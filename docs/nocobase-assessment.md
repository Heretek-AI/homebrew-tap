# NocoBase packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 302, "[Upstream request] Nocobase"
(synced from community-scripts/ProxmoxVE discussion 6375, upvotes: 2).
The issue names no website or source repository; by its description
("Similar to Nocodb but more features and functions to support API")
the product is **NocoBase** (upstream: `nocobase/nocobase`, "the
open-source platform for building, running, and evolving business
systems", <https://www.nocobase.com>), assessed at latest stable
release `v2.2.53` (2026-11-25).

Verdict: **BLOCKER — do not add a `Formula/nocobase.rb`, a
`pkg/packages.json` entry, or a service port.** This is not the usual
multi-service Compose verdict, and two tempting grounds are explicitly
*not* blockers here: an operator-supplied database is precedented in
this tap (§3), and the gateway can bind loopback and serve the UI
standalone under a single process (§2). What blocks a formula is the
combination in §§1–2 and 4: upstream ships no pinned production
artifact a bottle can be built from (the GitHub release has zero
assets; the supported production install is an npm-scaffolded app
resolved with floating dependencies and no shipped lockfile, while
the lockfile-pinned monorepo source build is the path upstream
explicitly recommends *against* for production), the supported
runtime is image machinery (`pm2-runtime` supervision plus an
entrypoint-generated nginx configuration plus DB-client/LibreOffice
payloads serving preset plugins) that a keg would have to invent or
replace, and the product license is a custom text that cannot be
represented honestly in a formula `license` field. Compounding the
verdict, upstream's own ProxmoxVE installer for this exact issue
already exists and is the correct vehicle (§"Supported installer
alternative"). No formula was written, and no port was reserved.

## What NocoBase is

NocoBase is a Node.js (>= 22) no-code/low-code platform for building
business systems (data models, pages, workflows, permissions) with a
TypeScript monorepo server (`packages/core/server`, Sequelize-based
`packages/core/database`), ~110 first-party plugins under
`packages/plugins/@nocobase/*`, and two web clients (legacy client and
client-v2). It is not a single static binary: the runnable unit is a
scaffolded application directory (template + `node_modules` +
`storage/` + `.env`) started with `yarn start`. The upstream issue
asks for a self-hosted ProxmoxVE service; that is the deployment this
assessment evaluates against the tap contract (one prefix-relocatable
keg, one loopback `service do` on a reserved 18000–18099 port, state
under `var/<formula>`, pinned `url`/`sha256`, per `CONTRIBUTING.md`).

## Evidence

All upstream citations are against the pinned `v2.2.53` tree (source
tarball 43,388,019 bytes, sha256
`5e07459250d8a7efd2bcbc4b02e914a44a47eeca85d7cd87d695cbfc1fa489ae`,
downloaded and inspected locally), plus the live GitHub/npm metadata
and a scaffold probe (§1) on 2026-12-15.

### 1. There is no pinned production artifact to bottle

- **The release publishes no assets.** `gh release view` and the API
  for `v2.2.53` (the latest non-prerelease release) list zero assets.
  There is no prebuilt archive to pin with a `sha256`, the artifact
  this tap's bottleable-defaults rule prefers (`CONTRIBUTING.md:28`:
  every source URL pinned; prefer a pinned upstream prebuilt archive).
- **The supported production installs are Docker and
  `create-nocobase-app`.** `docs/docs/en/get-started/deployment/production.md`
  in the `v2.2.53` tree: "we recommend deploying with Docker. If your
  system environment cannot use Docker, you can also deploy using
  create-nocobase-app", and ships the warning: "It is not recommended
  to deploy directly from source code in a production environment.
  The source code has many dependencies, is large in size, and a full
  compilation has high CPU and memory requirements." The git-source
  guide repeats it in step 6: "Production environment (not
  recommended) … It is not recommended to deploy from source in a
  production environment."
- **The monorepo source build is the only lockfile-pinned path, and
  it is the not-recommended one.** The tarball carries a 1,661,154-byte
  `yarn.lock` and 159 workspace `package.json` files under
  `packages/`; `yarn build` (`packages/core/cli-v1/src/commands/build.js`)
  compiles every package (server `lib/` plus both clients) before
  `yarn start` will run, and the git guide budgets "more than ten
  minutes" for `yarn install --frozen-lockfile` alone. A keg built
  this way is the whole monorepo tree (workspace symlinks, `storage/`,
  root `.env`) after a full compile upstream tells production users
  not to do. That is a documented target-gap build in none of this
  tap's senses; it is upstream's development checkout.
- **The production scaffold floats.** `create-nocobase-app@2.2.53`
  (the generator the Dockerfiles and docs use) templates an app whose
  root `package.json` depends on floating ranges (`pm2` `^7.0.0`,
  `mysql2` `^3.14.0`, `mariadb` `^2.5.6`, `pg` `^8.14.1`, …) plus the
  one exact pin the generator writes, `"@nocobase/app": "2.2.53"`.
  The template ships **no `yarn.lock`** (verified in both the npm
  tarball and a generated app, below), so `yarn install --production`
  resolves every transitive dependency — hundreds of packages under
  the ~100 exact-pinned `@nocobase/*` preset plugins
  (`@nocobase/preset-nocobase@2.2.53` alone declares 104
  dependencies) — fresh at build time. Upstream's own image builds
  accept this: `docker/nocobase/Dockerfile-full:3` defaults
  `CNA_VERSION=latest`, and the root `Dockerfile` scaffolds with an
  unpinned `yarn create nocobase-app`. The `build-docker.yml`
  workflow pins `CNA_VERSION` only for the `-full` Docker image.
- **Tap contrast.** Every accepted Node formula here installs from a
  lockfile shipped in its pinned tarball: `pnpm install
  --frozen-lockfile` (`bluesky-pds`, `gamevault`,
  `mermaid-live-editor`), `npm ci` (`phanpy`, `fider`'s UI builder),
  Cal.com's frozen workspace install. A NocoBase formula's pinned
  `url`/`sha256` could pin at most the generator/template; the
  1.1 GB `node_modules` tree (§1 probe) would be re-resolved on every
  bottle build, backfill included, from whatever the npm registry
  serves that day. The `yarn.lock` a build generates is a build-time
  artifact with no upstream URL or digest to pin it by — this tap
  has no mechanism (and no precedent) for vending one.
- **Probe (2026-12-15, host Node v26.15.0, yarn 1.22.22, TMPDIR
  scratch):** `npx create-nocobase-app@2.2.53 my-nocobase-app
  --skip-dev-dependencies -a -d postgres -e APP_ENV=production
  --empty-key` generated the app in 25 s with no pre-existing
  `yarn.lock`; `yarn install --production` then succeeded in 298 s
  producing a 1.1 GB `node_modules` (551 top-level entries, 123
  `@nocobase/*` packages), a generated 286.7 KB `yarn.lock` (893
  version entries) whose resolutions are whatever the registry
  served that day, and exactly four `.node` payloads
  (`@napi-rs/canvas` gnu/musl, `@nocobase/license-kit` gnu/musl).
  `@nocobase/app` itself arrives prebuilt (38 MB, `lib/index.js` and
  `dist/client/` present) — the scaffold path needs no compile,
  which is precisely why its only defect is float, and why Cal.com's
  180-minute pinned-build precedent does not rescue it: Cal.com
  floats nothing. The probe stopped at install; no boot was
  attempted, and none is needed for the verdict (§2 concedes the
  runtime shape honestly).

### 2. The supported runtime is image/entrypoint machinery, not a foreground server

Conceded first, because the precedents are real: the gateway binds
where it is told (`packages/core/server/src/gateway/index.ts:132`
defaults host `0.0.0.0`, `:737` resolves
`startOptions.host || process.env.APP_HOST || '0.0.0.0'`, `:876`
`listen(this.port, this.host)`; `APP_PORT` likewise), it can serve
the client itself (`handler(..., public: <app>/dist/client)` with
SPA rewrites, including the standalone-no-nginx asset mapping at
`:564`), and supervising an nginx frontend plus a backend from one
launcher is precedented (`openregex`, `dasharr`). A loopback
`127.0.0.1:<180xx>` service is therefore *expressible*. What a keg
cannot express without inventing machinery is upstream's supported
production runtime:

- **Process supervision is pm2, by default.** `yarn start` runs
  `packages/core/cli-v1/src/commands/start.js`, whose default
  `launchMode` is `pm2` (`:128`): the foreground-parent is
  `pm2-runtime` supervising the compiled `lib/index.js`, with
  `PM2_HOME`/IPC-socket files under the app storage tree
  (`deleteSockFiles`, `util.js` `generatePm2Home`), an IPC socket
  server for CLI passthrough (`gateway/ipc-socket-server.ts`), and
  a `--daemon` pm2 mode. The only non-pm2 path is the undocumented
  `APP_LAUNCH_MODE` environment bypass falling through to a bare
  `node lib/index.js` (`start.js:128-149`). No formula in this tap
  embeds pm2 as its service supervisor; the alternative is relying
  on an undocumented env knob in upstream's CLI.
- **Production static serving is an entrypoint-generated nginx
  config.** Both Dockerfiles' `docker-entrypoint.sh` sequence is:
  `yarn nocobase postinstall` → `db:auth` → `generate-instance-id`
  → `create-nginx-conf` → start nginx → run `storage/scripts/*.sh`
  → `yarn start --quickstart` (which also `downloadPro()`s, `:59`).
  The generated config (`packages/core/cli-v1/nocobase.conf.tpl`)
  is a system nginx server block: `listen 80;`, `access_log
  /var/log/nginx/nocobase.log`, `include /etc/nginx/mime.types;`,
  the legacy client served by `alias …/dist/client/` with
  `auth_request` legacy-file guards, and only the v2 client, `api/`,
  `ws` and `files/` proxied to `127.0.0.1:{{apiPort}}`. The `.env`
  template states the consequence plainly: with `APP_ENV=production`
  the app port alone shows "Not Found" and nginx is recommended to
  proxy static files. Rendering a keg-local equivalent means
  rewriting that template (tap precedents render their own nginx
  configs for phanpy/mermaid/openregex — but those are single-page
  static/app shells, not this auth-guarded split of two clients,
  plugin statics, uploads and well-known discovery routes) and
  re-implementing the entrypoint's first-boot sequencing
  (instance-id generation, db auth check, plugin symlink sync,
  storage scripts) inside a launcher lifecycle upstream does not
  define outside its image.
- **The full image carries payloads serving preset plugins.**
  `Dockerfile-full`'s runtime installs nginx, `postgresql-client-16`
  and `-17`, copies `mysql`/`mysqldump` out of `mysql:8.0.39`,
  downloads LibreOffice (for `@nocobase/plugin-file-previewer-office`,
  a preset plugin) and Oracle Instant Client 19.25 (for
  Oracle-backed data sources), plus CJK fonts. The slim root
  `Dockerfile` runtime likewise installs nginx, PG 16/17 clients
  and the MySQL client binaries (used by the preset backup
  plugins). Omitting these degrades preset features (other tap
  formulas omit upstream workers the same way — compounding, not
  decisive alone); bundling a LibreOffice + Oracle client + two
  database-client generations into a bottle is not a keg shape this
  tap has any precedent for.

### 3. Database: external is precedented and is not the blocker — but it is mandatory and first-boot-gated

The scaffold/git prerequisites allow only PostgreSQL 10+,
MySQL 8.0.17+ or MariaDB 10.9+ (`installation/create-nocobase-app.mdx`,
`installation/git.mdx`); `checkDBDialect`
(`packages/core/cli-v1/src/util.js:773-776`) throws when
`DB_DIALECT` is unset; and the generated production install contains
no `sqlite3`/`better-sqlite3` driver (probe, §1), although a sqlite
dialect exists in `packages/core/database` and a
`docker/app-sqlite` Compose variant exists. So the honest tap paths
are operator-supplied PostgreSQL/MySQL/MariaDB — precedented by
`fider`, `cal-com`, `lemmy` and `pgbackweb`, and not a blocker.
First boot is nevertheless a gated operator sequence, documented
honestly in caveats were a formula ever revisited:
`yarn nocobase install --lang=en-US` creates the schema and seed
data; `APP_KEY` (and `ENCRYPTION_FIELD_KEY` in the Compose variant)
must be operator-generated and stable; `INIT_ROOT_*` seeds the first
administrator (`admin@nocobase.com`/`admin123` in templates — must be
changed); the PostgreSQL Compose variant starts the server with
`wal_level=logical`; storage (`DB_STORAGE`, uploads, plugins,
pm2/IPC state) lives under the app's `storage/` tree (`STORAGE_PATH`
can relocate it, as the community installer does). None of this is
disqualifying; all of it belongs to an installer-shaped first boot,
which is where upstream puts it (below).

### 4. The license cannot be represented honestly in a formula

GitHub reports the repository license as `NOASSERTION`/`Other`.
`LICENSE.txt` (updated 2026-02-24) is a custom NocoBase License
Agreement that incorporates Apache-2.0 but provides that its
supplementary terms prevail on inconsistency (§4.2), including:
no removal of NocoBase branding/version/license information from
the interface (§5.2), **no providing to the public any no-code/
low-code/AI SaaS/PaaS product using the software, original or
modified (§5.4)**, and a three-tier commercial edition above the
community edition (§§6–7). Against that, `package.json` and every
npm package declare plain `Apache-2.0`, while source-file headers
(e.g. `start.js:6`) claim dual "AGPL-3.0 and NocoBase Commercial
License" — three conflicting signals for the same code. A formula
`license "Apache-2.0"` would misstate the governing terms;
`:cannot_represent` exists in this tap (Cal.com's `ee/` subset,
`Formula/cal-com.rb`), but in Sim Studio's assessment sense the
difference matters: there a separable `ee/` tree carried the
restriction, whereas here the *entire product* — kernel and the
~110 preset plugins, including the native `@nocobase/license-kit`
payload the production install itself ships (probe, §1) — is under
the custom text, with a field-of-use SaaS prohibition a public
GHCR bottle cannot police downstream. Cited as compounding, not as
the sole verdict: §§1–2 already reject the bottle; the license
removes the "just declare Apache-2.0 and ship the scaffold" shortcut
someone might propose to escape §1.

### 5. Deployment shape the upstream installer assumes

`production.md` warns that independent NocoBase services must use
distinct hostnames (cookies are per-hostname, shared across ports),
so a deployment is hostname-per-instance behind a TLS proxy, not
"one more loopback port on the shared host name". That is
caveat-level guidance for a proxy-fronted service — precedented
here — and is recorded for the installer alternative below rather
than counted as a blocker.

## Loopback paths considered and rejected

- **Scaffolded-app keg (`create-nocobase-app@2.2.53` +
  `yarn install --production` + external PostgreSQL + loopback
  `APP_HOST`/`APP_PORT`):** the closest viable shape, and the one
  the probe exercised. It fails the tap's pinned-build contract
  (§1: no shipped lockfile; floating resolution at bottle-build
  time), requires pm2-runtime supervision or the undocumented
  `APP_LAUNCH_MODE=node` bypass plus entrypoint-equivalent
  first-boot/nginx sequencing (§2), and carries the §4 license.
  It works — as an LXC installer. Upstream's own community script
  below is exactly this shape under systemd.
- **Monorepo source-build keg (`yarn install --frozen-lockfile` +
  `yarn build` from the pinned tarball):** lockfile-pinned, but it
  is the production path upstream explicitly recommends against
  (§1), needs a full 159-package compile of server plus two
  clients, and stages a development checkout (workspace symlinks,
  root `.env`, in-tree `storage/`) as a keg. Rejected as a bottle
  path; upstream directs production to Docker/scaffold.
- **SQLite-embedded keg:** no documented scaffold path, no sqlite
  driver in the production dependency tree (probe), and
  `DB_DIALECT` is required explicitly. The `docker/app-sqlite`
  variant is an image convenience, not a supported bare-metal mode.
  Rejected — it would be inventing a deployment upstream does not
  support.
- **External-DB single-binary framing:** there is no single binary;
  §3's database requirement is precedented and is not what rejects
  this path — §§1, 2 and 4 are.

## Port check (no port reserved)

Live registry on `origin/main` (`scripts/port_registry.json`, after
fetch 2026-12-15): 18001 gufo, 18003 gufo-ds41, 18005 project-maya,
18010 kyojin, 18011 hipfire, 18015 pgbackweb, 18016 whishper,
18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab, 18020 cal-com,
18021 openregex (18022 is its internal backend), 18023 peergos,
18024 gamevault, 18025 yac-reader-library, 18026 fider, 18027 stump,
18029 mermaid-live-editor, 18032 phanpy, 18036 lemmy, 18039 nutify,
18044 kanidm, 18053 hickory-dns, 18054 photoview. Open PR heads
claim the rest of the sequential chain: 18028 photo-gallery (#184),
18030 dasharr (#191, 18031 internal backend), 18033 mybibliotheca
(#206), 18034 icecast (#197), 18035 rybbit (#199, internal
18037/18038), 18040 keila (#207), 18041 claper (#209), 18042 taggarr
(#208). Against that live census (every remote branch's registry,
formula and `pkg/packages.json` grepped for `18043`: no claim), the
first free sequential tap-facing port at assessment time is
**18043**. Nothing is reserved here: registering a port for a
non-existent loopback service would only block the range, and a
future genuine candidate must recompute the first free port once
in-flight renumbering settles.

## Supported installer alternative (ProxmoxVE, not Homebrew)

This issue already has its upstream vehicle: community-scripts
merged `ct/nocobase.sh` + `install/nocobase-install.sh` for NocoBase
(PR #19177, Nov 2026; Node 22→24 bump #19194). A code search of
`Heretek-AI/ProxmoxVE` returns zero NocoBase hits — the fork has not
synced it. The correct resolution of issue 302 is to sync/port that
installer into Heretek-AI/ProxmoxVE, hardened as follows:

1. **Sync/port the upstream pair** (`ct/nocobase.sh`,
   `install/nocobase-install.sh`) keeping its shape: Debian 13 LXC
   (2 CPU / 2048 MB RAM / 8 GB disk upstream), Node 24 + yarn 1.22,
   PostgreSQL 17 in the LXC with a `nocobase` database/user.
2. **Pin the version.** Upstream defaults
   `NOCOBASE_VERSION="${var_appversion:-latest}"` and its update
   path reads `npm view @nocobase/app version`; a Heretek port
   should default to a pinned release (e.g. `2.2.53`) and pass it
   to `create-nocobase-app@<version>` explicitly.
3. **Configure secrets before first start:** scaffold with
   `-d postgres`, write `/opt/nocobase_data/.env` (mode 600) with a
   generated `APP_KEY` (`random_password 64` upstream), the
   provisioned `DB_*` values, `APP_ENV=production`, and
   operator-supplied `INIT_ROOT_EMAIL`/`INIT_ROOT_PASSWORD` (never
   leave `admin123`); change the seeded password after first login
   regardless.
4. **Install and initialise:** `yarn install --production`, then
   `yarn nocobase install --lang=en-US` (schema + seed data), with
   `storage/` symlinked/relocated to the data directory as upstream
   does (`STORAGE_PATH` + `.env` symlink).
5. **Restrict then expose:** upstream's systemd unit runs
   `yarn start` on all interfaces at `APP_PORT=13000`. Before first
   start, set `APP_HOST=127.0.0.1` (supported, §2) or firewall
   13000 to the proxy host, and front the service with the existing
   TLS reverse proxy on its **own hostname** (§5) — never expose
   multiple NocoBase instances by port on one hostname.
6. **Operate:** upgrades via the script's `update_script` shape
   (`npm pkg set dependencies.@nocobase/app=<pinned>`, `yarn
   install --production`, `yarn nocobase upgrade --skip-code-update`);
   back up the PostgreSQL database and the storage directory
   (`uploads/`, plugin data) together.

The Docker Compose variant (`docker/app-postgres` in the `v2.2.53`
tree: pinned `nocobase/nocobase:<tag>` — not `latest` — plus
`postgres` with `wal_level=logical`, generated `APP_KEY`/
`ENCRYPTION_FIELD_KEY`, `./storage:/app/nocobase/storage`, host
port rebound to loopback behind the same proxy) is an equally
supported VM-shaped alternative.

## Recommendation

Keep Heretek-AI/ProxmoxVE issue 302 as a ProxmoxVE LXC installer —
syncing upstream community-scripts' existing `ct/nocobase.sh` pair
with the pinning/hardening above — citing this assessment; do not
add a NocoBase formula, standalone package, or port reservation to
this tap. NocoBase's supported production paths are a Docker image
and a floating npm scaffold (§1) supervised by pm2-runtime behind
an entrypoint-generated nginx config with image-bundled
LibreOffice/Oracle/DB-client payloads (§2), under a custom license
whose prevailing terms are not SPDX-representable (§4) — none of
which a pinned, relocatable Homebrew bottle can express without
vendoring a lockfile upstream does not ship and re-implementing
the image entrypoint in a launcher.

The verdict would only change if upstream shipped a pinned
production artifact for the scaffolded app (a lockfile-bearing
release tarball with a digest), a documented non-pm2 foreground
server mode, and an SPDX-representable license for the community
product — at which point the fider/cal-com pattern (single gateway
process + external PostgreSQL + `.env` via the brew-services env
file + `yarn nocobase install` in caveats) would apply, on the
then-first-free sequential port (18043 at assessment time).

## Verification performed

- Read issue 302, this tap's `AGENTS.md` and `CONTRIBUTING.md`, the
  `runtime-packaging-review` skill, and the `pgbackweb` formula as
  the external-DB/service exemplar.
- Queried upstream `nocobase/nocobase` (latest release `v2.2.53`,
  zero assets; license `NOASSERTION`; default branch `v3`) and the
  npm metadata for `@nocobase/app@2.2.53`,
  `create-nocobase-app@2.2.53` and `@nocobase/preset-nocobase@2.2.53`
  via the GitHub/npm APIs.
- Downloaded the `v2.2.53` source tarball (43,388,019 bytes, sha256
  above) and inspected both `Dockerfile`s, the
  `docker/app-{postgres,mysql,mariadb,sqlite}` Compose variants,
  `.env.example` and `LICENSE.txt` vs `package.json`, the
  production/git/create-nocobase-app installation docs, cli-v1
  `start`/`build`/`create-nginx-conf` and the `nocobase.conf.tpl`
  template, the gateway's `APP_HOST`/`APP_PORT`/static-serving
  code, and `util.js` env/`checkDBDialect` handling.
- Ran the scaffold probe in isolated TMPDIR scratch (generation
  25 s; `yarn install --production` 298 s → 1.1 GB `node_modules`,
  551 top-level / 123 `@nocobase/*` packages, generated 286.7 KB
  `yarn.lock` with 893 entries, four `.node` payloads, no sqlite
  driver); no boot attempted (see §1).
- Checked the tap port registry live against `origin/main` and
  every open PR branch (#184/#191/#197/#199/#206/#207/#208/#209),
  including internal-port claims (18022, 18031, 18037/18038) and a
  repo-wide `18043` grep across remote branches: first free
  sequential port is 18043, and nothing was reserved.
- Fetched upstream community-scripts' `ct/nocobase.sh` and
  `install/nocobase-install.sh` (PRs #19177/#19194) and confirmed
  `Heretek-AI/ProxmoxVE` has no NocoBase script yet (code search:
  0 hits); confirmed no partial prior work existed on
  `feat/nocobase-standalone` (clean tree at `origin/main`) and no
  `nocobase` string anywhere in this tap before writing.
