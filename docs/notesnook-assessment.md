# Notesnook packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 277, "[Upstream request] Notesnook"
(synced from community-scripts/ProxmoxVE discussion 5497). The request
describes Notesnook as an end-to-end encrypted Evernote alternative
(XChaCha20-Poly1305 + Argon2, zero-knowledge) and names no website or
source repository in the issue body. By that description the product is
**Notesnook** (upstream clients: `streetwriters/notesnook`, GPL-3.0;
self-host server: `streetwriters/notesnook-sync-server`, AGPL-3.0).

Verdict: **BLOCKER — do not add a `Formula/notesnook.rb`, a
`pkg/packages.json` entry, or a service port.** Notesnook's self-hosted
server is not a single program with a loopback service path. Upstream
ships it only as a Docker Compose stack (three .NET 9 servers + a
MongoDB replica set + an S3 store + a monograph web app + an autoheal
watcher, plus one-shot validation and bucket-bootstrap services), the
three .NET servers bind `ListenAnyIP` with no host knob and the compose
file publishes every published port on `0.0.0.0` (both documented
exceptions in this tap, §1 — neither blocks on its own), and the client apps
refuse to self-host against fewer than four separately reachable
server URLs (HTTPS in any real deployment; see §3). A Homebrew
`service do` block runs one command on one loopback `180xx` port;
packaging Notesnook honestly would mean re-implementing the Compose
stack (MongoDB replica set, S3 bucket bootstrap, three .NET processes,
an SSE server, and a published-notes web app) inside a keg, or
shipping a sync API that can never complete a client login. No formula
was written, and no port was reserved (the 18000–18099 range stays
available for genuine candidates; see "Port check" below). The draft's
claims were re-audited against live upstream on 2026-12-15
(`notesnook-sync-server` `master` `e90f4ed6d770…`, the self-hosting
guide, and the monorepo `apps/monograph`); corrections from that audit
are folded in below (service counts in §1, monograph source in §5,
inbox-API scope in "Loopback paths considered", port claims at the
end).

## What Notesnook is

Notesnook is an end-to-end encrypted note-taking app (web, desktop and
mobile clients in `streetwriters/notesnook`). Notes are encrypted on
the device; the server stores only ciphertext. The upstream issue asks
for the self-hostable **server**, i.e. the stack a user runs so their
encrypted data syncs to their own machine instead of Notesnook's. That
server lives in a separate repository,
`streetwriters/notesnook-sync-server` ("Sync server for Notesnook
(self-hosting in alpha)", default branch `master`, AGPL-3.0, last
pushed 2026-12-11; assessed at `master` `e90f4ed6d770…`, release tag
`v1.0-beta.54`).

## Evidence

### 1. The only supported install is a Docker Compose stack

Upstream's self-hosting guide (`docs/help/contents/self-hosting.md` in
`streetwriters/notesnook`) is explicit: prerequisites are **Docker,
Docker Compose, wget, curl** (plus an optional reverse proxy), hardware
minimum **1 GB RAM / 20 GB storage**, and the install is:

1. `mkdir notesnook-sync-server && cd notesnook-sync-server`
2. `wget …/notesnook-sync-server/master/docker-compose.yml`
3. `wget …/notesnook-sync-server/master/.env`, edit it
4. `docker compose up -d`

The shipped `docker-compose.yml` defines **thirteen** services: nine
always-on (seven long-running — the guide's "you should see 7
containers" — plus the `validate` and `setup-s3` one-shots) and four
behind `--profile extras` (a `setup-themes` one-shot plus three
servers):

| Service | Image | Published port |
|---|---|---|
| `validate` | `vandot/alpine-bash` (env check, exits) | — |
| `notesnook-db` | `mongo:7.0.12` (`--replSet rs0 --bind_ip_all`) | internal 27017 |
| `notesnook-s3` | `pgsty/silo:RELEASE.2026-09-16T00-00-00Z` (MinIO-compatible) | `9000:9000` |
| `setup-s3` | `pgsty/mc:RELEASE.2026-09-13T00-00-00Z` (creates the `attachments` bucket) | — |
| `identity-server` | `streetwriters/identity:latest` (.NET) | `8264:8264` |
| `notesnook-server` | `streetwriters/notesnook-sync:latest` (.NET) | `5264:5264` |
| `sse-server` | `streetwriters/sse:latest` (.NET Messenger) | `7264:7264` |
| `monograph-server` | `streetwriters/monograph:latest` (Bun/Remix, §5) | `6264:3000` |
| `autoheal` | `willfarrell/autoheal:latest` (Docker socket watcher) | — |

Extras profile: `setup-themes` (one-shot, seeds `installs.json`),
`themes-server` (`9200:9000`), `cors-proxy`
(`3001:3000`, on its own isolated network because it fetches arbitrary
URLs), `inbox-api` (`5181:5181`, Bun/Express). The `notesnook` Compose
network wires the services by DNS name (`notesnook-db`, `notesnook-s3`,
`identity-server`, …) and the `x-server-discovery` anchor exports
`*_SERVER_HOST` / `*_SERVER_PORT` for the three .NET processes.

This tap's contract (`CONTRIBUTING.md`, `scripts/port_registry.json`)
is one prefix-relocatable keg, one loopback service (`127.0.0.1` on a
reserved 18000–18099 port), state under `var/<formula>`. Two parts of
that contract carry documented exceptions and are not hard blockers
on their own. `CONTRIBUTING.md:31` requires every `service do` block
to bind loopback on a registry port, but permits keeping the
documented command (recording the limitation in the registry notes,
without inventing flags) when an upstream binary exposes no host or
port control — the `bluesky-pds`, `gamevault` and `photoview` registry
entries exercise exactly that exception. And running multiple
processes from one launcher is established packaging here: `openregex`
supervises its nginx frontend, FastAPI backend and Python worker from
one `service do` block (`Formula/openregex.rb:435-450` caveats,
`:532-546` service block), with per-component loopback binds. Neither
missing host/port control nor multi-process supervision alone rejects
Notesnook. The contract mismatch is the rest: Notesnook's client
contract needs four separately reachable public HTTPS URLs (§3), its
mandatory MongoDB replica set and S3 bootstrap have no keg-local form
(§4), and its only supported deployment is image-pinned containers on a
private network, **five** always-on ports published on all host
interfaces (`9000`, `8264`, `5264`, `7264`, `6264`; three more with
`--profile extras`), Docker volumes as the state
store, and a socket-watching autoheal sidecar that restarts unhealthy
containers. There are no upstream release assets to pin either:
`v1.0-beta.54` (and every listed release) publishes zero assets — the
Docker images are the distribution.

### 2. Every server binds all interfaces; there is no loopback knob

All three .NET hosts hard-code an any-interface bind. In
`Notesnook.API/Program.cs` (lines 60–70), `Streetwriters.Identity/Program.cs`
(lines 68–70) and `Streetwriters.Messenger/Program.cs` (lines 53–57):

- `options.ListenAnyIP(Servers.NotesnookAPI.Port)` plus a second
  `ListenAnyIP(WampServers.NotesnookServer.Port)` (the WAMP port
  defaults to `NOTESNOOK_SERVER_PORT + 1` and is env-overridable as
  `NOTESNOOK_WAMP_PORT`, `Streetwriters.Common/Constants.cs:59`),
  plus a hardcoded metrics listener on `5067` (line 70);
- the same shape for identity (`IDENTITY_SERVER_PORT`, default env
  `8264`, WAMP default `IDENTITY_SERVER_PORT + 1`, plus its own
  `MetricsPort = 5068` const at `Program.cs:35`) and
  Messenger/SSE (`SSE_SERVER_PORT`, default env `7264`, WAMP default
  `SSE_SERVER_PORT + 1`; no metrics listener). Each .NET process
  also adds an optional `ListenAnyIP(443)` HTTPS listener when a
  certificate is configured.

Only the *port* is configurable (`NOTESNOOK_SERVER_PORT`,
`IDENTITY_SERVER_PORT`, `SSE_SERVER_PORT`); the *host* is not an
upstream knob anywhere in the .NET servers — `ListenAnyIP` has no
environment override, and the `*_SERVER_HOST` variables are discovery
names used to build URLs, not bind addresses. The Bun services are
mixed but do not rescue the stack: monograph's `server.ts` honors
`HOST` (default `localhost`, port `PORT || "3000"`) and `cors-proxy`
honors `HOST` (default `localhost`), but Compose overrides both to
`0.0.0.0`; `inbox-api` calls `app.listen(PORT)` with no host argument
(all interfaces, `Notesnook.Inbox.API/src/index.ts:220-222`), and no
Bun service is usable standalone (§5, "Loopback paths considered").

Contrast the pgbackweb exemplar: one Go binary, `PBW_LISTEN_HOST` /
`PBW_LISTEN_PORT` env knobs, loopback bind in the service block,
secrets via the per-service env file. The missing host knob alone
would only invoke the `CONTRIBUTING.md:31` exception (§1): a formula
could keep the documented command, record the limitation in the
registry notes, and front the service with a TLS proxy, as
`bluesky-pds` does. The blocker is not the bind — it is that no
upstream configuration lets one process serve the client, because the
client validates all four server URLs together:

> The apps validate all four together — you cannot self-host the sync
> server and leave the others pointing at Notesnook.

### 3. The client contract requires four public HTTPS URLs, not one loopback port

Every Notesnook app lets the user replace four server URLs (sync, auth,
events/SSE, monograph), tests each (`/version`, or `/api/version` for
monograph — reachability, server identity, and protocol version), and
only then saves. All four are required. The self-hosting guide's
"Exposing to the internet" section therefore publishes **five**
endpoints behind HTTPS (sync, monograph, events, attachments, auth)
via Cloudflare Tunnel or a reverse proxy, and warns that **HTTPS is
required** by browser and mobile apps. A `127.0.0.1:<180xx>` service
cannot satisfy that contract: the apps cannot register an account, log
in, or sync against a loopback-only stack from other devices, and the
server itself generates public URLs for email confirmation, password
reset and signed attachment links from the `*_PUBLIC_URL` variables.

The guide also documents the account consequence: logging out to change
server URLs strands the old backend's account ("An account on
Notesnook's servers does not exist on your own"), so first-run is an
operator sequence (backup → log out → sign up on the new instance →
restore), not a bottle `post_install` step.

### 4. MongoDB (replica set), S3 and Redis are mandatory infrastructure

- **MongoDB replica set `rs0` is required.** Both .NET servers take
  `MONGODB_CONNECTION_STRING` with `?replSet=rs0` hardcoded in Compose
  (`mongodb://notesnook-db:27017/identity?replSet=rs0`,
  `mongodb://notesnook-db:27017/?replSet=rs0` with `--replSet rs0
  --bind_ip_all`), and the healthcheck bootstraps the replica set
  (`rs.initiate()`). Upstream's own tests call for "an ephemeral
  single-node MongoDB replica set" (`tests/…/TestDatabase.cs`). The
  `examples/external-mongodb/` guide repeats: "Replica set `rs0` is
  required; the infra healthcheck initializes it" and "If infra stops,
  `identity-server` and `notesnook-server` fail until MongoDB is back".
  There is no embedded-store mode: `MONGODB_CONNECTION_STRING` and
  `MONGODB_DATABASE_NAME` throw when unset
  (`Streetwriters.Common/Constants.cs:82-83`), and S3 credentials throw
  the same way (lines 34–38). A keg that starts `Notesnook.API` without
  a live replica set cannot pass `brew test`-equivalent checks: the
  process fails its health gates and never serves a sync request.
- **An S3-compatible attachments store with a bootstrap step is
  mandatory.** Attachments go to the `attachments` bucket in Silo
  (`pgsty/silo`, MinIO-compatible) via presigned URLs; the `setup-s3`
  one-shot creates the bucket (`mc mb silo/attachments -p`), and
  `examples/garage/` / `examples/external-silo/` document the same
  bucket/key bootstrap for alternative S3 backends. The sync server
  mints presigned URLs, and Notesnook clients use them to transfer
  attachments directly with this store (upload and download) — the
  server never proxies the bytes. `ATTACHMENTS_SERVER_PUBLIC_URL`
  must therefore be a browser-reachable (client-reachable) public URL,
  not a loopback address, so operators expose the attachments host to
  clients, not only to the sync server.
- **Redis is the SignalR backplane when configured, optional otherwise
  — and that does not rescue the stack.** `SIGNALR_REDIS_CONNECTION_STRING`
  gates the Redis health check and `AddStackExchangeRedis`
  (`Notesnook.API/Startup.cs`), and `CACHE_REDIS_CONNECTION_STRING`
  gates the shared token cache; the comments note that without Redis
  "the server must run as one instance" and a Redis blip must not mark
  replicas down. Redis being optional only removes one of the three
  external systems; MongoDB + S3 remain unconditional, and so do the
  three additional server processes.

External-database formulae in this tap (lemmy, cal-com, fider,
pgbackweb) work because the application merely *connects* to an
operator-supplied PostgreSQL, and multi-process supervision is not
itself disqualifying (§1, `openregex`). Notesnook is different in kind,
not just in process count: four cooperating server processes (sync,
identity, SSE, monograph) plus a MongoDB *replica set* (which no
operator-supplied single-node database satisfies) and an S3 bucket
bootstrap are the product, wired together by Compose DNS names and
discovery constants — none of which a single relocation-aware launcher
reproduces without re-implementing the Compose stack (§"Bundling
MongoDB + S3 + the three .NET servers"). A keg that ships
`Notesnook.API` alone would install, link, and pass a shallow artifact
test, then fail on first login — the fake-daemon outcome the
ever-gauzy/ralph/tor/gns3 assessments rejected.

### 5. The monograph server is a separate cooperating process

Correction to the draft: the monograph *source* is public, but not as
a standalone server. There is no `streetwriters/monograph` repository
(GitHub API returns 404, re-verified 2026-12-15); the app lives in the
clients monorepo at `streetwriters/notesnook` `apps/monograph` (Remix
2.12 / Vite, `@notesnook/monograph` 1.3.1, GPL-3.0), served by a Bun
`server.ts` (`port: process.env.PORT || "3000"`,
`hostname: process.env.HOST || "localhost"`), and the
`streetwriters/monograph:latest` image's Dockerfile copies a prebuilt
`output` directory (`COPY output .`, then `bun install` /
`bun run start`). Building it in a keg means building a monorepo
workspace (`file:../../packages/{core,crypto,editor,intl,theme,ui}`,
plus a native `@napi-rs/canvas` dependency and a network font-loading
build step) — not a single relocatable binary. And it cannot be
omitted or run alone: it renders published notes fetched from the
sync API (`API_HOST`, set from `NOTESNOOK_API_PUBLIC_URL` in Compose),
and the client requires the monograph URL as one of its four mandatory
server URLs. Shipping the sync stack without monograph means the
app's server screen can never validate; shipping monograph alone
serves nothing without a running sync server behind it.

### 6. Required secrets and public-URL configuration gate first boot

The Compose `validate` service refuses to start the stack until
`INSTANCE_NAME`, `NOTESNOOK_API_SECRET`, `DISABLE_SIGNUPS`,
`AUTH_SERVER_PUBLIC_URL`, `NOTESNOOK_APP_PUBLIC_URL`,
`MONOGRAPH_PUBLIC_URL`, `ATTACHMENTS_SERVER_PUBLIC_URL` and
`NOTESNOOK_API_PUBLIC_URL` are all set, and warns when SMTP is absent
(email 2FA / password reset will not work; new users must switch 2FA
to an authenticator app). `NOTESNOOK_API_SECRET` is the token-signing
secret (`openssl rand -hex 32` per the guide). These are operator
public-internet values, not per-service env-file entries: the public
URLs must be reachable from outside the host for the clients to
validate, which a loopback-only `brew services` bind cannot provide.
The guide's exposure path is a Cloudflare Tunnel or reverse proxy in
front of all five endpoints, with HTTPS required.

### 7. Build/runtime shape does not fit a bottle either

Should anyone attempt the keg anyway: all three .NET projects target
`net9.0` with `PublishSingleFile` + `--self-contained` publishes whose
`dotnet restore --use-current-runtime` runs against the Alpine SDK
images (`mcr.microsoft.com/dotnet/sdk:9.0-alpine`). Homebrew's
`dotnet` is `11.0.101` (`dotnet@9` `9.0.124` is keg-only and
deprecated upstream, disabled 2027-11-10 per `brew info dotnet@9`,
re-verified 2026-12-15), so the tap
would bottle either a target-framework mismatch or a second keg-only
SDK; the produced binaries are self-contained single files whose
linkage story under the tap's RPATH/standalone contract
(`$ORIGIN/../lib`, no Homebrew-prefix references) is untested upstream.
That is a maintenance burden on top of the Compose-stack reimplementation
(§"Bundling MongoDB + S3 + the three .NET servers"), not the blocker
itself — the blockers are §§1–6 as qualified in §1.

## Loopback paths considered and rejected

- **Sync-API-only service (`NOTESNOOK_SERVER_PORT=<180xx>` + external
  MongoDB/S3 in caveats):** the `ListenAnyIP` bind with no host knob
  is not itself disqualifying — under the `CONTRIBUTING.md:31`
  exception a formula could keep the documented command, record the
  limitation in the registry notes, and front the port with a TLS
  reverse proxy (`bluesky-pds`/`gamevault` precedent, §1). What
  rejects this path is functional: it needs a MongoDB replica set and
  an S3 store provisioned outside the keg, and the client cannot log
  in without the identity, SSE and monograph servers. The result is
  a keg that passes `brew test` on an artifact while being unable to
  serve a single client — precisely the fake-daemon pattern rejected
  for Ever Gauzy (§2) and Ralph (§2).
- **Inbox API only:** `notesnook-inbox` (Bun/Express, `PORT` env,
  default 5181) is a genuinely single-process, port-configurable
  server, and upstream *does* document it as independently
  self-hostable (self-hosting guide, final section; its README shows
  `NOTESNOOK_API_SERVER_URL="https://api.notesnook.com"` — it throws
  at startup only when that variable is unset entirely,
  `src/index.ts:10-12`). Rejected as this issue's formula target
  because (a) scope: it is an extras-profile sidecar that stores
  nothing — it fetches the user's PGP key from the Notesnook API,
  encrypts the payload, and forwards it back — so bottling it as
  `notesnook` would misrepresent a request for the note/sync service,
  and bottling it as `notesnook-inbox` would be a different,
  unrequested product; (b) loopback: `app.listen(PORT)` takes no host
  argument (`src/index.ts:220-222`), so Express binds all interfaces
  with no `HOST` knob (unlike monograph/cors-proxy). That alone would
  only invoke the `CONTRIBUTING.md:31` exception (documented command,
  limitation in the registry notes, TLS proxy in front, §1) — it is
  not the rejection reason; (c) toolchain: its build
  is `bun build --target bun` and it needs a Bun ≥1.3 runtime, with
  no Bun dependency or bottle precedent in this tap.
- **Monograph only (`HOST=127.0.0.1 PORT=<180xx>`):** the one
  component whose bind *is* loopback-configurable
  (`apps/monograph/server.ts`), rejected because it only renders
  published notes fetched from a running sync API (§5) — alone it
  cannot satisfy the client contract, and the monorepo Remix build
  (workspace `file:` packages, native canvas dependency, prebuilt
  `output/` image shape) is not a keg-shaped single binary.
- **Bundling MongoDB + S3 + the three .NET servers as one
  `service do`:** supervising several processes from one launcher is
  precedented (`openregex`, §1); what has no precedent — and no
  keg-local form — is bundling a database replica set, an S3 store, a
  bucket-bootstrap job, three servers, a published-notes server and
  an autoheal watcher into one Ruby service block. One registry port
  per service
  (`scripts/port_registry.json`, `tests/test_repo_consistency.py`)
  also cannot describe five always-on published ports
  (5264/6264/7264/8264/9000) plus the derived WAMP listeners
  (default 5265/7265/8265) and the hardcoded metrics listeners
  (5067/5068). That is the Compose stack re-implemented in Ruby.
- **macOS bottle:** the .NET services are `ListenAnyIP` with public-URL
  semantics and the guide's prerequisites are Linux + Docker; a
  loopback-only macOS bottle would exclude the sync/HTTPS contract the
  product is defined by.

## Port check (no port reserved)

Live registry on `origin/main` (`scripts/port_registry.json`,
post-rebase `f1bc935`): 18001 gufo, 18003 gufo-ds41, 18005 project-maya,
18010 kyojin, 18011 hipfire, 18015 pgbackweb, 18016 whishper,
18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab, 18020 cal-com,
18021 openregex, 18022 (openregex internal backend), 18023 peergos,
18024 gamevault, 18026 fider, 18027 stump, 18036 lemmy, 18044 kanidm,
18053 hickory-dns, 18054 photoview (merged #187, now on `main`).
Open PR heads (re-checked 2026-12-15): 18025 yac-reader-library
(#181), 18028 photo-gallery (#184) **and** rybbit (#199, whose
internal backends also sit on 18029/18030), 18029 mermaid-live-editor
(#185), 18030 dasharr (#191; 18031 is its internal backend) **and**
icecast (#197), 18032 phanpy (#198). Two
claims are therefore contested (18028, 18030) and renumbering is in
flight on those branches (nutify has no open PR at audit time), so
this assessment deliberately names no "next free" port: a future
genuine candidate must recompute the first free sequential port once
the in-flight renumbering settles. What is certain is that it reserves
**nothing** here: registering a port for a non-existent loopback
service would only block the range, and Notesnook's ports
(5264/6264/7264/8264/9000, plus derived WAMP/metrics listeners) are
upstream defaults that must stay as-is behind the reverse proxy.

## Supported installer alternative (ProxmoxVE, not Homebrew)

The correct vehicle for issue 277 is a ProxmoxVE community script /
LXC installer following upstream's own guide
(<https://notesnook.com/help/self-hosting> and the repository README):

1. **VM/LXC sizing:** Linux, ≥1 GB RAM (2 GB+ recommended with MongoDB
   + Silo), ≥20 GB disk, AVX-capable CPU (ARM or x86). Install Docker
   Engine + the Compose plugin.
2. **Fetch the pinned pair:** `docker-compose.yml` and `.env` from
   `streetwriters/notesnook-sync-server` at a pinned tag (e.g.
   `v1.0-beta.54`), keeping the image tags explicit rather than
   `latest` where upstream allows.
3. **Configure `.env`:** set `INSTANCE_NAME`; generate
   `NOTESNOOK_API_SECRET` (`openssl rand -hex 32`); set unique
   generated values for **both** `MINIO_ROOT_USER` and
   `MINIO_ROOT_PASSWORD` — do not leave them empty: the pinned `.env`
   ships them blank and the Compose file then falls back to the
   well-known `minioadmin`/`minioadmin` pair both in the `setup-s3`
   bucket bootstrap and in the sync server's S3 credentials
   (`${MINIO_ROOT_USER:-minioadmin}`), so an empty value would start
   the attachments store with known root credentials; choose
   `DISABLE_SIGNUPS`; set the five public URLs
   (`NOTESNOOK_APP_PUBLIC_URL`, `MONOGRAPH_PUBLIC_URL`,
   `AUTH_SERVER_PUBLIC_URL`, `ATTACHMENTS_SERVER_PUBLIC_URL`,
   `NOTESNOOK_API_PUBLIC_URL`) to the eventual HTTPS origins.
   Configure `SMTP_*` if email-based 2FA / password reset are wanted;
   otherwise instruct users to switch 2FA to an authenticator app
   after signup (upstream's warning).
4. **Restrict the published ports, then start:** as pinned, the
   Compose file publishes `9000`, `8264`, `5264`, `7264` and `6264`
   on all host interfaces. Before the first `docker compose up -d`
   (step 5), remove those host mappings or rebind them to loopback
   via a Compose override, e.g. `docker-compose.override.yml`
   rebinding each service's port to `127.0.0.1:<port>:<port>`
   (`127.0.0.1:6264:3000` for `monograph-server`); a same-host proxy
   still reaches the services over loopback. As an alternative, add
   `DOCKER-USER` iptables rules restricting those ports to the proxy
   host — a `ufw` rule alone does not block Docker-published ports on
   Ubuntu. Until this is done the identity server (`8264`), which
   handles login credentials, and the sync, SSE and monograph
   endpoints are reachable over plain HTTP from the network.
   Then start: `docker compose up -d` (with the override);
   wait for healthchecks (the `validate` service gates boot, MongoDB
   initiates replica set `rs0`, `setup-s3` creates the `attachments`
   bucket). Optional extras: `docker compose --profile extras up`
   (themes, cors-proxy, inbox-api).
5. **Exposure:** front all five endpoints with the existing HTTPS
   reverse proxy (Caddy) or a Cloudflare Tunnel — HTTPS is required
   by the browser/mobile apps. Keep MongoDB (`notesnook-db`), Silo
   internals and the discovery wiring on the Compose network; publish
   only through the proxy (step 4's override or firewall rules — the
   proxy alone does not close the direct host ports).
6. **Client setup (per user):** back up existing notes, log out,
   Settings → Customization → Servers, enter all four URLs (sync,
   auth, SSE, monograph), Test connection, Save; sign up on the new
   instance and restore the backup. Document that accounts do not
   migrate between backends. After the first account, set
   `DISABLE_SIGNUPS=true` in `.env` **and recreate the identity
   service** (`docker compose up -d --force-recreate identity-server`):
   the Compose file passes `DISABLE_SIGNUPS` through the service's
   `env_file`, so editing `.env` alone does not change the running
   container's environment and registration stays enabled.
7. **Upgrades/backups:** pull new images and recreate; back up the
   `dbdata` and `s3data` volumes (and `.env`).

## Recommendation

Keep issue 277 in Heretek-AI/ProxmoxVE as a Docker-Compose LXC/VM
installer script following upstream's self-hosting guide, citing this
assessment; do not add a Notesnook formula, standalone package, or
port reservation to this tap. Notesnook's server is a multi-service
Compose stack (MongoDB replica set, S3 attachments store, three
`.NET 9` servers binding `ListenAnyIP`, a monograph web app from the
clients monorepo, and a Docker-socket autoheal watcher) whose clients
require four separately reachable server URLs — none of which a
single loopback `180xx` Homebrew service can express.

The verdict would only change if upstream shipped a single-machine,
prefix-relocatable server (a loopback-bindable host knob, an embedded
or single-process store, no separate identity/SSE/monograph processes,
and published binary release assets). That is not the Notesnook
design assessed here (`notesnook-sync-server` `master`
`e90f4ed6d770…`, tag `v1.0-beta.54`; clients `streetwriters/notesnook`
GPL-3.0).
