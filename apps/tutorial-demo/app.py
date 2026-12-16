"""Smallest app that fits templates/docker/python-asgi.Dockerfile.

Copy this directory to start a new app: it shows everything the standard
container expects and nothing else.
"""
import json
import os

from fastapi import FastAPI

# Optional config, read from $CONFIG_DIR (a Secret mount in Kubernetes).
CONFIG_DIR = os.environ.get("CONFIG_DIR", ".")
try:
    with open(os.path.join(CONFIG_DIR, "config.json")) as f:
        config = json.load(f)
except FileNotFoundError:
    config = {}

app = FastAPI(title="hello-webapp")


@app.get("/")
def hello():
    return {"message": config.get("greeting", "Hello from tutorial-demo!")}


@app.get("/healthz", include_in_schema=False)
def healthz():
    # Liveness/readiness probe target; keep it free of external dependencies.
    return {"status": "ok"}
