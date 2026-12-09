"""cube_demographics.csv's counting logic, with exact counts (--unsuppressed).

Suppression and rounding are tested in test_small_counts.py.
"""

import polars as pl
import pytest

from cohort_reporter.cohort_source import prepare_cohort_table
from cohort_reporter.cube_demographics import DEMOGRAPHICS_COLUMNS, build_cube_demographics

EXACT = {"threshold": 0, "rounding_target": 0}  # as cube --unsuppressed

MALE, FEMALE = 8507, 8532
WHITE, ASIAN = 8527, 8515


@pytest.fixture(autouse=True)
def people(omop):
    # The index date is the end of each person's observation period
    omop.cohort(1, 1, 2, 3, 4)
    omop.concept(WHITE, "White")
    omop.concept(ASIAN, "Asian")
    omop.person(1, gender_concept_id=FEMALE, year_of_birth=1990, month_of_birth=6,
                day_of_birth=15, race_concept_id=WHITE)
    omop.observation_period(1, "2000-01-01", "2010-06-14")  # day before 20th birthday: 19
    omop.person(2, gender_concept_id=FEMALE, year_of_birth=1990, month_of_birth=6,
                day_of_birth=15, race_concept_id=WHITE)
    omop.observation_period(2, "2000-01-01", "2010-06-15")  # 20th birthday: 20
    omop.person(3, gender_concept_id=MALE, year_of_birth=2000, race_concept_id=ASIAN)
    omop.observation_period(3, "2000-01-01", "2010-12-31")  # no month/day: 1 Jan, so 10
    omop.person(4, year_of_birth=1940)                       # sex and ethnicity unrecorded
    omop.observation_period(4, "2000-01-01", "2010-01-01")  # 70


def build(engine, settings, tmp_path) -> pl.DataFrame:
    return build_cube_demographics(
        engine, settings, prepare_cohort_table(engine, settings), tmp_path, **EXACT
    )


def cells(engine, settings, tmp_path) -> dict[tuple, tuple]:
    return {
        (r["sex"], r["age_group"], r["ethnicity"]): (r["n"], r["sum_age"], r["sum_age_sq"])
        for r in build(engine, settings, tmp_path).iter_rows(named=True)
    }


def test_cells_and_sums(engine, settings, tmp_path):
    assert cells(engine, settings, tmp_path) == {
        ("Female", "18-49", "White"): (2, 19 + 20, 19**2 + 20**2),
        ("Male", "0-17", "Asian"): (1, 10, 100),
        ("None", "65+", "Unknown"): (1, 70, 4900),
    }


def test_every_cohort_member_counted_once(engine, settings, tmp_path):
    assert build(engine, settings, tmp_path)["n"].sum() == 4


def test_csv_written_with_cohort_name(engine, settings, tmp_path):
    build(engine, settings, tmp_path)
    csv = pl.read_csv(tmp_path / "cube_demographics.csv")
    assert csv.columns == DEMOGRAPHICS_COLUMNS
    assert csv["cohort_name"].unique().to_list() == ["cohort_1"]
    