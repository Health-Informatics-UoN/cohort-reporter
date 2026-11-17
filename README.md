# Cohort Reporter
Site-side tool that characterises cohorts held in an OMOP CDM cohort table, for HDR UK Cohort
Discovery (RQuest) availability queries resolved by Bunny. It produces suppressed, stratified
aggregate outputs (`CohortCharacteristics`) for export through the airlock to the central
aggregation TRE, and builds tables, plots and a dashboard from them.

The RQuest → Circe converter now lives in its own repository (`rquest2circe`). Cohort generation
from Circe JSON, `CohortDiagnostics` and the cross-check against Bunny are planned as optional
routes (see [Roadmap](#roadmap)).


## Background
### Cohorts in OHDSI/OMOP
The Book of OHDSI ([Chapter 10, Defining Cohorts](https://ohdsi.github.io/TheBookOfOhdsi/Cohorts.html))
defines a cohort as a set of persons who "satisfy one or more inclusion criteria for a duration of
time". The terms cohort and *phenotype* are used interchangeably. Cohorts are defined independently
of one another, so a definition can be reused across studies and the analysis tools intersect
cohorts only when an analysis needs it.

A cohort is not a code list. A code set says which clinical codes matter; a cohort definition also
says how they are used (the first occurrence, or any occurrence?) and specifies how a person enters
the cohort and how they leave it.

Membership rules:
- A person can belong to several cohorts.
- A person can belong to the same cohort for several separate periods, but those periods cannot overlap.
- A cohort can have no members.

Cohorts are built either from explicit **rules** written with domain expertise (Atlas/Circe, and
Bunny's queries) or **probabilistically**, with a model that scores each person's likelihood of
membership. A rule-based definition is assembled from:

| Component | What it is | Example |
| --- | --- | --- |
| Domain | the CDM table holding the data | `DRUG_EXPOSURE`, `CONDITION_OCCURRENCE` |
| Concept set | the standard concepts for the clinical idea; each entry can include its descendants, be excluded, or pull in mapped non-standard concepts | myocardial infarction with descendants, excluding old myocardial infarction |
| Domain-specific attributes | extra fields of the record | days supply, a measurement value |
| Temporal logic | the window, relative to the index date, in which a criterion is checked | 365 days before index up to index |

and answers three questions:
1. **Entry event**: which event puts a person in the cohort? Its date is the **index date**. Everyone with an entry event forms the *initial event cohort*.
2. **Inclusion criteria**: which further rules, evaluated relative to the index date, must they meet? Those meeting all of them form the *qualifying cohort*; applying the rules one at a time gives the attrition chart.
3. **Exit**: when do they stop qualifying? For example, at the end of observation, a fixed time after entry, or when continuous exposure to a drug ends.

The OHDSI tools have no separate exclusion criteria: "no prior X" is written as an inclusion
criterion requiring exactly 0 occurrences of X.

We relate this to the `COHORT` and `COHORT_DEFINITION` tables in the OMOP CDM. Each row of `COHORT`
is one period of membership: `cohort_definition_id`, `subject_id`, `cohort_start_date` (the index
date) and `cohort_end_date`.

For Bunny, this means a query supplies concept sets and inclusion rules (a NOT rule maps to
"exactly 0 occurrences") but no entry event and no exit, so neither the index date nor the
membership period that an OHDSI cohort requires is defined. See
[Incompatibilities](#incompatibilities-as-it-stands).

### Characterisation in OHDSI
[Chapter 11, Characterization](https://ohdsi.github.io/TheBookOfOhdsi/Characterization.html)
describes four kinds of descriptive analysis:
- **Database-level**: a profile of the whole database, such as person count, age distribution, length of observation and prevalence of conditions or treatments over time (ACHILLES in Atlas).
- **Cohort characterisation**: a cohort's aggregate medical history; demographics at the index date plus all recorded conditions, drugs, devices, procedures and other observations.
- **Treatment pathways**: the sequence of treatments people receive after the index date.
- **Incidence**: the proportion or rate of people developing a new outcome during a time-at-risk.

All but the database-level analysis are anchored on the index date: the time before it is
**baseline**, and the index date onwards is **post-index**. Baseline features are counted in
windows that end on the index date; FeatureExtraction's defaults are any time prior, long term
(365 days), medium term (180 days) and short term (30 days). The book also recommends reporting
cohort characterisation as part of STROBE-compliant observational studies, and distinguishes
**strata**, which are mutually exclusive, from Atlas *subgroups*, which may overlap.

How this tool fits:
- It does cohort characterisation only, with `CohortCharacteristics` from the OMOPverse rather than FeatureExtraction or Atlas: counts, demographics at index, and large-scale characteristics in the `-365 to 0` (long term) and `-Inf to 0` (any time prior) windows.
- Sex, age group, ethnicity and IMD are strata in the book's sense: each person falls in exactly one level.
- With the default index at the end of observation there is no post-index time, so treatment pathways and incidence do not apply. They need cohorts with a real entry event, i.e. the Circe route.

### Bunny Task JSON
Using an example Bunny availability query JSON:

```json
{
  "task_id": "...", "project": "...", "owner": "...",
  "cohort": {
    "groups": [
      { "rules": [
          { "varname": "OMOP", "varcat": "Person", "type": "TEXT", "oper": "=", "value": "8507" }
        ],
        "rules_oper": "AND" }
    ],
    "groups_oper": "OR"
  },
  "collection": "...", "protocol_version": "v2", "char_salt": "...", "uuid": "..."
}
```

### Circe Task JSON
Circe is best described as OHDSI's cohort definition format plus its compiler:

The format is a JSON structure (often called the cohort expression) describing a cohort declaratively: concept sets, entry events, inclusion rules and exit rules.
The compiler is the circe-be Java library, with an R wrapper called CirceR. It turns that JSON into SQL, which SqlRender then translates for Postgres, SQL Server and other databases.

Atlas is essentially a graphical editor for Circe JSON. When you click Generate, WebAPI compiles the JSON with Circe and runs the resulting SQL. "Circe JSON", "cohort expression" or "Circe definition" are all accurate names.

Each part corresponds to something you set in Atlas (example: a Celecoxib new-user cohort):

| JSON | What you set in Atlas |
| --- | --- |
| `ConceptSets` | the Celecoxib concept set, with descendants included |
| `PrimaryCriteria.CriteriaList` | entry event: a drug exposure in concept set 0, `First: true` = "for the first time in the person's history" |
| `ObservationWindow` | 365 days before, 0 after |
| `PrimaryCriteriaLimit` / `QualifiedLimit` / `ExpressionLimit` | "earliest event per person" at each stage |
| `InclusionRules` | empty, which is why the attrition report showed nothing |
| `EndStrategy.CustomEra` | exit at the end of continuous exposure, with 30-day gaps allowed |
| `CollapseSettings` | cohort eras, with a gap size of 0 |

For Bunny, the question is whether each Bunny query can be written as `ConceptSets` + `PrimaryCriteria` + `InclusionRules` in this structure.


### Incompatibilities as it stands
- Index date. Bunny queries are set membership: "people who ever had X and Y and not Z". There's no specified "entry event" which Circe requires and everything else is measured relative to it. A converter would have to choose an artificial entry event, for example each person's observation period, with every rule written as a criterion that can occur at any time. That works for counting, but it's the same issue as before: `CohortDiagnostics` characterisation windows and incidence rates would be measured from that artificial date.
- What AGE and TIME are relative to. In Bunny, these are measured relative to today: current age, and "within the last 10 months". In Circe, they're relative to the index event. Converting them exactly may need the index to be anchored to a specific date.
- Descendants. Whether a rule like "concept 201826" also matches its descendant concepts in Bunny decides whether the Circe concept set should have includeDescendants: true. That's in the same file, and it matters a lot for whether the converted counts match Bunny's.
- Unsupported types. GEO_RADIUS, and the RQUEST types Bunny doesn't implement, would have to be rejected or flagged rather than silently dropped.

How this tool handles the index date: by default every person's index date is set to the end of
their latest observation period (`index_date: observation_period_end`). Characteristics then
describe people as they are at the end of their record, which matches Bunny's "current" view.
Cohorts with a meaningful entry event (e.g. from Atlas) can keep their own dates
(`index_date: cohort_start`).

#### `AGE` rules
- Circe always calculates age at the index date.
- Bunny means current age, relative to today or the query date.

With `observation_period_end` as the index, age at index is age at the end of observation: today
for people still observed, otherwise their age when their record ends.

### Rules for interconversion
Maintained with the converter in `rquest2circe`, alongside the equivalence tests against Bunny.


### Pitfalls of this approach
- We have to define our own rules for interconversion between Bunny cohorts and Circe cohorts which whilst I think sensible, are ultimately our decision, rather than based on a standard of some kind
- The re-dated index is a convention too: time windows (e.g. "365 days before index") mean "the last year of the person's record", not the year before a clinical event.


### Pros of this approach
- Interoperable with OHDSI tooling, could be easily modified to skip the bunny step for actual clinical cohort selection. Which is what Circe / ATLAS is actually for
- MVP visualisation tooling can be used off the shelf also (`CohortCharacteristics` plots and tables, `OmopViewer` dashboards; `CohortDiagnostics` once the Circe route is back)
- We don't have to write these tools ourselves
- The tools output a star-like schema (in the form of .csv files) from which appropriate database tables for BI visualisation can be constructed


## Directory Structure
```bash
cohort-reporter/
├── README.md
├── DESCRIPTION, NAMESPACE        # R package: CohortReporter
├── Dockerfile                    # R only; targets: site (default) and aggregate (+ dashboard)
├── renv.lock                     # pinned R packages
├── config/
│   ├── site.example.yaml         # PostgreSQL site config
│   └── site.duckdb.example.yaml  # local development on Eunomia GiBleed
├── R/
│   ├── cli.R                     # `cohort-reporter` commands
│   ├── config.R                  # site + analysis config, DB connection
│   ├── cohort_source.R           # which cohort table/ids; copy + re-date into the results schema
│   ├── characterise.R            # CohortCharacteristics, suppression, manifest
│   ├── site_hooks.R              # addEthnicity(), addImd(): replace per site
│   ├── tables.R                  # read results, characteristics tables
│   ├── plots.R                   # report plots
│   ├── dashboard.R               # OmopViewer shiny app
│   └── export.R                  # zip for the airlock
├── inst/
│   ├── analysis.yaml             # strata, age groups, time windows (shared by all sites)
│   └── bin/cohort-reporter       # wrapper script
└── tests/testthat/               # unit tests + end-to-end test on Eunomia
```

## Pipeline Overview
```
OMOP CDM + cohort table   →  copy chosen cohorts to results schema (re-date index)
  →  add sex, age group, ethnicity, IMD  →  CohortCharacteristics  →  suppress
  →  characteristics.csv + manifest.json  ──airlock──▶  report / dashboard (aggregation TRE)
```

1. **Cohort source**: any OMOP cohort table in the same database as the CDM
   (`cohort_definition_id`, `subject_id`, `cohort_start_date`, `cohort_end_date`), e.g. the rows
   Bunny persists. The chosen cohorts are copied into the results schema; the CDM is only read.
2. **Characterise**: counts, demographics and large-scale characteristics (conditions, procedures,
   drugs), stratified by sex, age group, ethnicity and, where available, IMD.
3. **Suppress and export**: cells below `min_cell_count` are suppressed before anything is written.
   Only `characteristics.csv` and `manifest.json` (no counts) go in the airlock zip.
4. **Report and dashboard**: built from the CSVs alone, so they run in the aggregation TRE on all
   sites' results stacked together.

## Usage
```sh
cohort-reporter characterise --config config/site.yaml [--cohort-table schema.table --cohort-ids 1,2] [--zip]
cohort-reporter report    out/<site>/characteristics.csv [--format png|html|docx]
cohort-reporter dashboard out/ [--launch --port 3838]
```
`cohort-reporter --help` lists every option. `report` and `dashboard` accept several CSVs, or a
folder searched for `characteristics.csv`. The database password is read from the env var named
by `database.password_env`. `COHORTREPORTER_DEBUG=1` shows full R errors.

## Configuration
- **Site config** (`config/site.example.yaml`): database, schemas, cohort source, minimum cell count, egress folder.
- **Analysis config** (`inst/analysis.yaml`): strata, age groups, windows. Keep it identical across sites so results stack.
- **Site hooks** (`R/site_hooks.R`): map the site's ethnicity and IMD sources to the shared `ethnicity` and `imd_quintile` columns.

## Development
```sh
Rscript -e 'renv::restore()'
EUNOMIA_DATA_FOLDER=~/.eunomia Rscript -e 'devtools::test()'   # without it, the end-to-end test is skipped
COHORTREPORTER_SRC=$PWD inst/bin/cohort-reporter --help        # run the source without installing
```

## Container
```sh
docker build -t cohort-reporter .                               # site image
docker build --target aggregate -t cohort-reporter:aggregate .  # + dashboard packages
docker run --rm -v $PWD/config:/work/config -v $PWD/out:/work/out \
  -e COHORTREPORTER_DB_PASSWORD cohort-reporter characterise
docker run --rm -p 3838:3838 -v $PWD/out:/work/out cohort-reporter:aggregate dashboard out --launch
```

## Roadmap
- `bunny` cohort source: find Bunny's persisted rows by query UUID (needs Bunny's persist feature, PR #331).
- `circe` cohort source: generate from a Circe JSON definition (from `rquest2circe` or Atlas); optional, as it needs the Java/JDBC stack.
- `CohortDiagnostics` and the person-level cross-check against Bunny, on top of the Circe route.
- Record the Bunny and converter versions in `manifest.json`.