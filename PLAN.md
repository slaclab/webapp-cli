# Plan: standard web app container + automated manifest generation

Feedback from the Kustomize tutorial review: replace the hard-coded,
per-app manifests with a standard web app container and generated
manifests. This plan uses `program-calendar-api/` as the reference app.

## Problems with the current layout

- **Duplicated values.** `program-calendar-api`, `program-calendar-dev`,
  port `8000`, the image name and `/docs` are repeated across
  `config.sh`, three YAML files, the Dockerfile and CI. Porting means
  editing all of them.
- **App-specific Dockerfile.** Secret-file symlinks are baked in, it runs
  as root, and it ignores `uv.lock`.
- **Single-app CI.** The path and `IMAGE_NAME` are hard-coded.
- **Mutable deploys.** `:dev` + `imagePullPolicy: Always` means you can't
  tell which build is running.

## Target design

You write one small file per app; a shared base and one CLI produce the
rest.

```
webapp-cli/
├── webapp                         # one CLI: build | render | deploy | diff | status | logs | delete
├── templates/
│   ├── docker/python-asgi.Dockerfile   # the standard image
│   └── k8s/
│       ├── base/                       # generic Kustomize base
│       │   ├── kustomization.yaml
│       │   ├── deployment.yaml         # name "webapp", port 8080, /healthz probes
│       │   └── service.yaml
│       └── components/ingress/         # optional component
├── .github/workflows/
│   ├── build-image.yml            # one job per discovered app dir
│   └── validate-manifests.yml     # render every app + kubeconform
└── apps/
    └── program-calendar-api/
        ├── webapp.env             # ← the only deploy file a developer edits
        └── (source: app.py, facet/, lcls/, …)
```

Example `webapp.env` (replaces `config.sh` and the three YAML files):

```bash
APP_NAME=program-calendar-api
NAMESPACE=program-calendar-dev
IMAGE=ghcr.io/slaclab/program-calendar-api
APP_MODULE=app:app          # ASGI entrypoint
PORT=8080
HEALTH_PATH=/healthz
REPLICAS=1
SECRET_FILES="credentials.json token.json config.json"   # optional
INGRESS_HOST=                                             # optional; empty = no Ingress
```

## Status

- [x] Steps 1–2 (standard image, app changes)
- [x] Steps 3–5 (Kustomize base, `webapp render`, the CLI); old scripts,
      `config.sh` and `manifests/` removed; README rewritten
- [x] Step 6 (CI discovers apps, `validate-manifests.yml`). CI runs
      `./webapp build` itself, so CI and `deploy` compute the same tag
      (tagging with the pushed head commit could miss the commit `deploy`
      looks for)
- [x] Step 7 (move to `apps/`, `apps/hello-webapp` as the second app and
      starting point for new ones)

## Steps

### 1. Standard container image (`templates/docker/python-asgi.Dockerfile`)
- Two build stages using `uv sync --frozen` from `uv.lock`; fall back to
  `requirements.txt` when there is no lock file.
- Non-root user, only runtime files in the final image,
  `PYTHONUNBUFFERED=1`.
- The contract every web app follows: listen on `$PORT`, serve
  `$APP_MODULE` via `uvicorn`, read config/secrets from `$CONFIG_DIR`
  (default `/app/config`), answer on `/healthz`.
- An app may still ship its own `Dockerfile`; the CLI and CI use it if
  present, otherwise the template via `docker build -f`.

### 2. Small app changes to fit the standard image
- Add `GET /healthz` to `app.py` (lighter than `/docs`, and unaffected by
  `rootPath`).
- In `base_events.py`, read `config.json`, `token.json` and
  `credentials.json` from `os.environ.get("CONFIG_DIR", ".")`. Removes the
  symlink hack; local runs behave as before.
- Fix: `base_events.py` writes `token.json` back after an OAuth refresh,
  which fails on a read-only Secret mount. Write the refreshed token to
  a writable path when one is configured, otherwise keep it in memory.

### 3. Generic Kustomize base (`templates/k8s/base/`)
- Plain YAML, same patterns as the tutorial; `app.kubernetes.io/*`
  labels, readiness + liveness probes, resource requests/limits,
  `securityContext` (non-root, read-only root filesystem).
- Ingress is a Kustomize *component*, included only when
  `INGRESS_HOST` is set.

### 4. Manifest generation (`webapp render <app>`)
- Reads `webapp.env` and writes `apps/<app>/.deploy/kustomization.yaml`:
  - `resources: [../../../templates/k8s/base]`
  - `namespace:`, `images:` (name + tag), `replicas:`, labels
  - `secretGenerator` from `SECRET_FILES` when the files exist
    (replaces the conditional block in `2-deploy.sh`)
  - JSON6902 patches for name, port, health path and `APP_MODULE`
- Runs `kubectl kustomize` → `.deploy/rendered.yaml` so you can see
  exactly what gets applied. No new tools: kubectl ships Kustomize v5.

### 5. One CLI instead of five scripts (`./webapp <cmd> <app>`)
- `build`, `render`, `deploy`, `diff`, `status`, `logs [-f]`,
  `delete [--namespace]`, mapping 1:1 onto today's `1-`…`5-` scripts.
- Prints every command before running it (same principle as today).
- `deploy` defaults to the immutable tag `TAG=$(git rev-parse HEAD)`;
  `:dev` + `Always` goes away.

### 6. CI that works for any app
- `build-image.yml` discovers every `apps/*/webapp.env` and builds each
  (own Dockerfile or the template), pushing `:<sha>` and `:dev`.
- `validate-manifests.yml` renders every app and checks it with
  `kubeconform`, so a broken config fails in the PR, not on the cluster.

### 7. Migration and docs
- Move `program-calendar-api/` → `apps/program-calendar-api/`.
- Delete `config.sh`, the numbered scripts, `manifests/`, and the custom
  Dockerfile.
- Rewrite the README's "Switch to a different app" section: copy source
  into `apps/<new>/`, write a `webapp.env`, push.

## Verification
1. Diff `webapp render program-calendar-api` against the current
   `manifests/*.yaml`; only the planned differences (labels, probes,
   security context, port) should appear.
2. Build with the template, run the container locally, check
   `curl localhost:8080/healthz` and `/docs`.
3. `webapp deploy` / `status` / `logs` on `ad-accel-online-ml-dev`, test
   via port-forward, then `webapp delete`.
4. Add the tutorial's hello-web as a second app to prove a new app needs
   only a `webapp.env`.

## Decisions
- **Kustomize over Helm.** Matches the tutorial ("the YAML you see is
  the YAML that gets applied") and needs no new tools.
- **Generated output is not committed.** All of `.deploy/` is gitignored:
  `kustomization.yaml` depends on local state (the image tag and which
  secret files are present) and `rendered.yaml` contains Secret data.
  An ArgoCD move would need CI to write the tag into git instead.
- **CI builds every branch** with an immutable `:<sha>` tag; only `main`
  moves `:dev`. `deploy` defaults to the newest commit touching the app
  or the Dockerfile template, so a pushed branch is deployable as-is.
- **Shared Dockerfile template**, not a pre-built shared base image
  (avoids maintaining a second image).
