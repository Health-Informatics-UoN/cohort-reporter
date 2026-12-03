"""Site hooks: the parts that differ between sites' ETLs. Replace per site.

Each hook returns a SELECT with one row per person: person_id and one text column. The cube
left-joins it on subject_id, so anyone the hook leaves out (or gives NULL) counts as "Unknown".
Keep the column name and labels the same at every site so results stack.
"""

from __future__ import annotations

from sqlalchemy import Select, and_, column, func, select, table

from cohort_reporter.config import Settings

UNKNOWN = "Unknown"


def ethnicity_by_person(settings: Settings) -> Select:
    """person_id -> ethnicity: the name of the person's race_concept_id in the OMOP vocabulary.

    Only the standard concept is used, so every site on the OMOP Race vocabulary gets the same
    labels. A race_concept_id of 0 or NULL, one missing from the concept table, or a concept with
    no name counts as "Unknown". race_source_value is ignored: a wrong mapping belongs fixed in
    the site's ETL. A site with another ethnicity source replaces this hook.
    """
    person = table(
        "person", column("person_id"), column("race_concept_id"), schema=settings.cdm_schema
    )
    concept = table(
        "concept", column("concept_id"), column("concept_name"), schema=settings.cdm_schema
    )

    return select(
        person.c.person_id,
        func.coalesce(concept.c.concept_name, UNKNOWN).label("ethnicity"),
    ).select_from(
        person.outerjoin(
            concept,
            and_(concept.c.concept_id == person.c.race_concept_id, concept.c.concept_id != 0),
        )
    )
