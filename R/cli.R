#' Command-line entry point
#'
#' Usage: cohort-reporter <command> [options]. Called by the `cohort-reporter` wrapper script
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
  handler <- switch(args[1],
    "characterise" = , "characterize" = cmdCharacterise,
    "cube"         = cmdCube,
    "report"       = cmdReport,
    "dashboard"    = cmdDashboard,
    stop("Unknown command '", args[1], "'\n\n", cliUsage(), call. = FALSE))
  handler(opts)
  0L
}

cliUsage <- function() {
  "Usage: cohort-reporter <command> [options]

Commands:
  characterise                 Characterise cohort(s) from a cohort table in the CDM database;
                               writes characteristics.csv (suppressed) and manifest.json
  cube                         Count people per cohort x sex x age band x ethnicity for the
                               Superset dashboard; writes cube.csv. UNSUPPRESSED: needs
                               --unsuppressed and is never zipped for the airlock
  report    CSV|DIR [MORE...]  Tables (one per stratification) and plots from characteristics.csv
  dashboard CSV|DIR [MORE...]  Build a shiny dashboard from characteristics.csv; --launch serves it

  Several CSVs (e.g. one per site) are stacked; a folder is searched for characteristics.csv.
  report and dashboard need no database connection.

characterise options:
  --config PATH          site config (default: $COHORTREPORTER_CONFIG, else config/site.yaml)
  --cohort-table T       schema.table holding the cohort(s) (overrides cohort_source.table)
  --cohort-ids 1,2       cohort_definition_id(s) (overrides cohort_source.cohort_ids)
  --names a,b            cohort names (default: from <table>_set, else cohort_<id>)
  --index WHICH          obs_end (default: end of latest observation period) or cohort_start
  --min-cell-count N     override outputs.min_cell_count
  --out DIR              output folder (default: out/<site_id>)
  --zip                  also zip the outputs into outputs.egress_dir for the airlock

cube options:
  --config, --cohort-table, --cohort-ids, --names, --index   as for characterise
  --out DIR              output folder (default: out/<site_id>_cube, kept apart from the
                         characterise folder so a later --zip can never pick it up)
  --unsuppressed         required: confirms you want counts with no small-cell suppression

report options:
  --out DIR              output folder (default: <folder of first CSV>/report)
  --by STRATA            one stratification only, e.g. sex or sex,age_group
  --format FMT           tables as png (default), html or docx; plots are always png

dashboard options:
  --out DIR              app folder (default: <folder of first CSV>/dashboard)
  --title TEXT           dashboard title
  --launch               serve the app after building it
  --host H --port N      where to serve (default 0.0.0.0:3838)

  -h, --help             show this help

Database password: environment variable named by database.password_env in the config.
"
}

# ---- argument parsing (base R only) ------------------------------------------------------------
# Options listed in `flags` never take a value, so `--launch out/a.csv` keeps the path positional.
parseCliArgs <- function(args, flags = c("help", "zip", "launch", "unsuppressed")) {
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

cliResultPaths <- function(opts) {
  paths <- opts$positional
  if (!length(paths)) stop("Missing characteristics.csv file or folder\n\n", cliUsage(), call. = FALSE)
  missing <- paths[!file.exists(paths)]
  if (length(missing)) stop("Not found: ", paste(missing, collapse = ", "), call. = FALSE)
  paths
}

# Default output folder next to the first input
besideInput <- function(paths, name) {
  base <- if (dir.exists(paths[1])) paths[1] else dirname(paths[1])
  file.path(base, name)
}

# ---- commands ----------------------------------------------------------------------------------
cmdCharacterise <- function(opts) {
  cfg <- readConfig(cliConfigPath(opts))
  if (!is.null(opts$`min-cell-count`))
    cfg$outputs$min_cell_count <- as.integer(opts$`min-cell-count`)
  source <- resolveCohortSource(cfg$cohort_source, opts, defaultSchema = cfg$schemas$results)
  outDir <- optOr(opts$out, file.path("out", optOr(cfg$site_id, "site")))
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  outDir <- normalizePath(outDir)

  runCharacterisation(cfg, source, outDir)
  if (isTRUE(opts$zip)) message("Airlock zip: ", exportOutputs(cfg, outDir))
  message("Next: cohort-reporter report ", file.path(outDir, "characteristics.csv"))
  invisible(outDir)
}

cmdCube <- function(opts) {
  if (!isTRUE(opts$unsuppressed))
    stop("cube writes UNSUPPRESSED counts; rerun with --unsuppressed to confirm", call. = FALSE)
  if (isTRUE(opts$zip))
    stop("cube output is unsuppressed and is never zipped for the airlock", call. = FALSE)
  cfg <- readConfig(cliConfigPath(opts))
  source <- resolveCohortSource(cfg$cohort_source, opts, defaultSchema = cfg$schemas$results)
  outDir <- optOr(opts$out, file.path("out", paste0(optOr(cfg$site_id, "site"), "_cube")))
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  outDir <- normalizePath(outDir)

  buildCube(cfg, source, outDir)
  message("Next: upload ", file.path(outDir, "cube.csv"), " to Superset")
  invisible(outDir)
}

cmdReport <- function(opts) {
  paths <- cliResultPaths(opts)
  outDir <- optOr(opts$out, besideInput(paths, "report"))
  writeReport(paths, outDir, by = splitComma(opts$by), format = optOr(opts$format, "png"))
  message("Report: ", outDir)
  invisible(outDir)
}

cmdDashboard <- function(opts) {
  paths <- cliResultPaths(opts)
  outDir <- optOr(opts$out, besideInput(paths, "dashboard"))
  appDir <- buildDashboard(paths, outDir, title = optOr(opts$title, "Cohort characteristics"))
  if (isTRUE(opts$launch))
    launchDashboard(appDir, host = optOr(opts$host, "0.0.0.0"), port = optOr(opts$port, 3838))
  else
    message("Serve with: cohort-reporter dashboard ", paste(paths, collapse = " "), " --launch")
  invisible(appDir)
}