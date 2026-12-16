# Sim Studio (Sim) packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 243, "[Upstream request] Sim Studio"
(synced from community-scripts/ProxmoxVE discussion 4319; labels
`upstream-request`, `upstream-deferred`). The issue names no website or
source repository; the product it describes is **Sim** (formerly Sim
Studio), upstream `simstudioai/sim` — "the collaborative workspace to
build, deploy, and monitor AI agents and workflows" (Apache-2.0 core).

Verdict: **BLOCKER — do not add a `Formula/sim-studio.rb` (or
`Formula/sim.rb`), a `pkg/packages.json` entry, or a service port.** Sim
has no genuine single-service deployment path. Upstream supports exactly
two self-hosting modes — Docker Compose (via `npx sim-setup`) and
Kubernetes/Helm — and both orchestrate four co-versioned processes plus
two external stores with health-gated ordering. A Homebrew `service do`
block runs one command; packaging Sim honestly would require inventing a
supervisor and a cron scheduler upstream does not ship, or shipping a
degraded app missing its headline scheduled-workflow feature. Compounding
this, the enterprise code is integral to the build and its license
forbids redistribution. No formula was written.

## What Sim is

Sim is a Bun/TypeScript monorepo (Next.js 16 app, `apps/sim`; Socket.IO
realtime server, `apps/realtime`; Drizzle/PostgreSQL schema,
`packages/db`; plus ~15 workspace packages). The visual workflow builder
deploys agentic workflows as APIs, chats, MCP servers, webhook/schedule
triggers, and polling triggers across 280+ integrations. The issue's
description (drag-and-drop builder, OpenAI/Anthropic models, API
deployment, webhook and scheduled triggers, Slack/Pinecone/Supabase
integrations) matches this product exactly.

## Evidence

All upstream citations are against the pinned release tree `v0.9.81`
(source tarball 80,623,838 bytes, sha256
`a045411c49019b906e09e4dbec04dad957493b38607707f87bb4adb72faae20f`,
downloaded and inspected locally).

### 1. The only supported self-host paths are multi-service Compose and Helm

- README "Self-hosting": `npx sim-setup` "writes a `sim/` directory with
  the Compose file and a generated `.env` … and starts Sim"; it "Needs
  Node.js 20+ and Docker". Docs offer Docker Compose or Kubernetes as
  the self-host choices. There is no supported bare-metal/single-binary
  server install.
- `docker-compose.prod.yml` (v0.9.81) defines **seven** services:
  - `simstudio` — `ghcr.io/simstudioai/simstudio:${SIM_VERSION}`,
    ports `${SIM_APP_PUBLISH:-3000}:3000`, healthcheck
    `GET /api/health`; `depends_on` db healthy, redis healthy,
    migrations `service_completed_successfully`, realtime healthy,
    uploads-init completed.
  - `realtime` — `ghcr.io/simstudioai/realtime:${SIM_VERSION}`,
    port 3002, healthcheck `GET /health`; same db/redis/migrations
    gates. Compose comment: "app, realtime and migrations share a
    database schema and must move together, so one variable drives all
    three."
  - `migrations` — `ghcr.io/simstudioai/migrations:${SIM_VERSION}`,
    one-shot `bun run db:migrate` in `packages/db`.
  - `cron` — `ghcr.io/simstudioai/cron`, a separate Alpine +
    [supercronic](https://github.com/aptible/supercronic) image running
    `docker/crontab` curl jobs against the app. Compose comment:
    "Without it none of those [scheduled workflows, polling triggers,
    connector syncs, the transactional outbox, subscription renewal,
    and data drains] run."
  - `redis` — `redis:7-alpine`; comment: "rate limiting, OTPs, pub/sub
    … all live here, and the app and realtime refuse to start without
    REDIS_URL."
  - `db` — `pgvector/pgvector:pg17` (see §3).
  - `uploads-init` — one-shot `chown` of the uploads volume.
- Each process has its own Dockerfile and its own `turbo prune`
  workspace subset (`docker/app.Dockerfile` prunes `@sim/app`,
  `docker/realtime.Dockerfile` prunes `@sim/realtime` plus a
  production-workspace prune script, `docker/db.Dockerfile` prunes
  `@sim/db`). The app image's runner `CMD` is
  `["bun", "apps/sim/bootstrap.js"]` — Bun is the primary runtime, with
  a pinned Node sidecar (below). This is a Compose/Kubernetes
  deployment model by design, not a server binary awaiting a wrapper.

### 2. No single brew service can express this honestly

Contrast the tap's accepted precedents: `Formula/cal-com.rb` packages
**one** process (Next standalone `server.js` under brew node) with
external PostgreSQL; `Formula/fider.rb` packages **one** Go binary with
external PostgreSQL; `Formula/pgbackweb.rb` packages **one** Go binary
with external PostgreSQL; `Formula/openregex.rb` supervises three
same-stack pieces (nginx frontend, FastAPI backend, Python worker) from
one launcher while leaving the other twelve workers external to
register on the shared Redis. External *stores* (PostgreSQL, Redis)
are precedented and are **not** the blocker here — brew ships
`postgresql@17`, `pgvector`, and `redis`, and Sim's migrations only need
the `vector`, `pg_trgm`, and `btree_gin` extensions.

Sim fails the single-service test on *processes*:

- **Realtime is a separate server, not a library.** The browser reaches
  it at `SOCKET_SERVER_URL` (default `http://realtime:3002`);
  `NEXT_PUBLIC_SOCKET_URL` is a build-time `NEXT_PUBLIC_*` variable the
  browser reads. Upstream deliberately leaves it unset in Compose so
  the client falls back to `localhost:3002` for a localhost page —
  a fallback that points at the wrong port for any tap `18xxx` bind
  and cannot be corrected without baking the deployment's public
  socket URL at build time (or an unproven placeholder-rewrite hack
  over Sim's client bundles, unlike Cal.com's single documented
  `NEXT_PUBLIC_WEBAPP_URL` placeholder).
- **Cron is a separate non-source artifact.** `docker/cron.Dockerfile`
  is Alpine + a downloaded supercronic binary (pinned sha256 per arch)
  + `docker/crontab` (~40 curl jobs: per-minute schedule execution,
  Gmail/Outlook/IMAP/RSS/etc. polling, outbox processing, connector
  syncs, retention cleanups). Upstream chose supercronic over crond
  precisely for stdout job logging, SIGTERM forwarding, and
  no-overlap guarantees. Reimplementing that scheduler in generated
  shell inside a formula launcher would be inventing deployment
  machinery upstream does not ship, and the runtime-packaging-review
  lifecycle contract (locks, failure states, signal handling) would
  have to be proven for it. Omitting it instead silently disables
  scheduled workflows and every polling trigger — headline features of
  issue 243 — which is a degraded fake, not a standalone package.
- **Startup ordering is health-gated.** Migrations must complete
  successfully, and db/redis/realtime must be healthy, before the app
  serves. A brew service has one `run` command and no
  `service_completed_successfully` semantics; a hand-rolled launcher
  would have to sequence migrations → realtime/app → cron, supervise
  three long-lived processes with per-process restart semantics, and
  keep the shared secrets (`BETTER_AUTH_SECRET`,
  `INTERNAL_API_SECRET`, `CRON_SECRET`, `ENCRYPTION_KEY`) consistent
  across all of them. That is a new orchestrator, not packaging.

### 3. License: enterprise code is integral and non-redistributable

- `apps/sim/ee/` (SSO/SCIM, access control, audit logs, data drains,
  …) is under the separate Sim Enterprise License; the core is
  Apache-2.0. Upstream's `apps/sim/ee/README.md` states plainly:
  "Enterprise features are imported directly throughout the codebase.
  The `ee/` directory is required at build time." In the v0.9.81 tree,
  223 source files under `apps/sim/{lib,app,components}` import
  `@/ee/*`; there is no ee-free build that does not mean modifying
  hundreds of call sites.
- The EE license §2 prohibits, for the ee Software: production use
  without an Enterprise subscription, **modification/derivative
  works, and redistribution**. A GHCR-published Homebrew bottle that
  compiles `ee/` into the shipped bundles is redistribution of that
  code to every installer. This differs from the Cal.com precedent
  (`Formula/cal-com.rb` ships `AGPL-3.0-only` + `:cannot_represent`):
  Cal.com's commercial license expressly permits subscribers to
  modify and publish patches, and the AGPL core is the product. Sim's
  EE text contains no such allowance, and upstream's own Docker images
  are distributed by upstream under its own terms — that does not
  extend to this tap's bottles.

### 4. Build/resource compounding (risk, not the sole verdict)

Even setting §§1–3 aside, mirroring `docker/app.Dockerfile` in a
formula means: three `turbo prune` + Bun installs; `bun install
--linker=hoisted` with the repo's `patchedDependencies` (patched
`next`, `postgres`, `oracledb`, `zod`, better-auth, …) and an
Oracle-driver patch verification + self-test at build time; a native
`isolated-vm` node-gyp rebuild (`JOBS=4`, documented as OOM-prone at
higher parallelism) against the Dockerfile-pinned Node 24.22.3
(ABI 137 lockstep; brew `node@24` is a different 24.x point release);
Next standalone output that only exists when `DOCKER_BUILD` is truthy
(`apps/sim/next.config.ts`), built with
`NODE_OPTIONS=--max-old-space-size=8192`; runtime sidecars `ffmpeg`
and `python3`; and six post-trace whole-package copies the Dockerfile
runner performs because each otherwise breaks a feature (complete
`yjs`/`lib0`/`y-protocols`, `sharp` + `@img` libvips ELF payloads,
`@napi-rs` canvas bindings, `isolated-vm`, patched `oracledb`, `ws`) —
i.e. a keg full of prebuilt ELF `.node`/`.so` payloads for
`brew linkage` to adjudicate, before realtime and migrations are even
staged. For scale: Cal.com — a *single*-workspace Next build — already
carries a 180-minute pin timeout in `.github/upstream-pins.json`
(tap default is 45). Sim would need three pruned installs plus the
above on top of an 8 GB-heap Next build. This is cited as compounding
risk; the verdict rests on §§1–3.

### 5. Ports

Upstream defaults are app 3000 / realtime 3002. Against the main
registry (`scripts/port_registry.json`), the next free sequential
tap port after fider (18026, merged) is **18027** — already claimed by
open PR #183 (stump), with #184 and #185 claiming 18028/18029 and #187
claiming 18054. Sim would need an app+realtime port pair in any case.
No port was reserved for Sim, intentionally: reserving one would
imply a formula path this assessment rejects.

## Supported installer alternatives (upstream-supported, not in a bottle)

- **Docker Compose (upstream-supported self-host):** `npx sim-setup`
  (needs Node 20+ and Docker), or hand-place
  `docker-compose.prod.yml` + a generated `.env` (`POSTGRES_PASSWORD`,
  `BETTER_AUTH_SECRET`, `ENCRYPTION_KEY`, `INTERNAL_API_SECRET`, all
  `openssl rand -hex …`). For the ProxmoxVE side of issue 243, the
  honest script shape is the community-scripts LXC pattern that
  generates exactly that Compose deployment — the same shape upstream
  `sim-setup` writes — not a Homebrew formula.
- **Kubernetes:** upstream Helm chart (`helm/sim`) for larger installs.
- **Sim Cloud / Desktop:** hosted app at sim.ai; macOS desktop app
  (the only release assets upstream publishes are the macOS
  `Sim-<version>-universal.dmg`/`.zip` — no Linux server artifact
  exists to bottle).

## Recommendation

Close (or keep deferred) Heretek-AI/ProxmoxVE#243 as a Compose/K8s
application rather than a standalone-bottle candidate, citing this
assessment — consistent with its `upstream-deferred` label. If the
ProxmoxVE script is pursued, scope it as "generate upstream Compose +
`.env` in the LXC and start `docker compose`", mirroring `sim-setup`.
Revisit a formula only if upstream ships a supported single-process
server path (e.g. an ee-free standalone build, or realtime/cron folded
into the app image) — at which point the Cal.com/fider pattern
(single process + external pgvector/PostgreSQL + Redis documented in
caveats) would apply.

## Verification performed

- Read issue 243, this tap's `AGENTS.md` and `CONTRIBUTING.md`, the
  `runtime-packaging-review` skill, and the `pgbackweb`, `cal-com`,
  `fider`, and `openregex` formulae as exemplars/contrasts.
- Queried upstream `simstudioai/sim` (repo metadata, Apache-2.0 core
  license, latest release `v0.9.81` and its assets) via the GitHub
  API.
- Downloaded the `v0.9.81` source tarball (sha256 above) and inspected
  `docker-compose.prod.yml`, `docker-compose.local.yml`,
  `docker/app.Dockerfile`, `docker/realtime.Dockerfile`,
  `docker/db.Dockerfile`, `docker/cron.Dockerfile`, `docker/crontab`,
  `apps/sim/package.json`, `apps/sim/next.config.ts`,
  `apps/realtime/package.json`, `packages/db/package.json`, the
  Drizzle migrations (`CREATE EXTENSION vector/pg_trgm/btree_gin`),
  `apps/sim/ee/README.md` and `apps/sim/ee/LICENSE`, and counted
  `@/ee/` importers (223 files).
- Checked the tap port registry against main and the open PRs
  #175/#181/#183/#184/#185/#187 for 180xx claims; confirmed brew
  carries `bun`, `node@24`, `postgresql@17`, `pgvector`, `redis`, and
  `ffmpeg` (external-store availability is not the blocker).
- Confirmed no partial prior work existed on
  `feat/sim-studio-standalone` (clean tree at `origin/main`) before
  writing this assessment.
