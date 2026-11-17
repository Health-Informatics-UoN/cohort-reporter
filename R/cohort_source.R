#' Resolve the cohort source from the site config and command-line overrides
#'
#' Only `type: table` is implemented: any OMOP cohort table (cohort_definition_id, subject_id,
#' cohort_start_date, cohort_end_date) in the same database as the CDM. `bunny` (Bunny's
#' persisted rows, found by query UUID) and `circe` (generate from a Circe JSON definition)
#' will be presets that end up in the same place: a cohort table.
#'
#' @param spec the config's `cohort_source` block (may be NULL)
#' @param opts parsed CLI options: cohort-table, cohort-ids, names, index
#' @param defaultSchema schema for a table given without one
resolveCohortSource <- function(spec, opts = list(), defaultSchema) {
  spec <- spec %||% list()
  type <- optOr(spec$type, "table")
  if (!is.null(opts$`cohort-table`)) {
    spec$table <- opts$`cohort-table`
    type <- "table"
  }

  if (type == "bunny")
    stop("cohort_source type 'bunny' is not implemented yet: use type 'table' pointing at the ",
         "cohort table Bunny writes to, with its cohort id(s)", call. = FALSE)
  if (type == "circe")
    stop("cohort_source type 'circe' is not implemented yet", call. = FALSE)
  if (type != "table") stop("Unknown cohort_source type: ", type, call. = FALSE)

  if (is.null(spec$table))
    stop("No cohort table: set cohort_source.table in the config or pass --cohort-table",
         call. = FALSE)

  ids <- splitComma(opts$`cohort-ids`) %||% unlist(spec$cohort_ids)
  if (is.null(ids)) stop("No cohort ids: set cohort_source.cohort_ids or pass --cohort-ids",
                         call. = FALSE)
  ids <- as.integer(ids)
  if (anyNA(ids)) stop("Cohort ids must be integers", call. = FALSE)

  names <- splitComma(opts$names) %||% unlist(spec$cohort_names)
  if (!is.null(names) && length(names) != length(ids))
    stop("Got ", length(names), " cohort name(s) for ", length(ids), " cohort id(s)", call. = FALSE)

  index <- optOr(opts$index, optOr(spec$index_date, "observation_period_end"))
  if (!is.character(index)) stop("--index needs a value: obs_end or cohort_start", call. = FALSE)
  index <- switch(index,
    observation_period_end = , obs_end = "observation_period_end",
    cohort_start = "cohort_start",
    stop("index_date must be observation_period_end (obs_end) or cohort_start", call. = FALSE))

  parts <- strsplit(spec$table, ".", fixed = TRUE)[[1]]
  if (length(parts) > 2) stop("Cohort table must be 'table' or 'schema.table'", call. = FALSE)
  list(type = "table",
       schema = if (length(parts) == 2) parts[1] else defaultSchema,
       table = parts[length(parts)],
       cohort_ids = ids, cohort_names = names, index = index)
}

#' Copy the chosen cohorts into the results schema, ready for CDMConnector
#'
#' Writes `<results>.<target>` and `<results>.<target>_set` (cohort names). With
#' index = "observation_period_end" each person's index date becomes the end of their latest
#' observation period: Bunny's rows carry the run date, and the converter's cohorts start at
#' the start of observation (often birth in synthetic data), so neither has a usable index.
#'
#' Plain SQL (GROUP BY rather than DISTINCT ON) so it runs on PostgreSQL and DuckDB. Done
#' before the cdm object is built because the source table may live outside the write schema.
#'
#' @return list(table, cohort_set)
prepareCohortTable <- function(con, cfg, source, target = "cr_char") {
  if (!identical(target, tolower(target))) stop("Cohort table names must be lower case")
  res <- cfg$schemas$results
  qid <- function(schema, table) DBI::dbQuoteIdentifier(con, DBI::Id(schema = schema, table = table))

  if (!DBI::dbExistsTable(con, DBI::Id(schema = source$schema, table = source$table)))
    stop("Cohort table not found: ", source$schema, ".", source$table, call. = FALSE)

  # Stale _attrition/_codelist tables from an earlier run would be read by CDMConnector
  for (suffix in c("", "_set", "_attrition", "_codelist"))
    DBI::dbExecute(con, sprintf("DROP TABLE IF EXISTS %s", qid(res, paste0(target, suffix))))

  ids <- paste(source$cohort_ids, collapse = ", ")
  src <- qid(source$schema, source$table)
  select <- if (source$index == "observation_period_end") {
    sprintf("
      SELECT c.cohort_definition_id, c.subject_id,
             op.end_date AS cohort_start_date, op.end_date AS cohort_end_date
      FROM (SELECT DISTINCT cohort_definition_id, subject_id FROM %s
            WHERE cohort_definition_id IN (%s)) c
      JOIN (SELECT person_id, MAX(observation_period_end_date) AS end_date
            FROM %s GROUP BY person_id) op
        ON op.person_id = c.subject_id",
      src, ids, qid(cfg$schemas$cdm, "observation_period"))
  } else {
    sprintf("SELECT cohort_definition_id, subject_id, cohort_start_date, cohort_end_date
             FROM %s WHERE cohort_definition_id IN (%s)", src, ids)
  }
  DBI::dbExecute(con, sprintf("CREATE TABLE %s AS %s", qid(res, target), select))

  # Only checked, never exported: these counts are unsuppressed
  found <- DBI::dbGetQuery(con, sprintf("SELECT DISTINCT cohort_definition_id FROM %s",
                                        qid(res, target)))$cohort_definition_id
  missing <- setdiff(source$cohort_ids, found)
  if (length(missing) == length(source$cohort_ids))
    stop("None of the requested cohorts have any rows in ", source$schema, ".", source$table,
         " (ids: ", ids, ")", call. = FALSE)
  if (length(missing))
    warning("No rows for cohort id(s) ", paste(missing, collapse = ", "), call. = FALSE)

  names <- source$cohort_names %||% sourceCohortNames(con, source)
  names <- make.unique(toSnakeCase(names), sep = "_")
  values <- paste(sprintf("(%d, %s)", source$cohort_ids,
                          as.character(DBI::dbQuoteString(con, names))), collapse = ", ")
  DBI::dbExecute(con, sprintf(
    "CREATE TABLE %s AS SELECT * FROM (VALUES %s) AS v(cohort_definition_id, cohort_name)",
    qid(res, paste0(target, "_set")), values))

  list(table = target,
       cohort_set = data.frame(cohort_definition_id = source$cohort_ids, cohort_name = names))
}

# Names from <source>_set if there is one, else cohort_<id>
sourceCohortNames <- function(con, source) {
  ids <- source$cohort_ids
  fallback <- paste0("cohort_", ids)
  setId <- DBI::Id(schema = source$schema, table = paste0(source$table, "_set"))
  if (!DBI::dbExistsTable(con, setId)) return(fallback)
  set <- tryCatch(
    DBI::dbGetQuery(con, sprintf("SELECT cohort_definition_id, cohort_name FROM %s",
                                 DBI::dbQuoteIdentifier(con, setId))),
    error = function(e) NULL)
  if (is.null(set)) return(fallback)
  found <- set$cohort_name[match(ids, set$cohort_definition_id)]
  ifelse(is.na(found), fallback, found)
}
