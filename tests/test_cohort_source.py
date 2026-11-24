from datetime import date

import pytest
from sqlalchemy import func, inspect, select, table

from cohort_reporter.cohort_source import prepare_cohort_table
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
        