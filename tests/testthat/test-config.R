test_that("default analysis config is read with numeric windows", {
  a <- readAnalysisConfig()
  expect_equal(a$large_scale$windows[[2]], c(-Inf, 0))
  expect_equal(a$age_groups[["65+"]], c(65, 150))
  expect_equal(a$strata[[4]], c("sex", "age_group"))
})

test_that("overrides replace top-level keys and merge large_scale one level down", {
  path <- withr::local_tempfile(fileext = ".yaml")
  yaml::write_yaml(list(strata = list("sex"),
                        large_scale = list(windows = list(c(-30, 0)))), path)
  a <- readAnalysisConfig(path)
  expect_equal(a$strata, list("sex"))
  expect_equal(a$large_scale$windows, list(c(-30, 0)))
  expect_equal(a$large_scale$event_tables, c("condition_occurrence", "procedure_occurrence"))
})

test_that("cohort source resolves from config and CLI overrides", {
  spec <- list(type = "table", table = "res.cohort", cohort_ids = c(1, 2))
  s <- resolveCohortSource(spec, list(), defaultSchema = "results")
  expect_equal(s$schema, "res")
  expect_equal(s$cohort_ids, c(1L, 2L))
  expect_equal(s$index, "observation_period_end")

  s <- resolveCohortSource(spec, list(`cohort-table` = "other", `cohort-ids` = "5",
                                      index = "cohort_start"), defaultSchema = "results")
  expect_equal(c(s$schema, s$table), c("results", "other"))
  expect_equal(s$cohort_ids, 5L)
  expect_equal(s$index, "cohort_start")

  expect_error(resolveCohortSource(list(type = "bunny"), list(), "results"), "not implemented")
  expect_error(resolveCohortSource(spec, list(names = "a"), "results"), "1 cohort name")
})
