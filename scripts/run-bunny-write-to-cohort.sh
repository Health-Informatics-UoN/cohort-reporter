#!/usr/bin/env bash
# Create a test cohort with Bunny, for running `cohort-reporter cube` locally.
#
# Runs Bunny (feat_cohorts branch, PERSIST_RESULTS_ENABLED=true) against the OMOP database in
# the DB container. Bunny writes the matched people to <CDM_SCHEMA>.cohort, named by the
# query's UUID in cohort_definition; this prints the COHORTREPORTER_COHORT_* lines for .env.
#
# Usage (from the repo root):
#   scripts/run-bunny-write-to-cohort.sh 198683          everyone with this condition concept id
#   scripts/run-bunny-write-to-cohort.sh query.json      any Bunny availability query
#   scripts/run-bunny-write-to-cohort.sh                 default: viral hepatitis B (198683)
#
# Env overrides:
#   DB_CONTAINER  (db)                        database name, user and password are read from it
#   CDM_SCHEMA    (public)
#   BUNNY_IMAGE   (hutch-bunny:feat_cohorts)  built once if missing
#   BUNNY_SRC     (GitHub feat_cohorts)       local hutch-bunny checkout to build from instead
set -euo pipefail

DB_CONTAINER="${DB_CONTAINER:-db}"
CDM_SCHEMA="${CDM_SCHEMA:-public}"
BUNNY_IMAGE="${BUNNY_IMAGE:-hutch-bunny:feat_cohorts}"
BUNNY_GIT="https://github.com/Health-Informatics-UoN/hutch-bunny.git#feat_cohorts"
WORK="out/bunny"

for c in docker jq uuidgen; do
  command -v "$c" >/dev/null || { echo "Missing: $c" >&2; exit 1; }
done

# ---- database: connection details from the container's own settings ------------------------
docker inspect "$DB_CONTAINER" >/dev/null 2>&1 || { echo "No container '$DB_CONTAINER'" >&2; exit 1; }
env_of() {
  docker inspect "$DB_CONTAINER" --format '{{range .Config.Env}}{{println .}}{{end}}' | sed -n "s/^$1=//p"
}
NET="$(docker inspect "$DB_CONTAINER" \
  --format '{{range $k, $_ := .NetworkSettings.Networks}}{{println $k}}{{end}}' | head -n1)"
DB_NAME="$(env_of POSTGRES_DB)";   DB_NAME="${DB_NAME:-postgres}"
DB_USER="$(env_of POSTGRES_USER)"; DB_USER="${DB_USER:-postgres}"
DB_PASSWORD="$(env_of POSTGRES_PASSWORD)"
psql_q() { docker exec -i "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -At -v ON_ERROR_STOP=1 -c "$1"; }

# ---- Bunny image: built once from the feat_cohorts branch -----------------------------------
if ! docker image inspect "$BUNNY_IMAGE" >/dev/null 2>&1; then
  echo "== Building $BUNNY_IMAGE from ${BUNNY_SRC:-$BUNNY_GIT}"
  # Bunny takes its version from git, so .git must stay in the build context
  docker build --build-arg BUILDKIT_CONTEXT_KEEP_GIT_DIR=1 -t "$BUNNY_IMAGE" "${BUNNY_SRC:-$BUNNY_GIT}"
fi

# ---- query, with a fresh UUID so every run is its own cohort --------------------------------
mkdir -p "$WORK"
UUID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
ARG="${1:-198683}"
if [[ -f "$ARG" ]]; then
  QUERY="$(cat "$ARG")"
elif [[ "$ARG" =~ ^[0-9]+$ ]]; then
  NAME="$(psql_q "SELECT concept_name FROM $CDM_SCHEMA.concept WHERE concept_id = $ARG")"
  echo "== Query: everyone with condition $ARG (${NAME:-not in the vocabulary})"
  QUERY="$(jq -n --arg v "$ARG" '{
    task_id: "cohort-reporter-test", project: "project_id", owner: "user1",
    cohort: {
      groups: [ { rules: [
        { varname: "OMOP", varcat: "Condition", type: "TEXT", oper: "=", value: $v }
      ], rules_oper: "AND" } ],
      groups_oper: "AND" },
    collection: "collection_id", protocol_version: "v2", char_salt: "salt", uuid: "" }')"
else
  echo "Expected a condition concept id or a query file, got: $ARG" >&2; exit 1
fi
jq --arg u "$UUID" '.uuid = $u' <<<"$QUERY" > "$WORK/query.json"

# ---- run Bunny -------------------------------------------------------------------------------
echo "== Bunny ($BUNNY_IMAGE) on $DB_USER@$DB_CONTAINER/$DB_NAME, schema $CDM_SCHEMA"
docker run --rm --network "$NET" -v "$PWD/$WORK:/work" \
  -e DATASOURCE_DB_HOST="$DB_CONTAINER" \
  -e DATASOURCE_DB_PORT=5432 \
  -e DATASOURCE_DB_USERNAME="$DB_USER" \
  -e DATASOURCE_DB_PASSWORD="$DB_PASSWORD" \
  -e DATASOURCE_DB_DATABASE="$DB_NAME" \
  -e DATASOURCE_DB_SCHEMA="$CDM_SCHEMA" \
  -e DATASOURCE_DB_DRIVERNAME=postgresql \
  -e PERSIST_RESULTS_ENABLED=true \
  -e CACHE_ENABLED=false \
  -e OTEL_ENABLED=false \
  -e PYTHONUNBUFFERED=1 \
  -e TASK_API_BASE_URL=https://localhost \
  -e TASK_API_USERNAME=unused \
  -e TASK_API_PASSWORD=unused \
  -e COLLECTION_ID=cohort-reporter \
  --entrypoint bunny "$BUNNY_IMAGE" \
  --body /work/query.json \
  --output /work/bunny_result.json

# ---- report the cohort ------------------------------------------------------------------------
ID="$(psql_q "SELECT cohort_definition_id FROM $CDM_SCHEMA.cohort_definition
              WHERE cohort_definition_name = '$UUID'")"
[[ -n "$ID" ]] || { echo "Bunny wrote no cohort for query $UUID" >&2; exit 1; }
N="$(psql_q "SELECT count(DISTINCT subject_id) FROM $CDM_SCHEMA.cohort WHERE cohort_definition_id = $ID")"

# cube moves each person's index date to the end of their latest observation period (Bunny
# writes today's date), so anyone without an observation period can't be counted there
NO_OP="$(psql_q "SELECT count(DISTINCT c.subject_id) FROM $CDM_SCHEMA.cohort c
                 WHERE c.cohort_definition_id = $ID
                   AND NOT EXISTS (SELECT 1 FROM $CDM_SCHEMA.observation_period o
                                   WHERE o.person_id = c.subject_id)")"

echo "== Cohort $ID: $N people (query $UUID)"
[[ "$NO_OP" == "0" ]] || echo "WARNING: $NO_OP of them have no observation period; cube will leave them out"
echo "Bunny's published result: $(jq -c . "$WORK/bunny_result.json")"
echo
echo "In .env:"
echo "COHORTREPORTER_COHORT_TABLE=$CDM_SCHEMA.cohort"
echo "COHORTREPORTER_COHORT_UUID=$UUID"
if [[ -n "${NAME:-}" ]]; then
  COHORT_NAME="$(tr '[:upper:]' '[:lower:]' <<<"$NAME" | tr -cs 'a-z0-9' '_' | sed 's/^_//; s/_$//')"
  echo "# rename if you like"
  echo "COHORTREPORTER_COHORT_NAME=$COHORT_NAME"
fi
