# Saleor packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 297, "[Upstream request] Saleor"
(synced from community-scripts/ProxmoxVE discussion 6224). The issue
names no website or source repository and no installation notes; the
product it describes ("#1 e-commerce platform on GitHub") is **Saleor**,
upstream `saleor/saleor` (core, BSD-3-Clause, https://saleor.io) plus
the decoupled dashboard in `saleor/saleor-dashboard`.

Verdict: **BLOCKER — do not add a `Formula/saleor.rb`, a
`pkg/packages.json` entry, or a service port.** Saleor has no genuine
single-service deployment path that this tap can bottle honestly.
Upstream's supported install is Docker Compose (`saleor-platform`),
and even after stripping its two development-only services
(Jaeger tracing, Mailpit mail catcher) the smallest supported stack
is five long-running pieces: the Django/GraphQL API, a Celery
worker+beat process, the separately built dashboard (nginx), an
external PostgreSQL, and an external Redis/Valkey used as both cache
(DB 0) and Celery broker (DB 1). The API and dashboard are different
repositories with independent release trains and different build
systems (Python 3.12/uv vs Node 24/pnpm/Vite), the API process and
its worker must share a writable `media/` tree inside the code root
(`PROJECT_ROOT/media`), the dashboard bundle is rewritten in place
at every container start, and a working install needs one-time
migrations plus database population/seed credentials before it can
serve anything a user would recognise as a shop. External
PostgreSQL (the `cal-com`/`pgbackweb` precedent) and an external
Redis (the `openregex` precedent) are each precedented in isolation;
what has no precedent here is the combination — two source builds,
three keg processes to supervise, two external servers, a shared
writable media tree, and a per-start bundle rewrite — for a product
whose own docs say "We recommend using Docker because it takes care
of all necessary dependencies". Packaging a subset would mean
inventing the supervisor and the runtime lifecycle upstream ships
only as Compose services and container entrypoints. No formula was
written, and no port was reserved.

## What Saleor is

Saleor is a headless e-commerce platform: a modular GraphQL commerce
API written in Python/Django (`saleor/saleor`, "the high performance,
composable, headless commerce API"), a React single-page admin
dashboard that talks to that API over GraphQL
(`saleor/saleor-dashboard`), and an optional example storefront
(`saleor/storefront`, Next.js; the core README still lists three
components — core, dashboard, storefront — that "you should use …
for all three"). Neither half is the product alone: the API has no
admin UI, and the dashboard is inert static files whose API endpoint
is baked in at build time.

Pinned at assessment time (2026-12-15, latest stable tags):

| Component | Repository | Tag | Source tarball sha256 |
| --- | --- | --- | --- |
| Core API | `saleor/saleor` | `3.23.54` (2026-12-11) | `e7009747ba3dd47024a46d6c0b7c571a6181a9a16ec45ce188a32d7e3d0ed728` (27 MB) |
| Dashboard | `saleor/saleor-dashboard` | `3.23.47` (2026-12-07) | `737fc8f70e9eefcce9c730e2173ac2d2d7791547b0dec9b0121bcb4cbfebbf5c` (10 MB) |

Note the version skew is structural, not a freeze-frame artefact:
the two release trains patch independently, and upstream's own
Compose file pins both by floating minor tag
(`ghcr.io/saleor/saleor:3.23`, `ghcr.io/saleor/saleor-dashboard:3.23`)
rather than by a joint release. A formula would have to pin and
track two source archives under one version number.

## Evidence

All upstream citations are against the pinned trees above
(downloaded and inspected locally), plus `saleor/saleor-platform`
`main` (no releases; the Compose file the docs point at) and the
docs page https://docs.saleor.io/setup/docker-compose.

### 1. The supported install is a seven-service Compose stack

The docs page is explicit: prerequisites are Docker and Docker
Compose, "We recommend using Docker because it takes care of all
necessary dependencies", then clone `saleor-platform`,
`docker compose pull`, apply migrations, optionally populate,
create a superuser, and `docker compose up`. The platform
`docker-compose.yml` defines:

| Service | Image | Role | Published port |
| --- | --- | --- | --- |
| `api` | `ghcr.io/saleor/saleor:3.23` | uvicorn serving `saleor.asgi`, 2 workers | 8000 |
| `dashboard` | `ghcr.io/saleor/saleor-dashboard:3.23` | nginx serving the React bundle | 9000→80 |
| `worker` | `ghcr.io/saleor/saleor:3.23` (same image) | `celery … worker … -B` (embedded beat) | — |
| `db` | `postgres:15-alpine` | primary database (+ read-only replica user init script) | 5432 |
| `cache` | `valkey/valkey:8.1-alpine` | cache DB 0 + Celery broker DB 1 | 6379 |
| `jaeger` | `jaegertracing/jaeger` | OpenTelemetry trace collection (dev) | 16686, 4317, 4318 |
| `mailpit` | `axllent/mailpit` | SMTP catcher + web UI (dev) | 1025, 8025 |

Startup is dependency-gated (`api` depends on `db` and `cache`;
`worker` on `cache` and `mailpit`), and `api` and `worker` share a
`saleor-media` volume mounted at `/app/media` in both containers.
The platform README itself warns the stack "is for local
development only and is not meant to be deployed in any production
environment" and asks for 5 GB dedicating to Docker; production
deployments keep the same five core services and replace the dev
fixtures. The core release publishes no installable artifact (its
sole release asset at `3.23.54` is `schema.graphql`), and the
dashboard release has no assets at all — only the GHCR images.

Even upstream's source (non-Docker) development path is not
single-service: `CONTRIBUTING.md` of `saleor/saleor` has the
developer run `docker compose up db dashboard cache mailpit` from
`.devcontainer/` for the backing services, then `uv sync`, then
three separate long-running poe tasks — `poe start` (uvicorn),
`poe worker` (Celery worker), `poe scheduler` (Celery beat with the
database scheduler) — plus one-shot `poe migrate` and
`poe populatedb`. A formula would be re-implementing that
multi-process development layout as a production service.

### 2. The API needs PostgreSQL, a broker/cache backend, and a worker

`saleor/settings.py` at the pinned tag:

- **Database:** `DATABASES` defaults to
  `postgres://saleor:saleor@localhost:5432/saleor` (via
  `dj-database-url`), with a replica alias driven by
  `DATABASE_URL_REPLICA`.
- **Broker/cache:** `CELERY_BROKER_URL` comes from the environment
  (platform: `redis://cache:6379/1`); `CACHE_URL`/`REDIS_URL` feeds
  `django-cache-url` (platform: `redis://cache:6379/0`). To be
  precise: the API can *boot* without either — with no broker URL,
  `CELERY_TASK_ALWAYS_EAGER = not CELERY_BROKER_URL` runs tasks
  synchronously in-process, and an unset `CACHE_URL` falls back to
  Django's default cache backend. But that fallback configuration
  silently drops the background-work semantics the platform is
  built around: no Celery worker, no beat scheduler, and therefore
  no periodic jobs. Upstream's own contributing guide notes the
  product-search-vector update task "is triggered by [the] celery
  beat scheduler … will not work without task queue configuration",
  and the platform ships the worker with embedded beat (`-B`)
  precisely so scheduled tasks (order expiry, search vectors,
  webhooks) run. Eager mode also changes webhook/export latency
  from queued to request-blocking.
- **Secrets and state:** `SECRET_KEY` is read from the environment
  (a random temporary key is generated only when `DEBUG` is on);
  the platform `backend.env` ships `SECRET_KEY=changeme`.
  `MEDIA_ROOT` is `PROJECT_ROOT/media` and `STATIC_ROOT` is
  `PROJECT_ROOT/static` — writable trees inside the code root,
  which is why Compose mounts a shared volume there instead of
  using image-layer storage.
- **One-time lifecycle:** `manage.py migrate`, then
  `manage.py populatedb` (example data; with `--createsuperuser`
  it creates `admin@example.com` / `admin`), then
  `createsuperuser` for a real admin. CORS/cross-component URLs
  (`DASHBOARD_URL=http://localhost:9000/`,
  `ALLOWED_HOSTS=localhost,127.0.0.1,api` in the platform file)
  must all be re-pointed together for any non-loopback deployment.

PostgreSQL alone would be precedented (`cal-com`, `pgbackweb`);
PostgreSQL *plus* Redis-as-cache-and-broker *plus* a worker/beat
process *plus* a populated database is a stack, not a dependency.

### 3. The dashboard is a second build with a per-start rewrite

The dashboard Dockerfile (pinned `3.23.47`) builds on
`node:24-alpine` with pnpm 11.13.1 (`engines.node >=24 <25`,
frozen lockfile), bakes `API_URL` (default
`http://localhost:8000/graphql/`) and `APP_MOUNT_URI` at build
time, builds with `NODE_OPTIONS=--max-old-space-size=8192`, and
runs the result under nginx. At every container start the nginx
entrypoint script `nginx/replace-env-vars.sh` runs `sed -i` on
`/app/dashboard/index.html` to rewrite `API_URL`,
`APP_MOUNT_URI`, and related values in place.

That is the same class of per-start bundle mutation that blocked
Ever Gauzy in this tap: the served tree must be writable (or copied
to a per-install `var/` tree and tracked across upgrades) before
nginx starts, and the API URL baked at build time is only a
default. Combined with §2, a formula-bound dashboard would need
its runtime URL to agree with `DASHBOARD_URL`/`ALLOWED_HOSTS` on
the API side — two independently configured loopback origins
(the tap's service model binds one loopback `180xx` port).

### 4. The Python build does not fit a keg boundary cleanly

The core image builds on `python:3.12` with uv
(`uv sync --locked`, `pyproject.toml` requires
`requires-python = ">=3.12,<3.13"`, uv.lock carries 237 packages),
installs Debian system libraries (`libmagic1`, `libpq5`, `libssl3`,
`libwebp7`, `libtiff6`, `liblcms2-2`, `libopenjp2-7`,
`libgdk-pixbuf-2.0-0`, `libffi8`, `libcurl4`, `media-types`),
runs `collectstatic` at image-build time with a dummy
`SECRET_KEY`, and starts with a hardcoded
`uvicorn … --host=0.0.0.0 --port=8000 --workers=2` CMD (host/port
are overridable by invoking uvicorn directly, so that part alone
would not block). Runtime dependencies include binary wheels
(`psycopg[binary]`, `cryptography`, `pillow`, `lxml`,
`pydantic-core`, …) whose ELF objects `brew linkage` would scan.

The runtime-packaging-review skill is explicit that a green
`brew install` is not enough, that heavyweight Python payloads
belong outside the bottle when linkage would otherwise scan them
(the `kyojin` text-only keg: runtime under `var/<formula>/`), and
that first-run bootstrap is a lifecycle to design and prove —
locks, failure states, upgrade invalidation — not an install-step
afterthought. Saleor would need all of it: a Python-3.12-pinned
venv bootstrap (upstream's own flow is `uv python install 3.12` +
`uv sync` in a checkout, with `brew install libmagic uv` as host
prerequisites), `collectstatic` into a tree the code root owns,
migrations and population against the operator's PostgreSQL, and
the §3 dashboard rewrite — with the dashboard's separate
Node 24/pnpm 11 build (8 GB heap default) stacked on top. The
8 GB heap alone is not claimed to exceed the hosted builders; the
blocker is the cumulative contract: two pinned toolchains, a
237-package ELF-bearing venv, and a multi-process first-run
lifecycle that CI cannot smoke-test without provisioning
PostgreSQL and Redis and seeding a shop.

### 5. Partial subsets do not satisfy the request

- **API only (PostgreSQL, eager tasks, default cache):** a
  headless GraphQL endpoint with no dashboard, no worker/beat,
  and no scheduled jobs. Integrators can drive it over GraphQL,
  but it is not the commerce platform the issue asks for and it
  cannot be managed without building a client.
- **API + worker/beat, no dashboard:** operable by API-literate
  developers; there is still no admin UI, which for Saleor is a
  separate product component, not a theme.
- **Dashboard only:** static files pointing at a baked-in
  `API_URL`; inert without the API and misleading inside a keg
  (its entrypoint rewrite, §3, has nothing to rewrite them
  against).
- **API + worker + dashboard from the keg, PostgreSQL and Redis
  external:** the only subset that resembles the platform — and
  it is precisely the reimplementation of §§1–4: a three-process
  supervisor (uvicorn, Celery worker+beat, nginx) invented for
  the tap, a shared writable `media/` tree, dual-repo version
  pinning under one formula version, and a `test do` block that
  could only assert `--help`-grade behaviour and file existence,
  because the service cannot start in CI without the two
  external servers and a migrated, populated database.

Contrast the tap exemplars: `pgbackweb` is one Go binary against
operator-provided PostgreSQL; `cal-com` is one Next.js standalone
server (one repository, one build) against external PostgreSQL.
The closest multi-process precedent, `openregex`, supervises two
processes from a *single* repository and single Python venv,
with one external service (Redis), no database server, no
migrations or seeding lifecycle, and no writable code-root trees.
Failure to meet that shape is not a packaging detail; it is the
product's deployment shape (README stack: Django + GraphQL +
Celery + PostgreSQL + Redis, dashboard decoupled).

## Port registry

No port was allocated. Live registry verified 2026-12-15 against
`main` and every open PR branch head (`scripts/port_registry.json`
via the GitHub contents API): `main` uses 18001 gufo, 18003
gufo-ds41, 18005 project-maya, 18010 kyojin, 18011 hipfire, 18015
pgbackweb, 18016 whishper, 18017 bluesky-pds, 18018 mcaptcha,
18019 crawlab, 18020 cal-com, 18021 openregex (18022 its internal
backend), 18023 peergos, 18024 gamevault, 18025 yac-reader-library,
18026 fider, 18027 stump, 18029 mermaid-live-editor, 18032 phanpy,
18036 lemmy, 18039 nutify, 18044 kanidm, 18053 hickory-dns, 18054
photoview; open PRs claim 18028 photo-gallery (#184), 18030
dasharr (#191; 18031 internal), 18033 mybibliotheca (#206), 18034
icecast (#197), 18035 rybbit (#199; 18037/18038 internal), 18040
keila (#207), 18041 claper (#209), 18042 taggarr (#208). The next
free sequential tap-facing port in that live chain would be
18043 — but it stays unreserved, because no formula is proposed:
Saleor's supported deployment publishes three loopback-facing
origins (API 8000, dashboard 9000, plus internal 5432/6379), not
one `180xx` service, and two of its three components would still
have to agree on each other's `180xx` URLs (§§2–3).

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 297 is a ProxmoxVE community script /
LXC or VM installer in the ProxmoxVE repository, following
upstream's own supported path (docs "Installation with Docker",
pinned 3.23 line):

1. **Platform Compose (demo/local, upstream's documented path):**
   Debian LXC/VM with Docker Compose; clone
   `saleor/saleor-platform`, `docker compose pull` (prebuilt GHCR
   images `ghcr.io/saleor/saleor:3.23`,
   `ghcr.io/saleor/saleor-dashboard:3.23`), then
   `docker compose run --rm api python3 manage.py migrate`,
   optionally `… populatedb`, create the admin with
   `createsuperuser` (or accept the documented
   `admin@example.com` / `admin` demo login from `populatedb`),
   and `docker compose up`. Dashboard on 9000, API on 8000,
   Mailpit UI on 8025, Jaeger on 16686.
2. **Harden before any LAN exposure:** replace every shipped
   default in `backend.env`/`docker-compose.yml` —
   `SECRET_KEY=changeme`, PostgreSQL `saleor`/`saleor` (and the
   `saleor_read_only` replica user from `replica_user.sql`), and
   the demo admin password — then set `DASHBOARD_URL`,
   `ALLOWED_HOSTS`, and the dashboard service's `API_URL` to the
   real public origins so the §3 bundle rewrite points at the
   deployed API. Prefer dropping the dev-only `jaeger` and
   `mailpit` services (or binding their ports to loopback) via a
   Compose override, publish only 8000/9000 (or a TLS reverse
   proxy in front of them), and persist the `saleor-db`,
   `saleor-cache`, and `saleor-media` volumes.
3. **Headless API only (optional subset):** `docker compose up
   api worker db cache` for GraphQL-only deployments; the
   dashboard service and the dev fixtures can be omitted, but
   the worker must stay — without it there is no beat scheduler
   and no async task processing (§2).
4. **Storefront (separate component):** the example storefront
   (`saleor/storefront`, Next.js) is not in the platform Compose
   file; a storefront VM/LXC would be a further service pointed
   at the API's GraphQL endpoint.

## Recommendation

Keep issue 297 in Heretek-AI/ProxmoxVE as a ProxmoxVE LXC/VM
script request using the upstream `saleor-platform` Compose path
above, and do not add a Saleor formula, standalone package, or
port reservation to this tap. Building one would require faking
the Compose supervision (API + Celery worker/beat + dashboard
nginx) and the first-run lifecycle (Python 3.12 venv bootstrap,
`collectstatic`, migrations, population, shared writable media,
per-start dashboard bundle rewrite) inside a read-only-relocatable
keg, across two independently versioned upstream repositories —
and the resulting "service" could pass a file-existence test
while being unable to serve a shop.

The verdict would only change if upstream shipped a
single-machine, prefix-relocatable artifact combining API,
worker, and dashboard (with the dashboard's API URL baked at
build time instead of rewritten per start), configurable
data/media paths outside the code root, and a build that fits
the hosted bottle builders and `brew linkage` — or if the tap
deliberately accepted a dual-repo, dual-toolchain, two-external-
service formula with a test block that cannot boot the product.
Neither is the `3.23.54` / `3.23.47` design assessed here.
