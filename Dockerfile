#   docker build -t cohort-reporter .
#   docker run --rm -v $PWD/config:/work/config -v $PWD/out:/work/out \
#     -e COHORTREPORTER_DB_PASSWORD cohort-reporter cube --unsuppressed --config config/site.yaml
FROM rocker/r-ver:4.4.2

# libpq for RPostgres; ssl/curl/xml2 for common dependencies of the OMOPverse packages
RUN apt-get update && apt-get install -y --no-install-recommends \
      libpq-dev libssl-dev libcurl4-openssl-dev libxml2-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/cohort-reporter
COPY renv.lock renv.lock
# Restore into the site library from the image's binary repository (rocker points at P3M).
# Development and test packages are not needed at run time.
RUN Rscript -e 'install.packages("renv")' \
 && Rscript -e 'options(renv.config.repos.override = getOption("repos")); \
      renv::restore(lockfile = "renv.lock", library = .libPaths()[1], prompt = FALSE, \
                    exclude = c("duckdb", "testthat", "withr", "roxygen2"))'

COPY DESCRIPTION NAMESPACE pkg/
COPY R pkg/R
COPY inst pkg/inst
RUN R CMD INSTALL pkg \
 && install -m 0755 pkg/inst/bin/cohort-reporter /usr/local/bin/cohort-reporter

WORKDIR /work
ENTRYPOINT ["cohort-reporter"]
CMD ["--help"]
