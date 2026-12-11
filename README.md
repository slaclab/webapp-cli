# webapp-cli

Deploy a simple web app to Kubernetes with one small CLI. Each app
describes itself in a `webapp.env` file; the Kubernetes manifests are
generated from a shared, standard template and the image is built from a
standard Dockerfile. Nothing is hidden: every command the CLI runs
(`kubectl`, `docker`) is printed before it executes.

Container images are built in CI (GitHub Actions) on every push, so
day-to-day you only need `deploy` / `status` / `logs` / `delete`. The
examples below use `apps/program-calendar-api`; any app under `apps/`
works the same way.

## What's here

```
webapp                                 # the CLI (run ./webapp --help)
templates/
├── docker/python-asgi.Dockerfile      # standard image for Python ASGI apps
└── k8s/
    ├── base/                          # generic Deployment + Service, named "webapp"
    └── components/ingress/            # optional Ingress
.github/workflows/
├── build-image.yml                    # CI: builds + pushes every app's image
└── validate-manifests.yml             # CI: renders + schema-checks every app
apps/
├── hello-webapp/                      # minimal example: copy this to start a new app
│   ├── webapp.env
│   ├── app.py
│   └── pyproject.toml, uv.lock
└── program-calendar-api/
    ├── webapp.env                     # ← the only deploy file you edit
    ├── app.py, base_events.py, …      # FastAPI source
    ├── facet/, lcls/, spear/, util/   # same
    └── pyproject.toml, uv.lock        # dependencies
```

Every directory under `apps/` with a `webapp.env` is an app; CI and
`./webapp list` find them automatically.

## How the pieces fit

```
   git push ──► GitHub Actions ──► ghcr.io/slaclab/program-calendar-api:<commit sha>
                                                     │
                                                     ▼
   ./webapp deploy apps/program-calendar-api
     │  webapp.env + templates/k8s ──► .deploy/kustomization.yaml (generated)
     │                             ──► .deploy/rendered.yaml      (what gets applied)
     └─► kubectl apply ──► Pod pulls image
                                                     │
                                                     ▼
                                       kubectl port-forward ──► localhost:8080
```

`.deploy/` is generated on every run and gitignored. Open
`.deploy/rendered.yaml` to see exactly what was sent to the cluster.

## The standard container

`templates/docker/python-asgi.Dockerfile` works for any Python ASGI app
(FastAPI, Starlette, …) that follows these rules:

- dependencies in `uv.lock` + `pyproject.toml` (or `requirements.txt`)
- an ASGI app named by `APP_MODULE` in `webapp.env` (default `app:app`)
- a `GET /healthz` endpoint (used by the readiness/liveness probes)
- config and secret files read from `$CONFIG_DIR` (`/app/config` in the
  container), not the working directory

The container runs as a non-root user with a read-only root filesystem
and listens on `$PORT` (8080). An app that needs something different can
ship its own `Dockerfile`; `./webapp build` uses it instead.

## Prereqs (for deploying)

- `kubectl` configured for your cluster (we use SLAC `ad-accel-online-ml-dev`)
- `python3` (used to compute a relative path when rendering)
- A green CI run for your latest commit to the app, so its image exists
- First time only: the GHCR package set to **public** so the cluster can
  pull it. (github.com/orgs/slaclab/packages → package → Package settings
  → Change visibility → Public.)

For local image builds (optional, only if iterating faster than CI allows):
- `docker` daemon running
- `docker login ghcr.io` as a GitHub user with push rights to `slaclab/`

## Everyday workflow

```bash
# 1. Edit code, commit, push.
git add apps/program-calendar-api/app.py
git commit -m "tweak events handler"
git push
# → GitHub Actions builds ghcr.io/slaclab/program-calendar-api:<sha>

# 2. Deploy that image to the cluster.
./webapp deploy apps/program-calendar-api
./webapp status apps/program-calendar-api
```

`deploy` uses the image tagged with the newest commit that touched the
app (or the Dockerfile template), which is exactly what CI built, so
you always know which code is running. Override it with
`TAG=<tag> ./webapp deploy apps/program-calendar-api`. Pushes to `main` also
update the `:dev` tag.

To preview changes before applying them:

```bash
./webapp diff apps/program-calendar-api
```

## Open it in a browser

```bash
kubectl -n program-calendar-dev port-forward svc/program-calendar-api 8080:80
# then open http://127.0.0.1:8080/docs
```

Or set `INGRESS_HOST` in `webapp.env` and re-deploy to get an Ingress.

## Logs

```bash
./webapp logs apps/program-calendar-api       # last 200 lines
./webapp logs apps/program-calendar-api -f    # follow
```

## Delete

```bash
./webapp delete apps/program-calendar-api               # removes the app (keeps namespace)
./webapp delete apps/program-calendar-api --namespace   # also removes the namespace
```

## Optional: Google Calendar credentials

The deployment runs without any secrets — `/docs` and `/openapi.json` work
out of the box. The `/events/*` endpoints will error until the Google
OAuth files are present, because the app can't reach Google Calendar
without them.

To enable live calendar data later:

1. Place the files listed in `SECRET_FILES` in `apps/program-calendar-api/`
   (all gitignored — never committed):
   - `credentials.json` — OAuth client secret from Google Cloud Console
   - `token.json` — generated by running the app once locally and
     completing the OAuth browser consent
   - `config.json` — runtime config (proxy URL, root path)
2. Re-run `./webapp deploy apps/program-calendar-api`. It packs them into a
   Secret mounted at `/app/config`. The Secret's name includes a hash of
   its contents, so changing a file and re-deploying restarts the Pod
   with the new values; old Secrets are cleaned up.

## Local build (bypass CI)

```bash
./webapp build apps/program-calendar-api             # docker build + push
./webapp build apps/program-calendar-api --no-push   # just build
```

Builds for `linux/amd64` (the cluster's architecture) even on Apple
Silicon; set `PLATFORM=...` to change that. With uncommitted changes the
tag ends in `-dirty`, and `deploy` picks up the same tag, so
`build` → `deploy` tests an uncommitted change.

## Add a different app

1. Copy `apps/hello-webapp/` to `apps/<your-app>/` and replace `app.py`
   and `pyproject.toml` with your app (run `uv lock` to refresh
   `uv.lock`), following the container rules above.
2. Edit `APP_NAME`, `NAMESPACE` and `IMAGE` in its `webapp.env`. See
   `apps/program-calendar-api/webapp.env` for the optional settings.
3. Commit and push. CI finds the new directory and builds its image. The
   image carries an `org.opencontainers.image.source` label, so GHCR
   creates the new package already connected to this repo and CI is
   allowed to push to it.
4. First time only: make the new GHCR package public (see Prereqs);
   new packages start out private.
5. `./webapp deploy apps/<your-app>`

No YAML to write and no CI to edit.

## CI

- **Build and push images** runs `./webapp build` for every app under
  `apps/`. It tags each image the same way `./webapp deploy` looks it up,
  and skips images that already exist, so a push only builds the apps it
  changed. Pushes to `main` also move each app's `:dev` tag. It can also
  be started by hand from the Actions tab.
- **Validate manifests** runs `shellcheck` on the CLI, then renders every
  app (plus a variant using the optional Ingress and Secret) and checks
  the output with `kubeconform`.
