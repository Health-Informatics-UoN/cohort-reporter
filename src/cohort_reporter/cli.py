"""Command-line entry point: cohort-reporter cube [--unsuppressed] [options].

Small counts are suppressed and the rest rounded by default. --unsuppressed is a deliberate
opt-out for local development and trusted settings; a TRE workflow never passes it.

Errors are printed as one line and give exit status 1. Set COHORTREPORTER_DEBUG=1 to get the
full traceback instead.
"""

from __future__ import annotations

import argparse
import os
import sys

from pydantic import ValidationError

from cohort_reporter.cohort_source import prepare_cohort_table
from cohort_reporter.config import create_db_engine, load_settings
from cohort_reporter.cube_concepts import build_cube_concepts
from cohort_reporter.cube_demographics import build_cube_demographics

DESCRIPTION = """\
Counts the cohort's people per sex x age band x ethnicity cell, in the CDM database, and
writes cube_demographics.csv (people and age sums per cell) and cube_concepts.csv (people
with each common condition, procedure and drug, per cell).

As in Bunny, a count below
COHORTREPORTER_LOW_NUMBER_SUPPRESSION_THRESHOLD (default 10) is not written, and every other
count and sum is rounded to the nearest multiple of COHORTREPORTER_ROUNDING_TARGET (default 10).
--unsuppressed writes exact counts instead, for local development and trusted settings only.

Settings come from the .env file (see .env.example). A real COHORTREPORTER_* environment
variable overrides the file for one run, e.g. COHORTREPORTER_COHORT_NAME=test cohort-reporter cube"""


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="cohort-reporter")
    commands = parser.add_subparsers(dest="command", required=True, metavar="COMMAND")

    cube = commands.add_parser(
        "cube",
        help="build cube_demographics.csv and cube_concepts.csv",
        description=DESCRIPTION,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    cube.add_argument(
        "--unsuppressed",
        action="store_true",
        help="write exact counts and sums, with no suppression or rounding "
        "(local development and trusted settings only)",
    )
    cube.add_argument("--env-file", default=".env", help="settings file (default: .env)")
    return parser


def run_cube(args: argparse.Namespace) -> None:
    # --env-file "" means environment variables only
    settings = load_settings(env_file=args.env_file or None)
    if args.unsuppressed:
        threshold, rounding_target, policy = 0, 0, "UNSUPPRESSED"
    else:
        threshold = settings.low_number_suppression_threshold
        rounding_target = settings.rounding_target
        policy = f"counts below {threshold} suppressed, rounded to {rounding_target}"
    out_dir = settings.output_dir

    engine = create_db_engine(settings)
    try:
        working_cohort_table = prepare_cohort_table(engine, settings)
        cells = build_cube_demographics(
            engine, settings, working_cohort_table, out_dir,
            threshold=threshold, rounding_target=rounding_target,
        )
        concepts = build_cube_concepts(
            engine, settings, working_cohort_table, out_dir,
            threshold=threshold, rounding_target=rounding_target,
        )
    finally:
        engine.dispose()

    pairs = concepts.select("domain", "window", "concept_id").n_unique()
    print(
        f"== Cube: {cells.height} cells, {cells['n'].sum()} people; {pairs} concept/window pairs "
        f"-> {out_dir} ({policy})"
    )


def format_validation_error(err: ValidationError) -> str:
    """One line per problem, named by environment variable."""
    lines = []
    for e in err.errors(include_url=False):
        if e["loc"]:
            lines.append(f"  COHORTREPORTER_{str(e['loc'][0]).upper()}: {e['msg']}")
        else:  # a check across several settings, e.g. COHORT_ID vs COHORT_UUID
            lines.append(f"  {e['msg']}")
    return "invalid settings:\n" + "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        run_cube(args)
    except Exception as err:
        if os.environ.get("COHORTREPORTER_DEBUG"):
            raise
        message = format_validation_error(err) if isinstance(err, ValidationError) else str(err)
        print(f"Error: {message}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
    