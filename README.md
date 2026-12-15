# Cohort Reporter

![Release](https://github.com/Health-Informatics-UoN/cohort-reporter/actions/workflows/release.yml/badge.svg?branch=main)

A site-side tool that turns a cohort held in an OMOP CDM cohort table into a small, additive CSV "cube". It was built for HDR UK Cohort Discovery availability queries resolved by Bunny. Any dashboard tool (Power BI, Apache Superset, …) can slice the cube by sex, age band and ethnicity, with no further processing.

> **Counts are obfuscated by default, as Bunny's are.** A count below the low-number threshold is not released, and every other count and sum is rounded to the nearest rounding target (both 10 by default; see [Disclosure control](#disclosure-control)). `cube --unsuppressed` writes exact counts instead; it is a deliberate opt-out for local development and trusted settings, and a TRE workflow never passes it.

## Overview

![design_overview](docs/cohortreporter_design.png)

```
Bunny query ──► public.cohort ──► cohort-reporter cube ──► out/<site>/cube_*.csv ──► BI tool
 (who's in)      (OMOP database)    (count & aggregate)      (the cubes)              (dashboard)
```

- **Bunny** (upstream) decides who is in the cohort and writes them to the CDM's `cohort` table.
- **`cohort-reporter`** counts that cohort by sex, age band and ethnicity, and writes `cube_demographics.csv`, plus `cube_concepts.csv` with its common conditions, drugs and procedures per cell.
- **A BI tool** (downstream) draws the charts.

`cohort-reporter` neither defines cohorts nor draws charts.

## Why this design 

CoFind needs cohort characterisations from many sites, without patient-level data leaving any of them. An additive cube fits that:

#### It compares like with like across sites
Every site produces the same cube: the same dimensions, the same bands and the same measures (`ANALYSIS` in `config.py`, fixed in code). Cubes from different sites can therefore be stacked in the central TRE and compared side by side on one dashboard, with site as one more dimension to slice by. Because every measure is a count or a sum, the same stacked cubes can also be added up for network-wide totals, means and SDs if that is ever needed.
#### Only aggregates leave the site
The heavy work runs inside each site's database; what is exported is one small table of counts and sums per cell. That is the natural place to apply disclosure control, before release.
#### It plugs into any BI tool
The cube is a single flat table, and every chart is a `SUM` over its rows. Power BI, Superset, Tableau or plain SQL can read it directly, so there is no custom dashboard application to build or maintain. 
#### It runs at any OMOP site
It reads the standard OMOP CDM and the cohort table Bunny already writes, so it reuses CoFind's existing cohort discovery queries.

## Quick start

Requirements:

- Python 3.13 or later, with [uv](https://docs.astral.sh/uv/);
- an OMOP CDM in PostgreSQL. For local work, use omop-lite, running as a Docker container named `db`;
- Docker, `jq` and `uuidgen`, for the Bunny script.

```bash
uv sync                          # creates .venv from uv.lock
cp .env.example .env             # then edit (see Configuration); git-ignored
```

### 1. Create a cohort with Bunny

This availability query (`queries/hepatitis_b.json`) selects everyone in the CDM with viral hepatitis B (concept 198683):

```json
{
  "task_id": "cohort-reporter-test",
  "project": "project_id",
  "owner": "user1",
  "cohort": {
    "groups": [
      {
        "rules": [
          { "varname": "OMOP", "varcat": "Condition", "type": "TEXT", "oper": "=", "value": "198683" }
        ],
        "rules_oper": "AND"
      }
    ],
    "groups_oper": "AND"
  },
  "collection": "collection_id",
  "protocol_version": "v2",
  "char_salt": "salt",
  "uuid": ""
}
```

Run it through Bunny:

```bash
scripts/run-bunny-write-to-cohort.sh queries/hepatitis_b.json   # or just a concept id: ... 198683
```

The script:

- builds Bunny's `feat_cohorts` image if it isn't present;
- gives the query a fresh UUID;
- runs Bunny with `PERSIST_RESULTS_ENABLED=true`, which writes the matched people to the CDM's `cohort` table;
- prints the new cohort id and the `COHORTREPORTER_COHORT_*` lines to paste into `.env`.

### 2. Run `cohort-reporter`

```bash
uv run cohort-reporter cube                  # obfuscated: writes out/<site_id>/cube_demographics.csv, cube_concepts.csv
uv run cohort-reporter cube --unsuppressed   # exact counts: local development and trusted settings only
```

The summary line ends with the policy applied, e.g. `(counts below 10 suppressed, rounded to 10)`, or `(UNSUPPRESSED)`.

The database does the heavy work. The queries are built with SQLAlchemy and run in Postgres, and only the small, already-aggregated and already-obfuscated result is brought into Python. It only reads from the database: the working cohort is built inside the queries and nothing is written back, so a read-only database user is enough (a TRE's per-job user usually is one).

|Option|Meaning|
|---|---|
|`--env-file PATH`|Settings file. Default: `.env`|
|`--unsuppressed`|Write exact counts and sums, with no suppression or rounding. For local development and trusted settings only|

Every other setting lives in `.env`. A `COHORTREPORTER_*` environment variable overrides the file for one run, e.g. `COHORTREPORTER_COHORT_NAME=test uv run cohort-reporter cube`.

Set `COHORTREPORTER_DEBUG=1` to see the full Python traceback instead of a one-line message.

### 3. Use the cube

Load `cube_demographics.csv` and `cube_concepts.csv` into any BI tool or database. Every figure is a `SUM` over rows. 

## Output: the cube

An excerpt of `cube_demographics.csv` for the hepatitis B cohort, as released (obfuscated). 

|cohort_name|sex|age_group|ethnicity|n|sum_age|sum_age_sq|
|---|---|---|---|---|---|---|
|hepatitis_b|Female|0-17|Black|90|790|9,030|
|hepatitis_b|Female|0-17|White|410|3,620|41,680|
|hepatitis_b|Female|18-49|White|110|2,720|69,890|
|hepatitis_b|Male|0-17|White|440|3,940|45,550|
|hepatitis_b|Male|18-49|White|260|6,680|184,860|
|…|||||||
Each row is one **cell**:

- the first four columns are its **dimensions** (which people it covers);
- `n` is the number of people;
- `sum_age` and `sum_age_sq` are the sums of their ages and squared ages.

For example, the second row says about 410 white females aged 0–17 whose ages add up to about 3,620 (a mean of 8.8). Adding rows gives any larger group: all White 0–17s are about 410 + 440 = 850 people. A cell of fewer than 10 people (here, 2 Asian males aged 50–64) is not written at all.

The index date is the end of each person's latest observation period, so ages describe people as they are at the end of their record. People with no observation period are left out.

### `cube_concepts.csv`

One row per cell, domain (`condition`, `procedure`, `drug`), window (`Any time before`, `Last year`) and concept, with `n_with_concept`, the number of people in the cell with that concept. Only concepts held by at least 1% of the cohort (`ANALYSIS.concept_min_frequency`) are candidates, and only rows whose count is released are written, so there are no zero rows. The windows overlap ("Last year" is inside "Any time before"), so never add across windows.

There is no `n` column: a cell's size is in `cube_demographics.csv`. For the **prevalence** of a concept in any slice, sum each cube over the same slice and divide:

```sql
SELECT c.with_concept / d.people AS prevalence
FROM (SELECT SUM(n_with_concept) AS with_concept FROM cube_concepts
      WHERE concept_id = 201826 AND "window" = 'Any time before' AND sex = 'Female') c,
     (SELECT SUM(n) AS people FROM cube_demographics WHERE sex = 'Female') d;
```

Don't join the two cubes row by row and sum `n` from the joined rows: cells with no released count for the concept have no row in `cube_concepts.csv`, so their people would drop out of the denominator. With suppression, both sums leave out small cells, so prevalence in a slice made of many small cells is approximate.

### Why it is shaped like this: OLAP

Databases serve two kinds of work:

- **OLTP** (online transaction processing) handles many small reads and writes of individual records: book an appointment, update a prescription.
- **OLAP** (online analytical processing) handles few, large, read-only questions that summarise many records: _how many patients, by sex and age band?_ OLAP organises data so these summaries are cheap and consistent. The usual way to picture that organisation is a **cube**.

![cube_demographics.csv as a cube](docs/cube_dimensions.png)

The parts of a cube:

- **Dimensions** are the axes you slice by: sex, age band and ethnicity.
- **Measures** are the numbers at each point: `n`, `sum_age` and `sum_age_sq`.
- A **cell** is one combination of dimension values (_Female × 18–49 × White_). It holds the measures for exactly the people in that combination. Each row of `cube_demographics.csv` is one cell.

The standard operations on a cube are:

|Operation|Example|
|---|---|
|**Slice**|Fix one dimension: only Females|
|**Dice**|Fix several: Females aged 18–49|
|**Roll up**|Collapse a dimension: all ethnicities together|
|**Drill down**|Go back to the finer detail|

Each one is a `GROUP BY` over some of the dimensions, with the measures summed. **ROLAP** (relational OLAP) keeps the finest-grained cells as ordinary table rows and computes roll-ups on request. That is what a BI tool does when it draws a chart from `cube_demographics.csv`.

This only works if every measure **adds up** across cells. Counts do; means and SDs do not. So the cube stores sums, and statistics for any slice are worked out _after_ summing:

|Statistic|Formula|
|---|---|
|People|`Σn`|
|Mean age|`Σsum_age / Σn`|
|SD of age|`√[(Σsum_age_sq − (Σsum_age)² / Σn) / (Σn − 1)]`|
|% female|`Σn[sex = Female] / Σn`|

Two consequences:

- **Only released cells are written.** The cube has at most as many rows as the cohort has people, and only cells of at least the threshold.
- **Every extra dimension splits the same people into smaller cells.** That raises the disclosure risk, and more cells fall below the threshold and are not released.

## Disclosure control

Every count and sum the cubes release is obfuscated as Bunny obfuscates its availability counts:

- **Suppression.** A row whose exact count (`n`, or `n_with_concept`) is below `COHORTREPORTER_LOW_NUMBER_SUPPRESSION_THRESHOLD` (default 10) is not released, as in Bunny. The decision is made on the exact count, before rounding.
- **Rounding.** Every other count, and the sums `sum_age` and `sum_age_sq`, is rounded to the nearest multiple of `COHORTREPORTER_ROUNDING_TARGET` (default 10; 0 means no rounding). This uses the database's own `round()`, as Bunny's solvers do. On Postgres, halves go away from zero: 15 → 20, 25 → 30.

With the defaults, 9 is not released, 10 to 14 are released as 10, and 15 as 20.

Both happen inside the SQL that does the aggregating. Suppression is `HAVING count >= threshold` on the exact count, so small rows are dropped while the result is built and never leave the database; rounding is `round_to()` (in `cube.py`) in the `SELECT`. Nothing is filtered or rounded afterwards in Python. Concepts whose cohort-wide count is below the threshold are also dropped before the per-cell counts are worked out, since no cell could release them.

Means and SDs rebuilt from rounded sums and a rounded `n` are approximate, and the error is largest for small cells: with `n` = 11 released as 10, a cell's mean is about 10% too high.

`--unsuppressed` turns all of this off by using a threshold of 0 and no rounding: exact counts and sums, with the same columns and the same row rules (only rows with a count above 0). The summary line then says `(UNSUPPRESSED)`.

## Configuration

- **Settings** (`.env.example` → `.env`, git-ignored): where the data is, which cohort to use, and the site's disclosure policy. Every variable starts with `COHORTREPORTER_`:
    
    ```bash
    COHORTREPORTER_DB_HOST=localhost              # plus DB_PORT, DB_NAME, DB_USER, DB_PASSWORD
    COHORTREPORTER_CDM_SCHEMA=public              # OMOP tables, read only
    COHORTREPORTER_COHORT_TABLE=public.cohort     # an existing OMOP cohort table, e.g. Bunny's
    COHORTREPORTER_COHORT_UUID=<bunny query uuid> # or COHORTREPORTER_COHORT_ID=<id>; set one
    COHORTREPORTER_COHORT_NAME=hepatitis_b        # optional; default cohort_<id or uuid>
    COHORTREPORTER_LOW_NUMBER_SUPPRESSION_THRESHOLD=10  # optional; counts below are not released
    COHORTREPORTER_ROUNDING_TARGET=10             # optional; 0 means no rounding
    ```
    
    Any `DB_*` setting can instead name another environment variable to read its value from, for platforms that inject credentials under their own names, e.g. `COHORTREPORTER_DB_PASSWORD_FROM=postgresPassword` (5S-TES). A pointer takes priority over every other source; the variable it names must be set in the real environment, not in `.env`.

    Settings are validated on load (`Settings` in `config.py`): a missing or misspelt variable is reported by name. In the real file keep comments on their own lines, as `docker --env-file` reads trailing comments as part of the value.

    The disclosure policy is a setting rather than part of `ANALYSIS` because, as in Bunny, it belongs to each site's data governance. Every site gets Bunny's defaults unless it sets otherwise.
- **Analysis** (`ANALYSIS` in `config.py`): the age bands and concept rules, fixed in code and identical at every site so results stack. Nothing in `.env` can change them; changing them is a new version of the package.
- **Site hooks** (`site_hooks.py`): `ethnicity_by_person()` returns each person's ethnicity as the name of their `race_concept_id` in the OMOP vocabulary (`race_source_value` is ignored, so fix any wrong mapping in the ETL); anyone it leaves out, or with concept 0, counts as `Unknown`. A site with another ethnicity source replaces this hook.

## Development

```sh
uv sync
uv run pytest                                # unit tests, against a temporary DuckDB: no Postgres needed
uv run ruff check --fix . && uv run ruff format .
```

Points to watch:

- **Checking a change.** Write to a separate folder, then compare with the previous output: `COHORTREPORTER_OUT_DIR=out/test uv run cohort-reporter cube --unsuppressed`, then compare `out/local/cube_demographics.csv` and `out/test/cube_demographics.csv` by value (e.g. with polars), not as text. Exact counts show small differences that rounding would hide.
- **Test data.** `tests/conftest.py` builds a small OMOP database per test; `omop.person(...)`, `omop.cohort(...)` and `omop.observation_period(...)` add rows in one line each. Tests of the counting logic run unsuppressed; `tests/test_small_counts.py` uses cells either side of the threshold.
- **Dependency pins.** `duckdb` is held below 2.0 for the tests; `uv.lock` records the exact versions that pass, so commit it.

## Container

```sh
docker build -t cohort-reporter .
docker run --rm --network <db network> \
	--env-file .env \
	-v $PWD/out:/work/out \
    cohort-reporter cube
```

Inside the container, `COHORTREPORTER_DB_HOST` must be the database's container name (e.g. `db`), not `localhost`. The image obfuscates by default; in a TRE deployment the TES task message never passes `--unsuppressed`, so exact counts cannot be produced without changing the workflow definition.

## Roadmap

- **Disclosure control**: secondary suppression. Primary suppression and rounding are in place, but a suppressed cell could in principle be recovered by differencing released totals from other slices or cohorts.
- **More cubes**: `cube_incidence.csv`, new patients per year and the incidence rate (prototyped in R on a separate branch).
- **Federation**: sites send base cells, and the central TRE stacks them and rolls them up.

## Security

The site image is built to be small and locked:

- multi-stage build on `python:3.13-slim`; only Python and the virtual environment reach the final image;
- dependencies installed exactly from `uv.lock` (`uv sync --frozen`); nothing is downloaded at run time;
- runs as root for now: Funnel, the TES backend, mounts `/outputs` as root-owned, so a non-root user can't write the cubes there. Revisit once the TES deployment allows a non-root user;
- pip and `ensurepip` removed from the run stage (not needed at run time, and their bundled packages carry CVEs);
- `.dockerignore` keeps `.env` (database password) and `out/` (cube outputs, which may be unsuppressed) out of the build context.

Scan the image with [Trivy](https://trivy.dev):

```bash
trivy image --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed cohort-reporter   # expected: no findings
trivy image --scanners vuln --severity HIGH,CRITICAL cohort-reporter                    # includes unfixed
```

All Python packages in the image scan clean. The remaining HIGH findings are Debian base-image packages for which Debian has not yet released a fix (status `affected` / `fix_deferred`), so neither `apt-get upgrade` nor a newer tag removes them. They are accepted because none is reachable from what this container does: a batch job that connects to Postgres and writes CSVs.

|Packages|CVEs|Why not reachable here|
|---|---|---|
|util-linux family (`mount`, `login`, `libmount1`, `libblkid1`, …)|CVE-2026-76642, CVE-2026-78408, CVE-2026-78409, CVE-2026-78410|mount helpers, `nsenter` and cgroups are never run|
|`libncursesw6`, `libtinfo6`, `ncurses-*`|CVE-2025-69720|terminal library; unused by a batch job|
|`libsqlite3-0`|CVE-2026-119373, CVE-2026-119374, CVE-2026-119379|SQLite FTS5 and session features; SQLite is not used|
|`libsystemd0`, `libudev1`|CVE-2026-16742|`systemd-homed`; there is no systemd in the container|
|`libacl1`|CVE-2026-54369|ACL symlink handling; not used|
|`perl-base`|CVE-2026-9538|Perl `Archive::Tar`; not used|

As of the Trivy scan of 24 November 2026 (Debian 13.8). Rebuild with `docker build --pull --build-arg APT_REFRESH=$(date +%F)` regularly to pick up fixes as Debian releases them, and revisit this table then.
