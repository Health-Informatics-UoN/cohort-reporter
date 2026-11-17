#' Write the report plots as PNGs
#'
#' Subject counts per stratum, age distribution per cohort and the most frequent concepts per
#' time window. Every plot is built from the suppressed result, so suppressed cells are simply
#' absent. A plot that fails is skipped with a warning rather than stopping the report.
#'
#' @param res summarised_result (readResults())
#' @param outDir output folder
#' @return paths of the written files
#' @export
writePlots <- function(res, outDir) {
  dir.create(outDir, recursive = TRUE, showWarnings = FALSE)
  plots <- c(
    safely(plotStrataCounts, res),
    list(age_by_cohort = safely(plotAge, res)),
    safely(plotTopConcepts, res))

  files <- character()
  for (name in names(plots)) {
    p <- plots[[name]]
    if (is.null(p)) next
    file <- file.path(outDir, paste0("plot_", name, ".png"))
    height <- if (startsWith(name, "top_concepts")) 8 else 6
    saved <- tryCatch({
      ggplot2::ggsave(file, p, width = 10, height = height, dpi = 150, bg = "white")
      TRUE
    }, error = function(e) {
      warning("Could not save plot '", name, "': ", conditionMessage(e), call. = FALSE)
      FALSE
    })
    if (saved) {
      message("Plot: ", file)
      files <- c(files, file)
    }
  }
  invisible(files)
}

safely <- function(f, ...) {
  name <- deparse(substitute(f))
  tryCatch(f(...), error = function(e) {
    warning(name, " failed: ", conditionMessage(e), call. = FALSE)
    NULL
  })
}

estimateValue <- function(x) suppressWarnings(as.numeric(x))
prettyLabel <- function(x) gsub("_", " ", x, fixed = TRUE)
safeName <- function(x) gsub("^_+|_+$", "", gsub("[^A-Za-z0-9]+", "_", x))

plotTheme <- function() {
  ggplot2::theme_minimal(base_size = 11) +
    ggplot2::theme(axis.text.x = ggplot2::element_text(angle = 30, hjust = 1),
                   legend.position = "bottom")
}

# One bar chart per single-variable stratification (sex, age_group, ethnicity, ...)
plotStrataCounts <- function(res) {
  x <- resultOfType(res, "summarise_cohort_count") |>
    dplyr::as_tibble() |>
    dplyr::filter(.data$variable_name == "Number subjects", .data$estimate_name == "count")
  x$value <- estimateValue(x$estimate_value)
  x <- x[!is.na(x$value), ]
  single <- setdiff(unique(x$strata_name[!grepl("&&&", x$strata_name, fixed = TRUE)]), "overall")
  plots <- lapply(single, function(s) {
    d <- x[x$strata_name == s, ]
    ggplot2::ggplot(d, ggplot2::aes(x = .data$strata_level, y = .data$value,
                                    fill = .data$group_level)) +
      ggplot2::geom_col(position = ggplot2::position_dodge(preserve = "single")) +
      ggplot2::facet_wrap(ggplot2::vars(.data$cdm_name), scales = "free_y") +
      ggplot2::labs(x = prettyLabel(s), y = "Subjects", fill = "Cohort",
                    title = paste("Subjects by", prettyLabel(s)),
                    caption = "Suppressed cells are not shown") +
      plotTheme()
  })
  stats::setNames(plots, paste0("counts_by_", single))
}

# Age at index: CohortCharacteristics' own boxplot
plotAge <- function(res) {
  age <- filterResult(resultOfType(res, "summarise_characteristics"),
                      .data$variable_name == "Age", .data$strata_name == "overall")
  if (!nrow(age)) return(NULL)
  CohortCharacteristics::plotCharacteristics(age, plotType = "boxplot",
                                             colour = "cohort_name", facet = "cdm_name")
}

# Top-n concepts by percentage, one plot per time window, overall stratum only
plotTopConcepts <- function(res, n = 20) {
  x <- resultOfType(res, "summarise_large_scale_characteristics") |>
    dplyr::as_tibble() |>
    dplyr::filter(.data$estimate_name == "percentage", .data$strata_name == "overall")
  x$value <- estimateValue(x$estimate_value)
  x <- x[!is.na(x$value), ]
  if (!nrow(x)) return(list())
  windows <- unique(x$variable_level)
  plots <- lapply(windows, function(w) {
    d <- x[x$variable_level == w, ]
    top <- d |>
      dplyr::group_by(.data$variable_name) |>
      dplyr::summarise(max = max(.data$value), .groups = "drop") |>
      dplyr::slice_max(order_by = .data$max, n = n, with_ties = FALSE)
    d <- d[d$variable_name %in% top$variable_name, ]
    d$concept <- factor(d$variable_name, levels = rev(top$variable_name))
    ggplot2::ggplot(d, ggplot2::aes(x = .data$value, y = .data$concept,
                                    fill = .data$group_level)) +
      ggplot2::geom_col(position = ggplot2::position_dodge(preserve = "single")) +
      ggplot2::facet_wrap(ggplot2::vars(.data$cdm_name)) +
      ggplot2::labs(x = "% of cohort", y = NULL, fill = "Cohort",
                    title = paste0("Most frequent concepts, window ", w, " days")) +
      ggplot2::theme_minimal(base_size = 10) +
      ggplot2::theme(legend.position = "bottom")
  })
  stats::setNames(plots, paste0("top_concepts_", safeName(windows)))
}
