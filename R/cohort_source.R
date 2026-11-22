#' Which cohort to report on
#'
#' The cohort must already exist in an OMOP cohort table (cohort_definition_id, subject_id,
#' cohort_start_date, cohort_end_date) in the same database as the CDM, e.g. the rows Bunny
#' writes to public.cohort. Settings come from the config's `cohort_source` block;
#' --cohort-table, --cohort-ids and --names override them.
#'
#' Reads the config and options only: nothing is written to the database (prepareCohortTable()
#' does that). A table given without a schema is looked for in the results schema.
#'
#' @param cfg site config (readConfig())
#' @param opts parsed CLI options
#' @return list(schema, table, cohort_ids, cohort_names)
resolveCohortSource <- function(cfg, opts = list()) {
  cohortSource <- cfg$cohort_source
  cohortTable <- opts$`cohort-table` %||% cohortSource$table
  if (is.null(cohortTable))
    stop("No cohort table: set cohort_source.table in the config or pass --cohort-table",
         call. = FALSE)
  parts <- strsplit(cohortTable, ".", fixed = TRUE)[[1]]
  if (length(parts) > 2) stop("Cohort table must be 'table' or 'schema.table'", call. = FALSE)

  cohortIds <- suppressWarnings(as.integer(
    splitComma(opts$`cohort-ids`) %||% unlist(cohortSource$cohort_ids)))
  if (length(cohortIds) == 0 || anyNA(cohortIds))
    stop("Cohort ids must be integers: set cohort_source.cohort_ids or pass --cohort-ids",
         call. = FALSE)

  cohortNames <- splitComma(opts$names) %||% unlist(cohortSource$cohort_names) %||% paste0("cohort_", cohortIds)
  if (length(cohortNames) != length(cohortIds))
    stop(
      "Got ", length(cohortNames), " cohort name(s) for ", length(cohortIds), " cohort id(s)",
      call. = FALSE
    )

  list(
    schema = if (length(parts) == 2) parts[1] else cfg$schemas$results,
    table = parts[length(parts)],
    cohort_ids = cohortIds,
    cohort_names = cohortNames
  )
}

#' Copy the chosen cohorts into the results schema, ready for CDMConnector
#'
#' Writes `<results>.<workingCohortTable>`: one row per person per cohort, with the index date
#' (cohort_start_date) set to the end of the person's latest observation period. Bunny's rows
#' carry the date the query ran, so they have no usable index date of their own. People with no
#' observation period are dropped.
#'
#' Also writes `<results>.<workingCohortTable>_set` (id -> name), which CDMConnector needs to
#' treat the table as a cohort. The source table is only read.
#'
#' @return the working cohort table's name
prepareCohortTable <- function(con, cfg, source, workingCohortTable = "cr_cohort") {
  resultsSchema <- cfg$schemas$results

  # "schema"."table", quoted the way this database expects, ready to paste into SQL
  quotedSqlTable <- function(schema, table) {
    as.character(DBI::dbQuoteIdentifier(con, DBI::Id(schema = schema, table = table)))
  }
  sourceSql <- quotedSqlTable(source$schema, source$table)
  workingSql <- quotedSqlTable(resultsSchema, workingCohortTable)
  settingsSql <- quotedSqlTable(resultsSchema, paste0(workingCohortTable, "_set"))
  observationSql <- quotedSqlTable(cfg$schemas$cdm, "observation_period")

  if (!DBI::dbExistsTable(con, DBI::Id(schema = source$schema, table = source$table)))
    stop("Cohort table not found: ", source$schema, ".", source$table, call. = FALSE)

  # Drop the previous run's tables: CDMConnector would otherwise read stale _attrition/_codelist
  for (suffix in c("", "_set", "_attrition", "_codelist")) {
    oldTable <- quotedSqlTable(resultsSchema, paste0(workingCohortTable, suffix))
    DBI::dbExecute(con, sprintf("DROP TABLE IF EXISTS %s", oldTable))
  }

  DBI::dbExecute(con, sprintf("
    CREATE TABLE %s AS
    SELECT c.cohort_definition_id, c.subject_id,
           op.end_date AS cohort_start_date, op.end_date AS cohort_end_date
    FROM (SELECT DISTINCT cohort_definition_id, subject_id FROM %s
          WHERE cohort_definition_id IN (%s)) c
    JOIN (SELECT person_id, MAX(observation_period_end_date) AS end_date
          FROM %s GROUP BY person_id) op
      ON op.person_id = c.subject_id",
    workingSql, sourceSql, paste(source$cohort_ids, collapse = ", "), observationSql))

  nRows <- DBI::dbGetQuery(con, sprintf("SELECT COUNT(*) AS n FROM %s", workingSql))$n
  if (as.numeric(nRows) == 0)
    stop("No rows for cohort id(s) ", paste(source$cohort_ids, collapse = ", "), " in ",
         source$schema, ".", source$table, call. = FALSE)

  cohortNames <- make.unique(toSnakeCase(source$cohort_names), sep = "_")
  values <- paste(sprintf("(%d, %s)", source$cohort_ids,
                          as.character(DBI::dbQuoteString(con, cohortNames))), collapse = ", ")
  DBI::dbExecute(con, sprintf(
    "CREATE TABLE %s AS SELECT * FROM (VALUES %s) AS v(cohort_definition_id, cohort_name)",
    settingsSql, values))

  workingCohortTable
}