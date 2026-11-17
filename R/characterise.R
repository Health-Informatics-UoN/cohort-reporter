#' Stratified characterisation with CohortCharacteristics
#'
#' Copies the requested cohorts into the results schema (re-dating them if asked), adds sex,
#' age group, ethnicity and IMD, runs CohortCharacteristics, suppresses small cells and writes
#' characteristics.csv plus manifest.json to outDir. Only those two files are meant to leave
#' the TRE.
#'
#' Ethnicity and IMD come from site hooks (site_hooks.R). Keep their output column names the
#' same at every site so results stack in the aggregation TRE.
#'
#' @param cfg site config (readConfig())
#' @param source cohort source (resolveCohortSource())
#' @param outDir output folder
#' @return the suppressed summarised_result, invisibly
#' @export
runCharacterisation <- function(cfg, source, outDir) {
  started <- format(Sys.time(), tz = "UTC", usetz = TRUE)
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  con <- dbiConnection(cfg)
  on.exit(dbiDisconnect(cfg, con), add = TRUE)
  ensureResultsSchema(cfg, con)

  message("== Preparing cohorts ", paste(source$cohort_ids, collapse = ", "), " from ",
          source$schema, ".", source$table, " (index: ", source$index, ")")
  prepared <- prepareCohortTable(con, cfg, source)
  target <- prepared$table

  cdm <- CDMConnector::cdmFromCon(con,
    cdmSchema = cfg$schemas$cdm, writeSchema = cfg$schemas$results,
    cohortTables = target, cdmName = optOr(cfg$site_id, "site"))

  a <- cfg$analysis
  message("== Adding demographics")
  cohort <- cdm[[target]] |>
    PatientProfiles::addSex() |>
    PatientProfiles::addAge(ageGroup = a$age_groups) |>
    addEthnicity(cdm) |>
    addImd(cdm) |>
    dplyr::compute(name = paste0(target, "_strata"), temporary = FALSE)

  strata <- a$strata
  imdLevels <- cohort |> dplyr::distinct(.data$imd_quintile) |> dplyr::pull()
  if (any(imdLevels != "Unknown")) strata <- c(strata, a$imd_strata)

  ls <- a$large_scale
  message("== Summarising")
  result <- omopgenerics::bind(
    CohortCharacteristics::summariseCohortCount(cohort, strata = strata),
    CohortCharacteristics::summariseCharacteristics(cohort, strata = strata),
    # Conditions, procedures and drugs by default: in some datasets OBSERVATION is mostly
    # encounter-type records (consultations etc.) that would dominate the list.
    CohortCharacteristics::summariseLargeScaleCharacteristics(
      cohort, strata = ls$strata, window = ls$windows,
      eventInWindow = nullIfEmpty(ls$event_tables),
      episodeInWindow = nullIfEmpty(ls$episode_tables),
      minimumFrequency = ls$minimum_frequency)
  ) |>
    omopgenerics::suppress(minCellCount = cfg$outputs$min_cell_count)

  omopgenerics::exportSummarisedResult(result, path = outDir, fileName = "characteristics.csv")
  writeManifest(cfg, source, prepared$cohort_set, outDir, started)
  message("== Wrote ", file.path(outDir, "characteristics.csv"))
  invisible(result)
}

# Provenance for the results. No counts here: the manifest leaves the TRE unsuppressed.
writeManifest <- function(cfg, source, cohortSet, outDir, started) {
  manifest <- list(
    site_id = optOr(cfg$site_id, "site"),
    status = "OK",
    started = started,
    finished = format(Sys.time(), tz = "UTC", usetz = TRUE),
    cohort_source = list(type = source$type, table = paste0(source$schema, ".", source$table),
                         index_date = source$index),
    cohorts = cohortSet,
    min_cell_count = cfg$outputs$min_cell_count,
    versions = pkgVersions(c("CohortReporter", "CohortCharacteristics", "PatientProfiles",
                             "CDMConnector", "omopgenerics")))
  path <- file.path(outDir, "manifest.json")
  jsonlite::write_json(manifest, path, auto_unbox = TRUE, pretty = TRUE, dataframe = "rows")
  invisible(path)
}
