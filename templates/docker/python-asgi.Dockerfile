# Standard image for Python ASGI web apps (FastAPI, Starlette, ...).
#
# The build context is the app directory:
#   docker build -f templates/docker/python-asgi.Dockerfile <app-dir>
#
# What the app must provide:
#   - dependencies in uv.lock + pyproject.toml (preferred) or requirements.txt
#   - an ASGI callable, named by APP_MODULE (default "app:app")
#   - a GET /healthz endpoint for the Kubernetes probes
#   - config / secret files read from $CONFIG_DIR, not the working directory
#
# Exclude secrets and deploy files with a .dockerignore in the app directory.

ARG PYTHON_VERSION=3.13

# ---- build: resolve dependencies into /opt/venv ---------------------------
FROM python:${PYTHON_VERSION}-slim AS build

ARG UV_VERSION=0.13.14
RUN pip install --no-cache-dir "uv==${UV_VERSION}"

ENV UV_PROJECT_ENVIRONMENT=/opt/venv \
    UV_PYTHON=/usr/local/bin/python3 \
    UV_PYTHON_DOWNLOADS=never \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy

WORKDIR /app

# Dependency files only, so code edits don't invalidate this layer.
COPY pyproject.toml* uv.lock* requirements.txt* ./
RUN if [ -f uv.lock ]; then \
      uv sync --frozen --no-dev --no-install-project; \
    elif [ -f requirements.txt ]; then \
      uv venv /opt/venv && uv pip install --python /opt/venv -r requirements.txt; \
    else \
      echo "error: app needs uv.lock or requirements.txt" >&2; exit 1; \
    fi

# ---- runtime: venv + source, non-root -------------------------------------
FROM python:${PYTHON_VERSION}-slim

RUN useradd --system --uid 10001 --no-create-home app

WORKDIR /app
COPY --from=build /opt/venv /opt/venv
COPY . .

ENV PATH=/opt/venv/bin:$PATH \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    APP_MODULE=app:app \
    PORT=8080 \
    CONFIG_DIR=/app/config

USER 10001
EXPOSE 8080

CMD ["sh", "-c", "exec uvicorn \"$APP_MODULE\" --host 0.0.0.0 --port \"$PORT\""]
