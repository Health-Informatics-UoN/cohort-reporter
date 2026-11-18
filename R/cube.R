#' Build the dashboard cubes for the cohort(s) in the config
#'
#' cube.csv           one row per cohort x sex x age band x ethnicity cell:
#'                    n (people), sum_age, sum_age_sq (so mean and SD of age can be rebuilt)
#' cube_concepts.csv  the same cells x domain x window x concept: n_with_concept, plus the
#'                    cell's n. Every cell has a row for every listed concept (0 if nobody has
#'                    it), so in any slice prevalence = SUM(n_with_concept) / SUM(n).
#'
#' Every total in the dashboard is a SUM over these rows. Concepts held by at least
#' analysis.large_scale.minimum_frequency of a cohort are kept (same list in every cell).
#' Uses the same cohort preparation, age groups and ethnicity hook as runCharacterisation().
#'
#' UNSUPPRESSED: proof of concept only, never zipped for the airlock.
#'
#' @param cfg site config (readConfig())
#' @param source cohort source (resolveCohortSource())
#' @param outDir output folder
#' @return the cells, invisibly
buildCube <- function(cfg, source, outDir) {
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  con <- dbiConnection(cfg)
  on.exit(dbiDisconnect(cfg, con), add = TRUE)
  ensureResultsSchema(cfg, con)

  target <- prepareCohortTable(con, cfg, source)$table
  cdm <- CDMConnector::cdmFromCon(con,
    cdmSchema = cfg$schemas$cdm, writeSchema = cfg$schemas$results,
    cohortTables = target, cdmName = optOr(cfg$site_id, "site"))
  cohortNames <- omopgenerics::settings(cdm[[target]])[, c("cohort_definition_id", "cohort_name")]

  # One row per person per cohort, with the cube dimensions and the index date
  dims <- c("cohort_definition_id", "sex", "age_group", "ethnicity")
  people <- cdm[[target]] |>
    PatientProfiles::addSex() |>
    PatientProfiles::addAge(ageGroup = cfg$analysis$age_groups) |>
    addEthnicity(cdm) |>
    dplyr::mutate(age = as.numeric(.data$age)) |>
    dplyr::select(dplyr::all_of(c(dims, "subject_id", "cohort_start_date", "age"))) |>
    dplyr::compute(name = paste0(target, "_people"), temporary = FALSE)

  # ---- cube.csv ------------------------------------------------------------------------------
  cells <- people |>
    dplyr::group_by(dplyr::across(dplyr::all_of(dims))) |>
    dplyr::summarise(n = dplyr::n_distinct(.data$subject_id),
                     sum_age = sum(.data$age, na.rm = TRUE),
                     sum_age_sq = sum(.data$age * .data$age, na.rm = TRUE),
                     .groups = "drop") |>
    dplyr::collect()
  cells$n <- as.integer(cells$n)

  # ---- cube_concepts.csv -----------------------------------------------------------------------
  # Conditions and procedures count when recorded on or before the index date; drugs when the
  # exposure started on or before it. "Last year" also needs the record (or the end of the
  # exposure) to fall within the 365 days before the index date.
  events <- dplyr::union_all(
    cdm$condition_occurrence |>
      dplyr::transmute(person_id = .data$person_id, domain = "condition",
                       concept_id = .data$condition_concept_id,
                       start_date = .data$condition_start_date,
                       end_date = .data$condition_start_date),
    cdm$procedure_occurrence |>
      dplyr::transmute(person_id = .data$person_id, domain = "procedure",
                       concept_id = .data$procedure_concept_id,
                       start_date = .data$procedure_date, end_date = .data$procedure_date),
    cdm$drug_exposure |>
      dplyr::transmute(person_id = .data$person_id, domain = "drug",
                       concept_id = .data$drug_concept_id,
                       start_date = .data$drug_exposure_start_date,
                       end_date = dplyr::coalesce(.data$drug_exposure_end_date,
                                                  .data$drug_exposure_start_date)))

  flags <- people |>
    dplyr::select("cohort_definition_id", "subject_id", index = "cohort_start_date") |>
    dplyr::inner_join(events, by = c("subject_id" = "person_id")) |>
    dplyr::filter(.data$concept_id != 0, .data$start_date <= .data$index) |>
    dplyr::mutate(recent = dplyr::if_else(.data$end_date >= .data$index - 365L, 1L, 0L)) |>
    dplyr::group_by(dplyr::across(dplyr::all_of(
      c("cohort_definition_id", "subject_id", "domain", "concept_id")))) |>
    dplyr::summarise(recent = max(.data$recent, na.rm = TRUE), .groups = "drop")

  personConcepts <- dplyr::union_all(
    flags |> dplyr::mutate(window = "Any time before"),
    flags |> dplyr::filter(.data$recent == 1L) |> dplyr::mutate(window = "Last year")) |>
    dplyr::select(-"recent") |>
    dplyr::compute(name = paste0(target, "_concepts"), temporary = FALSE)

  minFreq <- optOr(cfg$analysis$large_scale$minimum_frequency, 0.01)
  keep <- personConcepts |>
    dplyr::count(dplyr::across(dplyr::all_of(
      c("cohort_definition_id", "domain", "window", "concept_id")))) |>
    dplyr::inner_join(people |> dplyr::count(dplyr::across(dplyr::all_of("cohort_definition_id")),
                                                     name = "n_cohort"),
                      by = "cohort_definition_id") |>
    dplyr::filter(.data$n >= minFreq * .data$n_cohort) |>
    dplyr::select("cohort_definition_id", "domain", "window", "concept_id")

  counts <- personConcepts |>
    dplyr::inner_join(keep, by = c("cohort_definition_id", "domain", "window", "concept_id")) |>
    dplyr::inner_join(people |> dplyr::select(dplyr::all_of(c(dims, "subject_id"))),
                      by = c("cohort_definition_id", "subject_id")) |>
    dplyr::group_by(dplyr::across(dplyr::all_of(c(dims, "domain", "window", "concept_id")))) |>
    dplyr::summarise(n_with_concept = dplyr::n_distinct(.data$subject_id), .groups = "drop") |>
    dplyr::left_join(cdm$concept |> dplyr::select("concept_id", "concept_name"),
                     by = "concept_id") |>
    dplyr::collect()
  # Postgres counts arrive as 64-bit integers (bit64::integer64), which ifelse() below would
  # silently turn into 0s; convert them to plain integers first
  counts$n_with_concept <- as.integer(counts$n_with_concept)

  # Every cell x every kept concept, with 0 where nobody in the cell has it
  conceptList <- unique(counts[, c("cohort_definition_id", "domain", "window",
                                   "concept_id", "concept_name")])
  concepts <- merge(cells[, c(dims, "n")], conceptList, by = "cohort_definition_id")
  concepts <- merge(concepts, counts[, c(dims, "domain", "window", "concept_id", "n_with_concept")],
                    by = c(dims, "domain", "window", "concept_id"), all.x = TRUE)
  concepts$n_with_concept <- as.integer(ifelse(is.na(concepts$n_with_concept), 0,
                                               concepts$n_with_concept))

  # ---- write ---------------------------------------------------------------------------------
  write <- function(x, cols, file) {
    x <- merge(x, cohortNames, by = "cohort_definition_id")
    x <- x[do.call(order, x[c("cohort_name", "sex", "age_group", "ethnicity")]),
           c("cohort_name", "sex", "age_group", "ethnicity", cols)]
    utils::write.csv(x, file.path(outDir, file), row.names = FALSE)
  }
  write(cells, c("n", "sum_age", "sum_age_sq"), "cube.csv")
  write(concepts, c("domain", "window", "concept_id", "concept_name", "n_with_concept", "n"),
        "cube_concepts.csv")

  message("== Cube: ", nrow(cells), " cells, ", sum(cells$n), " people; ",
          nrow(conceptList), " concept/window pairs -> ", outDir, " (UNSUPPRESSED)")
  invisible(cells)
}
