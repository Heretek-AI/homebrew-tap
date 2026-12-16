# Ralph packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 269, "[Upstream request] Ralph"
(synced from community-scripts/ProxmoxVE discussion 5289). The issue
names no website or source repository; by its description ("full-featured
Asset Management, DCIM and CMDB system for data centers and back offices",
Apache-2.0) the product is **Ralph** (upstream `allegro/ralph`,
<https://ralph.allegro.tech>, default branch `ng`, latest release tag
`20261203.1` at assessment time).

Verdict: **BLOCKER — do not add a `Formula/ralph.rb`, a
`pkg/packages.json` entry, or a service port.** Ralph has no genuine
single-service deployment path in this tap's sense. Upstream distributes
Ralph only as a five-service Docker Compose stack (web + nginx + MySQL +
Redis + a separate LibreOffice-based PDF worker), pins an end-of-life
CPython 3.10 / Django 4.2 stack whose native dependencies ship no binary
wheels, and requires a MySQL server even for its own test settings and
`brew test`-equivalent checks. A Homebrew `service do` block runs one
command; packaging Ralph honestly would require inventing a supervisor,
a MySQL server, a Redis server and a headless LibreOffice — i.e.
rebuilding the Compose stack inside a keg — or shipping a degraded app
missing its headline PDF/async-transition features. No formula was
written, and no port was reserved (next free tap port after the live
registries — main uses up to 18053, open branches claim 18024
gamevault, 18025 yac-reader-library, 18028 photo-gallery, 18029
mermaid-live-editor and 18030 dasharr — remains available for a future
genuine candidate).

## What Ralph is

Ralph is a Django monolith (application package under `src/ralph/`,
~45 Django apps: assets, back office, data center / DCIM, dc_view,
deployment, networks, switchports, licences, accounts, dashboards,
REST API) for tracking hardware purchases and lifecycle, with a
built-in data-center visualisation. It is a server-rendered web
application: the `ralph` console script (`ralph.__main__:prod`) wraps
Django management commands, and production serving is Gunicorn behind
nginx.

## Evidence

### 1. The only supported install is a five-service Docker Compose stack

Upstream's installation guide (`docs/installation/installation.md` at
tag `20261203.1`) states:

> Ralph is distributed as Docker images published to Docker Hub:
> `allegro/ralph` (the application image) and
> `allegro/ralph-static-nginx` (static files served by Nginx).
> **Note:** Debian/Ubuntu packages are no longer published. The
> packages already available on packagecloud remain installable but
> will not receive any updates. Please migrate to the Docker-based
> installation.

The shipped `docker/docker-compose.yml` defines **five** services:

- `web` — `allegro/ralph:latest` (Gunicorn on 8000, volume-backed
  media/static, `docker compose run web init` applies migrations and
  prompts for a superuser);
- `nginx` — `allegro/ralph-static-nginx:latest`, publishing `80:80`,
  serving static/media and proxying `/` to `web:8000`
  (`contrib/docker/ralph.conf.nginx`);
- `db` — `mysql:8.4` (`ralph_dbdata` volume);
- `redis` — `redis:3.0`;
- `inkpy` — built from `docker/Dockerfile-inkpy`, a separate RQ PDF
  worker on the `allegro/inkpy:0.1.4` base image running supervisord
  with **two** programs: an `inkpy_jinja` rqworker (Python 3.8!) and a
  headless LibreOffice (`soffice --headless … --accept='socket,…,port=2002'`)
  for ODT→PDF conversion (`docker/provision/supervisor.conf`).

`docker/Dockerfile-prod` confirms the shape: a Node 22 asset stage
(`npm ci`, Bower install, `gulp`), a `uv sync` virtualenv stage on
Ubuntu Jammy with Python 3.10 (`libmysqlclient-dev`, `libldap2-dev`,
`libsasl2-dev`), and an Ubuntu Jammy runtime stage that creates a
`ralphsrv` system user, writes `/etc/ralph`, `/var/log/ralph`,
`/usr/share/ralph/static`, runs `ralph collectstatic` at image build
time, and starts via `docker-entrypoint.sh` → `start-ralph.sh`
(Gunicorn daemonised, then `tail -f` on the log files as PID 1's
foreground process).

This tap's contract (`CONTRIBUTING.md`, `scripts/port_registry.json`)
is one prefix-relocatable keg, one loopback service (`127.0.0.1` on a
reserved 18000–18099 port), state under `var/<formula>`. Ralph's
supported deployment is the opposite: image-pinned services wired by
Compose DNS names (`db`, `redis`, `web`), a web-facing nginx on port
80, and host volumes. There are no upstream release assets to pin
(`gh release view 20261203.1` lists zero assets; releases are
date-stamped tags such as `20261203.1` whose versioning is produced by
`get_version.sh` from git tags, and `pyproject.toml` declares a static
`version = "3"`).

### 2. A MySQL server and a Redis server are mandatory, not optional

- `src/ralph/settings/base.py` defaults
  `DATABASE_ENGINE` to `django.db.backends.mysql` (host `127.0.0.1`,
  port 3306) with MySQL-only session options (`sql_mode TRADITIONAL`,
  utf8mb4 collation, `SET SESSION TRANSACTION ISOLATION LEVEL READ
  COMMITTED`). PostgreSQL is switchable only through
  `DATABASE_ENGINE`/`TEST_DB_ENGINE` (used by the dev/test settings);
  there is no SQLite or embedded-store path anywhere in settings.
  Even `ralph.settings.test` points at MySQL by default and builds its
  RQ queue config from the Redis connection.
- Redis is unconditional in `base.py`: `REDIS_CONNECTION` and
  `RQ_QUEUES = {"default": dict(**REDIS_CONNECTION)}` are always
  constructed (plain or Sentinel), and the internal async services
  (`ralph_async_transitions`, `ralph_switchports`) plus the external
  PDF service (`ralph_ext_pdf` → `inkpy_jinja.pdf`) all enqueue onto
  RQ queues backed by that Redis. `prod.py` only *adds* optional
  Redis-backed sessions/cache (`STORE_SESSIONS_IN_REDIS`,
  `USE_REDIS_CACHE`); it never provides a no-Redis mode. Django's
  default LocMem cache exists only implicitly if the optional env
  vars are unset — the RQ queues do not.
- Gunicorn (`contrib/common/gunicorn/gunicorn.ini`) binds
  `GUNICORN_BIND`/`PORT` (default `0.0.0.0:8000`), so a loopback bind
  *is* expressible — but only for the web process. That does not
  collapse the MySQL, Redis, nginx-static and inkpy/soffice
  processes into one service.

External-DB formulas in this tap (lemmy, cal-com, fider, mcaptcha)
work because the application itself is a single binary/process that
merely *connects* to an operator-supplied PostgreSQL. Ralph is
different: its own test settings, migrations (`init`/`upgrade`
entrypoints), menu rebuild (`sitetree_resync_apps`) and superuser
prompt are part of the product lifecycle, and its PDF feature is a
separate Python-3.8/LibreOffice program consuming a queue. A keg
that starts Gunicorn without MySQL/Redis/inkpy would 500 on first
request and could never produce a PDF report; a `test do` block
cannot pass headlessly without provisioning both servers (the
runtime-packaging-review skill requires read-only commands and
linkage to work without special host state, and `brew test` runs
sandboxed/unprivileged).

### 3. The pinned runtime is end-of-life CPython 3.10 / Django 4.2, with sdist-only native deps

- `pyproject.toml`: `requires-python = ">=3.10.0,<3.11"`;
  `setup.py` asserts Python 3.10+; `mise.toml` pins `python = "3.10"`.
  Homebrew's `python@3.10` is **deprecated upstream**
  (`brew info --json=v2 python@3.10`: `deprecated: true`,
  deprecation date 2026-10-01, disable date 2027-10-01). An empirical
  probe was run for this assessment: a scratch formula depending on
  `python@3.10` in an isolated tap copy passes
  `brew audit --strict` today (only unrelated findings), so the
  deprecation alone is **not** the blocker — but it caps the runway
  at the 2027-10-01 disable date for any bottle built on it, and the
  tap's existing Python formulae pin currently-supported interpreters
  (3.12/3.14).
- `django~=4.2.0` (resolved `django==4.2.30` in
  `requirements/prod.txt`). Django 4.2 LTS security support ended
  **2026-04-07** (django.com download page), i.e. before this
  assessment. The tap would be bottling an unmaintained framework.
- The 138-pin production closure (`requirements/prod.txt`, generated
  by `uv pip compile`) contains native packages with **no cp310
  manylinux wheels** (verified empirically with
  `pip download --only-binary :all: --python-version 3.10`):
  `msgpack-python==0.4.7`, `python-ldap==3.4.4`,
  `mysqlclient==2.0.3` — plus `netifaces`, `wrapt`.
  `psycopg[binary]` does ship wheels; the others force source builds
  against system `libldap2-dev`/`libsasl2-dev`/`libmysqlclient-dev`
  (exactly the apt list in `Dockerfile-prod`) inside the bottle
  builder, producing ELF payloads whose linkage the tap's
  bottles/linkage gates then have to sustain. This is the
  heavyweight-ELF-in-keg failure mode the runtime-packaging-review
  skill exists to prevent; the tap's Python precedent (openregex)
  restricts itself to wheel-only closures under `--only-binary`.

### 4. Front-end build and the inkpy worker cannot be keg-built honestly

- Static assets are built with Node ≥22 (`package.json` engines),
  `npm ci`, **Bower** (`bower install --allow-root`), and Gulp
  (`gulpfile.js`: scss/css/fonts/js/vendor tasks over
  `bower_components`). Bower is unmaintained upstream and resolves
  components from the network at build time; reproducing
  `Dockerfile-prod` stage 1 in a bottle builder is possible in
  principle but adds a second, fragile, network-dependent build
  system beside the Python one, solely to emit CSS/JS that
  `collectstatic` then copies again.
- PDF generation is not part of the web process. Reports enqueue to
  the `ralph_ext_pdf` RQ queue, consumed by the separate
  `allegro/inkpy` image (upstream source: `allegro/inkpy-jinja`,
  "Generate PDF documents from ODT templates"), whose supervisor
  runs a Python 3.8 `rqworker` **and** a headless LibreOffice socket
  server on port 2002. LibreOffice exists in Homebrew only as a
  macOS **cask** (`brew info libreoffice` → Cask 26.8.3); there is no
  Linux formula to depend on, and a cask cannot be a formula runtime
  dependency. Dropping inkpy silently amputates a headline feature
  (generated transition/PDF reports); bundling it means shipping a
  `brew`-incompatible office suite and a second Python 3.8 runtime
  inside the keg.

### 5. Paths, users and lifecycle assume a system installation

The deb-era layout survives in `contrib/common/etc/ralph/ralph.conf`
(`RALPH_DIR=/var/local/ralph`, `STATIC_ROOT=/usr/share/ralph/static`,
`LOG_FILEPATH=/var/log/ralph/ralph.log`) and the prod image creates a
`ralphsrv` system user and chowns `/var/log/ralph`. Settings honour
`STATIC_ROOT`/`MEDIA_ROOT`/`LOG_FILEPATH` env overrides, so a keg
*layout* is conceivable — but first-run (`ralph migrate`,
`sitetree_resync_apps`, interactive `createsuperuser`) is an
operator-driven sequence against live MySQL+Redis that
`post_install_steps` cannot perform non-interactively against
servers the formula does not provide, and upgrades (`docker compose
run web upgrade`) likewise assume the Compose lifecycle. Contrast
the pgbackweb exemplar: one Go binary, `goose` migrations shipped in
the keg, credentials via the per-service env file. Ralph has no
equivalent single-binary + shipped-migrations shape.

## Loopback paths considered and rejected

- **Gunicorn-only service (`GUNICORN_BIND=127.0.0.1:<180xx>`) with
  external MySQL+Redis documented in caveats** (the lemmy/fider
  pattern): rejected because, unlike lemmy/fider, Ralph still needs
  (a) a non-interactive first-run story (migrate + menu rebuild +
  superuser) that fails closed without those servers, (b) the inkpy
  PDF worker for feature parity, and (c) a bottle whose `test do`
  cannot verify the service headlessly. The result would be a keg
  that installs, links, and passes a shallow artifact test, then
  cannot serve a single page without three additional hand-built
  services — precisely the fake-daemon outcome the ops/sim-studio
  assessments rejected.
- **Embedded SQLite smoke mode**: no such mode exists upstream;
  inventing settings overrides to swap the engine would diverge
  from every supported configuration (MySQL collations/options are
  baked into `base.py`, and test settings assume MySQL/PSQL).
- **Bundling MariaDB/Redis as service dependencies**: this tap has
  no multi-process supervisor precedent for bundling a database
  server, a cache server, nginx, Gunicorn, a Python-3.8 worker and
  LibreOffice into one `service do` block; one registry port per
  service (`tests/test_repo_consistency.py`) also cannot describe
  MySQL 3306 + Redis 6379 + nginx 80 + soffice 2002. That is the
  Compose stack re-implemented in Ruby, twelve months of maintenance
  for a stack upstream already ships as images.
- **macOS bottle**: `python-ldap`/`mysqlclient` sdist builds need
  system LDAP/MySQL headers outside the Homebrew prefix (the
  Dockerfile apt list has no macOS equivalent), and the
  `platform: linux/amd64` pin appears on every Compose service.
  Linux-only would be the ceiling even for a hypothetical keg.

## Supported installer alternative (ProxmoxVE, not Homebrew)

The correct vehicle for issue 269 is a ProxmoxVE community script /
LXC installer in the ProxmoxVE repository, following upstream's own
supported path:

1. **Docker Compose on a Debian/Ubuntu VM or privileged Docker LXC**
   (upstream `docs/installation/installation.md`): install Docker
   with the compose plugin; take
   `docker/docker-compose.yml` from a full `allegro/ralph` checkout
   at a pinned tag (e.g. `20261203.1`, editing the image tags from
   `latest`/`8.4`/`3.0` to explicit versions) — copying only the
   Compose file is not enough, because `inkpy` builds from
   `context: ../` with `dockerfile: docker/Dockerfile-inkpy`;
   **change every example credential**
   (`DATABASE_PASSWORD`, `MYSQL_PASSWORD`, `MYSQL_ROOT_PASSWORD`),
   setting `MYSQL_PASSWORD` to the same value as `DATABASE_PASSWORD`
   (the MySQL application user is created when `ralph_dbdata` is
   first initialized, so changing `MYSQL_PASSWORD` alone afterwards
   does not change it); leave `REDIS_PASSWORD` empty as upstream
   (`""` on `web` and `inkpy`, and the `redis:3.0` service has no
   `command`/`--requirepass`), or set it only together with a
   matching `--requirepass` on `redis` and the same value on both
   `web` and `inkpy`;
   run `docker compose run --rm web init` once (waits for the DB,
   migrates, rebuilds the menu, prompts for the superuser), then
   `docker compose up -d`. Publish only the nginx port (80) on the
   LAN/VLAN, or front it with the existing reverse proxy (Caddy)
   so `web:8000`, MySQL and Redis stay on the Compose network.
2. **Upgrades** follow upstream: first set the pinned image tags
   in `docker/docker-compose.yml` to the target release (pulling
   the tags pinned at install time returns the same images), then
   pull the new images and run
   `docker compose run --rm web upgrade` (migrations) before
   `docker compose up -d`. Keep `ralph_dbdata`, `ralph_media` and
   `ralph_static` volumes backed up; host MySQL outside the stack
   for production per upstream's guidance.
3. Optional integrations (LDAP via `requirements/prod_ldap.txt`,
   OpenStack sync, S3 media storage) are documented in upstream's
   `docs/installation/configuration.md` and belong in the LXC
   provisioning, not in a bottle.

## Recommendation

Keep issue 269 in Heretek-AI/ProxmoxVE as a Docker-Compose LXC/VM
script request, and do not add a Ralph formula, standalone package,
or port reservation to this tap. Building one would require
re-implementing upstream's five-service Compose deployment
(MySQL 8.4, Redis, nginx static serving, Gunicorn, and a
Python-3.8/LibreOffice PDF worker) inside a keg on an end-of-life
Python 3.10 / Django 4.2 stack with sdist-only native dependencies —
and the resulting "service" could pass a bottle test while being
unable to serve Ralph without the servers it does not bundle.

The verdict would only change if upstream shipped a
single-machine, prefix-relocatable server (configurable DB/cache
paths or embedded stores, no system user or `/etc`/`/var` system
paths, no separate PDF worker), supported a maintained CPython, or
published binary release assets. That is not the Ralph design
assessed here (tag `20261203.1`, branch `ng`).
