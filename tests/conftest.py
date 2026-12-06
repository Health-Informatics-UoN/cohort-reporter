"""Shared test fixtures: a small OMOP database in DuckDB, and settings pointing at it."""

from datetime import date

import pytest
from sqlalchemy import (
    BigInteger,
    Column,
    Date,
    Integer,
    MetaData,
    String,
    Table,
    create_engine,
    insert,
)
from sqlalchemy.schema import CreateSchema

from cohort_reporter.config import load_settings

# The OMOP tables the tests need, with only the columns the code uses
_metadata = MetaData()
COHORT = Table(
    "cohort", _metadata,
    Column("cohort_definition_id", Integer),
    Column("subject_id", BigInteger),
    Column("cohort_start_date", Date),
    Column("cohort_end_date", Date),
    schema="cdm",
)
COHORT_DEFINITION = Table(
    "cohort_definition", _metadata,
    Column("cohort_definition_id", Integer),
    Column("cohort_definition_name", String),  # Bunny writes the query UUID here
    schema="cdm",
)
OBSERVATION_PERIOD = Table(
    "observation_period", _metadata,
    Column("person_id", BigInteger),
    Column("observation_period_start_date", Date),
    Column("observation_period_end_date", Date),
    schema="cdm",
)

PERSON = Table(
    "person", _metadata,
    Column("person_id", BigInteger),
    Column("gender_concept_id", Integer),
    Column("year_of_birth", Integer),
    Column("month_of_birth", Integer),
    Column("day_of_birth", Integer),
    Column("race_concept_id", Integer),
    Column("race_source_value", String),
    schema="cdm",
)
CONCEPT = Table(
    "concept", _metadata,
    Column("concept_id", Integer),
    Column("concept_name", String),
    schema="cdm",
)

CONDITION_OCCURRENCE = Table(
    "condition_occurrence", _metadata,
    Column("person_id", BigInteger),
    Column("condition_concept_id", Integer),
    Column("condition_start_date", Date),
    schema="cdm",
)
PROCEDURE_OCCURRENCE = Table(
    "procedure_occurrence", _metadata,
    Column("person_id", BigInteger),
    Column("procedure_concept_id", Integer),
    Column("procedure_date", Date),
    schema="cdm",
)
DRUG_EXPOSURE = Table(
    "drug_exposure", _metadata,
    Column("person_id", BigInteger),
    Column("drug_concept_id", Integer),
    Column("drug_exposure_start_date", Date),
    Column("drug_exposure_end_date", Date),
    schema="cdm",
)

BUNNY_RUN_DATE = date(2026, 11, 23)  # Bunny writes the date the query ran as cohort_start_date


class Omop:
    """Add rows to the test database in one line each."""

    def __init__(self, engine):
        self.engine = engine

    def cohort(self, cohort_id: int, *person_ids: int) -> None:
        rows = [
            {"cohort_definition_id": cohort_id, "subject_id": p,
             "cohort_start_date": BUNNY_RUN_DATE, "cohort_end_date": BUNNY_RUN_DATE}
            for p in person_ids
        ]
        with self.engine.begin() as conn:
            conn.execute(insert(COHORT), rows)

    def cohort_definition(self, cohort_id: int, name: str) -> None:
        self._insert(COHORT_DEFINITION, cohort_definition_id=cohort_id, cohort_definition_name=name)

    def person(
        self,
        person_id: int,
        *,
        gender_concept_id: int = 0,
        year_of_birth: int = 1980,
        month_of_birth: int | None = None,
        day_of_birth: int | None = None,
        race_concept_id: int = 0,
        race_source_value: str | None = None,
    ) -> None:
        row = {"person_id": person_id, "gender_concept_id": gender_concept_id,
               "year_of_birth": year_of_birth, "month_of_birth": month_of_birth,
               "day_of_birth": day_of_birth, "race_concept_id": race_concept_id,
               "race_source_value": race_source_value}
        with self.engine.begin() as conn:
            conn.execute(insert(PERSON), [row])

    def concept(self, concept_id: int, concept_name: str | None) -> None:
        with self.engine.begin() as conn:
            conn.execute(insert(CONCEPT), [{"concept_id": concept_id, "concept_name": concept_name}])

    def condition(self, person_id: int, concept_id: int, on: str) -> None:
        self._insert(CONDITION_OCCURRENCE, person_id=person_id, condition_concept_id=concept_id,
                     condition_start_date=date.fromisoformat(on))

    def procedure(self, person_id: int, concept_id: int, on: str) -> None:
        self._insert(PROCEDURE_OCCURRENCE, person_id=person_id, procedure_concept_id=concept_id,
                     procedure_date=date.fromisoformat(on))

    def drug(self, person_id: int, concept_id: int, start: str, end: str | None = None) -> None:
        self._insert(DRUG_EXPOSURE, person_id=person_id, drug_concept_id=concept_id,
                     drug_exposure_start_date=date.fromisoformat(start),
                     drug_exposure_end_date=date.fromisoformat(end) if end else None)

    def _insert(self, table: Table, **row) -> None:
        with self.engine.begin() as conn:
            conn.execute(insert(table), [row])

    def observation_period(self, person_id: int, start: str, end: str) -> None:
        row = {"person_id": person_id,
               "observation_period_start_date": date.fromisoformat(start),
               "observation_period_end_date": date.fromisoformat(end)}
        with self.engine.begin() as conn:
            conn.execute(insert(OBSERVATION_PERIOD), [row])


@pytest.fixture
def engine(tmp_path):
    """An empty OMOP database (cdm and results schemas) in a temporary DuckDB file.

    A file rather than :memory:, so every pooled connection sees the same database."""
    engine = create_engine(f"duckdb:///{tmp_path / 'omop.duckdb'}")
    with engine.begin() as conn:
        conn.execute(CreateSchema("cdm"))
        conn.execute(CreateSchema("results"))
        _metadata.create_all(conn)
    yield engine
    engine.dispose()


@pytest.fixture
def omop(engine):
    return Omop(engine)


@pytest.fixture
def settings(monkeypatch):
    """Settings pointing at the test database's schemas, cohort 1."""
    env = {
        "COHORTREPORTER_DB_NAME": "omop",
        "COHORTREPORTER_DB_USER": "postgres",
        "COHORTREPORTER_DB_PASSWORD": "secret",
        "COHORTREPORTER_CDM_SCHEMA": "cdm",
        "COHORTREPORTER_RESULTS_SCHEMA": "results",
        "COHORTREPORTER_COHORT_TABLE": "cdm.cohort",
        "COHORTREPORTER_COHORT_ID": "1",
    }
    for key, value in env.items():
        monkeypatch.setenv(key, value)
    return load_settings(env_file=None)
    