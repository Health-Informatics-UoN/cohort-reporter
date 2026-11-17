#' Build the dashboard cube: people per cohort x sex x age band x ethnicity
#'
#' One row per non-empty cell; every total in the dashboard is a SUM over these rows.
#' Uses the same cohort preparation, age groups and ethnicity hook as runCharacterisation(),
#' so the cube and characteristics.csv describe the same people.
#'
#' UNSUPPRESSED: proof of concept only, never zipped for the airlock.
#'
#' @param cfg site config (readConfig())
#' @param source cohort source (resolveCohortSource())
#' @param outDir output folder; writes cube.csv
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

  dims <- c("cohort_definition_id", "sex", "age_group", "ethnicity")
  cells <- cdm[[target]] |>
    PatientProfiles::addSex() |>
    PatientProfiles::addAge(ageGroup = cfg$analysis$age_groups) |>
    addEthnicity(cdm) |>
    dplyr::group_by(dplyr::across(dplyr::all_of(dims))) |>
    dplyr::summarise(n = dplyr::n_distinct(.data$subject_id), .groups = "drop") |>
    dplyr::collect()

  names <- omopgenerics::settings(cdm[[target]])[, c("cohort_definition_id", "cohort_name")]
  cells <- merge(cells, names, by = "cohort_definition_id")
  cells <- cells[order(cells$cohort_name, cells$sex, cells$age_group, cells$ethnicity),
                 c("cohort_name", "sex", "age_group", "ethnicity", "n")]
  cells$n <- as.integer(cells$n)

  utils::write.csv(cells, file.path(outDir, "cube.csv"), row.names = FALSE)
  message("== Cube: ", nrow(cells), " cells, ", sum(cells$n), " people -> ",
          file.path(outDir, "cube.csv"), " (UNSUPPRESSED)")
  invisible(cells)
}