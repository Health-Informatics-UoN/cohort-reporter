test_that("analysis config gives the shipped age groups", {
  a <- readAnalysisConfig()
  expect_named(a, "age_groups")
  expect_equal(names(a$age_groups), c("0-17", "18-49", "50-64", "65+"))
  expect_equal(a$age_groups[["0-17"]], c(0, 17))
})

test_that("readConfig reads the password from the named env var", {
  path <- withr::local_tempfile(fileext = ".yaml")
  yaml::write_yaml(list(database = list(password_env = "CR_TEST_PW"),
                        schemas = list(cdm = "public", results = "cohort_reporter")), path)

  withr::local_envvar(CR_TEST_PW = "")
  expect_error(readConfig(path), "password env var not set")

  withr::local_envvar(CR_TEST_PW = "secret")
  cfg <- readConfig(path)
  expect_equal(cfg$database$password, "secret")
  expect_equal(cfg$database$dbms, "postgresql")
  expect_equal(cfg$analysis$age_groups[["65+"]], c(65, 150))
})

test_that("readConfig requires both schemas", {
  path <- withr::local_tempfile(fileext = ".yaml")
  yaml::write_yaml(list(database = list(password_env = "CR_TEST_PW"),
                        schemas = list(cdm = "public")), path)
  withr::local_envvar(CR_TEST_PW = "secret")
  expect_error(readConfig(path), "schemas.cdm and schemas.results")
})
