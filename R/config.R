#' Read the site configuration
#'
#' The site config holds the database connection, schemas, the cohort source and output
#' settings. The analysis settings (strata, age groups, time windows) are shared by every site:
#' defaults ship in inst/analysis.yaml and a site can point `analysis_config` at an override.
#'
#' @param path site YAML config
#' @export
readConfig <- function(path) {
  cfg <- yaml::read_yaml(path)
  cfg$database$dbms <- tolower(optOr(cfg$database$dbms, "postgresql"))

  if (cfg$database$dbms == "postgresql") {
    env <- cfg$database$password_env
    if (is.null(env)) stop("database.password_env is not set in ", path, call. = FALSE)
    cfg$database$password <- Sys.getenv(env)
    if (!nzchar(cfg$database$password)) stop("Database password env var not set: ", env, call. = FALSE)
  }
  if (is.null(cfg$schemas$cdm) || is.null(cfg$schemas$results))
    stop("schemas.cdm and schemas.results are required in ", path, call. = FALSE)

  cfg$outputs$min_cell_count <- as.integer(optOr(cfg$outputs$min_cell_count, 5L))

  analysisPath <- cfg$analysis_config
  if (!is.null(analysisPath) && !file.exists(analysisPath)) {
    relative <- file.path(dirname(path), analysisPath)   # allow paths relative to the config
    if (!file.exists(relative)) stop("Analysis config not found: ", analysisPath, call. = FALSE)
    analysisPath <- relative
  }
  cfg$analysis <- readAnalysisConfig(analysisPath)
  cfg
}

#' Analysis settings: package defaults, optionally overridden key by key
#'
#' Overrides replace whole top-level keys (e.g. all of `strata`); `large_scale` is merged one
#' level down, so an override can change only its `windows`.
readAnalysisConfig <- function(path = NULL) {
  a <- yaml::read_yaml(system.file("analysis.yaml", package = "CohortReporter", mustWork = TRUE))
  if (!is.null(path)) {
    override <- yaml::read_yaml(path)
    for (key in names(override)) {
      if (key == "large_scale") {
        for (k in names(override$large_scale)) a$large_scale[[k]] <- override$large_scale[[k]]
      } else {
        a[[key]] <- override[[key]]
      }
    }
  }
  ls <- a$large_scale
  list(
    age_groups = lapply(a$age_groups, as.numeric),
    strata = lapply(a$strata, as.character),
    imd_strata = lapply(a$imd_strata %||% list(), as.character),
    large_scale = list(
      strata = lapply(ls$strata %||% list(), as.character),
      # YAML has no -Inf literal R reads reliably, so windows may contain the string "-Inf"
      windows = lapply(ls$windows, function(w) as.numeric(unlist(w))),
      event_tables = as.character(unlist(ls$event_tables)),
      episode_tables = as.character(unlist(ls$episode_tables)),
      minimum_frequency = as.numeric(optOr(ls$minimum_frequency, 0.01))
    ), 
    incidence = list(
      washout_days = as.integer(optOr(a$incidence$washout_days, 365L))
    )
  )
}

# DBI connection: PostgreSQL at sites, DuckDB for local development and tests
dbiConnection <- function(cfg) {
  db <- cfg$database
  switch(db$dbms,
    postgresql = DBI::dbConnect(RPostgres::Postgres(), host = db$host, port = db$port,
                                dbname = db$name, user = db$user, password = db$password),
    duckdb = {
      rlang::check_installed("duckdb", reason = "for database.dbms: duckdb")
      DBI::dbConnect(duckdb::duckdb(), dbdir = db$path)
    },
    stop("Unsupported database.dbms: ", db$dbms, " (use postgresql or duckdb)", call. = FALSE))
}

dbiDisconnect <- function(cfg, con) {
  if (identical(cfg$database$dbms, "duckdb")) DBI::dbDisconnect(con, shutdown = TRUE)
  else DBI::dbDisconnect(con)
}

# Create the results (write) schema if it doesn't exist yet
ensureResultsSchema <- function(cfg, con) {
  DBI::dbExecute(con, sprintf("CREATE SCHEMA IF NOT EXISTS %s",
                              DBI::dbQuoteIdentifier(con, cfg$schemas$results)))
  invisible(TRUE)
}
