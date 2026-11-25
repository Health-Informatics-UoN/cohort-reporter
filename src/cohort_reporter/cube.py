"""Build cube.csv: one row per sex x age band x ethnicity cell of the cohort.

Each row holds n (people), sum_age and sum_age_sq, so any roll-up is a SUM over rows and the
mean and SD of age can be rebuilt for any slice. Everything up to the cells runs in the
database; only the cells (a few dozen rows) are loaded into Python.

UNSUPPRESSED: proof of concept only. Small cells are not hidden.
"""

from __future__ import annotations

from pathlib import Path

import polars as pl
from sqlalchemy import (
    Engine,
    Integer,
    Select,
    Subquery,
    Table,
    case,
    cast,
    column,
    extract,
    func,
    select,
    table,
)

from cohort_reporter.cohort_source import prepare_cohort_table
from cohort_reporter.config import ANALYSIS, Settings
from cohort_reporter.site_hooks import UNKNOWN, ethnicity_by_person

CUBE_DIMS = ["sex", "age_group", "ethnicity"]
CUBE_COLUMNS = ["cohort_name", *CUBE_DIMS, "n", "sum_age", "sum_age_sq"]

MALE, FEMALE = 8507, 8532  # OMOP gender concepts
NONE = "None"              # sex or age band not recorded (PatientProfiles' label)


def people_query(working_cohort_table: Table, settings: Settings) -> Subquery:
    """One row per cohort member: subject_id, sex, age at the index date, age_group, ethnicity.

    Age is in completed years at cohort_start_date (the index date). A missing month or day of
    birth is taken as 1, as PatientProfiles does.
    """
    person = table(
        "person",
        column("person_id"),
        column("gender_concept_id"),
        column("year_of_birth"),
        column("month_of_birth"),
        column("day_of_birth"),
        schema=settings.cdm_schema,
    )
    ethnicity = ethnicity_by_person(settings).subquery("ethnicity")
    cohort = working_cohort_table

    index_date = cohort.c.cohort_start_date
    birthday_not_yet = (
        cast(extract("month", index_date), Integer) * 100
        + cast(extract("day", index_date), Integer)
        < func.coalesce(person.c.month_of_birth, 1) * 100 + func.coalesce(person.c.day_of_birth, 1)
    )
    age = (
        cast(extract("year", index_date), Integer)
        - person.c.year_of_birth
        - case((birthday_not_yet, 1), else_=0)
    )
    sex = case(
        (person.c.gender_concept_id == MALE, "Male"),
        (person.c.gender_concept_id == FEMALE, "Female"),
        else_=NONE,
    )

    with_age = (
        select(
            cohort.c.subject_id,
            sex.label("sex"),
            age.label("age"),
            func.coalesce(ethnicity.c.ethnicity, UNKNOWN).label("ethnicity"),
        )
        .select_from(cohort)
        .outerjoin(person, person.c.person_id == cohort.c.subject_id)
        .outerjoin(ethnicity, ethnicity.c.person_id == cohort.c.subject_id)
        .subquery("with_age")
    )

    age_group = case(
        *[
            (with_age.c.age.between(lo, hi), label)
            for label, (lo, hi) in ANALYSIS.age_groups.items()
        ],
        else_=NONE,
    )
    return select(*with_age.c, age_group.label("age_group")).subquery("people")


def cells_query(people: Subquery) -> Select:
    """n, sum_age and sum_age_sq per sex x age band x ethnicity cell."""
    dims = [people.c[d] for d in CUBE_DIMS]
    return select(
        *dims,
        func.count(people.c.subject_id.distinct()).label("n"),
        func.sum(people.c.age).label("sum_age"),
        func.sum(people.c.age * people.c.age).label("sum_age_sq"),
    ).group_by(*dims)


def build_cube(engine: Engine, settings: Settings, out_dir: str | Path) -> pl.DataFrame:
    """Build the cube for the configured cohort and write <out_dir>/cube.csv."""
    working_cohort_table = prepare_cohort_table(engine, settings)
    query = cells_query(people_query(working_cohort_table, settings))

    with engine.connect() as conn:
        rows = conn.execute(query).all()  # the cells: the only rows that leave the database

    cells = (
        pl.DataFrame(
            rows,
            schema={"sex": pl.String, "age_group": pl.String, "ethnicity": pl.String,
                    "n": pl.Int64, "sum_age": pl.Int64, "sum_age_sq": pl.Int64},
            orient="row",
        )
        .with_columns(cohort_name=pl.lit(settings.name))
        .select(CUBE_COLUMNS)
        .sort(CUBE_DIMS)
    )

    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    cells.write_csv(out_dir / "cube.csv", quote_style="non_numeric")  # quoting as R's write.csv
    return cells
