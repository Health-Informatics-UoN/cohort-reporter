# syntax=docker/dockerfile:1
# Site image: runs `cohort-reporter cube` against the site's OMOP database.
#   docker build -t cohort-reporter .
#   docker run --rm --network <db network> --env-file .env -v $PWD/out:/work/out \
#     cohort-reporter cube --unsuppressed

# Pin to the uv version you develop with (`uv --version`)
ARG UV_VERSION=latest
FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv

# ---- build: install the locked dependencies and the package into a virtual environment -------
FROM python:3.13-slim AS build
COPY --from=uv /uv /usr/local/bin/uv
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never

WORKDIR /app
# Dependencies first, so this layer is cached until uv.lock changes
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project
# Then the package itself, installed (not linked) so the source isn't needed at run time
COPY README.md ./
COPY src ./src
RUN uv sync --frozen --no-dev --no-editable

# ---- run: just Python and the virtual environment, as a non-root user -----------------------
FROM python:3.13-slim
# Apply Debian security fixes released since the base image was built.
# Debian fixes don't change the base image digest, so a cached layer would keep the old packages:
# CI passes a new APT_REFRESH each run to rebuild this layer (locally: --build-arg APT_REFRESH=$(date +%F)).
ARG APT_REFRESH
# pip (and the copy ensurepip keeps) is not needed at run time, and its bundled packages
# (urllib3, msgpack, ...) carry CVEs of their own
RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/* \
    && pip uninstall -y pip \
    && rm -rf /usr/local/lib/python3.13/ensurepip \
    && useradd --create-home --uid 1000 reporter
COPY --from=build --chown=reporter:reporter /app/.venv /app/.venv
ENV PATH="/app/.venv/bin:$PATH" \
    PYTHONUNBUFFERED=1

WORKDIR /work
USER reporter
ENTRYPOINT ["cohort-reporter"]
CMD ["--help"]
