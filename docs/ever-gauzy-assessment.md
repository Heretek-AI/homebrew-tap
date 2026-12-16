# Ever Gauzy packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 264, "[Upstream request] Every-Gauzy"
(synced from community-scripts/ProxmoxVE discussion 4895). The issue
names no website or source repository; the product it describes is
**Ever Gauzy**, upstream `ever-co/ever-gauzy` (redirects to
`ever-co/gauzy`) — "Open Business Management Platform
(ERP/CRM/HRM/ATS/PM)", AGPL-3.0, https://gauzy.co. The requester
compares it to Dolibarr, a classic multi-service LAMP-style business
application; the assessment below confirms that shape.

Verdict: **BLOCKER — do not add a `Formula/ever-gauzy.rb`, a
`pkg/packages.json` entry, or a service port.** Ever Gauzy has no
genuine single-service deployment path that this tap can bottle
honestly. Upstream's supported self-host is Docker Compose (demo,
production, build, and Caddy variants) or Kubernetes, and even the
smallest supported variant — the `DEMO=true` three-container stack —
needs an external PostgreSQL plus two separately built processes (API
and webapp) whose built bundles are **rewritten in place at every
container start**, which a read-only Homebrew keg cannot do. The
production Compose file adds a `worker` process and twelve
infrastructure services (PostgreSQL, Redis, MinIO, OpenSearch,
OpenSearch Dashboards, Dejavu, Cube, Zipkin, Jitsu, a second Redis,
pgweb). Compounding this, both the API and the Angular webapp Docker
builds default to a 30 GB Node heap
(`--max-old-space-size=30000`), which exceeds the tap's hosted
`macos-26` / `ubuntu-latest` bottle builders, and the source tree is a
120-plugin Nx/Yarn monorepo whose per-package `node_modules` assembly
is spelled out over ~90 copy lines in a 646-line Dockerfile.
Packaging only a subset
(API + nginx, say) would require inventing the supervisor, the
bundle-rewrite, and the build trimming upstream does not ship. No
formula was written.

Note on naming: the upstream repository is `ever-co/gauzy` (the
request's `ever-co/ever-gauzy` URL redirects there), default branch
`develop`, homepage https://gauzy.co. "Gauzy" below means that
project; "Ever Gauzy" is the issue's name for it.

## What Ever Gauzy is

Ever Gauzy is a TypeScript Nx/Lerna/Yarn-workspaces monorepo
(`package.json` at the pinned tag: `engines.node >=26`,
`packageManager: yarn@1.22.22`): a NestJS API (`apps/api`, built with
webpack `main.js` + `migration.js` entry points), an Angular webapp
(`apps/gauzy`, served by nginx), a separate `worker` app
(`apps/worker`), ~120 plugin packages under `packages/plugins/`, and
shared libraries under `packages/{common,config,core,...}`. The
README's own stack list is TypeScript / Node / NestJS / Nx / Lerna /
Angular / TypeORM / MikroORM / Knex, with "PostgreSQL or MySQL" and
"Kubernetes, Docker" recommended for production. Data can also be
SQLite (`better-sqlite3` is the `.env.sample` default, described in
the README as "SQLite (default, for demos)").

There is no MongoDB anywhere in the stack: the primary database is
PostgreSQL (Compose) or SQLite/MySQL (sample defaults), and the
search/cache/object/analytics infrastructure is OpenSearch, Redis,
MinIO, and Cube. The task brief's "SEED mong??" guess is answered:
no.

## Evidence

All upstream citations are against the pinned release tree
`v111.332.2` (the latest non-prerelease tag at assessment time;
source tarball 67.5 MB, sha256
`522c54b79eeef7bc424119005215226bf9d46d162bf1d96ff202a0a6c1ab12db`,
downloaded and inspected locally). The `develop` branch was checked
first and is materially identical for every claim below, except that
`docker-compose.yml` there additionally carries the `worker` service
already present at the tag via `docker-compose.build.yml`.

### 1. The actual stack is a multi-service Compose deployment

`docker-compose.yml` (v111.332.2) defines `api`, `webapp`, and
`worker`, and *includes* `docker-compose.infra.yml`, which adds
twelve infrastructure services:

| Service | Image | Role |
| --- | --- | --- |
| `api` | `ghcr.io/ever-co/gauzy-api:latest` | NestJS API, `node main.js`, port 3000 |
| `webapp` | `ghcr.io/ever-co/gauzy-webapp:latest` | nginx serving the Angular bundle, port 4200 |
| `worker` | `ghcr.io/ever-co/gauzy-worker:latest` | Fires scheduled jobs (outbox, webhooks, sweeps); the API only enqueues when Redis is on |
| `db` | `postgres:17-alpine` | Primary database (`DB_TYPE=postgres` in `.env.compose`) |
| `redis` | `redis:alpine` | Queue/pub-sub (`REDIS_ENABLED=true` in `.env.compose`) |
| `minio` + `minio_create_buckets` | `quay.io/minio/minio`, `minio/mc` | S3-compatible uploads, ports 9000/9001 |
| `opensearch` + `opensearch-dashboards` + `dejavu` | OpenSearch, Dashboards, Dejavu 3.8.3 | Search index + UIs (9200/9600, 5601, 1358) |
| `cube` | `cubejs/cube:latest` | Semantic layer for reports/analytics (4000, 5430) |
| `zipkin` | `ghcr.io/openzipkin/zipkin-slim:latest` | Tracing (9411) |
| `jitsu` + `jitsu_redis_users_recognition` | `jitsucom/jitsu`, `redis:alpine` | Analytics ingestion (8000), second Redis (6380) |
| `pgweb` | `sosedoff/pgweb` | Postgres web client (8081) |

Startup is health-gated throughout: the API `depends_on` db
(`service_healthy`), MinIO (`service_healthy`), and Redis, Zipkin,
OpenSearch, and Cube (`service_started`); the webapp depends on db,
Redis, MinIO, OpenSearch, and the API. The README confirms this is
the production path ("Run `docker-compose up -d` … in minimal
production configuration", with Kubernetes recommended instead), and
lists the same infrastructure components by name. The API image alone
ships ~75 `@gauzy/*` workspace packages with per-package
`node_modules` copied in by hand — 89 `cp -r` lines across a 646-line Dockerfile (see §4); the
release publishes no
binary assets (`gh release view` for `v111.332.2` lists zero assets)
— only the GHCR container images above. (The brief's NestJS +
Angular + Postgres guess is otherwise right; see §2 for the
SQLite/queue-off demo configuration.)

### 2. Even the smallest supported variant needs Postgres + two processes

`docker-compose.demo.yml` is upstream's "basic configuration (e.g. for
Demo / explore functionality / quick run)": three services — `db`
(`postgres:17-alpine`), `api`, and `webapp`. It sets `DEMO=true`,
`NODE_ENV=production`, `DB_TYPE=postgres`,
`REDIS_ENABLED=false`, `WORKER_QUEUE_ENABLED=false`,
`WORKER_SCHEDULER_ENABLED=false`, and `FILE_PROVIDER=LOCAL` in
`.env.demo.compose`. So the demo disables Redis, the queue, and the
scheduler *by configuration*, but it still requires:

- **An external PostgreSQL server.** The demo stack provisions its
  own `postgres:17-alpine` container; `DB_TYPE=postgres` is
  hardcoded in both `.env.demo.compose` and `.env.compose`. External
  PostgreSQL is precedented in this tap (`cal-com`, `fider`,
  `pgbackweb`) and is not by itself the blocker — but it already
  rules out a self-contained single-binary formula.
- **Two separately built processes.** The API (`node main.js`, port
  3000) and the webapp (nginx serving the Angular bundle, port 4200)
  are different images built by different Dockerfiles
  (`.deploy/api/Dockerfile`, `.deploy/webapp/Dockerfile`) from the
  same monorepo. A tap `service do` block runs one command;
  supervising API + nginx from one launcher has precedent
  (`openregex`, `dasharr`), so two processes alone would not block.
  What blocks is §3.

The SQLite default in `.env.sample` (`DB_TYPE=better-sqlite3`,
`REDIS_ENABLED=false`, queue/scheduler off, `FILE_PROVIDER=LOCAL`)
describes the *developer* quick-start (`yarn start:api` against a
checkout), where the README itself calls SQLite "for demos". It is
not a packaged deployment path: there is no supported single-process
server artifact, no `docker-compose` variant without PostgreSQL, and
no release asset to install. A formula that reverse-engineered the
dev-server layout from source would be inventing a deployment mode
upstream does not ship — and would still hit §3 and §4.

### 3. The webapp bundles are rewritten in place at every start

This is the decisive incompatibility with a Homebrew keg. The Angular
bundle is compiled with `DOCKER_*` placeholders, and at **every
container start** `.deploy/webapp/entrypoint.compose.sh` (and its
`entrypoint.prod.sh` twin) runs:

- `envsubst < replacements.sed > replacements_values.sed` to render
  the current environment (`API_BASE_URL`, `CLIENT_BASE_URL`, app
  links, etc.) into a sed script;
- `sed -i -f replacements_values.sed *.js` to rewrite the built JS
  bundles **in place** with the runtime URLs;
- an `md5sum` pass generating `/etc/nginx/conf.d/runtime-config-bundles.conf`
  so rewritten bundles are revalidated instead of cached immutably;
- `envsubst` of the nginx template to `/etc/nginx/nginx.conf`, then
  `./wait` against the API host.

A bottle is read-only once installed (`brew services` runs the keg as
the user; the keg directory is not writable by the service). The
rewrites would have to target a per-install copy under `var/`, which
means copying several hundred MB of bundles at first start, tracking
them across upgrades, and keeping the generated nginx config and
cache map in sync — precisely the generated-shell lifecycle
(`runtime-packaging-review`) that a formula would have to invent and
prove, for a behaviour upstream implements as a container entrypoint
assuming a writable container filesystem. Cal.com's formula needed
only a one-shot placeholder rewrite of its extracted `.next/public`
tree at first launch; Gauzy needs a rewrite on *every* start (the
URLs live in the env file by design), plus bundle hashing. That is
not a wrapper around the product; it is a reimplementation of its
container entrypoint.

### 4. The source build does not fit the bottle builders

Both Dockerfiles build from `node:26.12.1-alpine3.24` with the same
shape: a `dependencies` stage (`yarn install --frozen-lockfile
--ignore-scripts --network-concurrency 4`, `npm@9`, global `yarn` and
`node-gyp@10.2.0`, `sed`-rewriting `yarn.lock` registry URLs when the
internal Verdaccio cache is used), a `build` stage, and a
`production` stage that assembles `node_modules` by copying each
workspace package's own `node_modules` by hand (89 `cp -r` lines;
184 `COPY … package.json` lines in the dependencies stages). The
build stages set:

```dockerfile
ENV NODE_OPTIONS=${NODE_OPTIONS:-"--max-old-space-size=30000"}
```

for **both** `yarn build:api:prod:docker` and
`yarn build:gauzy:prod:docker` (the Angular production build, itself
`yarn ng:docker build gauzy -c=production`). The runtime stages bake
`--max-old-space-size=12288`. Thirty GB is upstream's default heap
ceiling; the tap's bottle builders are GitHub-hosted `ubuntu-latest`
and `macos-26` runners (see `.github/workflows/build-hosted.yml`),
which do not offer 30 GB heaps, and the longest existing formula
timeout is 180 minutes (`cal-com`, `lemmy`, `project-maya` in
`.github/upstream-pins.json`). A 4,635-resolution `yarn.lock`
(2,345 registry.yarnpkg.com + 2,290 registry.npmjs.org entries,
verified against the pinned tag; no `packages.ever.co` references in
the lockfile itself) with native builds (`better-sqlite3`, `sharp`,
`bcrypt`, `snappy`, `vips` in the API image's `apk` line) does not
fit that envelope either — and lowering the heap until the build
fits would be an unproven change to upstream's documented build,
risking OOM-killed or silently truncated Angular bundles. The
runtime-packaging-review skill is explicit that a green `brew
install` is not enough: linkage scans every ELF in the keg, and a
keg carrying the API's assembled `node_modules` (native `.node`
addons built against Alpine/musl) would fail that audit on glibc
Linux untouched. This is a build-contract mismatch, not a flag to
tune.

### 5. Production mode refuses to start without operator secrets

`.env.compose` ships `NODE_ENV=production`, `DEMO=false`,
`DB_TYPE=postgres`, `REDIS_ENABLED=true`, queue and scheduler on,
and blank `JWT_SECRET` / `EXPRESS_SESSION_SECRET` /
`JWT_REFRESH_TOKEN_SECRET` / `JWT_VERIFICATION_TOKEN_SECRET` plus
blank `DEMO_*_PASSWORD` seed credentials. The API refuses to start
in production on blank or known-default secrets ("INSECURE SECRETS"),
refuses to seed while the three seeded passwords are unset or left
at their published defaults (`admin@ever.co`/`admin`,
`local.admin@ever.co`/`admin`, `employee@ever.co`/`12345678`), and
the README's production section repeats the requirement verbatim.
The demo stack is exempt only because `DEMO=true` ("this `DEMO=true`
stack still falls back to the published defaults in code", per
`.env.demo.compose`). A formula would therefore have to gate its
service on at least seven operator-supplied secrets via the
brew-services env file (the `pgbackweb` precedent) — doable in
isolation, but stacked on §§2–4 it means the "standalone" service
could not even be smoke-tested in CI without provisioning PostgreSQL,
seeding accounts, and rewriting bundles (§3). The test block could
only assert that files exist.

### 6. Partial subsets do not satisfy the request

- **API only:** `node main.js` against PostgreSQL (or SQLite) with
  Redis/queue off. The browser UI is a separate nginx-served bundle;
  the API alone is not the business-management platform the issue
  asks for, and its `test do` block could only assert `--help`-grade
  behaviour (§5).
- **Webapp only:** static Angular files whose API URLs are
  placeholders until the §3 entrypoint rewrite runs; without the API
  behind them they are inert.
- **API + nginx with a copied bundle tree:** technically
  constructible, but it is the entrypoint reimplementation of §3
  plus the §4 build — inventing deployment machinery upstream ships
  only as container entrypoints, with no way to validate the
  lifecycle (locks, failure states, upgrade invalidation) the
  runtime-packaging-review skill requires.
- **`worker` only / infra only:** the worker fires scheduled jobs
  for an API that is not there; the twelve infra services are
  third-party images (PostgreSQL, Redis, MinIO, OpenSearch, Cube,
  Zipkin, Jitsu) that other formulae already cover individually
  where applicable. None of these is "Ever Gauzy".

Contrast the tap exemplars: `pgbackweb` is one Go binary talking to
operator-provided PostgreSQL and binding loopback on a reserved
port; `cal-com` is one Next.js standalone server with external
PostgreSQL. Gauzy at its smallest supported size is PostgreSQL +
API process + nginx process + per-start bundle rewriting, built by a
30 GB-heap monorepo build. That is a Compose stack, not a formula.

## Port registry

No port was allocated. Live registry (`scripts/port_registry.json`
on `main`) in use at assessment time: 18001 gufo, 18003 gufo-ds41,
18005 project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb,
18016 whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab,
18020 cal-com, 18021 openregex (18022 its internal backend), 18023
peergos, 18026 fider, 18027 stump, 18036 lemmy, 18044 kanidm, 18053
hickory-dns. Open branches claim 18024 (gamevault, PR #175), 18025
(yac-reader-library, PR #181), 18028 (photo-gallery, PR #184), 18029
(mermaid, PR #185), 18030 (dasharr, PR #191), and 18054 (photoview,
PR #187). The next free sequential tap port would be 18031 — but
18031 is dasharr's *internal* backend port on its branch, and more
fundamentally no port is reserved here because no formula is
proposed: Gauzy's supported deployments publish 3000/4200 (Compose),
4000/5430/5432/5601/6379/6380/8000/8081/9000/9001/9200/9300/9411/9600
(infra), none of which map to a single loopback `180xx` service
without the §3 rewrite machinery.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 264 is a ProxmoxVE community script /
LXC or VM installer in the ProxmoxVE repository, following upstream's
own supported paths (README "Quick Start", pinned tag):

1. **Demo / evaluation (smallest supported stack):** Debian LXC/VM
   with Docker Compose v2.20+; clone `ever-co/gauzy`, run
   `docker compose -f docker-compose.demo.yml up` (prebuilt GHCR
   images; the README notes these track `master`). This starts
   PostgreSQL 17, the API on 3000, and the webapp on 4200 with
   `DEMO=true` and the published demo logins
   (`admin@ever.co` / `admin`, `employee@ever.co` / `12345678`).
   Suitable for a quick look, not for real data.
2. **Production Compose:** same host; fill `.env.compose` first —
   strong unique `JWT_SECRET`, `JWT_REFRESH_TOKEN_SECRET`,
   `JWT_VERIFICATION_TOKEN_SECRET`, `EXPRESS_SESSION_SECRET`
   (`openssl rand -hex 64`), the three `DEMO_*_PASSWORD` seed values
   (the API refuses to seed or serve on blanks/defaults),
   `TRUST_PROXY` for the proxy in front, and database credentials —
   then `docker compose up -d`. This runs the full stack of §1
   (API, webapp, worker, PostgreSQL, Redis, MinIO, OpenSearch +
   Dashboards + Dejavu, Cube, Zipkin, Jitsu, pgweb); publish only
   the webapp/API ports (or a reverse proxy) to the LAN.
3. **Caddy single-origin variant:** `docker compose -f
   docker-compose.caddy.yml --env-file .env.caddy up -d` with
   `GAUZY_DOMAIN` set; Caddy is the only published container and
   terminates HTTPS itself. Upstream's README presents this as the
   self-hosting-with-automatic-HTTPS path.
4. **Build from source (slow):** `docker compose -f
   docker-compose.build.yml up -d` builds both images locally;
   upstream warns "this is extremely long process … Other options
   above are much faster". Budget the §4 build resources (30 GB
   Node heap defaults) accordingly.
5. **Kubernetes:** upstream recommends Kubernetes over Compose for
   production ("we recommend using Kubernetes for production
   workloads instead of Docker Compose"); manifests live under
   `.deploy/k8s`.

## Recommendation

Keep issue 264 in Heretek-AI/ProxmoxVE as a ProxmoxVE LXC/VM script
request using the upstream Compose paths above (demo for evaluation,
production or Caddy for real use), and do not add an Ever Gauzy
formula, standalone package, or port reservation to this tap.
Building one would require faking the container-entrypoint bundle
rewriting, the health-gated multi-process supervision, and a
30 GB-heap monorepo build inside a read-only keg on hosted runners —
and the resulting "service" could pass a file-existence test while
being unable to serve the platform.

The verdict would only change if upstream shipped a single-machine,
prefix-relocatable server artifact (API + webapp in one process, or
with the bundle URLs baked at build time instead of rewritten per
start) with configurable data/config paths, no per-start mutation of
its own bundles, and a build that fits hosted-runner memory. That is
not the `v111.332.2` design assessed here.
