"""The working cohort that every cube is built from, as a query: nothing is written."""

from __future__ import annotations

from sqlalchemy import CTE, Engine, column, func, inspect, select, table

from cohort_reporter.config import Settings

WORKING_COHORT_TABLE = "cr_cohort"


def prepare_cohort_table(
    engine: Engine, settings: Settings, name: str = WORKING_COHORT_TABLE
) -> CTE:
    """The cohort with its index date moved, as a CTE the cubes build on.

    One row per person, with cohort_start_date (the index date) and cohort_end_date both set to
    the end of the person's latest observation period: Bunny's rows carry the date the query
    ran, so they have no usable index date of their own. People with no observation period are
    dropped.

    Read only: the cohort and CDM tables are only queried and nothing is written, so it
    needs no write access (a TRE's per-job database user usually has none). The cohort
    is checked to be non-empty here, so a bad id or UUID fails early.
    """
    source_schema, source_table = settings.cohort_schema_table
    if not inspect(engine).has_table(source_table, schema=source_schema):
        raise ValueError(f"Cohort table not found: {source_schema}.{source_table}")
    cohort_id = resolve_cohort_id(engine, settings)

    # Lightweight descriptions of the source tables: only the columns used, no reflection
    source_cohort = table(
        source_table, column("cohort_definition_id"), column("subject_id"), schema=source_schema
    )
    observation = table(
        "observation_period",
        column("person_id"),
        column("observation_period_end_date"),
        schema=settings.cdm_schema,
    )

    people = (
        select(source_cohort.c.cohort_definition_id, source_cohort.c.subject_id)
        .where(source_cohort.c.cohort_definition_id == cohort_id)
        .distinct()
        .subquery("people")
    )
    last_end = (
        select(
            observation.c.person_id,
            func.max(observation.c.observation_period_end_date).label("end_date"),
        )
        .group_by(observation.c.person_id)
        .subquery("last_end")
    )
    working_rows = select(
        people.c.cohort_definition_id,
        people.c.subject_id,
        last_end.c.end_date.label("cohort_start_date"),
        last_end.c.end_date.label("cohort_end_date"),
    ).join_from(people, last_end, people.c.subject_id == last_end.c.person_id)

    working_cohort = working_rows.cte(name)

    with engine.connect() as conn:
        n = conn.execute(select(func.count()).select_from(working_cohort)).scalar_one()
    if n == 0:
        raise ValueError(
            f"No rows for cohort id {cohort_id} in {source_schema}.{source_table} "
            "(or none of its people have an observation period)"
        )
    return working_cohort


def resolve_cohort_id(engine: Engine, settings: Settings) -> int:
    """The cohort id: as given, or looked up from Bunny's cohort_definition by query UUID.
    The latest wins if the same UUID was run more than once."""
    if settings.cohort_id is not None:
        return settings.cohort_id
    schema, _ = settings.cohort_schema_table
    definition = table(
        "cohort_definition",
        column("cohort_definition_id"),
        column("cohort_definition_name"),
        schema=schema,
    )
    with engine.connect() as conn:
        cohort_id = conn.execute(
            select(func.max(definition.c.cohort_definition_id))
            .where(definition.c.cohort_definition_name == settings.cohort_uuid)
        ).scalar_one()
    if cohort_id is None:
        raise ValueError(
            f"No cohort named {settings.cohort_uuid!r} in {schema}.cohort_definition "
            "(Bunny logs a failed write and still exits 0: check its log)"
        )
    return cohort_id
    