# Glass Keep packaging assessment — BLOCKER (no formula)

> **Update (2026-12-16, wave54):** The previous-wave blocker below was
> superseded by a packaging decision that implements the two minimal
> source patches it identified as missing, rather than leaving issue 343
> unimplemented: `Formula/glass-keep.rb` applies a documented build-time
> patch to `server/index.js` so `API_HOST` (default `127.0.0.1`) selects
> the listen address instead of the hardcoded `0.0.0.0`, and removes the
> silent `"dev-secret-please-change"` JWT fallback so startup fails
> closed unless `JWT_SECRET` is set. The LXC installer keeps the LXC
> secret/probe/rollback contract and consumes the published standalone
> package. `llama-server` remains unbundled (note features work; AI
> questions report guidance until `LLAMA_SERVER_BIN` is set), and the
> standalone keg carries Node 24 requirements, mode-0700 SQLite state
> under `var/glass-keep`, and port `18065` (the next free live-census
> sequential tap port; the prior port 18055 census is historical). The
> assessment body below is preserved as the evidence record for why
> those patches and caveats are required.

Request: Heretek-AI/ProxmoxVE issue 343, "[Upstream request] Glass Keep"
(synced from community-scripts/ProxmoxVE discussion 8249 by @djafrika,
2 upvotes). The synced issue names no website or source repository and
gives no description beyond "I think this script needs a spotlight...";
the upstream discussion body supplies the website
<https://github.com/nikunjsingh93/react-glass-keep>. By that link the
product is **Glass Keep** (upstream: `nikunjsingh93/react-glass-keep`,
"Glass Keep is Keep Notes alternative using Glass design. Docker
Server, Tauri Clients and PWA", MIT, ~611 stars; latest release
`v1.0.22`, 2026-11-08).

Verdict: **BLOCKER — do not add a `Formula/glass-keep.rb`, a
`pkg/packages.json` entry, or a service port for this issue.** Two
tempting grounds are explicitly *not* blockers here: the source builds
with the ordinary npm/Vite path (the Dockerfile's builder stage is a
complete, reproducible recipe; §2), and the database is embedded
SQLite with an env-configurable path (§3). What blocks a formula is
that there is no genuine loopback path: the single server listener is
hardcoded to `app.listen(PORT, "0.0.0.0", ...)` in source, no host
environment variable is read anywhere in `server/`, and a live probe
with `HOST`/`API_HOST` set to `127.0.0.1` still listened on all
interfaces and answered on the LAN address (§3). The tap contract
requires every `service do` block to bind loopback on a reserved
18000–18099 port, and no formula here patches a hardcoded listen
address to invent that bind (the WeedingShare assessment, PR #233,
states the same rule). Compounding, the server silently signs tokens
with a shipped development secret when `JWT_SECRET` is unset or empty
(§4), and its headline local-AI feature depends on a Docker-only
pinned llama.cpp build plus a 533 MB first-use model download (§5).
No formula was written, and no port was reserved (§"Port check"). The
correct vehicle is a ProxmoxVE LXC installer using the pinned
official Docker image (§"Supported installer alternative").

## What Glass Keep is

A self-hosted, multi-user Google Keep-style notes app (Markdown,
checklists, images, tags, collaboration, admin panel, PWA) built with
Vite + React on the frontend and a single-file Express + SQLite API
(`server/index.js`, `better-sqlite3`) on the backend. The runnable
server unit serves the built frontend from `dist/` in production
(`NODE_ENV=production`) and the API under `/api/*` from the same
process and port. The Windows, macOS and Android apps are Tauri
**clients only** — upstream states repeatedly that a running Glass
Keep server is required and the clients do not install or run it —
so they are not formula targets; the server is the only candidate
unit, and it is what the upstream discussion requested as a ProxmoxVE
script. The tap contract this would have to satisfy is the usual one:
one prefix-relocatable keg, one loopback `service do` on a reserved
18000–18099 port from `scripts/port_registry.json` (which declares
`"bind_host": "127.0.0.1"`), state under `var/<formula>`, pinned
`url`/`sha256`, per `CONTRIBUTING.md`.

## Evidence

All upstream citations are against release `v1.0.22` (2026-11-08),
inspected via the GitHub API and a locally downloaded source tarball
(4.0 MB, sha256
`38a14b45f0f61de6c2e9de2ce01daf7918ba35023e8fa70ac4cdb9efc791d5da`),
plus a live server probe in isolated TMPDIR scratch (§3). The
`v1.0.22` GitHub release assets are client installers only
(Windows `.exe`, macOS `.dmg`, Android `.apk`, `SHA256SUMS.txt`) —
there is no server tarball. Docker Hub publishes the server image as
`nikunjsingh/glass-keep` with a version tag per release (`1.0.22`,
no `v` prefix, digest in §"Supported installer alternative").

### 1. Identity and supported server shape

- `package.json` (v1.0.22): name `liquid-keep`, `engines.node`
  `>=24 <25`; production dependencies include `express` ^4.22.3 and
  `better-sqlite3` ^13.0.3; scripts include `build` (`vite build`)
  and `api` (dev watch server on `API_PORT=8080`).
- The `Dockerfile` is upstream's supported server deployment: a
  three-stage build (pinned llama.cpp builder, Node 24 builder,
  Node 24 runtime) ending in `CMD ["node", "server/index.js"]`,
  `ENV API_PORT=8080`, `EXPOSE 8080`. The README's Docker and
  docker-compose examples publish `8080:8080` and mount a host data
  directory at `/app/data`.
- The same Dockerfile builder stage defines a complete non-Docker
  production build: `npm ci`, copy `src`/`public`/`server`,
  `npm run build` (Vite), `npm prune --omit=dev`, then run
  `node server/index.js` with `NODE_ENV=production` serving `dist/`.
  A formula could reproduce those steps with the tap's npm fetch
  hardening; this is configuration of upstream's own recipe, not
  machinery invention.

### 2. Build shape (explicitly not the blocker)

- The lockfile (`package-lock.json`, 344 KB) pins the full tree;
  `npm ci` in the probe installed 158 production packages cleanly
  (Node 24.24.0, `--omit=dev`), and `better-sqlite3` loads and
  answers queries (its install script builds/loads the native
  binding). Node 24 is available in the tap as `node@24`.
- Dev-only weight exists (`@tauri-apps/cli`, `@playwright/test`,
  ESLint, Vite) but is pruned after the frontend build, exactly as
  upstream's builder stage does.
- State location is env-configurable: `DB_FILE` (or `SQLITE_FILE`)
  overrides the default `server/data.sqlite` beside the code
  (`server/index.js:54-57`), so a keg could point the database at
  `var/glass-keep/notes.db` with no patch. The AI model cache
  likewise sits beside the database or at `AI_CACHE_DIR` (§5).

### 3. No loopback path — the listen host is hardcoded (blocker)

- The only server listener in the tree is
  `app.listen(PORT, "0.0.0.0", ...)` (`server/index.js:1211`), with
  `PORT` from `API_PORT`/`PORT` env (`server/index.js:21`,
  default 8080). A search of `server/` for any host variable
  (`HOST`, `API_HOST`, `LISTEN_HOST`, …) finds none: the complete
  env surface is `API_PORT`, `PORT`, `NODE_ENV`, `DB_FILE`,
  `SQLITE_FILE`, `JWT_SECRET`, `JWT_TTL`, `INITIAL_ADMIN_*`,
  `ALLOW_REGISTRATION`, `ADMIN_EMAILS`, `TRUST_PROXY`,
  `AI_CACHE_DIR`, `AI_IDLE_SECONDS`, `AI_THREADS`,
  `LLAMA_SERVER_BIN`. The port is configurable; the bind address is
  not.
- **Verified live (2026-12-16):** the pinned tree was installed in
  isolated TMPDIR scratch (`npm ci --omit=dev`, Node 24) and run
  with `HOST=127.0.0.1 API_HOST=127.0.0.1 API_PORT=18255`
  (scratch port; §"Port check"), `NODE_ENV=development`, a throwaway
  `DB_FILE`, `JWT_SECRET`, and the required initial-admin variables.
  It logged `API listening on http://0.0.0.0:18255`, `ss` showed
  `LISTEN 0.0.0.0:18255`, `/api/health` returned
  `{"ok":true,"env":"development","version":"1.0.22"}` on loopback,
  and the same request **succeeded via the host's LAN address** —
  the process is reachable from the network exactly as a Dockerised
  `8080:8080` publish intends, and no env knob changes that.
- **Tap contrast, stated honestly.** `bluesky-pds`, `gamevault`
  (`app.listen(port)`, always `0.0.0.0`) and `photoview` shipped in
  earlier waves despite binding all interfaces, with registry notes
  and caveats requiring a TLS reverse proxy and/or host firewall.
  Glass Keep has the same shape as `gamevault` (a port env knob, a
  hardcoded all-interfaces bind), so this assessment does not claim
  a loopback-less formula is *impossible* in the abstract — it
  records that (a) the current `CONTRIBUTING.md` service contract
  says every service block **must bind loopback**, (b) the wave
  instruction for this leaf was to build only with a genuine
  loopback path, and (c) the one-line source patch
  (`"0.0.0.0"` → `"127.0.0.1"` in `install`) has no precedent in
  this tap — the WeedingShare assessment (PR #233, same wave)
  rejected the identical move for a hardcoded `UseUrls("http://*:5000")`,
  noting there is no anchored declaration for
  `test_formula_ports_match_port_registry` to agree with beyond the
  port env. This product is also a worse candidate for the
  old 0.0.0.0-with-caveats shape than a single-admin tool: it is a
  multi-user authenticated notes service, so an all-interfaces
  listener with the §4 default secret is a network-exposed credential
  system by default. Rewriting the bind by patch is precisely the
  deployment upstream does not define.

### 4. Secrets and first-boot shape (compounding)

- `JWT_SECRET` defaults in source to the literal
  `"dev-secret-please-change"` (`server/index.js:25`), with an
  upstream comment recording the intent to preserve signing behavior
  on installations *without* an explicit secret. The fallback is
  silent: unset **or empty** (`JWT_SECRET=""`, as in upstream's own
  compose sample with `${JWT_SECRET:-}`) yields the publicly known
  secret, so every deployment token is forgeable by anyone who has
  read the source. Unlike `pgbackweb` — whose binary exits when its
  required variables are unset — Glass Keep starts happily on this
  default. A keg would have to invent a launcher guard that refuses
  to start without a strong secret; that is tap machinery upstream
  neither defines nor tests, and it exists only to paper over §3's
  all-interfaces exposure.
- First boot is otherwise sound: on an empty user table the server
  **throws** unless `INITIAL_ADMIN_USERNAME` and a 12+-character
  `INITIAL_ADMIN_PASSWORD` are supplied (`server/index.js:269-274`),
  and logs that the password must be removed from the environment
  after setup. There are no default credentials. As with
  `pgbackweb`, these could be supplied through the per-service
  `brew services` env file in caveats — no objection there; the
  objection is the silent JWT fallback above.

### 5. The local-AI subsystem is Docker-shaped (compounding)

- The headline "Private AI Assistant" needs a `llama-server`
  executable from a **pinned llama.cpp commit**
  (`620d2225cc436ab0b001e3200e590e3b286ef9ab`) that the Dockerfile
  downloads as a tarball (no checksum in the `RUN curl … | tar`
  step) and cross-builds with CMake/Ninja per architecture, then
  installs at `/opt/llama/llama-server` with
  `LLAMA_SERVER_BIN=/opt/llama/llama-server`,
  `LD_LIBRARY_PATH=/opt/llama`, and shipped license texts. Outside
  Docker the default binary path is `/usr/local/bin/llama-server`
  (`server/ai-runtime.js:21`) and upstream's local-AI guide tells
  non-Docker developers to build that pinned llama.cpp themselves.
- On first AI use the server downloads a **532,517,120-byte**
  Qwen3.5-0.8B GGUF from Hugging Face into `ai-models` beside the
  database, verifying the pinned revision and SHA-256 in
  `server/ai-model.json` before loading. The runtime download is
  upstream-designed and verified; it is not a bottle blocker by
  itself, but no Homebrew bottle can contain a 533 MB
  download-on-first-question payload honestly as a mere dependency.
- Upstream documents that ordinary note features work without
  `llama-server` (an AI question reports installation guidance), so
  a keg could ship with AI degraded — the `photoview`/`darktable-cli`
  precedent. But that ships a headline feature dead, to save
  reproducing a pinned cross-architecture C++ build that upstream
  only defines inside its Dockerfile. (The AI worker itself is
  well-behaved: it binds an ephemeral **loopback** port with a
  random API key, `server/ai-runtime.js:59-64` — internal plumbing,
  not the §3 problem.)

### 6. Repacking the Docker image is not a formula path

Upstream's supported server artifact is the Docker image
(§1); the GitHub release ships clients only. There is no tap
mechanism or precedent for repacking a third-party image into a
keg, and the image's runtime assumptions (`/opt/llama`,
`LLAMA_SERVER_BIN`, `EXPOSE 8080`, `/app/data`) are container-shaped.
The pinned image is the installer alternative below.

## Port check (no port reserved)

Live census on 2026-12-16: `origin/main`'s
`scripts/port_registry.json`, every pushed `origin/feat/*` branch
registry, and every open PR head registry of
Heretek-AI/homebrew-tap were parsed. On `main` the top of the range
is 18044 kanidm, 18045 prefetcharr (merged #226), 18053 hickory-dns
and 18054 photoview. Open branches claim 18040 keila (#207), 18041
claper (#209), 18042 taggarr (#208), 18043 error-pages (#222), 18046
whisper-asr-webservice (#223), 18047 soularr (#224), 18049
stremio-service (#229), 18050 itop (#228), 18051 get-iplayer (#227)
and 18052 redmine (#230). **No pushed registry claims any port
≥18055**, so the first free sequential port at or above the wave
floor 18055 is **18055** — the same unreserved candidate the
m3u-editor (PR #231), enshrouded-server (PR #232) and weedingshare
(PR #233) assessments recorded without reserving. Nothing is
reserved here: registering 18055 for a service that cannot bind
loopback would only block the range, and concurrent unpushed wave
leaves were observed targeting 18055 locally (a bookshelf registry
edit and an overtalkerr live probe on this host), so a future
genuine formula attempt **must recompute the first free port** when
in-flight renumbering settles rather than trusting this number.

## Supported installer alternative (ProxmoxVE, not Homebrew)

No installer exists yet for this issue: code searches of both
`Heretek-AI/ProxmoxVE` and `community-scripts/ProxmoxVE` for
`glass-keep`/`glasskeep` return zero hits (2026-12-16), and upstream
has no community script — discussion 8249 is a request, not a
script. The correct resolution of issue 343 is a new ProxmoxVE LXC
installer following upstream's documented Docker deployment,
hardened as follows:

1. **Shape:** Debian LXC (or VM) with Docker, running upstream's
   single-image server pinned by digest, never the floating
   `latest` upstream's README uses:
   `nikunjsingh/glass-keep:1.0.22` @
   `sha256:10839423d8edf1a96335cc3baf7703464dae13dbdaeb38b1e39475babd4a4683`
   (Docker Hub tag `1.0.22`, pushed 2026-11-08; `latest` pointed at
   the same digest at assessment time). One service; API and web UI
   share `API_PORT=8080` inside the container.
2. **Secrets before first start:** generate a strong `JWT_SECRET`
   (never unset or empty — both silently fall back to the shipped
   development secret, §4) and set `INITIAL_ADMIN_USERNAME` /
   `INITIAL_ADMIN_PASSWORD` (12+ characters) via an installer env
   file (mode 600). Set `ALLOW_REGISTRATION=false` unless open
   signup is intended. **Remove `INITIAL_ADMIN_PASSWORD` after the
   first boot** (upstream logs this; the variables are ignored once
   accounts exist, but the secret should not linger in the env).
3. **Data:** bind-mount a persistent host directory at `/app/data`
   (`DB_FILE=/app/data/notes.db`); the AI model cache
   (`ai-models/`, ~533 MB after first AI question) lands beside the
   database in the same volume. Back up the whole volume —
   database, SQLite sidecars and model cache together.
4. **Exposure:** the container listens on all interfaces by design
   (§3), so the installer must decide exposure deliberately: publish
   only on the LAN/bind address the LXC actually serves, and front
   it with the operator's TLS reverse proxy for anything beyond
   that, setting `TRUST_PROXY=1` when proxied (upstream's documented
   variable for Nginx Proxy Manager setups). Do not publish the
   llama.cpp worker — it is internal loopback-only by design and
   needs no port mapping.
5. **Updates:** pull the next pinned `1.0.22`-style tag by digest,
   recreate the container against the same `/app/data` volume, and
   update the Tauri/PWA clients separately from the GitHub release.
   Keep the data volume across upgrades; upstream's updating guide
   is a hard refresh after recreating.

## What would change this verdict

A tagged upstream release that honors a host variable in
`server/index.js` (for example `API_HOST`/`HOST` passed to
`app.listen`, or a loopback default) — demonstrated by the same
live probe showing `LISTEN 127.0.0.1:<port>` and LAN-address refusal
— would remove the blocker. The formula then becomes mechanical
and precedented: pinned `v1.0.x` tarball, `node@24`,
hardened `npm ci`, Vite build, prune to production deps,
`API_PORT=18055` (or the recomputed first-free port) and
`DB_FILE` under `var/glass-keep/` via the launcher/service env,
`INITIAL_ADMIN_*` and a mandatory `JWT_SECRET` through the
per-service `brew services` env file (with the §4 silent-default
caveat stated or guarded), and an explicit decision on shipping
without `llama-server` (AI degraded, documented) versus reproducing
the pinned llama.cpp build. Until upstream ships that knob, a
loopback Glass Keep service in this tap would be a patched fork of
the listen call, not a packaging of the assessed release.

## Verification performed

- Issue and upstream discussion read
  (`gh issue view 343 --repo Heretek-AI/ProxmoxVE`; discussion 8249
  via the GitHub API — the discussion, not the synced issue, names
  the upstream repository).
- Upstream identity, license, releases and assets via the GitHub
  API (`nikunjsingh93/react-glass-keep` v1.0.22); Docker Hub tag
  and digest via the Hub API.
- Pinned v1.0.22 tarball downloaded in isolated TMPDIR; sha256
  recorded above; `server/index.js`, `server/ai-runtime.js`,
  `server/ai-model.json`, `package.json`, `Dockerfile`,
  `docs/local-ai.md` and the README Docker section read at the
  pinned tree.
- Live probe (2026-12-16): `npm ci --omit=dev` on Node 24 in
  scratch, server spawned with host env vars set to `127.0.0.1`;
  `ss` showed `0.0.0.0` listen and the LAN address answered
  `/api/health` (version 1.0.22). Probe process terminated.
- Port census: `origin/main`, all pushed `origin/feat/*` registries
  and all open-PR head registries parsed from
  `scripts/port_registry.json`; no claim ≥18055; nothing reserved.
- No formula, registry, pins, README or test changes are proposed
  by this assessment; the only tap change is this document.

Not verified: a full production Vite build of the pinned tree (the
builder-stage recipe was read, and production `npm ci` was run, but
`npm run build` was not executed — it is not needed to decide the
loopback question, and a future formula attempt must still run the
full `brew install`/`brew test` loop), and the Docker image itself
was not pulled or run (the installer alternative is upstream's
documented deployment, cited from its Dockerfile/README/Hub
metadata).
