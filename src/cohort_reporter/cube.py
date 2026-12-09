"""The cohort's people and cells, shared by every cube.

A cell is one sex x age band x ethnicity combination. people_query gives one row per cohort
member with their cell and index date; cells_query gives each cell's n, sum_age and sum_age_sq.
Both are lazy queries: nothing runs until a cube executes them.

Small counts are dealt with inside these queries, not afterwards in Python: a row whose exact
count is at or below the threshold is dropped by HAVING, and released values are rounded with
round_to() in the SELECT. With threshold 0 and rounding target 0 (cube --unsuppressed) the
counts are exact.
"""

from __future__ import annotations

from sqlalchemy import (
    CTE,
    Integer,
    Select,
    Subquery,
    case,
    cast,
    column,
    extract,
    func,
    literal_column,
    select,
    table,
)

from cohort_reporter.config import ANALYSIS, Settings
from cohort_reporter.site_hooks import UNKNOWN, ethnicity_by_person

CUBE_DIMS = ["sex", "age_group", "ethnicity"]

MALE, FEMALE = 8507, 8532  # OMOP gender concepts
NONE = "None"              # sex or age band not recorded (PatientProfiles' label)


def people_query(working_cohort_table: CTE, settings: Settings) -> Subquery:
    """One row per cohort member: subject_id, index_date, sex, age at the index date, age_group,
    ethnicity.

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
            index_date.label("index_date"),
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


def round_to(value, target: int):
    """value rounded to the nearest multiple of target, halves to the even multiple as Bunny's
    rounding() does (15 -> 20, 25 -> 20 for a target of 10). A target of 0 or 1 leaves it as is.

    Integer arithmetic only: Postgres and DuckDB disagree on integer division, but not on %.
    """
    if target <= 1:
        return value
    t = literal_column(str(int(target)), Integer)
    lower = value - value % t
    return case(
        (value % t * 2 < t, lower),
        (value % t * 2 > t, lower + t),
        (lower % (t * 2) == 0, lower),  # a half: whichever of lower, lower + t is even
        else_=lower + t,
    )


def cells_query(people: Subquery, *, threshold: int, rounding_target: int) -> Select:
    """n, sum_age and sum_age_sq per sex x age band x ethnicity cell, for cells of more than
    threshold people, rounded to rounding_target."""
    dims = [people.c[d] for d in CUBE_DIMS]
    n = func.count(people.c.subject_id.distinct())
    return (
        select(
            *dims,
            round_to(n, rounding_target).label("n"),
            round_to(func.sum(people.c.age), rounding_target).label("sum_age"),
            round_to(func.sum(people.c.age * people.c.age), rounding_target).label("sum_age_sq"),
        )
        .group_by(*dims)
        .having(n > threshold)  # the exact count, not the rounded one
    )
    