#' cube_incidence.csv: new cases and time at risk per year, sex, age band and ethnicity
#'
#' A person is a new case on their first record of any entry concept, if that date falls
#' inside an observation period with at least `washout` days of observation before it.
#'
#' Time at risk is counted over the whole database: each observation period contributes
#' from `washout` days after its start until it ends or the person's first entry record,
#' whichever is earlier, split by calendar year. Age is the age reached in that year
#' (year - year_of_birth), for both cases and time at risk.
#'
#' Both measures add up, so in any slice:
#'   new patients per year = SUM(n_new)
#'   incidence rate        = SUM(n_new) / SUM(person_years)
#'
#' The first and last years are partial (observation starts and stops part way through).
#'
#' @param cdm cdm reference
#' @param target name of the prepared cohort table (used to name working tables)
#' @param cohortId the cohort's cohort_definition_id, for labelling
#' @param entryConceptIds concept ids whose first record marks entry (e.g. 198683)
#' @param ageGroups the config's age groups (same bands as cube.csv)
#' @param washout days of prior observation needed before a first record counts as new
#' @noRd
buildCubeIncidence <- function(cdm, target, cohortId, entryConceptIds, ageGroups, washout = 365L) {
  washout <- as.integer(washout)

  op <- cdm$observation_period |>
    dplyr::select(
        subject_id = "person_id",
        op_start = "observation_period_start_date",
        op_end = "observation_period_end_date"
    )

  # Each person's first record of an entry concept, anywhere in their history
  firstEvent <- cubeEvents(cdm) |>
    dplyr::filter(.data$concept_id %in% !!as.integer(entryConceptIds)) |>
    dplyr::group_by(dplyr::across(dplyr::all_of("person_id"))) |>
    dplyr::summarise(entry_date = min(.data$start_date, na.rm = TRUE), .groups = "drop") |>
    dplyr::rename(subject_id = "person_id") |>
    dplyr::compute(name = paste0(target, "_first_event"), temporary = FALSE)

  # New cases: first record inside an observation period, after the washout
  cases <- firstEvent |>
    dplyr::inner_join(op, by = "subject_id") |>
    dplyr::filter(.data$entry_date >= .data$op_start + !!washout,
                  .data$entry_date <= .data$op_end) |>
    dplyr::select("subject_id", "entry_date")

  # Time at risk: per observation period, from the end of the washout to the period end or
  # the first record. Periods after the first record (or ending inside the washout) drop out.
  atRisk <- op |>
    dplyr::left_join(firstEvent, by = "subject_id") |>
    dplyr::mutate(
        risk_start = .data$op_start + !!washout,
        risk_end = dplyr::if_else(
            !is.na(.data$entry_date) & .data$entry_date < .data$op_end,
            .data$entry_date, .data$op_end
        )
    ) |>
    dplyr::filter(.data$risk_start <= .data$risk_end) |>
    dplyr::select("subject_id", "risk_start", "risk_end") |>
    dplyr::compute(name = paste0(target, "_at_risk"), temporary = FALSE)

  # Calendar years covered by the data, as a small table in the database
  span <- op |>
    dplyr::summarise(first_date = min(.data$op_start, na.rm = TRUE),
                     last_date = max(.data$op_end, na.rm = TRUE)) |>
    dplyr::collect()
  yrs <- seq(as.integer(format(span$first_date, "%Y")), as.integer(format(span$last_date, "%Y")))
  yearsName <- paste0(target, "_years")
  cdm <- omopgenerics::insertTable(cdm, name = yearsName, table = data.frame(
    year = yrs,
    year_start = as.Date(sprintf("%d-01-01", yrs)),
    year_end = as.Date(sprintf("%d-12-31", yrs))))
  years <- cdm[[yearsName]]

  # Sex, ethnicity and year of birth for everyone (the denominator is the whole database)
  demog <- cdm$person |>
    dplyr::select(subject_id = "person_id", "year_of_birth") |>
    PatientProfiles::addSex() |>
    addEthnicity(cdm) |>
    dplyr::select("subject_id", "year_of_birth", "sex", "ethnicity") |>
    dplyr::compute(name = paste0(target, "_demog"), temporary = FALSE)

  strata <- c("year", "sex", "ethnicity", "age")

  # Days at risk per year, aggregated in the database by single year of age
  personDays <- atRisk |>
    dplyr::inner_join(years, by = dplyr::join_by(risk_start <= year_end,
                                                 risk_end >= year_start)) |>
    dplyr::mutate(
      day_from = dplyr::if_else(.data$risk_start > .data$year_start,
                                .data$risk_start, .data$year_start),
      day_to = dplyr::if_else(.data$risk_end < .data$year_end,
                              .data$risk_end, .data$year_end)) |>
    dplyr::mutate(days = .data$day_to - .data$day_from + 1L) |>
    dplyr::inner_join(demog, by = "subject_id") |>
    dplyr::mutate(age = .data$year - .data$year_of_birth) |>
    dplyr::group_by(dplyr::across(dplyr::all_of(strata))) |>
    dplyr::summarise(person_days = sum(.data$days, na.rm = TRUE), .groups = "drop") |>
    dplyr::collect()

  # New cases per year, same strata
  newCases <- cases |>
    dplyr::inner_join(years, by = dplyr::join_by(between(entry_date, year_start, year_end))) |>
    dplyr::inner_join(demog, by = "subject_id") |>
    dplyr::mutate(age = .data$year - .data$year_of_birth) |>
    dplyr::count(dplyr::across(dplyr::all_of(strata)), name = "n_new") |>
    dplyr::collect()

  # Postgres sums and counts arrive as bit64::integer64; make them plain numbers
  personDays$person_days <- as.numeric(personDays$person_days)
  newCases$n_new <- as.integer(newCases$n_new)

  # Single years of age -> the same age bands as cube.csv, then collapse
  keys <- c("year", "sex", "age_group", "ethnicity")
  personDays$age_group <- cubeAgeBand(personDays$age, ageGroups)
  newCases$age_group <- cubeAgeBand(newCases$age, ageGroups)

  py <- personDays |>
    dplyr::group_by(dplyr::across(dplyr::all_of(keys))) |>
    dplyr::summarise(person_years = round(sum(.data$person_days) / 365.25, 2), .groups = "drop")
  nn <- newCases |>
    dplyr::group_by(dplyr::across(dplyr::all_of(keys))) |>
    dplyr::summarise(n_new = sum(.data$n_new), .groups = "drop")

  incidence <- merge(py, nn, by = keys, all = TRUE)
  incidence$n_new <- dplyr::coalesce(incidence$n_new, 0L)
  incidence$person_years <- dplyr::coalesce(incidence$person_years, 0)
  incidence$cohort_definition_id <- cohortId
  incidence
}

#' Label ages with the config's age bands (the labels addAge() gives in cube.csv)
#'
#' Accepts a named list of c(lower, upper) bands, or that list wrapped in one more list
#' (list(age_group = list(...))). Ages outside every band are "None".
#' @noRd
cubeAgeBand <- function(age, ageGroups) {
  if (length(ageGroups) == 1 && is.list(ageGroups[[1]])) ageGroups <- ageGroups[[1]]
  labels <- names(ageGroups)
  if (is.null(labels)) {
    labels <- vapply(ageGroups, function(b) paste(b[1], "to", b[2]), character(1))
  }
  band <- rep("None", length(age))
  for (i in seq_along(ageGroups)) {
    b <- ageGroups[[i]]
    band[!is.na(age) & age >= b[1] & age <= b[2]] <- labels[i]
  }
  band
}
