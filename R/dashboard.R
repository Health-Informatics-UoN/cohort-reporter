#' Build a shiny dashboard from characteristics.csv file(s)
#'
#' Uses OmopViewer::exportStaticApp(), which writes an ordinary shiny project (global.R, ui.R,
#' server.R, data/) with panels for each result type. The generated code can be edited, and
#' is the starting point if CoFind needs a bespoke app later.
#'
#' Needs the Suggests packages OmopViewer and shiny (the `aggregate` image target has them).
#'
#' @param paths characteristics.csv file(s) or folder(s)
#' @param outDir folder to create the app in
#' @param title dashboard title
#' @return path of the app folder
#' @export
buildDashboard <- function(paths, outDir, title = "Cohort characteristics") {
  rlang::check_installed(c("OmopViewer", "shiny"), reason = "to build the dashboard")
  res <- readResults(paths)
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  unlink(file.path(outDir, "shiny"), recursive = TRUE)   # rebuild from scratch each time
  OmopViewer::exportStaticApp(result = res, directory = outDir, title = title, open = FALSE)
  appDir <- file.path(outDir, "shiny")
  if (!dir.exists(appDir)) appDir <- outDir
  message("Dashboard: ", appDir)
  appDir
}

#' Serve a dashboard built by buildDashboard()
#'
#' Listens on all interfaces by default so it is reachable from outside a container.
#'
#' @param appDir app folder
#' @param host,port where to listen
#' @export
launchDashboard <- function(appDir, host = "0.0.0.0", port = 3838) {
  rlang::check_installed("shiny", reason = "to serve the dashboard")
  message("Serving ", appDir, " on http://", host, ":", port)
  shiny::runApp(appDir, host = host, port = as.integer(port), launch.browser = FALSE)
}
