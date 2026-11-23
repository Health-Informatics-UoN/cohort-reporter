#' Build cube.csv for the cohort(s) in the config
#'
#' One row per cohort x sex x age band x ethnicity cell: n (people), sum_age, sum_age_sq
#' (so mean and SD of age can be rebuilt). Every total in the dashboard is a SUM over these rows.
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

  workingCohortTable <- prepareCohortTable(con, cfg, source)
  cdm <- CDMConnector::cdmFromCon(
    con,
    cdmSchema = cfg$schemas$cdm,
    writeSchema = cfg$schemas$results,
    cohortTables = workingCohortTable,
    cdmName = optOr(cfg$site_id, "site")
  )
  cohortNames <- omopgenerics::settings(cdm[[workingCohortTable]])[, c("cohort_definition_id", "cohort_name")]

  people <- cubePeople(cdm, workingCohortTable, cfg$analysis$age_groups)
  cells <- buildCubeCells(people)

  writeCubeCsv(
    cells,
    cohortNames,
    c("n", "sum_age", "sum_age_sq"),
    file.path(outDir, "cube.csv")
  )

  message("== Cube: ", nrow(cells), " cells, ", sum(cells$n), " people -> ", outDir, " (UNSUPPRESSED)")
  invisible(cells)
}

# The cube's dimensions: every count is per combination of these
cubeDims <- c("cohort_definition_id", "sex", "age_group", "ethnicity")

#' One row per person per cohort, with the cube dimensions, index date and age
#'
#' Saved in the results schema as <workingCohortTable>_people, since every cube joins to it.
#' @noRd
cubePeople <- function(cdm, workingCohortTable, ageGroups) {
  cdm[[workingCohortTable]] |>
    PatientProfiles::addSex() |>
    PatientProfiles::addAge(ageGroup = ageGroups) |>
    addEthnicity(cdm) |>
    dplyr::mutate(age = as.numeric(.data$age)) |>
    dplyr::select(dplyr::all_of(c(cubeDims, "subject_id", "cohort_start_date", "age"))) |>
    dplyr::compute(name = paste0(workingCohortTable, "_people"), temporary = FALSE)
}

#' cube.csv: people and age sums per cell
#' @noRd
buildCubeCells <- function(people) {
  cells <- people |>
    dplyr::group_by(dplyr::across(dplyr::all_of(cubeDims))) |>
    dplyr::summarise(
      n = dplyr::n_distinct(.data$subject_id),
      sum_age = sum(.data$age, na.rm = TRUE),
      sum_age_sq = sum(.data$age * .data$age, na.rm = TRUE),
      .groups = "drop"
    ) |>
    dplyr::collect()
  # Postgres counts arrive as bit64::integer64; make them plain integers
  cells$n <- as.integer(cells$n)
  cells
}

#' Label rows with the cohort name, sort, and write the chosen columns
#' @noRd
writeCubeCsv <- function(x, cohortNames, cols, path) {
  x <- merge(x, cohortNames, by = "cohort_definition_id")
  x <- x[do.call(order, x[c("cohort_name", "sex", "age_group", "ethnicity")]),
         c("cohort_name", "sex", "age_group", "ethnicity", cols)]
  utils::write.csv(x, path, row.names = FALSE)
}