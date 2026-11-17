# End to end on Eunomia GiBleed (DuckDB). Downloads the dataset once into EUNOMIA_DATA_FOLDER.
test_that("characterise, report and dashboard run end to end", {
  skip_on_cran()
  skip_if_not_installed("duckdb")
  skip_if(!nzchar(Sys.getenv("EUNOMIA_DATA_FOLDER")), "EUNOMIA_DATA_FOLDER not set")
  withr::local_envvar(COHORTREPORTER_DEBUG = "1")   # real errors, not exit status 1

  dbPath <- CDMConnector::eunomiaDir("GiBleed")      # a fresh copy each call
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = dbPath)
  # Two cohorts without any cohort-building package: first GI bleed (1), first viral sinusitis (2)
  DBI::dbExecute(con, "
    CREATE TABLE main.test_cohort AS
    SELECT CASE WHEN condition_concept_id = 192671 THEN 1 ELSE 2 END AS cohort_definition_id,
           person_id AS subject_id,
           MIN(condition_start_date) AS cohort_start_date,
           MIN(condition_start_date) AS cohort_end_date
    FROM main.condition_occurrence
    WHERE condition_concept_id IN (192671, 40481087)
    GROUP BY 1, 2")
  DBI::dbDisconnect(con, shutdown = TRUE)

  dir <- withr::local_tempdir()
  cfgPath <- file.path(dir, "site.yaml")
  yaml::write_yaml(list(
    site_id = "eunomia",
    database = list(dbms = "duckdb", path = dbPath),
    schemas = list(cdm = "main", results = "results"),
    cohort_source = list(type = "table", table = "main.test_cohort", cohort_ids = c(1L, 2L),
                         cohort_names = c("gi_bleed", "sinusitis")),
    outputs = list(min_cell_count = 5L)), cfgPath)
  out <- file.path(dir, "out")

  expect_equal(main(c("characterise", "--config", cfgPath, "--out", out), exit = FALSE), 0L)
  csv <- file.path(out, "characteristics.csv")
  expect_true(file.exists(csv))
  manifest <- jsonlite::read_json(file.path(out, "manifest.json"))
  expect_equal(manifest$status, "OK")

  res <- readResults(csv)
  expect_setequal(unique(res$group_level), c("gi_bleed", "sinusitis"))
  expect_true("sex &&& age_group" %in% res$strata_name)

  expect_equal(main(c("report", csv, "--format", "html"), exit = FALSE), 0L)
  expect_true(file.exists(file.path(out, "report", "characteristics_overall.html")))
  expect_true(file.exists(file.path(out, "report", "characteristics_sex_by_age_group.html")))
  expect_true(any(grepl("^plot_counts_by_sex", list.files(file.path(out, "report")))))

  skip_if_not_installed("OmopViewer")
  expect_equal(main(c("dashboard", csv), exit = FALSE), 0L)
  expect_true(file.exists(file.path(out, "dashboard", "shiny", "ui.R")))
})
