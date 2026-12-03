import polars as pl
import pytest

from cohort_reporter import cube_concepts
from cohort_reporter.cohort_source import prepare_cohort_table
from cohort_reporter.config import Analysis
from cohort_reporter.cube_concepts import ANY_TIME, CONCEPT_COLUMNS, LAST_YEAR, build_cube_concepts

MALE, FEMALE = 8507, 8532
WHITE, ASIAN = 8527, 8515
ASTHMA, APPENDECTOMY, ASPIRIN = 100, 200, 300

F, M = ("Female", "18-49", "White"), ("Male", "0-17", "Asian")  # the two cells


@pytest.fixture(autouse=True)
def people(omop):
    # Everyone's index date (end of observation) is 2010-12-31, so "Last year" starts 2009-12-31
    omop.cohort(1, 1, 2, 3, 4)
    omop.concept(WHITE, "White")
    omop.concept(ASIAN, "Asian")
    for person_id in (1, 2):
        omop.person(person_id, gender_concept_id=FEMALE, year_of_birth=1990,
                    race_concept_id=WHITE)
    for person_id in (3, 4):
        omop.person(person_id, gender_concept_id=MALE, year_of_birth=2000,
                    race_concept_id=ASIAN)
    for person_id in (1, 2, 3, 4):
        omop.observation_period(person_id, "2000-01-01", "2010-12-31")

    omop.concept(ASTHMA, "Asthma")
    omop.concept(APPENDECTOMY, "Appendectomy")
    omop.concept(ASPIRIN, "Aspirin")

    omop.condition(1, ASTHMA, "2005-01-01")                  # any time, not last year
    omop.condition(3, ASTHMA, "2010-06-01")                  # last year
    omop.condition(2, 0, "2010-06-01")                       # unmapped: ignored
    omop.procedure(2, APPENDECTOMY, "2010-12-31")            # on the index date: last year
    omop.drug(4, ASPIRIN, "2009-01-01", "2010-03-01")        # started before, ended last year
    omop.drug(1, ASPIRIN, "2011-01-05")                      # after the index date: ignored


def build(engine, settings, tmp_path) -> pl.DataFrame:
    return build_cube_concepts(engine, settings, prepare_cohort_table(engine, settings), tmp_path)


def counts(concepts: pl.DataFrame) -> dict[tuple, int]:
    return {
        ((r["sex"], r["age_group"], r["ethnicity"]), r["domain"], r["window"], r["concept_id"]):
            r["n_with_concept"]
        for r in concepts.iter_rows(named=True)
    }


def test_people_per_cell_concept_and_window(engine, settings, tmp_path):
    c = counts(build(engine, settings, tmp_path))
    assert c[(F, "condition", ANY_TIME, ASTHMA)] == 1
    assert c[(M, "condition", ANY_TIME, ASTHMA)] == 1
    assert c[(F, "condition", LAST_YEAR, ASTHMA)] == 0       # person 1's was in 2005
    assert c[(M, "condition", LAST_YEAR, ASTHMA)] == 1
    assert c[(F, "procedure", LAST_YEAR, APPENDECTOMY)] == 1  # index date counts
    assert c[(M, "drug", LAST_YEAR, ASPIRIN)] == 1            # exposure ended within the year
    assert c[(F, "drug", ANY_TIME, ASPIRIN)] == 0             # started after the index date


def test_every_cell_has_every_concept(engine, settings, tmp_path):
    concepts = build(engine, settings, tmp_path)
    assert concepts.height == 2 * 6                           # 2 cells x 6 concept/window pairs
    assert set(concepts["n"].to_list()) == {2}                # each cell's n, on every row
    assert 0 not in concepts["concept_id"].to_list()          # unmapped records never appear


def test_prevalence_rolls_up_by_summing(engine, settings, tmp_path):
    asthma = build(engine, settings, tmp_path).filter(
        (pl.col("concept_id") == ASTHMA) & (pl.col("window") == ANY_TIME)
    )
    assert asthma["n_with_concept"].sum() / asthma["n"].sum() == 2 / 4


def test_rare_concepts_are_dropped(engine, settings, tmp_path, monkeypatch):
    # Keep only concepts held by at least half the cohort: just asthma, any time (2 of 4)
    monkeypatch.setattr(cube_concepts, "ANALYSIS", Analysis(concept_min_frequency=0.5))
    concepts = build(engine, settings, tmp_path)
    kept = concepts.select("domain", "window", "concept_id").unique().rows()
    assert kept == [("condition", ANY_TIME, ASTHMA)]


def test_csv_written(engine, settings, tmp_path):
    build(engine, settings, tmp_path)
    csv = pl.read_csv(tmp_path / "cube_concepts.csv")
    assert csv.columns == CONCEPT_COLUMNS
    assert set(csv["concept_name"].to_list()) == {"Asthma", "Appendectomy", "Aspirin"}
    