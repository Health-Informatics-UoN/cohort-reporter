# syntax=docker/dockerfile:1
# R only: no Java/JDBC, no Python.
#   docker build -t cohort-reporter .                          # site image (default): characterise, report
#   docker build --target aggregate -t cohort-reporter:aggregate .   # + OmopViewer/shiny for the dashboard
FROM rocker/r-ver:4.4.2 AS site

RUN apt-get update && apt-get install -y --no-install-recommends \
      libpq-dev libssl-dev libcurl4-openssl-dev libxml2-dev \
      libfontconfig1-dev libfreetype6-dev libharfbuzz-dev libfribidi-dev \
      libpng-dev libjpeg-dev libtiff5-dev zip \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/cohort-reporter
COPY renv.lock renv.lock
# Restore into the site library, using the image's binary repository (rocker points at P3M).
# Dashboard-only and test packages are left for the aggregate target.
RUN Rscript -e 'install.packages("renv")' \
 && Rscript -e 'options(renv.config.repos.override = getOption("repos")); \
      renv::restore(lockfile = "renv.lock", library = .libPaths()[1], prompt = FALSE, \
                    exclude = c("OmopViewer", "shiny", "duckdb", "testthat"))'

COPY DESCRIPTION NAMESPACE pkg/
COPY R pkg/R
COPY inst pkg/inst
RUN R CMD INSTALL pkg \
 && install -m 0755 pkg/inst/bin/cohort-reporter /usr/local/bin/cohort-reporter

WORKDIR /work
ENTRYPOINT ["cohort-reporter"]
CMD ["--help"]

# ---- aggregation side: adds the dashboard packages --------------------------------------------
FROM site AS aggregate
RUN Rscript -e 'options(renv.config.repos.override = getOption("repos")); \
      renv::restore(lockfile = "/opt/cohort-reporter/renv.lock", library = .libPaths()[1], \
                    packages = c("OmopViewer", "shiny"), prompt = FALSE)'
EXPOSE 3838

# ---- default target: the lean site image ----------------------------------------------------
FROM site
