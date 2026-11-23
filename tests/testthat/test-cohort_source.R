cfg <- list(
  schemas = list(results = "cohort_reporter"),
  cohort_source = list(table = "public.cohort", cohort_ids = list(1L),
                       cohort_names = list("hepatitis_b"))
)

test_that("the config's cohort_source is resolved", {
  s <- resolveCohortSource(cfg)
  expect_equal(s$schema, "public")
  expect_equal(s$table, "cohort")
  expect_equal(s$cohort_ids, 1L)
  expect_equal(s$cohort_names, "hepatitis_b")
})

test_that("command-line options override the config", {
  s <- resolveCohortSource(cfg, list(`cohort-table` = "other.cohort",
                                     `cohort-ids` = "2,3", names = "a,b"))
  expect_equal(s$schema, "other")
  expect_equal(s$cohort_ids, c(2L, 3L))
  expect_equal(s$cohort_names, c("a", "b"))
})

test_that("a bare table name uses the results schema, and names default to cohort_<id>", {
  bare <- list(schemas = list(results = "cohort_reporter"),
               cohort_source = list(table = "cohort", cohort_ids = list(4L)))
  s <- resolveCohortSource(bare)
  expect_equal(s$schema, "cohort_reporter")
  expect_equal(s$cohort_names, "cohort_4")
})

test_that("bad input is rejected", {
  noTable <- list(schemas = list(results = "r"), cohort_source = list(cohort_ids = list(1L)))
  expect_error(resolveCohortSource(noTable), "No cohort table")
  expect_error(resolveCohortSource(cfg, list(`cohort-ids` = "x")), "must be integers")
  expect_error(resolveCohortSource(cfg, list(`cohort-ids` = "1,2")), "1 cohort name\\(s\\) for 2")
  expect_error(resolveCohortSource(cfg, list(`cohort-table` = "a.b.c")), "schema.table")
})
