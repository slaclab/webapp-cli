# Tutorial: deploying web apps with webapp-cli

A walkthrough for presenting webapp-cli: deploy the calendar API, deploy
the hello app, add a brand-new app, ship a change, use Secrets, and take
everything down. Every step is a command you can run live.

Ports used below, so the port-forwards never collide:

| App | Namespace | Local port |
|---|---|---|
| program-calendar-api | `program-calendar-dev` | 8080 |
| hello-webapp | `hello-webapp-dev` | 8081 |
| tutorial-demo (new) | `tutorial-demo-dev` | 8082 |

---

## 0. Presenter prep (the day before)

1. **Get the code** (until the branch is merged, use the branch):
   ```bash
   git clone https://github.com/slaclab/webapp-cli.git
   cd webapp-cli
   git checkout standard-webapp-manifests   # skip once merged into main
   ```
2. **Make sure everything is pushed and CI is green.** In
   https://github.com/slaclab/webapp-cli/actions, both *Build and push
   images* and *Validate manifests* must be green for your latest
   commit. Otherwise `deploy` asks for images that don't exist yet.
3. **Tools:** `kubectl`, `python3`, Docker Desktop running (section 4),
   `uv` (`brew install uv`).
4. **Cluster login:** log in to the vcluster, then check:
   ```bash
   kubectl config current-context     # ad-accel-online-ml-dev
   kubectl auth can-i create deployments -n default
   ```
5. **Start clean:** nothing deployed, no old port-forwards:
   ```bash
   for app in $(./webapp list); do ./webapp status "$app"; done
   lsof -nP -iTCP -sTCP:LISTEN | grep kubectl    # kill any old port-forwards
   ```
6. **Open two terminals** in the repo: one for commands, one for
   port-forwards (they run in the foreground; Ctrl+C stops them).
7. **Do a full dry run** of this tutorial once, then take it down
   (section 7). Section 4 creates a new GHCR package; delete it
   afterwards so the real run starts fresh.

> If attendees follow along on the same cluster, have each pick unique
> names (e.g. `NAMESPACE=<yourname>-demo`) so they don't overwrite each
> other.

---

## 1. The big picture (≈5 min)

The problem: every app used to carry its own hand-written Kubernetes
YAML, Dockerfile and scripts, all repeating the same names and ports.

The solution:

- **One standard image** for Python web apps:
  `templates/docker/python-asgi.Dockerfile`
- **One generic set of manifests**: `templates/k8s/base/`
- **One small file per app**: `apps/<name>/webapp.env`
- **One CLI** that combines them: `./webapp`

```bash
./webapp --help
./webapp list                       # every app under apps/
cat apps/hello-webapp/webapp.env    # an entire app's deploy config: 3 lines
ls templates/k8s/base               # the shared manifests
```

The rules an app follows to fit the standard image: serve a `GET /healthz`
endpoint, read config/secrets from `$CONFIG_DIR`, and be an ASGI app
(`app:app` by default).

---

## 2. Deploy the calendar API (≈10 min)

**Which image will be deployed?**
```bash
./webapp image apps/program-calendar-api
```
The tag is the newest commit that changed the app's code, which is the
same image CI built for that commit. You always know what's running.

**Try to deploy:**
```bash
./webapp deploy apps/program-calendar-api
```
It **refuses**: the Google credential files listed in `SECRET_FILES`
aren't in this clone (they're gitignored). This is a safety guard:
deploying without them would strip the credentials from a running app.
Nothing was changed on the cluster.

**Deploy without credentials, on purpose:**
```bash
./webapp deploy apps/program-calendar-api --allow-missing-secrets
```
Point out the printed `kubectl` commands and the rollout wait.

**Check on it:**
```bash
./webapp status apps/program-calendar-api
./webapp logs apps/program-calendar-api        # add -f to follow
```

**Open it** (second terminal):
```bash
kubectl -n program-calendar-dev port-forward svc/program-calendar-api 8080:80
```
- http://127.0.0.1:8080/docs: the API docs
- http://127.0.0.1:8080/healthz: `{"status":"ok"}` (what Kubernetes probes)
- `/events/`: errors, as expected without credentials

**Look behind the curtain.** No magic, just Kubernetes YAML:
```bash
cat apps/program-calendar-api/.deploy/kustomization.yaml   # generated from webapp.env
less apps/program-calendar-api/.deploy/rendered.yaml       # exactly what was applied
kubectl -n program-calendar-dev get all
```

---

## 3. Deploy the hello app (≈5 min)

```bash
cat apps/hello-webapp/webapp.env
./webapp deploy apps/hello-webapp
./webapp status apps/hello-webapp
```
No `SECRET_FILES`, so no flag needed.

Second terminal (Ctrl+C the previous port-forward first, or use a new tab):
```bash
kubectl -n hello-webapp-dev port-forward svc/hello-webapp 8081:80
```
```bash
curl http://127.0.0.1:8081/          # {"message":"Hello from webapp-cli!"}
```

The point to make: a different app, the same commands, and no YAML
written for it.

---

## 4. Add a new app (≈15 min, including CI wait)

**4.1 Copy the example app**
```bash
cp -r apps/hello-webapp apps/tutorial-demo
```

**4.2 Make it yours.** Change the greeting and the project name, then
refresh the lock file:
```bash
sed -i '' 's/Hello from webapp-cli!/Hello from tutorial-demo!/' apps/tutorial-demo/app.py
sed -i '' 's/^name = "hello-webapp"/name = "tutorial-demo"/' apps/tutorial-demo/pyproject.toml
(cd apps/tutorial-demo && uv lock)
```
(On Linux, use `sed -i` without the `''`.)

**4.3 Describe the deployment.** This is the only deploy config:
```bash
cat > apps/tutorial-demo/webapp.env <<'EOF'
APP_NAME=tutorial-demo
NAMESPACE=tutorial-demo-dev
IMAGE=ghcr.io/slaclab/tutorial-demo
EOF
```

**4.4 Check it locally before pushing (optional but good to show)**
```bash
./webapp render apps/tutorial-demo                 # generate the manifests
less apps/tutorial-demo/.deploy/rendered.yaml

./webapp build apps/tutorial-demo --no-push        # build the image locally
docker run --rm -p 9090:8080 "$(./webapp image apps/tutorial-demo)"
curl http://127.0.0.1:9090/                        # in another terminal; Ctrl+C the container after
```
The tag ends in `-dirty` because the code isn't committed yet. The
platform warning on Apple Silicon is expected: the image is built for the
cluster's amd64 CPUs.

**4.5 Commit and push**
```bash
git add apps/tutorial-demo
git commit -m "Add tutorial-demo app"
git push
```
In the Actions tab, show that:
- *Build and push images* found **all** apps but only built
  `tutorial-demo`; the others' images already exist, so they're skipped.
- *Validate manifests* checked every app's generated YAML.

**4.6 First time only: make the package public.** GitHub → slaclab →
Packages → `tutorial-demo` → Package settings → Change visibility →
Public. New packages start private and the cluster can't pull them.

**4.7 Deploy it**
```bash
./webapp deploy apps/tutorial-demo
kubectl -n tutorial-demo-dev port-forward svc/tutorial-demo 8082:80   # second terminal
curl http://127.0.0.1:8082/          # {"message":"Hello from tutorial-demo!"}
```

What it took: copy a folder, edit code, write 3 lines of config, push,
deploy. No YAML, no Dockerfile, no CI changes.

---

## 5. Ship a change (≈5 min)

**Code change, which needs a new image:**
```bash
sed -i '' 's/Hello from tutorial-demo!/Hello again, version 2!/' apps/tutorial-demo/app.py
git commit -am "tutorial-demo: v2 greeting" && git push
```
Wait for CI to go green, then:
```bash
./webapp diff apps/tutorial-demo     # shows the image tag changing
./webapp deploy apps/tutorial-demo
curl http://127.0.0.1:8082/          # restart the port-forward if it dropped
```

**Config change, which needs no new image:**
```bash
echo 'REPLICAS=2' >> apps/tutorial-demo/webapp.env
./webapp deploy apps/tutorial-demo
./webapp status apps/tutorial-demo   # two pods
```
`webapp.env` isn't part of the image, so this deploys immediately, with
no CI wait. (Commit it afterwards so the change isn't lost.)

> If `deploy` prints `warning: uncommitted changes`, you edited code
> without committing and pushing it. That image doesn't exist, so commit
> and push first.

---

## 6. Secrets (≈5 min)

The hello app (and so `tutorial-demo`) reads an optional `config.json`
from `$CONFIG_DIR`. Supply it as a Secret:

```bash
echo 'SECRET_FILES="config.json"' >> apps/tutorial-demo/webapp.env
echo '{"greeting": "Hello from a Secret!"}' > apps/tutorial-demo/config.json
git status apps/tutorial-demo          # config.json is ignored: it never gets committed
./webapp deploy apps/tutorial-demo
curl http://127.0.0.1:8082/            # restart the port-forward first
kubectl -n tutorial-demo-dev get secrets   # tutorial-demo-secrets-<hash>
```

**Change the secret.** The name changes, the pods restart with the new
value, and the old Secret is deleted:
```bash
echo '{"greeting": "Rotated secret!"}' > apps/tutorial-demo/config.json
./webapp deploy apps/tutorial-demo     # note the "delete secret/..." line
```

**Show the safety guard:**
```bash
mv apps/tutorial-demo/config.json /tmp/
./webapp deploy apps/tutorial-demo     # refuses; nothing on the cluster changes
curl http://127.0.0.1:8082/            # still serving the Secret's greeting
mv /tmp/config.json apps/tutorial-demo/
```
Someone deploying from a fresh clone can't accidentally wipe credentials.

---

## 7. Take everything down (≈3 min)

1. Ctrl+C every port-forward.
2. Delete the apps and their namespaces:
   ```bash
   ./webapp delete apps/tutorial-demo --namespace
   ./webapp delete apps/hello-webapp --namespace
   ./webapp delete apps/program-calendar-api --namespace
   ```
   Without `--namespace`, the namespace is kept and only the app's
   resources (Deployment, Service, Ingress, Secrets) are removed.
3. Check:
   ```bash
   kubectl get ns | grep -E 'program-calendar|hello-webapp|tutorial-demo'   # nothing
   ```
4. Remove the demo app from the repo. `-f` because `webapp.env` has
   uncommitted edits from sections 5–6, and the final `rm` removes the
   ignored `config.json` that git leaves behind:
   ```bash
   git rm -rf apps/tutorial-demo && rm -rf apps/tutorial-demo
   git commit -m "Remove tutorial-demo" && git push
   ```
5. Delete the image package: GitHub → slaclab → Packages →
   `tutorial-demo` → Package settings → Delete this package.

---

## 8. Troubleshooting

| You see | Cause and fix |
|---|---|
| `missing … in apps/… (listed in SECRET_FILES)` | The secret files aren't in your clone. Get them from a teammate, or add `--allow-missing-secrets` on purpose. |
| Pod in `ImagePullBackOff` | The image doesn't exist (CI not finished or failed) or the package is still private. Check the Actions tab and the package visibility. |
| `warning: uncommitted changes` | Commit and push, wait for CI, then deploy. Or `./webapp build` it yourself. |
| `rollout status` times out | The app isn't answering `/healthz`. Check `./webapp logs <app>` and `kubectl -n <ns> describe pod`. |
| `address already in use` on port-forward | An old port-forward still runs. `lsof -nP -iTCP:8080 -sTCP:LISTEN`, then stop it, or use another local port. |
| `No valid id-token` | Your cluster login expired. Log in to the vcluster again. |
| CI push `denied` on a new app | The package isn't connected to the repo. Package settings → Manage Actions access → add `webapp-cli` with Write, then re-run the job. |

---

## 9. Cheat sheet

```bash
./webapp list                                   # all apps
./webapp image   apps/<app>                     # image:tag that deploy uses
./webapp render  apps/<app>                     # generate .deploy/ (no cluster needed)
./webapp diff    apps/<app>                     # what deploy would change
./webapp deploy  apps/<app> [--allow-missing-secrets]
./webapp status  apps/<app>
./webapp logs    apps/<app> [-f]
./webapp delete  apps/<app> [--namespace]
./webapp build   apps/<app> [--no-push]         # local build (CI normally does this)
TAG=<tag> ./webapp deploy apps/<app>            # deploy a specific image
```

`webapp.env` settings: `APP_NAME`, `NAMESPACE`, `IMAGE` (required);
`APP_MODULE`, `PORT`, `HEALTH_PATH`, `REPLICAS`, `SECRET_FILES`,
`INGRESS_HOST` (optional; see `apps/program-calendar-api/webapp.env`).

## Going further (mention if time allows)

- **A real URL:** set `INGRESS_HOST=<hostname>` in `webapp.env` and
  re-deploy to get an Ingress instead of port-forwarding.
- **Non-Python apps:** put your own `Dockerfile` in the app folder. Same
  rules: listen on `$PORT` (8080), serve `/healthz`, run as non-root.
