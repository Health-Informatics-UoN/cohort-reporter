"""Site hooks: the parts that differ between sites' ETLs. Replace per site.

Each hook returns a SELECT with one row per person: person_id and one text column. The cube
left-joins it on subject_id, so anyone the hook leaves out (or gives NULL) counts as "Unknown".
Keep the column name and labels the same at every site so results stack.
"""

from __future__ import annotations

from sqlalchemy import Select, and_, case, column, func, select, table

from cohort_reporter.config import Settings

UNKNOWN = "Unknown"


def ethnicity_by_person(settings: Settings) -> Select:
    """person_id -> ethnicity.

    This version is for US-style data (e.g. Delphi dataset): race categories in race_source_value,
    with mixed values joined by '|'. The source value is used first because some ETLs map
    race_concept_id incorrectly (e.g. 'asian' -> 8657 American Indian); the concept name is
    the fallback. A UK site replaces this with its own ethnicity source.
    """
    person = table(
        "person",
        column("person_id"),
        column("race_concept_id"),
        column("race_source_value"),
        schema=settings.cdm_schema,
    )
    concept = table(
        "concept", column("concept_id"), column("concept_name"), schema=settings.cdm_schema
    )

    source = person.c.race_source_value
    ethnicity = case(
        (source.like("%|%"), "Mixed"),
        (source == "white", "White"),
        (source == "black", "Black"),
        (source.like("%asian%"), "Asian"),
        (source.like("%native american%"), "American Indian or Alaska Native"),
        (source.like("%pacific islander%"), "Native Hawaiian or Other Pacific Islander"),
        (
            and_(person.c.race_concept_id.is_not(None), person.c.race_concept_id != 0),
            concept.c.concept_name,
        ),
        else_=UNKNOWN,
    )

    return select(
        person.c.person_id,
        func.coalesce(ethnicity, UNKNOWN).label("ethnicity"),  # a concept with no name: Unknown
    ).select_from(person.outerjoin(concept, concept.c.concept_id == person.c.race_concept_id))