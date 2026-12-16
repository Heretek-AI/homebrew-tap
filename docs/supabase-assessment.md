# Supabase packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 415, "[Upstream request] Supabase"
(synced from community-scripts/ProxmoxVE discussion 10533). The issue
describes Supabase as the open-source Postgres development platform:
hosted Postgres, auth, auto-generated REST/GraphQL APIs, realtime,
database/edge functions, file storage, AI/vector toolkit and a dashboard.
It names no repository or installation notes; the product is
**Supabase** (upstream `supabase/supabase`, Apache-2.0,
https://supabase.com).

Verdict: **BLOCKER — do not add a `Formula/supabase.rb`, a
`pkg/packages.json` entry, or a tap service port.** Supabase's supported
self-hosted deployment is a multi-container Docker Compose stack
(`supabase/supabase` `docker/`), pinned here at the `self-hosted/v0.8.6`
release tag (`d65dacdb74d173f73839c98c09d74ddcc88a6502`,
`docker/docker-compose.yml` SHA-256
`b788d1f620869598cf9559d948b6822e6a230e6b8d8f2baf619cc1c0c131e2e2`,
`.env.example` SHA-256
`e9cec36e56ed2083ef2d30bb2b882a562f5b909f06986b87b4e6b89bdb9f7d7c`).
The base stack is eleven cooperating services wired by Compose DNS names,
plus eight SQL init scripts, an Envoy dynamic configuration (including a
1376-line Lua/routing template), an Edge Runtime Deno function payload,
and a Supavisor config; there is no single upstream-buildable service,
binary release asset or prefix-relocatable keg shape. A Homebrew
`service do` block runs one process on one loopback port; packaging this
honestly would mean re-implementing the Compose stack, its gateway and
database bootstrap inside a keg, or shipping one component that cannot
serve a Supabase project. No formula was written and no tap port was
reserved. The ProxmoxVE side deploys the upstream Compose path in an LXC
(`ct/supabase.sh` + `install/supabase-install.sh`, separate PR), where
the multi-process supervision naturally belongs.

## Evidence

### 1. The only supported self-hosted install is the Docker Compose stack

`supabase/supabase` `docker/README.md` at `self-hosted/v0.8.6` calls
itself "the official Docker Compose setup for self-hosted Supabase" and
lists the prerequisites as Git and Docker. Upstream's `setup.sh`
sparse-clones `docker/` from the latest `self-hosted/v*` tag (or HEAD),
generates secrets, and starts the stack through `docker compose`. No
upstream release carries a native installer, package or single binary;
the GitHub releases for the self-hosted line are stack snapshots around
the Compose tree, not packaged applications.

The base `docker/docker-compose.yml` at `self-hosted/v0.8.6` defines
eleven long-running services:

| Service | Image | Published port | Role |
|---|---|---|---|
| `studio` | `supabase/studio:2026.11.30-sha-2135b29` | — (behind gateway) | Dashboard |
| `api-gw` | `envoyproxy/envoy:v1.39.6` | `${API_GW_HTTP_PORT}:8000` | Envoy API gateway (Kong is an optional override) |
| `auth` | `supabase/gotrue:v2.199.0` | — | Authentication/authorization |
| `rest` | `postgrest/postgrest:v14.18` | — | REST/GraphQL API from Postgres |
| `realtime` | `supabase/realtime:v2.177.1` | — | Elixir websocket/realtime server |
| `storage` | `supabase/storage-api:v1.98.7` | — | File storage API |
| `imgproxy` | `ghcr.io/imgproxy/imgproxy:v4.0.25` | — | Image transformation |
| `meta` | `supabase/postgres-meta:v0.100.1` | — | Postgres metadata API for Studio |
| `functions` | `supabase/edge-runtime:v1.79.2` | — | Deno Edge Functions runtime |
| `db` | `supabase/postgres:17.6.1.136` | — (Compose-internal) | PostgreSQL with Supabase extensions |
| `supavisor` | `supabase/supavisor:2.10.2` | `${POSTGRES_PORT}:5432`, `${POOLER_PROXY_PORT_TRANSACTION}:6543` | Connection pooler + SQL port |

Every image is a separately built upstream service with its own release
cadence; the stack is pinned as a set. The base stack alone publishes the
gateway port plus two Supavisor database ports; optional Compose
overrides (`docker-compose.logs.yml` adding Logflare/Vector,
`docker-compose.caddy.yml`/`nginx.yml`, `docker-compose.s3.yml`/
`rustfs.yml`, `kong.yml`, `pgbouncer.yml`, `pg15.yml`/`pg17.yml`) layer
more services on top. The checked-in `docker/versions.md` shows
independent version bumps across Studio, Auth, Realtime, Storage,
imgproxy, Postgres Meta, Edge Runtime, Supavisor, Envoy and the
database image.

### 2. The services cannot be collapsed into one keg process

- **Cross-service configuration contract.** `docker-compose.yml` wires
  services by Compose service names (`db`, `meta`, `api-gw`, `auth`,
  `rest`, `realtime`, `storage`, `imgproxy`, `functions`) with shared
  secrets (`POSTGRES_PASSWORD`, `JWT_SECRET`, `ANON_KEY`,
  `SERVICE_ROLE_KEY`, `SECRET_KEY_BASE`, `VAULT_ENC_KEY`,
  `PG_META_CRYPTO_KEY`, `S3_PROTOCOL_*`) and URL-valued environment
  (`SUPABASE_PUBLIC_URL`, `API_EXTERNAL_URL`, `SITE_URL`). The Envoy
  gateway route table is a template (`volumes/api/envoy/lds.template.yaml`)
  rendered by `volumes/api/envoy/docker-entrypoint.sh` from the API keys,
  service-role keys and dashboard basic-auth hash; it routes `/auth/v1`,
  `/rest/v1`, `/graphql/v1`, `/realtime/v1`, `/storage/v1`,
  `/functions/v1`, `/pg/` and `/` to the individual services. That is a
  service mesh contract, not a single daemon.
- **Database bootstrap is a directory of init scripts.** `db` mounts
  `volumes/db/{realtime,webhooks,roles,jwt,_supabase,logs,pooler}.sql`
  into `/docker-entrypoint-initdb.d` plus a persistent
  `volumes/db/data` directory and the `db-config` named volume. Roles,
  JWT expiry, schemas (_realtime, _supabase, supabase_functions), pg_net
  hooks and Supavisor setup are created by the postgres image's
  entrypoint on first init; a keg packaging only a Postgres client would
  still need to reproduce this bootstrap and the `supabase_admin`/
  `authenticator`/`supabase_auth_admin`/`supabase_storage_admin` role
  layout.
- **Storage and functions need their payloads.** `storage` and
  `imgproxy` share `./volumes/storage`; `functions` mounts
  `./volumes/functions` (the Deno main/event workers, hello function,
  `deno.jsonc`) and the `deno-cache` named volume, and executes the
  Edge Runtime's `start --event-worker ... --main-service ...` command.
  `studio` mounts `./volumes/snippets` and `./volumes/functions` and
  reads `STUDIO_PG_META_URL`/`SUPABASE_URL` from Compose DNS names.
- **Health-gated ordering spans the stack.** `auth`, `rest`, `realtime`,
  `meta`, `storage` and `supavisor` depend on a healthy `db`; `storage`
  additionally waits for `imgproxy`; `db` has its own `pg_isready`
  healthcheck. Upstream's `run.sh start` is `docker compose up -d --wait`.
  A single Homebrew `service do` block has no honest way to supervise
  eleven containers, their health order, the Postgres init directory and
  the named volumes.
- **Upstream already treats the deployment as a versioned directory.**
  `setup.sh` copies `docker/` into a project directory, stamps
  `.supabase-version`, and `update.sh` performs a 3-way merge of vendor
  files against `.supabase-version` while preserving user-owned `.env`,
  `docker-compose.override.yml`, `volumes/db/data`, `volumes/storage` and
  volumes. That lifecycle (vendor tree + user tree + version stamp) is a
  Compose project, not a Homebrew keg.

### 3. Partial subsets do not satisfy the request

- **Studio only:** a Next.js dashboard with no API, database or auth; its
  environment points at `meta`, `api-gw` and `storage` service names.
- **Postgres only:** the `supabase/postgres` image is a database server;
  the issue asks for the Supabase platform (auth, REST/GraphQL, realtime,
  functions, storage, AI/vector toolkit, dashboard), and the product's
  API contracts live in the other services.
- **One service (Auth/REST/Realtime/Storage/Edge Runtime) with external
  Postgres:** each is only one endpoint of the product and expects the
  gateway, shared JWT keys and sibling service URLs. Shipping one would
  require inventing the rest of the stack's configuration contract in
  caveats while delivering something that cannot run a Supabase project.
- **Compose wrapper inside a keg:** a `service do` block supervising
  `docker compose up` would require Docker on every host, could not bind
  a single loopback `180xx` port (the stack publishes the gateway plus
  Supavisor 5432/6543 and uses Compose-internal DNS), and would duplicate
  upstream `setup.sh`/`run.sh`/`update.sh` in a formula. That is the
  ProxmoxVE LXC installer's job, not the tap's.

Contrast the tap's single-service exemplars: `pgbackweb` is one Go binary
against operator-provided PostgreSQL; `cal-com` and `inbox-zero` are one
Next.js standalone server against external PostgreSQL; `openregex` is
the closest multi-process precedent, supervising two processes from one
repository and one Python venv with one external Redis. Supabase's eleven
upstream images, Envoy route template, SQL init directory, Deno function
payload and Compose DNS contract are a different deployment shape.

## Port registry

No tap port was allocated and `scripts/port_registry.json` is unchanged:
there is no `Formula/supabase.rb` and no standalone package. The
ProxmoxVE installer publishes the Envoy API gateway on port 18136 (the
wave-assigned port, matching its catalog `interface_port`) and keeps the
Supavisor SQL/pooler ports bound to loopback inside the container; that
is an LXC deployment choice, not a tap service reservation.

## Supported installer path (ProxmoxVE, not Homebrew)

The correct vehicle for issue 415 is a ProxmoxVE LXC installer following
upstream's own Compose path (`docker/setup.sh` / `docker/run.sh`), which
is implemented in `Heretek-AI/ProxmoxVE` on the Supabase issue branch as
`ct/supabase.sh` + `install/supabase-install.sh`:

1. Install Docker inside the unprivileged LXC (nesting/keyctl enabled by
   the ct script; no host Docker socket passthrough, except optional
   operator overrides).
2. Vendor the `self-hosted/v0.8.6` Compose shape at `/opt/supabase`,
   pin every service image by tag and digest, and generate `.env` mode
   0600 with fresh `JWT_SECRET`, HS256 `ANON_KEY`/`SERVICE_ROLE_KEY`,
   `POSTGRES_PASSWORD`, `SECRET_KEY_BASE`, `REALTIME_DB_ENC_KEY`,
   `VAULT_ENC_KEY`, `PG_META_CRYPTO_KEY`, `S3_PROTOCOL_*`,
   `DASHBOARD_PASSWORD` and the Logflare/S3 placeholders — never the
   upstream `.env.example` defaults. The upstream asymmetric/opaque
   `sb_publishable_`/`sb_secret_` keys are optional and not generated by
   this installer; the stack runs in legacy HS256 API-key mode.
3. Bind the Supavisor SQL/pooler ports to `127.0.0.1` rather than all
   interfaces (the gateway is the only published application port on
   18136), start the stack via `docker compose up -d`, and wait for a
   bounded gateway probe.
4. Document first-run login (dashboard username/password in
   `/opt/supabase/.env`), plain-HTTP/TLS reverse-proxy requirement,
   SMTP placeholders, optional override files (`logs`, `s3`/`rustfs`,
   `caddy`/`nginx`, `kong`, `pgbouncer`) that are not deployed,
   volume/backup guidance, and the updater's scope (moves pinned image
   tags/digests to a newer `self-hosted/v*` release; Compose/config
   layout changes and database schema upgrades for existing data still
   require following upstream's update guide/backup).

The verdict would only change if upstream shipped a single
prefix-relocatable artifact bundling the gateway, auth, REST, realtime,
storage, meta, Edge Runtime and dashboard processes with a local
Postgres cluster and no Compose DNS/volume contract — which is not the
`self-hosted/v0.8.6` design assessed here.
