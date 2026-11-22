#' cube_concepts.csv: people with each common concept, per cell, domain and window
#'
#' A record counts in "Any time before" if it started on or before the index date, and in
#' "Last year" if it also ended within the 365 days before it. Concepts held by at least
#' minFreq of a cohort are kept, and every cell gets a row for each (0 if nobody has it).
#' @noRd
buildCubeConcepts <- function(cdm, people, cells, target, cubeDims, minFreq = 0.01) {
  stopifnot("cohort_definition_id" %in% cubeDims)

  personConcepts <- buildPersonConcepts(
    cdm,
    people,
    target
  )

  keep <- filterCommonConcepts(
    personConcepts,
    people,
    minFreq
  )

  counts <- countCellConcepts(
    cdm,
    personConcepts,
    keep,
    people,
    cubeDims
  )

  completeCellConcepts(
    cells,
    counts,
    cubeDims
  )
}


#' All clinical events as person_id, domain, concept_id, start_date, end_date
#'
#' Conditions and procedures are single-day records (end = start); drug exposures run from
#' start to end. To add a domain, add another block to the list.
#' @noRd
cubeEvents <- function(cdm) {
    # union_all() takes two tables only (a third is silently ignored), so fold over the list
    Reduce(
        dplyr::union_all, 
        list(
            cdm$condition_occurrence |>
                dplyr::transmute(
                    person_id = .data$person_id, 
                    domain = "condition",
                    concept_id = .data$condition_concept_id,
                    start_date = .data$condition_start_date,
                    end_date = .data$condition_start_date
                ),
            cdm$procedure_occurrence |>
                dplyr::transmute(
                    person_id = .data$person_id, 
                    domain = "procedure",
                    concept_id = .data$procedure_concept_id,
                    start_date = .data$procedure_date, 
                    end_date = .data$procedure_date
                ),
            cdm$drug_exposure |>
            dplyr::transmute(
                person_id = .data$person_id, 
                domain = "drug",
                concept_id = .data$drug_concept_id,
                start_date = .data$drug_exposure_start_date,
                end_date = dplyr::coalesce(.data$drug_exposure_end_date, .data$drug_exposure_start_date)
            )
        )
    )
}


#' Build person-level concepts for each time window
#' @noRd
buildPersonConcepts <- function(cdm, people, target) {
  cohortKey <- "cohort_definition_id"
  personKeys <- c(cohortKey, "subject_id")
  conceptKeys <- c("domain", "concept_id")

  flags <- people |>
    dplyr::select(
      dplyr::all_of(personKeys),
      index = "cohort_start_date"
    ) |>
    dplyr::inner_join(
      cubeEvents(cdm),
      by = c("subject_id" = "person_id")
    ) |>
    dplyr::filter(
      .data$concept_id != 0,
      .data$start_date <= .data$index
    ) |>
    dplyr::mutate(
      recent = dplyr::if_else(
        .data$end_date >= .data$index - 365L, 1L, 0L
      )
    ) |>
    dplyr::group_by(
      dplyr::across(dplyr::all_of(c(personKeys, conceptKeys)))
    ) |>
    dplyr::summarise(
      recent = max(.data$recent, na.rm = TRUE),
      .groups = "drop"
    )

  dplyr::union_all(
    flags |>
      dplyr::mutate(window = "Any time before"),
    flags |>
      dplyr::filter(.data$recent == 1L) |>
      dplyr::mutate(window = "Last year")
  ) |>
    dplyr::select(-"recent") |>
    dplyr::compute(
      name = paste0(target, "_concepts"),
      temporary = FALSE
    )
}


#' Keep concepts meeting the cohort prevalence threshold
#' @noRd
filterCommonConcepts <- function(personConcepts, people, minFreq = 0.01) {
  cohortConceptKeys <- c(
    "cohort_definition_id",
    "domain",
    "concept_id",
    "window"
  )

  personConcepts |>
    dplyr::count(
      dplyr::across(dplyr::all_of(cohortConceptKeys))
    ) |>
    dplyr::inner_join(
      people |>
        dplyr::count(
          cohort_definition_id,
          name = "n_cohort"
        ),
      by = "cohort_definition_id"
    ) |>
    dplyr::filter(
      .data$n >= minFreq * .data$n_cohort
    ) |>
    dplyr::select(dplyr::all_of(cohortConceptKeys))
}


#' Count people with each retained concept in each cube cell
#' @noRd
countCellConcepts <- function(cdm, personConcepts, keep, people, cubeDims) {
  cohortConceptKeys <- c(
    "cohort_definition_id",
    "domain",
    "concept_id",
    "window"
  )

  cubeConceptKeys <- c(
    cubeDims,
    "domain",
    "concept_id",
    "window"
  )

  cubePersonKeys <- unique(c(cubeDims, "subject_id"))

  personConcepts |>
    dplyr::inner_join(
      keep,
      by = cohortConceptKeys
    ) |>
    dplyr::inner_join(
      people |>
        dplyr::select(dplyr::all_of(cubePersonKeys)),
      by = c("cohort_definition_id", "subject_id")
    ) |>
    dplyr::group_by(
      dplyr::across(dplyr::all_of(cubeConceptKeys))
    ) |>
    dplyr::summarise(
      n_with_concept = dplyr::n_distinct(.data$subject_id),
      .groups = "drop"
    ) |>
    dplyr::left_join(
      cdm$concept |>
        dplyr::select("concept_id", "concept_name"),
      by = "concept_id"
    ) |>
    dplyr::collect() |>
    dplyr::mutate(
      n_with_concept = as.integer(.data$n_with_concept)
    )
}


#' Complete the cell-concept combinations with zero counts
#' @noRd
completeCellConcepts <- function(cells, counts, cubeDims) {
  cohortConceptKeys <- c(
    "cohort_definition_id",
    "domain",
    "concept_id",
    "window"
  )

  cubeConceptKeys <- c(
    cubeDims,
    "domain",
    "concept_id",
    "window"
  )

  conceptList <- counts |>
    dplyr::select(
      dplyr::all_of(c(cohortConceptKeys, "concept_name"))
    ) |>
    dplyr::distinct()

  concepts <- merge(
    cells |>
      dplyr::select(dplyr::all_of(c(cubeDims, "n"))),
    conceptList,
    by = "cohort_definition_id"
  )

  concepts <- merge(
    concepts,
    counts |>
      dplyr::select(
        dplyr::all_of(c(cubeConceptKeys, "n_with_concept"))
      ),
    by = cubeConceptKeys,
    all.x = TRUE
  )

  concepts |>
    dplyr::mutate(
      n_with_concept = dplyr::coalesce(
        .data$n_with_concept,
        0L
      )
    )
}