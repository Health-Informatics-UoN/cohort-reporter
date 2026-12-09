import polars as pl
import pytest
from sqlalchemy import inspect

from cohort_reporter import cli

RUN = ["cube", "--env-file", ""]  # settings from the test environment only
RUN_UNSUPPRESSED = [*RUN, "--unsuppressed"]


@pytest.fixture(autouse=True)
def people(omop):
    omop.cohort(1, 1, 2)
    omop.concept(8527, "White")
    omop.concept(8516, "Black or African American")
    omop.person(1, gender_concept_id=8532, year_of_birth=1990, race_concept_id=8527)
    omop.person(2, gender_concept_id=8507, year_of_birth=1950, race_concept_id=8516)
    omop.observation_period(1, "2000-01-01", "2010-12-31")
    omop.observation_period(2, "2000-01-01", "2010-12-31")


@pytest.fixture
def run_env(settings, engine, tmp_path, monkeypatch):
    """The CLI pointed at the DuckDB test database, writing to tmp_path."""
    monkeypatch.setattr(cli, "create_db_engine", lambda settings: engine)
    monkeypatch.setenv("COHORTREPORTER_OUT_DIR", str(tmp_path))
    return tmp_path


def test_obfuscates_by_default(run_env, capsys):
    # Two cells of one person each: both at or below the threshold, so nothing is released
    assert cli.main(RUN) == 0
    assert pl.read_csv(run_env / "cube_demographics.csv").height == 0
    out = capsys.readouterr().out
    assert "0 cells, 0 people" in out
    assert "(counts <= 10 suppressed, rounded to 10)" in out


def test_policy_comes_from_settings(run_env, monkeypatch, capsys):
    monkeypatch.setenv("COHORTREPORTER_LOW_NUMBER_SUPPRESSION_THRESHOLD", "0")
    monkeypatch.setenv("COHORTREPORTER_ROUNDING_TARGET", "5")
    assert cli.main(RUN) == 0
    assert pl.read_csv(run_env / "cube_demographics.csv")["n"].to_list() == [0, 0]  # 1 -> 0
    assert "(counts <= 0 suppressed, rounded to 5)" in capsys.readouterr().out


def test_unsuppressed_writes_exact_counts_and_says_so(run_env, capsys):
    assert cli.main(RUN_UNSUPPRESSED) == 0
    assert pl.read_csv(run_env / "cube_demographics.csv")["n"].sum() == 2
    out = capsys.readouterr().out
    assert "2 cells, 2 people" in out
    assert "(UNSUPPRESSED)" in out


def test_environment_variable_overrides_for_one_run(run_env, monkeypatch):
    monkeypatch.setenv("COHORTREPORTER_COHORT_NAME", "hepatitis_b")
    cli.main(RUN_UNSUPPRESSED)
    csv = pl.read_csv(run_env / "cube_demographics.csv")
    assert csv["cohort_name"].unique().to_list() == ["hepatitis_b"]


def test_errors_are_one_line_with_status_1(run_env, monkeypatch, capsys):
    monkeypatch.setenv("COHORTREPORTER_COHORT_ID", "99")
    assert cli.main(RUN) == 1
    assert capsys.readouterr().err.startswith("Error: No rows for cohort id 99")


def test_invalid_settings_name_the_variable(run_env, monkeypatch, capsys):
    monkeypatch.delenv("COHORTREPORTER_DB_NAME")
    assert cli.main(RUN) == 1
    assert "COHORTREPORTER_DB_NAME" in capsys.readouterr().err
    


def test_cohort_id_and_uuid_together_is_one_clear_error(run_env, monkeypatch, capsys):
    monkeypatch.setenv("COHORTREPORTER_COHORT_UUID", "abc-123")  # COHORT_ID is also set
    assert cli.main(RUN) == 1
    err = capsys.readouterr().err
    assert "set one of COHORTREPORTER_COHORT_ID or COHORTREPORTER_COHORT_UUID" in err
    assert "COHORTREPORTER_:" not in err


def test_cube_writes_nothing_to_the_database(run_env, engine):
    tables_before = inspect(engine).get_table_names(schema="cdm")
    assert cli.main(RUN) == 0
    assert inspect(engine).get_table_names(schema="cdm") == tables_before
    