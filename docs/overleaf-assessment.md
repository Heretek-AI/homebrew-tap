# Overleaf packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 363, "[Upstream request] Overleaf"
(synced from community-scripts/ProxmoxVE discussion 8699, upvotes: 1).
The issue names no website or source repository and says only that
Overleaf is "a great tool for those who wants to build their resume or
make their own business card or to write their thesis". The product is
**Overleaf Community Edition (CE)** — upstream `overleaf/overleaf`
("A web-based collaborative LaTeX editor", AGPL-3.0), operated through
the **Overleaf Toolkit** (`overleaf/toolkit`), assessed live on
2026-12-16.

Verdict: **BLOCKER — do not add a `Formula/overleaf.rb`, a
`pkg/packages.json` entry, or a service port.** Overleaf CE is a
multi-service Docker Compose deployment (§§2–3), not a single
prefix-relocatable process: the supported install is a set of Docker
images managed by the toolkit (`bin/up` → `docker compose`), where one
`sharelatex` container runs ten Node services under Phusion/runit
behind an in-container nginx on a full TeX Live base image, beside the
default MongoDB (initialised as a replica set) and Redis containers
(deselectable only by pointing at external MongoDB/Redis services, §4).
Upstream publishes no release assets a bottle could pin (§1), and
rebuilding the image contents as a keg would mean reimplementing the
Phusion init system, the runit service tree, the in-container nginx
routing, and the TeX Live/CLSI compile stack as generated launcher
shell — a second container runtime wearing a formula's clothes.
Explicitly *not* blockers: the AGPL-3.0 license is plain SPDX (§5),
and an operator-supplied database is precedented in this tap
(`pgbackweb`, `cal-com`, `crawlab`) — though here MongoDB *and* Redis
are both mandatory and MongoDB needs replica-set bootstrap (§4).
No formula was written, and no port was reserved.

## What Overleaf CE is

Overleaf CE is the free, self-hosted edition of the collaborative
LaTeX editor: a web UI with real-time collaboration, project/file
management, history, notifications, and server-side LaTeX compilation
(CLSI) producing PDF output. It is a Node.js/Yarn-PnP monorepo
(`services/{web,real-time,document-updater,clsi,filestore,docstore,
chat,notifications,project-history,history-v1,git-bridge}` plus shared
`libraries/`), but the shippable unit upstream defines is not a
service directory — it is the `sharelatex/sharelatex` Docker image
(CE) built on a `sharelatex-base` image (Phusion baseimage +
TeX Live), run by Compose alongside `mongo` and `redis` (§2). The
paid Server Pro edition uses a private registry image and adds
sandboxed compiles via sibling containers; it is out of scope for
this issue and even less keg-shaped (§3).

The upstream issue asks for a self-hosted Overleaf service; that is
the deployment this assessment evaluates against the tap contract
(one prefix-relocatable keg, one loopback `service do` on a reserved
18000–18099 port, state under `var/<formula>`, pinned `url`/`sha256`,
per `CONTRIBUTING.md`).

## Evidence

All upstream citations are live GitHub API/raw fetches from
`overleaf/overleaf@main`, `overleaf/toolkit@master` and the root
`docker-compose.yml` on 2026-12-16. No local build was attempted:
the distribution shape (§§1–3) is already decisive, and a source
build probe would only re-measure the Dockerfile the assessment
rejects (§6).

### 1. There is no pinned production artifact to bottle — the product *is* a Docker image

- **Releases publish nothing.** `gh api repos/overleaf/overleaf/releases`
  lists only pre-2016 releases (`v0.1.3`, 2015-02-26, is the newest
  release object; tags stop at `v0.2.0`) with **zero assets**. There
  is no tarball or archive to pin with `sha256` — the artifact this
  tap's bottleable-defaults rule prefers (`CONTRIBUTING.md:28`:
  prefer the pinned upstream prebuilt archive; pin every source URL).
- **The supported install is the toolkit + Docker.** The monorepo
  README's Installation section consists of one sentence: "We have
  detailed installation instructions in the Overleaf Toolkit", and
  the toolkit README/overview state the software "is distributed in
  Docker images" and CE "as a docker image on Docker Hub". The
  toolkit quick-start's only prerequisites are `bash` and `docker`;
  its flow is `git clone … ./overleaf-toolkit`, `bin/init`,
  `bin/up` (which wraps `docker compose`), then create the first
  admin at `/launchpad`. Versioning lives in the toolkit's
  `lib/config-seed/version` (currently `6.3.4`), which selects image
  tags — a Compose-level pin, not a source digest a bottle can carry.
- **The image build is a two-image system.** `server-ce/Dockerfile`
  builds `sharelatex/sharelatex` on `sharelatex-base:latest`;
  `server-ce/Dockerfile-base` builds that base `FROM
  phusion/baseimage:noble-1.0.3`. The base layer apt-installs
  build-essential, nginx, git, python3, poppler-utils, optipng, qpdf
  and Node.js 24 (NodeSource), then installs TeX Live from a CTAN
  mirror (`scheme-basic` plus `tlmgr install latexmk texcount synctex
  etoolbox xetex`). The app layer copies the Yarn-PnP monorepo in,
  runs `node genScript install | bash` and `node genScript compile |
  bash` (Yarn 4.18.0 via corepack, `NODE_OPTIONS=--require
  /overleaf/.pnp.cjs …`), copies runit services to `/etc/service`,
  settings to `/etc/overleaf/settings.js`, nginx templates to
  `/etc/nginx/…`, cron/logrotate/init scripts to system paths, and
  sets `ENTRYPOINT ["/sbin/my_init"]`. Every one of those absolute
  system paths (`/etc/service`, `/etc/my_init.d`, `/sbin/my_init`,
  `/sbin/setuser www-data`, `/var/lib/overleaf`,
  `/var/log/overleaf`) is image machinery a relocatable keg cannot
  reproduce without becoming a container runtime (§6).

### 2. The supported runtime is multi-container Compose

Both Compose definitions upstream ships describe the same default topology —
three default containers, plus optional ones (the bundled MongoDB/Redis
containers are deselectable via external-service settings, §4 — the
MongoDB and Redis *services* stay required):

- **Monorepo `docker-compose.yml`:** `sharelatex` (image
  `sharelatex/sharelatex`, `ports: 80:80`, volume
  `~/sharelatex_data:/var/lib/overleaf`, `depends_on` mongo
  `service_healthy` / redis `service_started`,
  `OVERLEAF_MONGO_URL=mongodb://mongo/sharelatex`,
  `OVERLEAF_REDIS_HOST=redis`), `mongo` (image `mongo:8.0`,
  `command: "--replSet overleaf"`, volume `~/mongo_data:/data/db`,
  a replica-set init script mounted into
  `/docker-entrypoint-initdb.d/`, a `mongosh` healthcheck), and
  `redis` (image `redis:6.2`, volume `~/redis_data:/data`).
- **Toolkit `lib/docker-compose.{base,mongo,redis,nginx}.yml`:**
  the same services parameterised (`${IMAGE}`, `${MONGO_DOCKER_IMAGE}`,
  `${REDIS_IMAGE}`), with `sharelatex` depending on healthy mongo and
  started redis, mongo/redis ports only `expose`d inside the Compose
  network, an optional nginx TLS-proxy container (443, cert volumes),
  and an optional git-bridge service. `lib/default.rc` defaults
  `MONGO_ENABLED=true`, `REDIS_ENABLED=true`, `OVERLEAF_PORT=80`.

That is at minimum a three-container default deployment with named volumes, a
replica-set bootstrap script, health-gated startup ordering, and a
60 s stop grace period — none of which a single `service do` process
expresses. This tap has precedents for supervising a frontend plus one
backend from one launcher (`openregex`, `dasharr`) and for one app
process against an external database (`pgbackweb`, `cal-com`,
`crawlab`), but no precedent for *owning* the database and cache
containers, their replica-set initialisation, and their data volumes
inside the formula's lifecycle (see §4).

### 3. Inside the `sharelatex` container there are ten more services, runit, nginx and TeX Live

Collapsing the Compose tier into one keg process does not collapse
the system. `server-ce/services.js` enumerates the ten Node services
the image compiles and runs — `web`, `real-time`,
`document-updater`, `clsi`, `filestore`, `docstore`, `chat`,
`notifications`, `project-history`, `history-v1` — and
`server-ce/runit/` carries one runit service directory per service
(`web-overleaf`, `real-time-overleaf`, `clsi-overleaf`, …, plus
`nginx`), each `run` script sourcing `/etc/overleaf/env.sh` and
exec'ing `setuser www-data` node against absolute `/overleaf/...`
paths with per-service logs under `/var/log/overleaf/`. Phusion's
`my_init` supervises runit; `server-ce/init_scripts/` sequences
first-boot checks (old bind mounts, missing secrets, secret
generation, data-dir creation, nginx template rendering, DB access
check, web migrations, TeX Live image check) before any service
starts. The in-container nginx (`server-ce/nginx/nginx.conf.template`,
`user www-data`, `daemon off`) is the only public listener (`EXPOSE
80`); the Node services listen on loopback inside the container
(`server-ce/config/settings.js` wires `web` at `127.0.0.1:3000`,
`project_history` at `127.0.0.1:3054`, `v1_history` at
`127.0.0.1:3100/api`, …).

Compilation is its own subsystem: the CLSI service drives the base
image's TeX Live (`latexmk`/`xelatex` via tlmgr, §1) with
`TEXMFVAR` under `/var/lib/overleaf/tmp`, and the monorepo README
carries the load-bearing caution verbatim in substance: CE "is
intended for use in environments where **all** users are trusted",
is "not appropriate for scenarios where isolation of users is
required", and without Server Pro's Sandboxed Compiles (which need
the Docker socket for sibling containers) "users have full read and
write access to the `sharelatex` container resources (filesystem,
network, environment variables) when running LaTeX compiles". A
loopback `brew services` daemon compiling untrusted-user LaTeX
without the container boundary contradicts upstream's own deployment
guidance for CE.

### 4. MongoDB and Redis are mandatory, and MongoDB needs replica-set bootstrap

Conceded first: needing an operator-supplied database is precedented
and is not, alone, the blocker (§Verdict). What differs here is
shape and bundling:

- MongoDB is not an optional DSN: the Compose files run it with
  `--replSet overleaf`, mount an init script that initialises the
  replica set, gate `sharelatex` on a `mongosh db.stats().ok`
  healthcheck, and add `mongo:127.0.0.1` to `extra_hosts` "required
  when using the automatic database setup for initializing the
  replica set". Pointing a keg at an operator's existing standalone
  MongoDB skips a clustering bootstrap upstream considers part of
  the deployment; pointing it at an operator's replica set is
  undocumented.
- Redis is likewise mandatory in both Compose files
  (`REDIS_HOST`/`REDIS_PORT`, `depends_on: service_started`; the
  toolkit can disable it only via its own rc machinery, and the
  services use it for real-time/session state, not as an optional
  cache the way `mcaptcha`'s tap formula treats Redis).
- Both data sets live in Compose volumes (`/data/db`, `/data`,
  `/var/lib/overleaf`) with backup/upgrade semantics defined by the
  toolkit (`bin/backup-config`, `data/` tree), not by brew's
  `var/<formula>` lifecycle.

So the honest keg alternatives are (a) bundle MongoDB + Redis
lifecycle (provisioning, replica-set init, health ordering, upgrades,
volume backup) into the formula — three stateful systems this tap
has never owned — or (b) narrow upstream's supported topology to
external MongoDB and Redis services. Upstream documents that
configuration (`MONGO_ENABLED=false` + `MONGO_URL`,
`REDIS_ENABLED=false` + `REDIS_HOST`/`REDIS_PORT`), but this option
drops the bundled containers that the default Compose topology
runs. Either way this compounds §§1–3 rather than rescuing the
formula.

### 5. License: AGPL-3.0, representable — not a blocker

GitHub reports `overleaf/overleaf` and `overleaf/toolkit` as
AGPL-3.0, and the monorepo `LICENSE` is the GNU Affero General Public
License v3. A formula `license "AGPL-3.0-only"` (or `-or-later`, per
the exact text) would be honest. Recorded explicitly so no future
revisit spends effort here; the verdict rests on §§1–4 and 6.

### 6. The source-build keg path reimplements the container

The only non-Docker path is building the monorepo natively: Yarn 4
PnP workspace install + `genScript compile` for eleven services and
shared libraries, then recreating at keg scope what the Dockerfiles
assemble at image scope — Phusion-style init ordering
(`init_scripts` 000–910), a runit-equivalent supervisor keeping ten
Node processes alive with per-service logs and restart semantics,
the nginx routing layer that is the services' only entry point,
`/etc/overleaf/settings.js`-equivalent configuration with
loopback service URLs, a `www-data`-equivalent unprivileged user,
TeX Live + `latexmk` + poppler/optipng/qpdf tooling, and the MongoDB
replica-set + Redis external dependencies of §4. Under the tap's
`runtime-packaging-review` skill, generated shell *is* production
code: each launcher/supervisor script would need path-quoting, lock,
readiness-identity, failure-state and upgrade-invalidation proof —
for a runtime boundary upstream defines only inside its image. That
is not wrapping Overleaf; it is reimplementing `sharelatex-base` +
`sharelatex` as a Homebrew formula, with CE's unsandboxed-compile
trust model (§3) degraded further (no container filesystem/network
boundary at all). Rejected.

## Loopback paths considered and rejected

- **Toolkit-as-formula (`bin/init` + `bin/up` from a keg):** the
  toolkit is a `docker compose` wrapper; kegging it makes the formula
  a Docker-Compose installer for three containers (§2), not a
  service. The loopback port (`OVERLEAF_PORT`, toolkit-default 127.0.0.1:80)
  is expressible, but everything behind it is container machinery.
- **Native source-build keg (all ten services + nginx + TeX Live +
  external MongoDB/Redis):** §§3–4, 6. A supervisor tree plus a
  replica-set database plus a TeX distribution is not one
  relocatable bottle; it is the image, rebuilt badly.
- **Web-only slice (`services/web` alone):** `settings.js` wires web
  to real-time, document-updater, filestore/docstore, project-history
  and history-v1 over loopback HTTP; a web-only keg is a login page
  whose editor, saves and compiles cannot work. Hollow, rejected.
- **Single-container copy ("just ship the image contents"):** the
  contents assume Phusion `my_init`, runit, `setuser www-data`,
  `/etc/service`, `/etc/overleaf` and `/var/lib/overleaf` (§1) —
  copying them into a keg copies the container's root filesystem
  contract, not a Homebrew prefix layout.
- **External-DB single-binary framing:** there is no single binary;
  §4's databases are precedented as *external DSNs* but mandatory,
  replica-set-initialised and volume-backed here, and they are not
  what decisively rejects the path — §§1–3 and 6 are.

## Port check (no port reserved)

Live census on 2026-12-16. `origin/main`
(`scripts/port_registry.json`): 18001 gufo, 18003 gufo-ds41,
18005 project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb,
18016 whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab,
18020 cal-com, 18021 openregex (18022 internal backend), 18023
peergos, 18024 gamevault, 18025 yac-reader-library, 18026 fider,
18027 stump, 18028 photo-gallery, 18029 mermaid-live-editor,
18032 phanpy, 18033 mybibliotheca, 18036 lemmy, 18039 nutify,
18044 kanidm, 18045 prefetcharr, 18053 hickory-dns, 18054 photoview.
Open PR heads claim, beyond main: 18030 dasharr (#191; 18031
internal backend), 18034 icecast (#197), 18035 rybbit (#199;
18037/18038 internal), 18040 keila (#207), 18041 claper (#209),
18042 taggarr (#208), 18043 error-pages (#222), 18046
whisper-asr-webservice (#223), 18047 soularr (#224), 18048
gamehub-backlog (#239), 18049 stremio-service (#229), 18050 itop
(#228), 18051 get-iplayer (#227), 18052 redmine (#230), and
**18055 lightrag (#241)**. Against that live census the first free
sequential tap-facing port at or above 18055 is **18056** (18055
itself was claimed by #241 after this assessment was briefed
expecting it free — exactly the cross-branch drift
`CONTRIBUTING.md` defers). Nothing is reserved here: registering a
port for a non-existent loopback service would only block the
range, and any future genuine candidate must recompute the first
free port (18056 at assessment time) once in-flight claims settle.

## Supported installer alternative (ProxmoxVE, not Homebrew)

No upstream ProxmoxVE script exists to sync: code searches for
`overleaf` return zero hits in both `community-scripts/ProxmoxVE`
and `Heretek-AI/ProxmoxVE` (2026-12-16), and discussion 8699 is
still open. The correct vehicle for issue 363 is therefore a **new**
ProxmoxVE LXC/VM installer in Heretek-AI/ProxmoxVE that drives
upstream's supported toolkit deployment, pinned and hardened as
follows:

1. **Provision a Docker host.** Debian LXC or (preferably, given the
   TeX Live base image's size) a VM with generous disk; install
   Docker Engine + Compose plugin. Upstream tests the toolkit on
   modern Ubuntu-class Linux; treat other bases as unsupported.
2. **Pin the toolkit.** Clone `overleaf/toolkit` and check out a
   tested commit whose `lib/config-seed/version` reads `6.3.4` (e.g.
   `ee6c6e5`, "Updated config-seed version to 6.3.4 (#448)",
   verified 2026-12-16 — do not float on `master`); run `bin/init`
   to seed `config/{overleaf.rc,variables.env,version}`. The
   `6.3.4` value names the sharelatex *image* version `bin/init`
   copies into `config/version`, not a toolkit revision —
   `bin/upgrade` updates toolkit code via git and the image via
   `config/version` against the seed independently.
3. **Configure before first start:** in `config/overleaf.rc` set
   `OVERLEAF_PORT` (and listen IP) deliberately — loopback or the
   proxy host only, never a bare LAN/WAN bind; in
   `config/variables.env` (mode-protected, it can carry secrets) set
   a generated `OVERLEAF_INVITE_TOKEN_SECRET`
   (`openssl rand -base64 32`, marked required in upstream's Compose
   file), `OVERLEAF_SITE_URL`, and SMTP settings if mail is wanted.
   Leave the commented Server Pro sandbox variables commented for CE.
4. **Start via the toolkit:** `bin/up` (starts sharelatex, mongo
   with replica-set init, redis; nginx TLS proxy only after
   `bin/init --tls` has generated its nginx config and sample
   certificate *and* `NGINX_ENABLED` is set to `true` in
   `config/overleaf.rc`, followed by a re-run of `bin/up`).
   Replace the sample key/certificate
   (`config/nginx/certs/overleaf_key.pem`,
   `config/nginx/certs/overleaf_certificate.pem`) with a trusted
   certificate before exposing the instance. Create the first admin via the
   `/launchpad` form, then disable/ignore the launchpad per upstream
   guidance once the admin exists.
5. **Expose safely:** front with the existing TLS reverse proxy on
   its own hostname; keep the toolkit port bound to
   loopback/proxy. **Heed upstream's CE caution (§3):** CE is for
   fully trusted users only — no sandboxed compiles, so anyone who
   can compile LaTeX has the container's filesystem/network reach.
   Do not offer it as a multi-tenant public service; that is
   Server Pro's sandboxed-compiles territory.
6. **Operate:** upgrades with `bin/upgrade` (same toolkit pin
   discipline); back up by first stopping user writes and stopping
   the services, then copying the configured application and
   database paths — `OVERLEAF_DATA_PATH` (`data/overleaf` in the
   current seed, `data/sharelatex` in older checkouts),
   `MONGO_DATA_PATH` (`data/mongo`), `REDIS_DATA_PATH`
   (`data/redis`) *and* `config/` (toolkit warns backups contain
   secrets) as one consistent set. Upstream's data-and-backups
   guidance (`overleaf/toolkit` `doc/persistent-data.md` →
   `overleaf/overleaf` wiki "Data and Backups") is explicit:
   producing a consistent backup *mandates* stopping users from
   producing new data while the backup runs (a maintenance window
   during which users cannot edit), and the procedure stops the
   `sharelatex` container (`bin/stop` for a toolkit layout, `docker
   stop sharelatex mongo redis` for a plain Compose layout) before
   copying. Copying live directories while users edit yields
   mutually inconsistent MongoDB/Redis/filesystem stores; check
   logs with `bin/logs`.

The monorepo root `docker-compose.yml` (mongo:8.0 replica set,
redis:6.2, `sharelatex/sharelatex`) is an equally supported
VM-shaped alternative if a thinner installer is preferred — pin the
image digests/tags the pinned toolkit version selects rather than
floating on `latest`.

## Recommendation

Keep Heretek-AI/ProxmoxVE issue 363 as a ProxmoxVE LXC/VM installer
request implementing the toolkit deployment above, citing this
assessment; do not add an Overleaf formula, standalone package, or
port reservation to this tap. CE's supported form is a
three-container default Compose deployment (§2) whose main container is a
Phusion/runit image running ten Node services behind in-container
nginx on a TeX Live base (§§1, 3), with mandatory replica-set
MongoDB and Redis (§4) and an explicitly trusted-users-only compile
model (§3) — none of which a pinned, relocatable Homebrew bottle
can express without reimplementing the container (§6).

The verdict would only change if upstream shipped a
prefix-relocatable server artifact (a pinned archive with a digest)
with a documented single-process or supervisor-light operating mode,
configurable data/config paths that respect a Homebrew prefix,
external MongoDB/Redis as plain DSNs (no bundled replica-set
bootstrap), and a compile path whose trust model is documented for
non-container deployment. That is not the CE design assessed here.

## Verification performed

- Read issue 363 (`gh issue view 363 --repo Heretek-AI/ProxmoxVE`;
  synced from discussion 8699, no website/repo/installation notes
  provided), this tap's `AGENTS.md` and `CONTRIBUTING.md`, the
  `runtime-packaging-review` skill, and `Formula/pgbackweb.rb` as
  the external-database/single-binary service exemplar (plus
  `crawlab`/`mcaptcha` for the external-MongoDB/Redis precedents).
- Prior leaf audited before writing: clean tree on
  `feat/overleaf-standalone` at `917fb50`, six commits behind
  `origin/main` with zero ahead; fast-forwarded to `origin/main`
  (`65a8886`, incl. prefetcharr) — no prior Overleaf work existed
  (no `overleaf` string anywhere in the tap).
- Queried upstream live (2026-12-16): `overleaf/overleaf` (AGPL-3.0;
  releases/tags asset-less, newest release object `v0.1.3` 2015;
  `services/` listing, `server-ce/Dockerfile{,-base}`,
  `server-ce/services.js`, `server-ce/runit/*`,
  `server-ce/config/settings.js`, `server-ce/init_scripts/`), the
  monorepo `docker-compose.yml` (mongo:8.0 replica set, redis:6.2,
  sharelatex 80:80), and `overleaf/toolkit` (`lib/docker-compose.
  {base,mongo,redis,nginx}.yml`, `lib/default.rc`,
  `lib/config-seed/version` = `6.3.4`, quick-start prerequisites
  `bash`+`docker`, `bin/init`/`bin/up`/`/launchpad` flow).
- Confirmed no installer exists to sync: code search `overleaf`
  returns 0 hits in both `community-scripts/ProxmoxVE` and
  `Heretek-AI/ProxmoxVE`.
- Port census verified live against `main` and every open PR
  branch's registry via the GitHub API (extras beyond main:
  #191/#197/#199/#207/#208/#209/#222/#223/#224/#227/#228/#229/
  #230/#239/#241): first free sequential tap-facing port ≥18055 is
  **18056** (18055 claimed by lightrag #241); nothing reserved.
- No formula was built, so `HERETEK_TAP_PATH`-isolated
  `brew install/test/audit` verification is not applicable; this is
  a documentation-only BLOCKER change. Docs verification:
  `python3 -m unittest discover -s tests`, `python3
  scripts/generate_readme.py --check`, and `git diff --check` run
  before commit (results in the PR body).
