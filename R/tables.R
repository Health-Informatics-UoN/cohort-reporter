#' Read one or more characteristics.csv files into a single summarised_result
#'
#' Paths may be files or folders; folders are searched recursively for characteristics.csv,
#' so a folder of per-site results can be passed as is.
#'
#' @param paths files and/or folders
#' @export
readResults <- function(paths) {
  files <- unlist(lapply(paths, function(p) {
    if (dir.exists(p)) list.files(p, pattern = "^characteristics\\.csv$", recursive = TRUE,
                                  full.names = TRUE)
    else p
  }))
  if (!length(files)) stop("No characteristics.csv found in: ", paste(paths, collapse = ", "),
                           call. = FALSE)
  missing <- files[!file.exists(files)]
  if (length(missing)) stop("Not found: ", paste(missing, collapse = ", "), call. = FALSE)
  results <- lapply(files, omopgenerics::importSummarisedResult)
  if (length(results) == 1) results[[1]] else do.call(omopgenerics::bind, results)
}

# .env: the settings table has its own `type` column (from large-scale characteristics),
# which would otherwise shadow the argument inside the filter
resultOfType <- function(res, type) {
  out <- omopgenerics::filterSettings(res, .data$result_type == .env$type)
  if (nrow(out) == 0)
    stop("No '", type, "' results in the input. Result types present: ",
         paste(unique(omopgenerics::settings(res)$result_type), collapse = ", "), call. = FALSE)
  out
}

# dplyr::filter, keeping the summarised_result class if dplyr dropped it
filterResult <- function(res, ...) {
  out <- dplyr::filter(res, ...)
  if (!inherits(out, "summarised_result"))
    out <- omopgenerics::newSummarisedResult(out, settings = omopgenerics::settings(res))
  out
}

#' Characteristics table for one stratification
#'
#' @param res summarised_result (readResults())
#' @param by strata to show as columns, e.g. "sex" or c("sex", "age_group");
#'   character() for the overall table only
#' @param type table type passed to CohortCharacteristics::tableCharacteristics()
#' @export
characteristicsTable <- function(res, by = character(), type = "flextable") {
  res <- resultOfType(res, "summarise_characteristics")
  strataName <- if (length(by)) paste(by, collapse = " &&& ") else "overall"
  available <- unique(res$strata_name)
  if (!strataName %in% available)
    stop("No results stratified by '", strataName, "'. Available: ",
         paste(setdiff(available, "overall"), collapse = ", "), call. = FALSE)

  # The stratum's rows plus the overall rows (shown as an 'overall' column)
  filtered <- filterResult(res, .data$strata_name %in% unique(c("overall", strataName)))
  header <- c("cdm_name", "cohort_name", by)
  hide <- c(setdiff(omopgenerics::strataColumns(filtered), by),
            omopgenerics::additionalColumns(filtered),
            omopgenerics::settingsColumns(filtered))
  CohortCharacteristics::tableCharacteristics(filtered, type = type, header = header, hide = hide)
}

# Stratifications present, as a list of character vectors (character() = overall)
availableStrata <- function(res) {
  res <- resultOfType(res, "summarise_characteristics")
  names <- setdiff(unique(res$strata_name), "overall")
  c(list(character()), lapply(names, function(x) strsplit(x, " &&& ", fixed = TRUE)[[1]]))
}

# HTML is written with htmltools rather than flextable::save_as_html(), which needs pandoc.
# White cell backgrounds keep the table readable in dark-mode viewers.
writeCharacteristicsTable <- function(res, output, by = character()) {
  tbl <- characteristicsTable(res, by = by, type = "flextable")
  tbl <- flextable::bg(tbl, bg = "white", part = "body")
  switch(tolower(tools::file_ext(output)),
    html = htmltools::save_html(flextable::htmltools_value(tbl), file = output),
    docx = flextable::save_as_docx(tbl, path = output),
    png  = flextable::save_as_image(tbl, path = output),
    stop("Unsupported output type (use .html, .docx or .png): ", output, call. = FALSE))
  invisible(output)
}

#' Write the static report: one table per stratification, plus plots
#'
#' @param paths characteristics.csv file(s) or folder(s)
#' @param outDir output folder
#' @param by one stratification only (character vector); NULL for overall + all
#' @param format table format: png, html or docx (plots are always png)
#' @export
writeReport <- function(paths, outDir, by = NULL, format = "png") {
  format <- match.arg(format, c("png", "html", "docx"))
  res <- readResults(paths)
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  strata <- if (is.null(by)) availableStrata(res) else list(by)
  tables <- vapply(strata, function(s) {
    label <- if (length(s)) paste(s, collapse = "_by_") else "overall"
    output <- file.path(outDir, paste0("characteristics_", label, ".", format))
    writeCharacteristicsTable(res, output, by = s)
    message("Table: ", output)
    output
  }, "")
  plots <- writePlots(res, outDir)
  invisible(c(tables, plots))
}
