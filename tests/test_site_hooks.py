import pytest

from cohort_reporter.site_hooks import ethnicity_by_person

WHITE, BLACK, ASIAN = 8527, 8516, 8515


def ethnicities(engine, settings) -> dict[int, str]:
    with engine.connect() as conn:
        return dict(conn.execute(ethnicity_by_person(settings)).all())


@pytest.mark.parametrize(
    ("concept_id", "concept_name"),
    [(WHITE, "White"), (BLACK, "Black or African American"), (ASIAN, "Asian")],
)
def test_uses_the_race_concept_name(engine, settings, omop, concept_id, concept_name):
    omop.concept(concept_id, concept_name)
    omop.person(1, race_concept_id=concept_id)
    assert ethnicities(engine, settings) == {1: concept_name}


def test_ignores_the_source_value(engine, settings, omop):
    omop.concept(8657, "American Indian or Alaska Native")
    omop.person(1, race_concept_id=8657, race_source_value="asian")  # wrong ETL mapping: fix there
    assert ethnicities(engine, settings) == {1: "American Indian or Alaska Native"}


def test_unknown_when_nothing_usable(engine, settings, omop):
    omop.person(1, race_source_value="white")              # concept 0, source value ignored
    omop.person(2, race_concept_id=999)                    # concept not in the vocabulary
    omop.concept(998, None)
    omop.person(3, race_concept_id=998)                    # concept with no name
    omop.concept(0, "No matching concept")
    omop.person(4, race_concept_id=0)                      # concept 0, even if in the vocabulary
    assert ethnicities(engine, settings) == {
        1: "Unknown", 2: "Unknown", 3: "Unknown", 4: "Unknown"
    }


def test_one_row_per_person(engine, settings, omop):
    omop.concept(WHITE, "White")
    for person_id in range(5):
        omop.person(person_id, race_concept_id=WHITE)
    assert len(ethnicities(engine, settings)) == 5
