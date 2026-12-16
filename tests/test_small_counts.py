"""Suppression (HAVING count >= threshold, as in Bunny) and rounding (round_to), in both cubes."""

import pytest
from sqlalchemy import BigInteger, Column, MetaData, Table, insert, select

from cohort_reporter.cohort_source import prepare_cohort_table
from cohort_reporter.cube import cells_query, people_query, round_to
from cohort_reporter.cube_concepts import (
    ANY_TIME,
    LAST_YEAR,
    build_cube_concepts,
    common_concepts_query,
    concepts_query,
    prepare_person_concepts_table,
)
from cohort_reporter.cube_demographics import build_cube_demographics

DEFAULTS = {"threshold": 10, "rounding_target": 10}  # the settings' defaults, as Bunny's
EXACT = {"threshold": 0, "rounding_target": 0}       # as cube --unsuppressed

MALE, FEMALE = 8507, 8532
WHITE, ASIAN = 8527, 8515
ASTHMA, APPENDECTOMY, ASPIRIN = 100, 200, 300

F, M, S = ("Female", "18-49", "White"), ("Male", "0-17", "Asian"), ("None", "65+", "Unknown")
F_IDS, M_IDS, S_IDS = range(1, 26), range(101, 111), range(201, 210)  # 25, 10 and 9 people
F_AGES = [20 + i % 10 for i in F_IDS]                                   # 20 to 29


def half_up(value: int, nearest: int = 10) -> int:
    """Nearest multiple, halves away from zero: what Postgres's round() and Bunny's SQL give."""
    return nearest * ((value + nearest // 2) // nearest)


# ---- round_to on its own -------------------------------------------------------------------


@pytest.fixture
def numbers(engine):
    """cdm.numbers in the test database: one row for each n from 0 to 200."""
    t = Table("numbers", MetaData(), Column("n", BigInteger), schema="cdm")
    with engine.begin() as conn:
        t.create(conn)
        conn.execute(insert(t), [{"n": n} for n in range(201)])
    return t


def rounded(engine, numbers, target) -> dict[int, int]:
    with engine.connect() as conn:
        return dict(conn.execute(select(numbers.c.n, round_to(numbers.c.n, target))).all())


@pytest.mark.parametrize("target", [2, 3, 5, 7, 10, 20])
def test_round_to_is_the_nearest_multiple(engine, numbers, target):
    assert rounded(engine, numbers, target) == {n: half_up(n, target) for n in range(201)}


def test_halves_go_away_from_zero_as_in_bunny(engine, numbers):
    r = rounded(engine, numbers, 10)
    assert [r[n] for n in (11, 14, 15, 25, 35, 45)] == [10, 10, 20, 30, 40, 50]


@pytest.mark.parametrize("target", [0, 1])
def test_target_0_or_1_leaves_values_as_they_are(engine, numbers, target):
    assert rounded(engine, numbers, target) == {n: n for n in range(201)}


# ---- both cubes, with cells either side of the threshold -----------------------------------


@pytest.fixture(autouse=True)
def people(omop):
    # Index date (end of observation) 2010-12-31; no month or day of birth, so born 1 January
    omop.cohort(1, *F_IDS, *M_IDS, *S_IDS)
    omop.concept(WHITE, "White")
    omop.concept(ASIAN, "Asian")
    for i in F_IDS:
        omop.person(i, gender_concept_id=FEMALE, year_of_birth=1990 - i % 10, race_concept_id=WHITE)
    for i in M_IDS:
        omop.person(i, gender_concept_id=MALE, year_of_birth=2000, race_concept_id=ASIAN)
    for i in S_IDS:
        omop.person(i, year_of_birth=1940)
    for i in (*F_IDS, *M_IDS, *S_IDS):
        omop.observation_period(i, "2000-01-01", "2010-12-31")

    omop.concept(ASTHMA, "Asthma")
    omop.concept(APPENDECTOMY, "Appendectomy")
    omop.concept(ASPIRIN, "Aspirin")
    for i in (*range(1, 16), *range(101, 105)):  # 15 in F, 4 in M: 19 in the cohort
        omop.condition(i, ASTHMA, "2010-06-01")
    for i in range(1, 11):                       # 10 in F: at the threshold
        omop.drug(i, ASPIRIN, "2010-01-01", "2010-02-01")
    for i in range(1, 10):                       # 9 in F, and 9 in the cohort
        omop.procedure(i, APPENDECTOMY, "2010-12-31")


def demographics(engine, settings, tmp_path, rules) -> dict[tuple, tuple]:
    cells = build_cube_demographics(
        engine, settings, prepare_cohort_table(engine, settings), tmp_path, **rules
    )
    return {
        (r["sex"], r["age_group"], r["ethnicity"]): (r["n"], r["sum_age"], r["sum_age_sq"])
        for r in cells.iter_rows(named=True)
    }


def concepts(engine, settings, tmp_path, rules) -> dict[tuple, int]:
    rows = build_cube_concepts(
        engine, settings, prepare_cohort_table(engine, settings), tmp_path, **rules
    )
    return {
        ((r["sex"], r["age_group"], r["ethnicity"]), r["domain"], r["window"], r["concept_id"]):
            r["n_with_concept"]
        for r in rows.iter_rows(named=True)
    }


def test_demographics_suppressed_and_rounded(engine, settings, tmp_path):
    sum_age, sum_age_sq = sum(F_AGES), sum(a * a for a in F_AGES)
    assert sum_age == 605                                # a half: released as 610
    assert demographics(engine, settings, tmp_path, DEFAULTS) == {
        F: (30, half_up(sum_age), half_up(sum_age_sq)),  # n = 25: a half, up to 30
        M: (10, 100, 1000),                              # n = 10: at the threshold, released
        # S (n = 9, below the threshold) is not released
    }


def test_demographics_exact(engine, settings, tmp_path):
    assert demographics(engine, settings, tmp_path, EXACT) == {
        F: (25, sum(F_AGES), sum(a * a for a in F_AGES)),
        M: (10, 100, 1000),
        S: (9, 630, 44100),
    }


def test_concepts_suppressed_and_rounded(engine, settings, tmp_path):
    assert concepts(engine, settings, tmp_path, DEFAULTS) == {
        (F, "condition", ANY_TIME, ASTHMA): 20,   # 15: a half, up to 20
        (F, "condition", LAST_YEAR, ASTHMA): 20,
        (F, "drug", ANY_TIME, ASPIRIN): 10,       # 10: at the threshold, released
        (F, "drug", LAST_YEAR, ASPIRIN): 10,
        # M's asthma (4) is suppressed in its cell although 19 have it in the cohort;
        # appendectomy (9) is below the threshold, so it is not released anywhere
    }


def test_concepts_exact(engine, settings, tmp_path):
    c = concepts(engine, settings, tmp_path, EXACT)
    assert c[(F, "condition", ANY_TIME, ASTHMA)] == 15
    assert c[(M, "condition", ANY_TIME, ASTHMA)] == 4
    assert c[(F, "drug", ANY_TIME, ASPIRIN)] == 10
    assert c[(F, "procedure", ANY_TIME, APPENDECTOMY)] == 9
    assert min(c.values()) > 0


def test_concepts_below_the_threshold_in_the_cohort_are_dropped_early(engine, settings):
    people = people_query(prepare_cohort_table(engine, settings), settings)
    person_concepts = prepare_person_concepts_table(settings, people)

    def common(threshold) -> set[int]:
        query = select(common_concepts_query(person_concepts, people, threshold=threshold))
        with engine.connect() as conn:
            return {row.concept_id for row in conn.execute(query)}

    assert common(10) == {ASTHMA, ASPIRIN}
    assert common(0) == {ASTHMA, ASPIRIN, APPENDECTOMY}


def test_small_counts_are_dropped_in_the_sql(engine, settings):
    people = people_query(prepare_cohort_table(engine, settings), settings)
    person_concepts = prepare_person_concepts_table(settings, people)
    for query in (
        cells_query(people, **DEFAULTS),
        concepts_query(settings, people, person_concepts, **DEFAULTS),
    ):
        assert "HAVING count(DISTINCT" in str(query.compile(engine))
        