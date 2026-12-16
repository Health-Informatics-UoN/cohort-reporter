import pytest
from pydantic import ValidationError

from cohort_reporter.config import ANALYSIS, Analysis, load_settings

REQUIRED = {
    "COHORTREPORTER_DB_NAME": "omop",
    "COHORTREPORTER_DB_USER": "postgres",
    "COHORTREPORTER_DB_PASSWORD": "secret",
    "COHORTREPORTER_CDM_SCHEMA": "public",
    "COHORTREPORTER_COHORT_TABLE": "public.cohort",
    "COHORTREPORTER_COHORT_ID": "1",
}


@pytest.fixture(autouse=True)
def clean_env(monkeypatch):
    """Start every test with no COHORTREPORTER_ variables, whatever the developer's shell has."""
    import os

    for key in list(os.environ):
        if key.startswith("COHORTREPORTER_"):
            monkeypatch.delenv(key)


@pytest.fixture
def env(monkeypatch):
    for key, value in REQUIRED.items():
        monkeypatch.setenv(key, value)


def test_reads_environment_and_applies_defaults(env):
    s = load_settings(env_file=None)
    assert s.db_host == "localhost"
    assert s.db_port == 5432
    assert s.cohort_id == 1  # "1" from the environment is parsed to int
    assert s.site_id == "site"


def test_password_is_hidden(env):
    s = load_settings(env_file=None)
    assert "secret" not in repr(s)
    assert s.db_password.get_secret_value() == "secret"


def test_missing_required_settings_are_all_reported():
    with pytest.raises(ValidationError) as err:
        load_settings(env_file=None)
    missing = {e["loc"][0] for e in err.value.errors()}
    assert {"db_name", "db_user", "db_password", "cohort_table"} <= missing


def test_bad_values_are_rejected(env, monkeypatch):
    monkeypatch.setenv("COHORTREPORTER_COHORT_ID", "abc")
    with pytest.raises(ValidationError):
        load_settings(env_file=None)
    monkeypatch.setenv("COHORTREPORTER_COHORT_ID", "1")
    monkeypatch.setenv("COHORTREPORTER_COHORT_TABLE", "a.b.c")
    with pytest.raises(ValidationError, match="schema.table"):
        load_settings(env_file=None)


@pytest.mark.parametrize(
    ("table", "expected"),
    [("public.cohort", ("public", "cohort")), ("cohort", ("public", "cohort"))],
)
def test_cohort_table_schema(env, monkeypatch, table, expected):
    monkeypatch.setenv("COHORTREPORTER_COHORT_TABLE", table)
    assert load_settings(env_file=None).cohort_schema_table == expected


def test_cohort_name_defaults_to_id(env, monkeypatch):
    assert load_settings(env_file=None).name == "cohort_1"
    monkeypatch.setenv("COHORTREPORTER_COHORT_NAME", "hepatitis_b")
    assert load_settings(env_file=None).name == "hepatitis_b"


def test_disclosure_policy_defaults_to_bunnys(env):
    s = load_settings(env_file=None)
    assert (s.low_number_suppression_threshold, s.rounding_target) == (10, 10)


def test_disclosure_policy_is_set_per_site(env, monkeypatch):
    monkeypatch.setenv("COHORTREPORTER_LOW_NUMBER_SUPPRESSION_THRESHOLD", "20")
    monkeypatch.setenv("COHORTREPORTER_ROUNDING_TARGET", "5")
    s = load_settings(env_file=None)
    assert (s.low_number_suppression_threshold, s.rounding_target) == (20, 5)


@pytest.mark.parametrize("field", ["LOW_NUMBER_SUPPRESSION_THRESHOLD", "ROUNDING_TARGET"])
def test_negative_disclosure_settings_are_rejected(env, monkeypatch, field):
    monkeypatch.setenv(f"COHORTREPORTER_{field}", "-1")
    with pytest.raises(ValidationError):
        load_settings(env_file=None)


def test_dotenv_file_is_read(tmp_path):
    dotenv = tmp_path / ".env"
    dotenv.write_text("\n".join(f"{k}={v}" for k, v in REQUIRED.items()))
    assert load_settings(env_file=str(dotenv)).db_name == "omop"


def test_misspelt_variable_in_dotenv_is_an_error(tmp_path):
    dotenv = tmp_path / ".env"
    dotenv.write_text(
        "\n".join(f"{k}={v}" for k, v in REQUIRED.items()) + "\nCOHORTREPORTER_DB_HSOT=db\n"
    )
    with pytest.raises(ValidationError):
        load_settings(env_file=str(dotenv))


def test_overrides_beat_environment_and_none_means_not_given(env):
    s = load_settings(env_file=None, cohort_id=7, cohort_name=None)
    assert s.cohort_id == 7
    assert s.name == "cohort_7"


def test_settings_are_read_only(env):
    s = load_settings(env_file=None)
    with pytest.raises(ValidationError):
        s.cohort_id = 2


def test_shipped_age_bands():
    assert list(ANALYSIS.age_groups) == ["0-17", "18-49", "50-64", "65+"]
    assert ANALYSIS.age_groups["0-17"] == (0, 17)


@pytest.mark.parametrize(
    ("bands", "message"),
    [({"a": (5, 1)}, "lower bound above"), ({"a": (0, 17), "b": (17, 30)}, "overlap")],
)
def test_bad_age_bands_are_rejected(bands, message):
    with pytest.raises(ValidationError, match=message):
        Analysis(age_groups=bands)


def test_analysis_is_read_only():
    with pytest.raises(ValidationError):
        ANALYSIS.age_groups = {}


def test_cohort_by_uuid_instead_of_id(env, monkeypatch):
    monkeypatch.delenv("COHORTREPORTER_COHORT_ID")
    monkeypatch.setenv("COHORTREPORTER_COHORT_UUID", "abc-123")
    s = load_settings(env_file=None)
    assert s.cohort_id is None
    assert s.cohort_uuid == "abc-123"
    assert s.name == "cohort_abc-123"


@pytest.mark.parametrize("uuid", [None, "abc-123"])  # neither set, or both set
def test_exactly_one_of_cohort_id_and_uuid(env, monkeypatch, uuid):
    if uuid is None:
        monkeypatch.delenv("COHORTREPORTER_COHORT_ID")
    else:
        monkeypatch.setenv("COHORTREPORTER_COHORT_UUID", uuid)
    with pytest.raises(ValidationError, match="set one of"):
        load_settings(env_file=None)


def test_setting_read_from_another_variable(env, monkeypatch):
    monkeypatch.delenv("COHORTREPORTER_DB_USER")
    monkeypatch.setenv("TRE_USER", "ephemeral")
    monkeypatch.setenv("COHORTREPORTER_DB_USER_FROM", "TRE_USER")
    assert load_settings(env_file=None).db_user == "ephemeral"


def test_from_naming_an_unset_variable_is_an_error(env, monkeypatch):
    monkeypatch.setenv("COHORTREPORTER_DB_USER_FROM", "NOPE")
    with pytest.raises(ValidationError, match="NOPE"):
        load_settings(env_file=None)


def test_from_in_dotenv(tmp_path, monkeypatch):
    monkeypatch.setenv("TRE_USER", "ephemeral")
    dotenv = tmp_path / ".env"
    settings = {**REQUIRED, "COHORTREPORTER_DB_USER_FROM": "TRE_USER"}
    dotenv.write_text("\n".join(f"{k}={v}" for k, v in settings.items()))
    assert load_settings(env_file=str(dotenv)).db_user == "ephemeral"
