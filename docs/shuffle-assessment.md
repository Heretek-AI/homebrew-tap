# Shuffle packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 314, "[Upstream request] Shuffle"
(synced from community-scripts/ProxmoxVE discussion 6941, upvotes: 1).
The issue names no website or source repository; by its description
("open-source SOAR platform … automate tasks like alert triage, threat
hunting, incident response, and vulnerability management") the product
is **Shuffle**, upstream `Shuffle/Shuffle` (https://shuffler.io,
"Shuffle: A general purpose security automation platform", AGPL-3.0).

Verdict: **BLOCKER — do not add a `Formula/shuffle.rb`, a
`pkg/packages.json` entry, or a service port.** Shuffle is not a single
program with a loopback service path. Upstream ships it only as a
five-container Docker Compose stack (two nginx frontends, a Go backend,
an Orborus execution agent, and OpenSearch), and its headline feature —
workflow execution — only works by deploying ephemeral worker
containers through the host Docker socket (Docker Swarm `run` mode).
The backend itself talks to the Docker API to build app images, Orborus
lives in a separate repository (`Shuffle/orborus`) that ships no
`LICENSE` file at all, OpenSearch is mandatory with a 3 GB heap and
host-level `vm.max_map_count`/`memlock` requirements, and the release
publishes no assets to pin (the Compose images are `:latest`). A
Homebrew `service do` block runs one command on one loopback `180xx`
port; packaging Shuffle honestly would mean re-implementing the
Compose stack (five co-versioned images, a Docker socket, Swarm
worker deployment, OpenSearch bootstrap) inside a keg, or shipping a
web UI/API that can never execute a workflow — the fake-daemon outcome
the Notesnook / Ever Gauzy / Ralph assessments rejected. No formula was
written, and no build is claimed: the blocker is architectural, not
compilation. No port was reserved (see "Port registry" below).

## What Shuffle is

Shuffle is a security orchestration, automation and response (SOAR)
platform: a React workflow editor, a Go REST backend, a library of
third-party "apps" (integrations such as VirusTotal, TheHive, MISP),
and an execution plane that runs each workflow's actions inside
short-lived containers. Users build workflows in the GUI, trigger them
by webhook/schedule/API, and watch app actions execute against their
security tools. The assessment is pinned at release `v2.3.0`
(2026-09-28, zero release assets; source tarball 5,760,147 bytes,
sha256 `20bdbde99886fdc4456ea6f13ddffd71ef36bbcb830f3b173e493ae74e2a6a4a`,
downloaded and inspected locally; tree commit
`473cc335e5fcc663006d8e5ca16af5ee71fefa68`).

## Evidence

### 1. The only supported install is a Docker Compose stack

Upstream's install guide (`.github/install-guide.md` at `v2.3.0`) is
explicit: "Installation of Shuffle is currently available for docker
and kubernetes", prerequisites are Docker, git, a **minimum of 4 GB of
RAM** (8 GB+ recommended for local development), plus host tweaks —
`chown -R 1000:1000 shuffle-database`, `swapoff -a`, and
`sysctl -w vm.max_map_count=262144` so OpenSearch works — then
`docker compose up -d`. The shipped `docker-compose.yml` defines
**five always-on services** on a private bridge network, wired by
container DNS names:

| Service | Image | Published port(s) |
|---|---|---|
| `shuffle-security` | `ghcr.io/shuffle/shuffle-security:latest` (`build: .`) | `${SHUFFLE_SECURITY_PORT:-3002}:80`, `${SHUFFLE_SECURITY_PORT_HTTPS:-3444}:443` |
| `frontend` | `ghcr.io/shuffle/shuffle-frontend:latest` | `${FRONTEND_PORT}:80` (3001), `${FRONTEND_PORT_HTTPS}:443` (3443) |
| `backend` | `ghcr.io/shuffle/shuffle-backend:latest` | `${BACKEND_PORT}:5001` |
| `orborus` | `ghcr.io/shuffle/shuffle-orborus:latest` | — (execution agent) |
| `opensearch` | `opensearchproject/opensearch:3.2.0` | `9200:9200` |

Three of four Shuffle images track floating `:latest` tags — there is
no pinned image digest in the shipped Compose file to reproduce in a
bottle — and the GitHub release publishes zero assets. The one
pinned image, OpenSearch, is a JVM database that no tap formula
vendors.

This tap's contract (`CONTRIBUTING.md`, `scripts/port_registry.json`)
is one prefix-relocatable keg, one loopback service (`127.0.0.1` on a
reserved 18000–18099 port), state under `var/<formula>`. Multi-process
supervision alone does not reject a candidate here (`openregex`
supervises its nginx frontend, FastAPI backend and worker from one
`service do` block), and documented external datastores do not either
(`pgbackweb` and `lemmy` declare an operator-provided PostgreSQL in
their caveats). Shuffle fails on the rest: execution requires the
host Docker socket and Swarm (§2), the Orborus agent is a separate
unlicensed repository (§2), OpenSearch needs host sysctl/ulimit
control no user service can grant (§3), and both frontends are nginx
containers proxying to container-DNS hostnames (§4).

### 2. Workflow execution is Docker-in-Docker by design

This is the decisive blocker. Shuffle's purpose is executing
workflows, and execution is container orchestration:

- The **backend mounts the host Docker socket**
  (`docker-compose.yml:47`, `/var/run/docker.sock:/var/run/docker.sock`)
  and uses the Docker API itself: `backend/go-app/docker.go` builds
  app images (`buildImageMemory`, `shuffle.GetDockerClient()`) from a
  baseline Dockerfile (`FROM frikky/shuffle:app_sdk`,
  `backend/app_gen/python-lib/baseline/Dockerfile`). On first start
  the backend downloads the app library
  (`SHUFFLE_APP_DOWNLOAD_LOCATION=https://github.com/shuffle/python-apps`
  in `.env`) and builds those images in the background — the install
  guide's troubleshooting section tells operators that an empty Apps
  list means "the backend is still downloading and building apps".
- **Orborus**, the execution agent, mounts the Docker socket too
  (`docker-compose.yml:63`), runs with `seccomp:unconfined`
  (`docker-compose.yml:83`), `SHUFFLE_SWARM_CONFIG=run` and
  `SHUFFLE_WORKER_IMAGE=ghcr.io/shuffle/shuffle-worker:latest`
  (`docker-compose.yml:77-79`), and deploys a worker container per
  execution (`functions/onprem/README.md` at `v2.3.0`: "A worker is
  deployed for every execution", "Starting and stopping APPS in
  docker"). The install guide states the consequence plainly:
  "Building and editing workflows works [without Orborus]. To actually
  **execute** workflows, also start Orborus".
- Orborus is **not in this repository**: at `v2.3.0` the tree contains
  only the worker (`functions/onprem/worker/`); Orborus ships from the
  separate `Shuffle/orborus` repository (release `v2.3.0`, zero
  assets). That repository contains **no `LICENSE` file** (verified at
  its default-branch HEAD when assessed), so this tap cannot
  responsibly bottle its binary under any license. Its source also
  hard-codes the Docker socket (`/var/run/docker.sock` binds and
  default socket path in `orborus.go`) and Swarm service deployment.

A brew service is an unprivileged user process. It cannot hold the
Docker socket, deploy Swarm services, or pull and run
`ghcr.io/shuffle/shuffle-worker:latest` per execution. A keg that
stopped at backend + frontend + OpenSearch would render the workflow
editor and then fail every execution — the product's core function —
which is worse than not offering the formula.

### 3. OpenSearch is mandatory, host-tuned, and stateful

There is no embedded-store mode. The `.env` sample at `v2.3.0`
defaults `SHUFFLE_ELASTIC=true` and
`SHUFFLE_OPENSEARCH_URL=https://shuffle-opensearch:9200` with
`admin` credentials; the backend changelog path in `main.go`
("Starting INIT setup for Elasticsearch/Opensearch" →
`InitOpensearchIndexes()`) waits for OpenSearch at boot and indexes
organisations/users/executions there. The Compose service pins
`OPENSEARCH_JAVA_OPTS=-Xms3072m -Xmx3072m`, `bootstrap.memory_lock=true`,
65536 `memlock`/`nofile` ulimits, an initial-admin password taken
from the same `.env`, and a bind-mounted data volume
(`shuffle-database:/usr/share/opensearch/data`, host path
`${DB_LOCATION}` = `./shuffle-database`, owned `1000:1000`).

Homebrew core does carry an `opensearch` formula, so an external
OpenSearch could in principle be documented like `pgbackweb`'s
PostgreSQL — but that does not rescue the formula. The documented
wiring expects the Compose hostname `shuffle-opensearch:9200`, the
`vm.max_map_count=262144` sysctl, `memlock` ulimits and a writable,
correctly-owned data directory; an unprivileged `brew services`
process can grant none of the host settings, and §2 still blocks
execution. OpenSearch is a documented external runtime here, never
the shipped service.

### 4. Both frontends are nginx containers proxying to container DNS

The `frontend` image (`frontend/Dockerfile`) builds the React app
with Node 23 and serves it from `nginx:1.29.3`; its entrypoint runs
`envsubst` over the nginx template to inject `BACKEND_HOSTNAME`
(default `shuffle-backend`), and `/api/v1|v2` requests are proxied to
`http://${BACKEND_HOSTNAME}:5001` with 900-second timeouts
(`frontend/confd/templates/nginx.conf`). The `shuffle-security`
service is a second nginx doing the same proxying on 3002/3444, and
at `v2.3.0` its Compose entry even declares `build: .` while the
pinned tree contains no root `Dockerfile` — only the prebuilt
`:latest` image works. A loopback `127.0.0.1:180xx` service could
express one of these proxies in principle (the `openregex`/`phanpy`
launcher precedent), but proxying to a backend hostname that only
resolves inside the Compose network, in front of a backend that
cannot execute (§2), does not produce a working Shuffle.

### 5. No reproducible artifact to pin

Even the buildable pieces do not pin cleanly:

- GitHub release `v2.3.0` (and the listed nightly releases) publish
  **zero assets**; the Compose images are the distribution and three
  of them float on `:latest`.
- The backend image build fetches a moving target at build time:
  `backend/Dockerfile` runs
  `wget -O /app_sdk/app_base.py https://raw.githubusercontent.com/Shuffle/app_sdk/refs/heads/main/shuffle_sdk/shuffle_sdk.py`
  — branch HEAD, not a tag or checksum. A bottle built from it would
  not be reproducible.
- Large portions of the backend live in another repository
  (`github.com/shuffle/shuffle-shared`, required at `v1.3.22` in
  `backend/go-app/go.mod`), and the app/worker images
  (`frikky/shuffle:app_sdk`, `shuffle-worker`) are likewise separate
  container artifacts. The install guide's "run the pieces natively"
  path is explicitly a developer debugging path (stop the container,
  keep OpenSearch in Docker, `go run main.go walkoff.go docker.go`) —
  and execution still needs Orborus plus Docker (§2).

### 6. Secrets and host contract in `.env`

A working instance depends on operator-generated secrets that must
survive upgrades: `SHUFFLE_ENCRYPTION_MODIFIER` ("If this key is lost
or changed, you will have to reauthenticate all apps", `.env`),
`SHUFFLE_OPENSEARCH_PASSWORD` (also OpenSearch's initial admin
password), optional pre-seeded `SHUFFLE_DEFAULT_USERNAME` /
`SHUFFLE_DEFAULT_PASSWORD` / `SHUFFLE_DEFAULT_APIKEY`, and
`OUTER_HOSTNAME`/`BASE_URL` pointing at the host address Orborus
workers call back to (`BASE_URL=http://shuffle-backend:5001` inside
Compose). State lives in three host trees (`shuffle-database`,
`shuffle-apps`, `shuffle-files`). This is a Compose-managed
deployment contract, not a keg-local `var/<formula>` layout with
`brew services` env files.

## Loopback paths considered

- **Native backend + brew OpenSearch + npm-built frontend behind a
  launcher nginx** (the `openregex`/`phanpy` pattern, with OpenSearch
  as a documented external runtime like `pgbackweb`'s PostgreSQL):
  rejected. The backend builds app images through the Docker API, and
  without Orborus spawning worker containers no workflow executes
  (§2) — the install guide itself scopes the native path to editing
  and debugging. Orborus cannot be added: it is a separate repository
  with no `LICENSE` file, it requires the Docker socket and Swarm,
  and the worker it deploys is another container image.
- **Frontend/security nginx only:** a static UI proxying
  `/api/v1|v2` to a `shuffle-backend` hostname that does not exist
  outside the Compose network; every API call fails. Rejected.
- **Backend only:** an API on a loopback port (§5 caveats aside) with
  no UI and still no execution path. Rejected.
- **Supervising the upstream containers from a shell wrapper:**
  re-implementing `docker compose up` inside a keg, with
  `:latest` images, a root-equivalent Docker socket and host sysctls.
  That is precisely the ProxmoxVE installer vehicle recommended
  below, not a Homebrew formula.

## Port registry

No port was allocated or reserved. Live registry check performed
2026-12-15 against `scripts/port_registry.json` on `main` and on every
open-PR branch head: `main` uses 18001 gufo, 18003 gufo-ds41, 18005
project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb, 18016
whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab, 18020
cal-com, 18021 openregex (18022 its internal backend), 18023 peergos,
18024 gamevault, 18025 yac-reader-library, 18026 fider, 18027 stump,
18029 mermaid-live-editor, 18032 phanpy, 18036 lemmy, 18039 nutify,
18044 kanidm, 18053 hickory-dns, 18054 photoview. Open PR branches add
18028 photo-gallery (#184), 18030 dasharr (#191; 18031 internal),
18033 mybibliotheca (#206), 18034 icecast (#197), 18035 rybbit (#199),
18040 keila (#207), 18041 claper (#209) and 18042 taggarr (#208). The
first free sequential tap-facing port is therefore **18043** — recorded
here for accuracy, but deliberately **not reserved**: there is no
loopback service to bind it to, and upstream's supported deployment
publishes the frontend on 3001/3443 (plus backend 5001, security
3002/3444 and OpenSearch 9200) behind Docker. A future candidate must
recompute the port once the open-PR claims settle.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 314 is a ProxmoxVE community script /
Docker LXC or VM installer in the ProxmoxVE repository, following
upstream's own install guide at the pinned release:

1. **Provision:** a Debian VM/LXC with Docker Engine + Compose v2,
   ≥4 GB RAM (8 GB recommended; OpenSearch alone is configured with a
   3 GB heap), and enough disk for the OpenSearch data and built app
   images. Docker must be a real host capability here — unprivileged
   LXC nesting/privilege for Docker plus the socket mounts is
   upstream's deployment model, not a workaround.
2. **Fetch the pinned tree:** clone `Shuffle/Shuffle` at tag `v2.3.0`
   (commit `473cc335e5fcc663006d8e5ca16af5ee71fefa68`; tarball sha256
   in §"What Shuffle is") rather than tracking `main`, then
   `chown -R 1000:1000 shuffle-database`,
   `sysctl -w vm.max_map_count=262144`, and note upstream's `swapoff`
   guidance for the OpenSearch host.
3. **Generate secrets in `.env`** (never commit them): a strong
   `SHUFFLE_OPENSEARCH_PASSWORD` (it also becomes OpenSearch's
   initial admin password — upstream's sample value must be
   replaced), `SHUFFLE_ENCRYPTION_MODIFIER` via
   `openssl rand -hex 32` (back it up with the database; losing it
   forces re-authentication of every app), and `OUTER_HOSTNAME` set
   to the host's IP/FQDN so Orborus workers can call the backend.
   Either leave the default admin to first-run signup at
   `http://<host>:3001` (upstream creates no default user) or
   pre-seed `SHUFFLE_DEFAULT_USERNAME`/`SHUFFLE_DEFAULT_PASSWORD`.
4. **Restrict the published ports, then start:** as shipped, Compose
   publishes frontend 3001/3443, backend 5001, security 3002/3444 and
   OpenSearch 9200 on all host interfaces. The frontend port is the
   intended UI; backend 5001 and OpenSearch 9200 should not be
   network-exposed — rebind them to loopback (or the proxy host only)
   via a `docker-compose.override.yml` before the first
   `docker compose up -d`, or restrict them with `DOCKER-USER`
   firewall rules (a plain `ufw` rule does not filter Docker-published
   ports). Pin the pulled images by digest/version at install time
   (`docker compose pull`, then record the digests) instead of
   silently tracking `:latest` forever.
5. **Verify end to end:** wait for OpenSearch and the backend
   (`curl http://localhost:5001/api/v1/checkusers` →
   `{"success": true, ...}`), confirm the Apps list finishes
   downloading/building, sign in at `http://<host>:3001`, and run one
   bundled sample workflow to prove Orborus can deploy a worker
   container — UI-up alone does not prove Shuffle works (§2).
6. **Exposure:** the bundled HTTPS certificates are upstream's
   localhost-challenge pair; front the UI with the existing HTTPS
   reverse proxy (Caddy) or a Cloudflare Tunnel with a real
   certificate instead of publishing 3443 directly.
7. **Upgrades/backups:** `docker compose pull && docker compose up -d`
   per upstream's updating guide; back up `./shuffle-database`
   (OpenSearch data), `./shuffle-apps`, `./shuffle-files` and the
   `.env` holding `SHUFFLE_ENCRYPTION_MODIFIER` and
   `SHUFFLE_OPENSEARCH_PASSWORD` together.

## Recommendation

Keep issue 314 in Heretek-AI/ProxmoxVE as a Docker-Compose LXC/VM
installer script following upstream's install guide at `v2.3.0`,
citing this assessment; do not add a Shuffle formula, standalone
package, or port reservation to this tap. Shuffle is a five-container
Compose stack whose workflow execution, app-image builds and worker
deployment all require the host Docker socket and Swarm, whose
execution agent ships from a separate unlicensed repository, and
whose only published artifacts are floating `:latest` container
images — none of which a single loopback `180xx` Homebrew service can
express.

The verdict would only change if upstream shipped a single-machine,
prefix-relocatable distribution: pinned binary release assets, a
loopback-bindable host knob, Orborus (licensed, in-repo) executing
workflows without a Docker socket/Swarm, and a supported
embedded-store or documented-external-OpenSearch wiring a user
service can actually run. That is not the Shuffle design assessed
here (`Shuffle/Shuffle` `v2.3.0`, `Shuffle/orborus` `v2.3.0`).
