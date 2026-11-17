test_that("options, values and positionals are parsed", {
  o <- parseCliArgs(c("a.csv", "--out", "x", "--by=sex,age_group", "b.csv"))
  expect_equal(o$positional, c("a.csv", "b.csv"))
  expect_equal(o$out, "x")
  expect_equal(o$by, "sex,age_group")
})

test_that("boolean flags never swallow the next argument", {
  o <- parseCliArgs(c("--launch", "a.csv", "--zip"))
  expect_true(o$launch)
  expect_true(o$zip)
  expect_equal(o$positional, "a.csv")
})

test_that("help and unknown commands return a status instead of quitting", {
  expect_output(status <- main("--help", exit = FALSE), "Usage")
  expect_equal(status, 0L)
  expect_equal(suppressMessages(main("nope", exit = FALSE)), 1L)
})
