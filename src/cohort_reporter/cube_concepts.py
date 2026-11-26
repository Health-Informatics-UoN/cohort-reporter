"""Build cube_concepts.csv: people with each common concept, per cube cell, domain and window.

A record counts in "Any time before" if it started on or before the index date, and in "Last
year" if it also ended within ANALYSIS.recent_window_days before it. Conditions and procedures
are single-day records; drug exposures run from start to end. Concepts held by at least
ANALYSIS.concept_min_frequency of the cohort are kept, and every cell gets a row for each of
them (0 if nobody in the cell has it), so in any slice prevalence = SUM(n_with_concept) / SUM(n).

The windows overlap ("Last year" is inside "Any time before"), so never sum across windows.

Everything runs in the database; only the finished rows (cells x concepts) are loaded.
UNSUPPRESSED: proof of concept only.
"""

from __future__ import annotations

from pathlib import Path

import polars as pl
from sqlalchemy import (
    BigInteger,
    Column,
    Engine,
    Integer,
    MetaData,
    Select,
    String,
    Subquery,
    Table,
    and_,
    case,
    column,
    func,
    insert,
    literal_column,
    select,
    table,
    true,
    union_all,
)

from cohort_reporter.config import ANALYSIS, Settings
from cohort_reporter.cube import CUBE_DIMS, cells_query, people_query

ANY_TIME = "Any time before"
LAST_YEAR = "Last year"

PERSON_CONCEPTS_TABLE = "cr_cohort_concepts"
# "window" is reserved in SQL, so the column is time_window in the database and window in the CSV
CONCEPT_KEYS = ["domain", "time_window", "concept_id"]
CONCEPT_COLUMNS = [
    "cohort_name", *CUBE_DIMS,
    "domain", "window", "concept_id", "concept_name", "n_with_concept", "n",
]


def _text(value: str):
    """A fixed text value written into the SQL (not a bound parameter, so UNIONs type it)."""
    return literal_column(f"'{value}'", String)


def _days(n: int):
    """A whole number of days written into the SQL, so date - n is date arithmetic everywhere."""
    return literal_column(str(int(n)), Integer)


def events_query(settings: Settings) -> Select: 
    """Every clinical event as person_id, domain, concept_id, start_date, end_date.

    To add a domain, add another SELECT to the union.
    """
    cdm = settings.cdm_schema 
    condition = table(
        "condition_occurrence", 
        column("person_id"), 
        column("condition_concept_id"), 
        column("condition_start_date"), 
        schema=cdm 
    )
    procedure = table(
        "procedure_occurrence", 
        column("person_id"), 
        column("procedure_concept_id"), 
        column("procedure_date"), 
        schema=cdm 
    )
    drug = table(
        "drug_exposure",
        column("person_id"), 
        column("drug_concept_id"),
        column("drug_exposure_start_date"), 
        column("drug_exposure_end_date"),
        schema=cdm,
    )
    # This return statement stacks the tables via row-wise binding (vertically) 
    return union_all(
        select(
            condition.c.person_id,
            _text("condition").label("domain"),
            condition.c.condition_concept_id.label("concept_id"),
            condition.c.condition_start_date.label("start_date"),
            condition.c.condition_start_date.label("end_date"),
        ),
        select(
            procedure.c.person_id,
            _text("procedure").label("domain"),
            procedure.c.procedure_concept_id.label("concept_id"),
            procedure.c.procedure_date.label("start_date"),
            procedure.c.procedure_date.label("end_date"),
        ),
        select(
            drug.c.person_id,
            _text("drug").label("domain"),
            drug.c.drug_concept_id.label("concept_id"),
            drug.c.drug_exposure_start_date.label("start_date"),
            func.coalesce(
                drug.c.drug_exposure_end_date, drug.c.drug_exposure_start_date
            ).label("end_date"),
        ),
    )


def prepare_person_concepts_table(
    engine: Engine, 
    settings: Settings, 
    people: Subquery, 
    name: str = PERSON_CONCEPTS_TABLE
) -> Table:
    """One row per person, concept and window, saved in the results schema.

    This is the expensive step (every event of every cohort member), so it is written once
    and reused by the later queries, like the R version's compute().
    """
    events = events_query(settings).subquery("events")
    index_date = people.c.index_date
    recent = case(
        (events.c.end_date >= index_date - _days(ANALYSIS.recent_window_days), 1), else_=0
    )
    flags = (
        select(
            people.c.subject_id,
            events.c.domain,
            events.c.concept_id,
            func.max(recent).label("recent"),
        )
        .select_from(people.join(events, events.c.person_id == people.c.subject_id))
        .where(events.c.concept_id != 0, events.c.start_date <= index_date)
        .group_by(people.c.subject_id, events.c.domain, events.c.concept_id)
        .subquery("flags")
    )
    rows = union_all(
        select(
            flags.c.subject_id, flags.c.domain, flags.c.concept_id,
            _text(ANY_TIME).label("time_window"),
        ),
        select(
            flags.c.subject_id, flags.c.domain, flags.c.concept_id,
            _text(LAST_YEAR).label("time_window"),
        ).where(flags.c.recent == 1),
    )

    person_concepts = Table(
        name,
        MetaData(),
        Column("subject_id", BigInteger, nullable=False),
        Column("domain", String, nullable=False),
        Column("concept_id", Integer, nullable=False),
        Column("time_window", String, nullable=False),
        schema=settings.results_schema,
    )
    with engine.begin() as conn:  # one transaction: an error rolls everything back
        person_concepts.drop(conn, checkfirst=True)
        person_concepts.create(conn)
        conn.execute(
            insert(person_concepts).from_select(
                ["subject_id", "domain", "concept_id", "time_window"], rows
            )
        )
    return person_concepts


def common_concepts_query(person_concepts: Table, people: Subquery) -> Subquery:
    """Domain, window and concept held by at least concept_min_frequency of the cohort.

    The threshold is on the whole cohort, not per cell, so every cell lists the same concepts.
    """
    cohort_size = select(func.count()).select_from(people).scalar_subquery().correlate(None)
    keys = [person_concepts.c[k] for k in CONCEPT_KEYS]
    return (
        select(*keys)
        .group_by(*keys)
        .having(func.count() >= ANALYSIS.concept_min_frequency * cohort_size)
        .subquery("common")
    )


def concepts_query(
    settings: Settings, 
    people: Subquery, 
    person_concepts: Table
) -> Select: 
    """Every cell x every common concept, with n_with_concept (0 if nobody) and the cell's n."""
    common = common_concepts_query(person_concepts, people)
    concept = table(
        "concept", 
        column("concept_id"), 
        column("concept_name"), 
        schema=settings.cdm_schema
    )
    concept_list = (
        select(*common.c, concept.c.concept_name)
        .select_from(common.outerjoin(concept, concept.c.concept_id == common.c.concept_id))
        .subquery("concept_list")
    )

    dims = [people.c[d] for d in CUBE_DIMS]
    keys = [person_concepts.c[k] for k in CONCEPT_KEYS]
    counts = (
        select(*dims, *keys, func.count(person_concepts.c.subject_id.distinct()).label("n_with_concept"))
        .select_from(
            person_concepts.join(people, people.c.subject_id == person_concepts.c.subject_id).join(
                common, and_(*[common.c[k] == person_concepts.c[k] for k in CONCEPT_KEYS])
            )
        )
        .group_by(*dims, *keys)
        .subquery("counts")
    )

    cells = cells_query(people).subquery("cells")
    same_cell = [counts.c[d] == cells.c[d] for d in CUBE_DIMS]
    same_concept = [counts.c[k] == concept_list.c[k] for k in CONCEPT_KEYS]
    return select(
        *[cells.c[d] for d in CUBE_DIMS],
        *[concept_list.c[k] for k in CONCEPT_KEYS],
        concept_list.c.concept_name,
        func.coalesce(counts.c.n_with_concept, 0).label("n_with_concept"),
        cells.c.n,
    ).select_from(
        cells.join(concept_list, true()).outerjoin(counts, and_(*same_cell, *same_concept))
    )


def build_cube_concepts(
    engine: Engine, settings: Settings, working_cohort_table: Table, out_dir: str | Path
) -> pl.DataFrame:
    """Build cube_concepts.csv from the prepared working cohort table."""
    people = people_query(working_cohort_table, settings)
    person_concepts = prepare_person_concepts_table(engine, settings, people)

    with engine.connect() as conn:
        rows = conn.execute(concepts_query(settings, people, person_concepts)).all()

    concepts = (
        pl.DataFrame(
            rows,
            schema={
                "sex": pl.String, "age_group": pl.String, "ethnicity": pl.String,
                "domain": pl.String, "time_window": pl.String, "concept_id": pl.Int64,
                "concept_name": pl.String, "n_with_concept": pl.Int64, "n": pl.Int64,
            },
            orient="row",
        )
        .rename({"time_window": "window"})
        .with_columns(cohort_name=pl.lit(settings.name))
        .select(CONCEPT_COLUMNS)
        .sort([*CUBE_DIMS, "domain", "window", "concept_id"])
    )

    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    concepts.write_csv(out_dir / "cube_concepts.csv", quote_style="non_numeric")
    return concepts
