from datetime import date

import pytest
from sqlalchemy import func, inspect, select, table

from cohort_reporter.cohort_source import prepare_cohort_table, resolve_cohort_id
from cohort_reporter.config import load_settings


@pytest.fixture(autouse=True)
def people(omop):
    omop.cohort(1, 10, 11, 11, 12, 13)  # 11 is listed twice
    omop.cohort(2, 14)
    omop.observation_period(10, "2000-01-01", "2004-12-31")
    omop.observation_period(10, "2005-01-01", "2011-06-30")  # 10 has two periods
    omop.observation_period(11, "2001-01-01", "2009-01-01")
    omop.observation_period(12, "2002-01-01", "2010-01-01")
    omop.observation_period(14, "2003-01-01", "2011-01-01")
    # 13 has no observation period


def read(engine, working_cohort_table):
    with engine.connect() as conn:
        query = select(working_cohort_table).order_by(working_cohort_table.c.subject_id)
        return conn.execute(query).all()


def test_index_date_is_end_of_latest_observation_period(engine, settings):
    rows = read(engine, prepare_cohort_table(engine, settings))
    assert [r.subject_id for r in rows] == [10, 11, 12]       # 13: no observation period
    assert rows[0].cohort_start_date == date(2011, 6, 30)      # latest of person 10's two
    assert all(r.cohort_start_date == r.cohort_end_date for r in rows)


def test_one_row_per_person_and_only_the_chosen_cohort(engine, settings):
    rows = read(engine, prepare_cohort_table(engine, settings))
    assert len(rows) == 3                                      # 11 once; 14 is cohort 2
    assert {r.cohort_definition_id for r in rows} == {1}


def test_written_to_results_schema_and_rebuilt_on_rerun(engine, settings):
    prepare_cohort_table(engine, settings)
    rows = read(engine, prepare_cohort_table(engine, settings))  # second run replaces the first
    assert len(rows) == 3
    assert inspect(engine).has_table("cr_cohort", schema="results")


def test_missing_table_and_empty_cohort_are_errors(engine, settings, monkeypatch):
    monkeypatch.setenv("COHORTREPORTER_COHORT_TABLE", "cdm.nope")
    with pytest.raises(ValueError, match="not found"):
        prepare_cohort_table(engine, load_settings(env_file=None))

    monkeypatch.setenv("COHORTREPORTER_COHORT_TABLE", "cdm.cohort")
    monkeypatch.setenv("COHORTREPORTER_COHORT_ID", "99")
    with pytest.raises(ValueError, match="No rows"):
        prepare_cohort_table(engine, load_settings(env_file=None))


def test_failed_rebuild_keeps_the_previous_copy(engine, settings, monkeypatch):
    prepare_cohort_table(engine, settings)
    monkeypatch.setenv("COHORTREPORTER_COHORT_ID", "99")
    with pytest.raises(ValueError):
        prepare_cohort_table(engine, load_settings(env_file=None))
    with engine.connect() as conn:
        count = select(func.count()).select_from(table("cr_cohort", schema="results"))
        assert conn.execute(count).scalar_one() == 3
        


@pytest.fixture
def by_uuid(monkeypatch):
    """Settings that name the cohort by Bunny's query UUID instead of its id."""

    def settings_for(uuid: str):
        monkeypatch.delenv("COHORTREPORTER_COHORT_ID")
        monkeypatch.setenv("COHORTREPORTER_COHORT_UUID", uuid)
        return load_settings(env_file=None)

    return settings_for


def test_cohort_id_given_is_used_as_is(engine, settings):
    assert resolve_cohort_id(engine, settings) == 1


def test_cohort_found_by_uuid(engine, omop, settings, by_uuid):
    omop.cohort_definition(1, "query-a")
    omop.cohort_definition(2, "query-b")
    rows = read(engine, prepare_cohort_table(engine, by_uuid("query-a")))
    assert [r.subject_id for r in rows] == [10, 11, 12]


def test_same_uuid_twice_takes_the_latest(engine, omop, settings, by_uuid):
    omop.cohort_definition(1, "query-a")
    omop.cohort_definition(2, "query-a")  # the query was run again
    assert resolve_cohort_id(engine, by_uuid("query-a")) == 2


def test_unknown_uuid_is_an_error(engine, omop, settings, by_uuid):
    omop.cohort_definition(1, "query-a")
    with pytest.raises(ValueError, match="No cohort named 'query-z'"):
        resolve_cohort_id(engine, by_uuid("query-z"))


def test_results_schema_is_created_if_missing(engine, settings, monkeypatch):
    monkeypatch.setenv("COHORTREPORTER_RESULTS_SCHEMA", "new_results")
    prepare_cohort_table(engine, load_settings(env_file=None))
    assert inspect(engine).has_table("cr_cohort", schema="new_results")
        