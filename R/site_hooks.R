# ---- Site hooks: replace per site ------------------------------------------------------
# Ethnicity and IMD live in different places depending on each site's ETL. Each hook takes the
# cohort and the cdm and must add exactly one character column (`ethnicity`, `imd_quintile`),
# using "Unknown" for missing values, so that results stack across sites.

addEthnicity <- function(cohort, cdm) {
  # Dataset-specific: US race categories in race_source_value (mixed values joined by '|').
  # The source value is used first because some ETLs map race_concept_id incorrectly
  # (e.g. 'asian' -> 8657 American Indian). A UK site replaces this with its own ethnicity
  # source, keeping the column name `ethnicity`.
  cohort |>
    dplyr::left_join(cdm$person |> dplyr::select(subject_id = "person_id", "race_concept_id",
                                                 "race_source_value"), by = "subject_id") |>
    dplyr::left_join(cdm$concept |> dplyr::select(race_concept_id = "concept_id",
                                                  race_name = "concept_name"), by = "race_concept_id") |>
    dplyr::mutate(ethnicity = dplyr::case_when(
      .data$race_source_value %LIKE% "%|%"                ~ "Mixed",
      .data$race_source_value == "white"                  ~ "White",
      .data$race_source_value == "black"                  ~ "Black",
      .data$race_source_value %LIKE% "%asian%"            ~ "Asian",
      .data$race_source_value %LIKE% "%native american%"  ~ "American Indian or Alaska Native",
      .data$race_source_value %LIKE% "%pacific islander%" ~ "Native Hawaiian or Other Pacific Islander",
      !is.na(.data$race_concept_id) & .data$race_concept_id != 0 ~ .data$race_name,
      TRUE                                                ~ "Unknown")) |>
    dplyr::select(-"race_concept_id", -"race_source_value", -"race_name")
}

addImd <- function(cohort, cdm) {
  # TODO: join to this site's IMD source (OBSERVATION concept, or LOCATION -> LSOA lookup),
  # keeping the column name `imd_quintile`. IMD strata are added automatically once any
  # value is not "Unknown".
  cohort |> dplyr::mutate(imd_quintile = "Unknown")
}
