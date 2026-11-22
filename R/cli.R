#' Command-line entry point
#'
#' Usage: cohort-reporter cube [options]. Called by the `cohort-reporter` wrapper script
#' (inst/bin/cohort-reporter), both in the container and in a local checkout.
#'
#' Errors are printed as one line and give exit status 1. Set COHORTREPORTER_DEBUG=1 to get
#' the full R error instead.
#'
#' @param args command-line arguments (defaults to the trailing Rscript arguments)
#' @param exit quit R with the exit status (TRUE when run from Rscript)
#' @return exit status, invisibly (when exit = FALSE)
#' @export
main <- function(args = commandArgs(trailingOnly = TRUE), exit = !interactive()) {
  status <- tryCatch(runCli(args), error = function(e) {
    if (nzchar(Sys.getenv("COHORTREPORTER_DEBUG"))) stop(e)
    message("Error: ", conditionMessage(e))
    1L
  })
  if (exit) quit(save = "no", status = status)
  invisible(status)
}

runCli <- function(args) {
  if (length(args) == 0 || args[1] %in% c("-h", "--help", "help")) {
    cat(cliUsage())
    return(0L)
  }
  opts <- parseCliArgs(args[-1])
  if (isTRUE(opts$help)) {
    cat(cliUsage())
    return(0L)
  }
  handler <- switch(
    args[1],
    "cube" = cmdCube,
    stop("Unknown command '", args[1], "'\n\n", cliUsage(), call. = FALSE)
  )
  handler(opts)
  0L
}

cliUsage <- function() {
  "Usage: cohort-reporter cube [options]

Counts people per cohort x sex x age band x ethnicity in the CDM database, for the Superset
dashboard. Writes cube.csv (people, age sums) and cube_concepts.csv (concept counts per cell).
UNSUPPRESSED: proof of concept only.

Options:
  --config PATH       site config (default: $COHORTREPORTER_CONFIG, else config/site.yaml)
  --cohort-table T    schema.table holding the cohort(s) (overrides cohort_source.table)
  --cohort-ids 1,2    cohort_definition_id(s) (overrides cohort_source.cohort_ids)
  --names a,b         cohort names (default: from <table>_set, else cohort_<id>)
  --index WHICH       obs_end (default: end of latest observation period) or cohort_start
  --out DIR           output folder (default: out/<site_id>)
  --unsuppressed      required: confirms you want counts with no small-cell suppression
  -h, --help          show this help

Database password: environment variable named by database.password_env in the config.
"
}

# ---- argument parsing (base R only) ------------------------------------------------------------
# Options listed in `flags` never take a value, so a flag never swallows the next argument.
parseCliArgs <- function(args, flags = c("help", "unsuppressed")) {
  out <- list(positional = character())
  i <- 1
  while (i <= length(args)) {
    a <- args[i]
    if (a %in% c("-h", "--help")) {
      out$help <- TRUE
    } else if (startsWith(a, "--")) {
      key <- sub("^--", "", a)
      if (grepl("=", key, fixed = TRUE)) {
        kv <- strsplit(key, "=", fixed = TRUE)[[1]]
        out[[kv[1]]] <- paste(kv[-1], collapse = "=")
      } else if (!key %in% flags && i < length(args) && !startsWith(args[i + 1], "--")) {
        out[[key]] <- args[i + 1]
        i <- i + 1
      } else {
        out[[key]] <- TRUE
      }
    } else {
      out$positional <- c(out$positional, a)
    }
    i <- i + 1
  }
  out
}

cliConfigPath <- function(opts) {
  path <- optOr(opts$config, optOr(Sys.getenv("COHORTREPORTER_CONFIG"), "config/site.yaml"))
  if (!file.exists(path)) stop("Config not found: ", path, " (use --config or COHORTREPORTER_CONFIG)",
                               call. = FALSE)
  path
}

# ---- commands ----------------------------------------------------------------------------------
cmdCube <- function(opts) {
  if (!isTRUE(opts$unsuppressed))
    stop("cube writes UNSUPPRESSED counts; rerun with --unsuppressed to confirm", call. = FALSE)
  cfg <- readConfig(cliConfigPath(opts))
  source <- resolveCohortSource(cfg$cohort_source, opts, defaultSchema = cfg$schemas$results)
  outDir <- optOr(opts$out, file.path("out", optOr(cfg$site_id, "site")))
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  outDir <- normalizePath(outDir)

  buildCube(cfg, source, outDir)
  message("Next: upload ", file.path(outDir, "cube.csv"), " and ",
          file.path(outDir, "cube_concepts.csv"), " to Superset")
  invisible(outDir)
}
