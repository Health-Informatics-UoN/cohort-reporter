"""Configuration: the site and cohort settings (from the environment), and the fixed analysis.

Settings: every variable starts with COHORTREPORTER_. Real environment variables take priority
over .env, and arguments passed to load_settings() over both. A DB_* setting can instead point
at another environment variable (COHORTREPORTER_DB_USER_FROM=postgresUsername); a pointer beats
every other source. The disclosure policy (low-number suppression threshold and rounding
target) is a setting: as in Bunny, it belongs to each site's data governance, not to the
analysis.

ANALYSIS: fixed in code and identical at every site, so cubes from different sites can be added
together. It is a plain BaseModel, so nothing in the environment can change it; changing it is
a new version of the package.
"""

from __future__ import annotations

import os
from itertools import pairwise
from pathlib import Path

from pydantic import BaseModel, ConfigDict, Field, SecretStr, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict
from sqlalchemy import URL, Engine, create_engine


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_prefix="COHORTREPORTER_",
        env_file=".env",
        env_file_encoding="utf-8",
        extra="forbid",  # a misspelt COHORTREPORTER_ variable is an error, not silently ignored
        frozen=True,
    )

    # Site
    site_id: str = "site"
    db_host: str = "localhost"
    db_port: int = 5432
    db_name: str
    db_user: str
    db_password: SecretStr  # shown as ********** in logs and errors
    cdm_schema: str         # OMOP tables, read only; nothing is written to the database

    # Read a DB setting from another variable instead, for platforms (e.g. a TRE) that inject
    # credentials under their own names: COHORTREPORTER_DB_PASSWORD_FROM=postgresPassword
    db_host_from: str | None = None
    db_port_from: str | None = None
    db_name_from: str | None = None
    db_user_from: str | None = None
    db_password_from: str | None = None

    # Disclosure control, applied unless `cube --unsuppressed`. Named after Bunny's
    # LOW_NUMBER_SUPPRESSION_THRESHOLD and ROUNDING_TARGET, with the same defaults.
    # A count at or below the threshold is not released; released counts and sums are rounded
    # to the nearest multiple of the target (0: not rounded).
    low_number_suppression_threshold: int = Field(default=10, ge=0)
    rounding_target: int = Field(default=10, ge=0)

    # Cohort: one per run, by id or by the Bunny query UUID that names its cohort_definition
    cohort_table: str               # "schema.table", or "table" in the CDM schema
    cohort_id: int | None = None
    cohort_uuid: str | None = None
    cohort_name: str | None = None  # default: cohort_<id or uuid>

    # Output
    out_dir: Path | None = None     # default: out/<site_id>

    @model_validator(mode="before")
    @classmethod
    def _read_from_other_variables(cls, data: dict) -> dict:
        """Resolve the *_FROM pointers before validation, so the value they point at is checked
        and converted like any other (e.g. "5432" -> 5432). data is the raw values gathered from
        every source, keyed by field name."""
        for field in ("db_host", "db_port", "db_name", "db_user", "db_password"):
            source = data.get(f"{field}_from")
            if source:
                if source not in os.environ:
                    raise ValueError(
                        f"COHORTREPORTER_{field.upper()}_FROM names {source}, which is not set"
                    )
                data[field] = os.environ[source]
        return data

    @model_validator(mode="after")
    def _one_cohort(self) -> Settings:
        if (self.cohort_id is None) == (self.cohort_uuid is None):
            raise ValueError("set one of COHORTREPORTER_COHORT_ID or COHORTREPORTER_COHORT_UUID")
        return self

    @field_validator("cohort_table")
    @classmethod
    def _table_format(cls, v: str) -> str:
        if not 1 <= len(v.split(".")) <= 2:
            raise ValueError("must be 'table' or 'schema.table'")
        return v

    @property
    def name(self) -> str:
        return self.cohort_name or f"cohort_{self.cohort_id or self.cohort_uuid}"

    @property
    def output_dir(self) -> Path:
        return (self.out_dir or Path("out") / self.site_id).resolve()

    @property
    def cohort_schema_table(self) -> tuple[str, str]:
        """The cohort table as (schema, table)."""
        parts = self.cohort_table.split(".")
        return (parts[0], parts[1]) if len(parts) == 2 else (self.cdm_schema, parts[0])


def load_settings(env_file: str | None = ".env", **overrides: object) -> Settings:
    """Load and validate the settings. Overrides that are None (not given) are dropped.
    Raises pydantic.ValidationError listing every problem."""
    given = {k: v for k, v in overrides.items() if v is not None}
    return Settings(_env_file=env_file, **given)


def create_db_engine(settings: Settings) -> Engine:
    """A SQLAlchemy engine for the site's PostgreSQL database. URL.create escapes special
    characters in the password."""
    url = URL.create(
        "postgresql+psycopg",
        username=settings.db_user,
        password=settings.db_password.get_secret_value(),
        host=settings.db_host,
        port=settings.db_port,
        database=settings.db_name,
    )
    return create_engine(url)


class Analysis(BaseModel):
    model_config = ConfigDict(frozen=True, extra="forbid", validate_default=True)

    # label -> (lower, upper), inclusive
    age_groups: dict[str, tuple[int, int]] = {
        "0-17": (0, 17),
        "18-49": (18, 49),
        "50-64": (50, 64),
        "65+": (65, 150),
    }

    # cube_concepts.csv: keep concepts held by at least this share of the cohort
    concept_min_frequency: float = Field(default=0.01, gt=0, le=1)
    # cube_concepts.csv: the "Last year" window, in days before the index date
    recent_window_days: int = Field(default=365, gt=0)

    @field_validator("age_groups")
    @classmethod
    def _bands_ordered_and_disjoint(
        cls, v: dict[str, tuple[int, int]]
    ) -> dict[str, tuple[int, int]]:
        bands = sorted(v.items(), key=lambda kv: kv[1][0])
        for label, (lo, hi) in bands:
            if lo > hi:
                raise ValueError(f"age band {label!r}: lower bound above upper bound")
        for (a, (_, a_hi)), (b, (b_lo, _)) in pairwise(bands):
            if b_lo <= a_hi:
                raise ValueError(f"age bands {a!r} and {b!r} overlap")
        return v


ANALYSIS = Analysis()
