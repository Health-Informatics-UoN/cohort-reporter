import pytest

from cohort_reporter.site_hooks import ethnicity_by_person


def ethnicities(engine, settings) -> dict[int, str]:
    with engine.connect() as conn:
        return dict(conn.execute(ethnicity_by_person(settings)).all())


@pytest.mark.parametrize(
    ("race_source_value", "expected"),
    [
        ("white", "White"),
        ("black", "Black"),
        ("asian", "Asian"),
        ("native american", "American Indian or Alaska Native"),
        ("pacific islander", "Native Hawaiian or Other Pacific Islander"),
        ("white|black", "Mixed"),
    ],
)
def test_source_value_mapping(engine, settings, omop, race_source_value, expected):
    omop.person(1, race_source_value=race_source_value)
    assert ethnicities(engine, settings) == {1: expected}


def test_source_value_wins_over_a_wrong_concept(engine, settings, omop):
    omop.concept(8657, "American Indian or Alaska Native")
    omop.person(1, race_concept_id=8657, race_source_value="asian")  # a known ETL mistake
    assert ethnicities(engine, settings) == {1: "Asian"}


def test_falls_back_to_the_concept_name(engine, settings, omop):
    omop.concept(8527, "White")
    omop.person(1, race_concept_id=8527, race_source_value="something else")
    assert ethnicities(engine, settings) == {1: "White"}


def test_unknown_when_nothing_usable(engine, settings, omop):
    omop.person(1)                                         # no source value, concept 0
    omop.person(2, race_concept_id=999)                    # concept not in the vocabulary
    omop.concept(998, None)
    omop.person(3, race_concept_id=998)                    # concept with no name
    assert ethnicities(engine, settings) == {1: "Unknown", 2: "Unknown", 3: "Unknown"}


def test_one_row_per_person(engine, settings, omop):
    for person_id in range(5):
        omop.person(person_id, race_source_value="white")
    assert len(ethnicities(engine, settings)) == 5
    