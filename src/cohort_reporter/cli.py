"""Command-line entry point: cohort-reporter cube --unsuppressed [options].

Errors are printed as one line and give exit status 1. Set COHORTREPORTER_DEBUG=1 to get the
full traceback instead.
"""

from __future__ import annotations

import argparse
import os
import sys

from pydantic import ValidationError

from cohort_reporter.config import create_db_engine, load_settings
from cohort_reporter.cube import build_cube

DESCRIPTION = """\
Counts the cohort's people per sex x age band x ethnicity cell, in the CDM database, and
writes cube.csv (people and age sums per cell). UNSUPPRESSED: proof of concept only.

Settings come from the .env file (see .env.example). A real COHORTREPORTER_* environment
variable overrides the file for one run, e.g. COHORTREPORTER_COHORT_ID=3 cohort-reporter cube ..."""


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="cohort-reporter")
    commands = parser.add_subparsers(dest="command", required=True, metavar="COMMAND")

    cube = commands.add_parser(
        "cube",
        help="build cube.csv",
        description=DESCRIPTION,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    cube.add_argument(
        "--unsuppressed",
        action="store_true",
        help="required: confirms you want counts with no small-cell suppression",
    )
    cube.add_argument("--env-file", default=".env", help="settings file (default: .env)")
    return parser


def run_cube(args: argparse.Namespace) -> None:
    # --env-file "" means environment variables only
    settings = load_settings(env_file=args.env_file or None)
    out_dir = settings.output_dir

    engine = create_db_engine(settings)
    try:
        cells = build_cube(engine, settings, out_dir)
    finally:
        engine.dispose()

    print(
        f"== Cube: {cells.height} cells, {cells['n'].sum()} people -> {out_dir / 'cube.csv'} "
        "(UNSUPPRESSED)"
    )


def format_validation_error(err: ValidationError) -> str:
    """One line per problem, named by environment variable."""
    lines = []
    for e in err.errors(include_url=False):
        field = str(e["loc"][0]) if e["loc"] else ""
        lines.append(f"  COHORTREPORTER_{field.upper()}: {e['msg']}")
    return "invalid settings:\n" + "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.command == "cube" and not args.unsuppressed:
        parser.error("cube writes UNSUPPRESSED counts; rerun with --unsuppressed to confirm")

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
