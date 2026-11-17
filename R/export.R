#' Zip the files that may leave the TRE
#'
#' Only characteristics.csv (suppressed) and manifest.json (no counts) are included, whatever
#' else is in outDir. The zip goes to outputs.egress_dir, or outDir if that isn't set.
exportOutputs <- function(cfg, outDir, files = c("characteristics.csv", "manifest.json")) {
  egress <- optOr(cfg$outputs$egress_dir, outDir)
  dir.create(egress, recursive = TRUE, showWarnings = FALSE)
  paths <- file.path(outDir, files)
  missing <- paths[!file.exists(paths)]
  if (length(missing)) stop("Cannot export, missing: ", paste(missing, collapse = ", "), call. = FALSE)
  zipPath <- file.path(normalizePath(egress), sprintf("cohortreporter_%s_%s.zip",
    optOr(cfg$site_id, "site"), format(Sys.time(), "%Y%m%dT%H%M%SZ", tz = "UTC")))
  utils::zip(zipPath, paths, flags = "-j9q")
  zipPath
}
