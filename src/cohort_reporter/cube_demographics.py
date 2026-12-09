"""Build cube_demographics.csv: one row per sex x age band x ethnicity cell of the cohort.

Each row holds n (people), sum_age and sum_age_sq, so any roll-up is a SUM over rows and the
mean and SD of age can be rebuilt for any slice. Everything up to the cells runs in the
database; only the cells (a few dozen rows) are loaded into Python.

A cell with n at or below the threshold is not written, and n and both sums are rounded to the
rounding target. Both happen in the SQL (cells_query), so small cells never leave the database.
"""

from __future__ import annotations

from pathlib import Path

import polars as pl
from sqlalchemy import CTE, Engine

from cohort_reporter.config import Settings
from cohort_reporter.cube import CUBE_DIMS, cells_query, people_query

DEMOGRAPHICS_COLUMNS = ["cohort_name", *CUBE_DIMS, "n", "sum_age", "sum_age_sq"]


def build_cube_demographics(
    engine: Engine,
    settings: Settings,
    working_cohort_table: CTE,
    out_dir: str | Path,
    *,
    threshold: int,
    rounding_target: int,
) -> pl.DataFrame:
    """Build cube_demographics.csv from the working cohort."""
    people = people_query(working_cohort_table, settings)
    query = cells_query(people, threshold=threshold, rounding_target=rounding_target)

    with engine.connect() as conn:
        rows = conn.execute(query).all()  # the released cells: the only rows that leave the database

    cells = (
        pl.DataFrame(
            rows,
            schema={"sex": pl.String, "age_group": pl.String, "ethnicity": pl.String,
                    "n": pl.Int64, "sum_age": pl.Int64, "sum_age_sq": pl.Int64},
            orient="row",
        )
        .with_columns(cohort_name=pl.lit(settings.name))
        .select(DEMOGRAPHICS_COLUMNS)
        .sort(CUBE_DIMS)
    )

    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    cells.write_csv(out_dir / "cube_demographics.csv", quote_style="non_numeric")
    return cells
    