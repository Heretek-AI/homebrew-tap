# M3U Editor packaging assessment — no native formula; text-keg Docker wrapper

> **Follow-up (2026-12-16, wave54c):** the original assessment below concluded
> BLOCKER for a *native* formula (no invented supervisor/entrypoint) and
> recommended the ProxmoxVE Docker-pattern installer. The wave54c standalone
> track subsequently asked for a best-effort text-keg wrapper rather than no
> tap package: `Formula/m3u-editor.rb` now ships a self-locating shell
> launcher plus adapted `proxy`/`aio` Compose files that run upstream's
> pinned published images (`sparkison/m3u-editor:0.14.9`,
> `sparkison/m3u-proxy:0.5.3`, `redis:alpine3.22`) on host Docker Engine +
> Compose v2, with an env sample seeded once at mode 0600. It still
> reimplements no container entrypoint and builds no native binaries, so the
> evidence and caveats below remain accurate; tap port 18154 is allocated for
> this wrapper (the earlier 18055 note predates the wave54c assignment).

Request: Heretek-AI/ProxmoxVE issue 338, "[Upstream request] m3u editor"
(synced from community-scripts/ProxmoxVE discussion 8137). The issue
names no website or source repository; by its description verbatim
("A full-featured and powerful IPTV editor, including features similar
to xteve or threadfin. Also includes full EPG management, full Xtream
API output, series management with ability to store and sync .strm
files, post processing with ability to call custom scripts, send
webhook requests, or send an email") the product is **M3U Editor**,
upstream `m3ue/m3u-editor` (https://m3ue.sparkison.dev), a Laravel/PHP
IPTV playlist and EPG manager, assessed at latest stable release
`v0.14.9` (2026-12-01). The branch audited at assessment time
(`feat/m3u-editor-standalone`) was clean at `main` with no prior
formula or assessment work for this application.

Verdict: **BLOCKER — do not add a `Formula/m3u-editor.rb`, a
`pkg/packages.json` entry, or a service port.** M3U Editor has no
genuine single-service loopback deployment path that this tap can
bottle honestly. Upstream's supported install is Docker
(`docker-compose.aio.yml` all-in-one, or the recommended modular
`docker-compose.proxy.yml`), and the runnable unit inside the image
is container machinery: a 546-line entrypoint (`start-container`)
plus `supervisord` running eleven programs (nginx, PHP-FPM, Redis,
Horizon, Reverb, cron scheduler, migrations one-shot, webhook
registration one-shot, and — in embedded mode — PostgreSQL 17/18 and
the separate Python `m3u-proxy` service), with configuration
templates rendered into container-only paths under `/etc` and
`/var/www`. Reproducing that lifecycle as a `brew services` unit
would mean inventing the supervisor and entrypoint upstream ships
only as image machinery, across two repositories with independent
release trains (editor `v0.14.9`, proxy `v0.5.3`), a third-party C
tool built in the Dockerfile (Comskip), and five upstream templates
that bind `0.0.0.0` by design. Two tempting grounds are explicitly
*not* blockers, and are recorded so the verdict rests on the real
ones: PHP 8.4 is available in Homebrew (§3), and an
operator-supplied or SQLite database is precedented in this tap
(`pgbackweb`, `gamevault`). No formula was written, and no port was
reserved.

## What M3U Editor is

M3U Editor is a self-hosted IPTV playlist/EPG manager in the spirit
of xTeVe/Threadfin: import M3U/M3U8/M3U+ playlists or Xtream Codes
logins, edit channels/groups/VOD/series, map XMLTV or Schedules
Direct EPG, generate `.strm` files, run post-processing (custom
scripts, webhooks, e-mail), and publish M3U, Xtream API, HDHomeRun
and XMLTV outputs for Plex/Jellyfin/Emby and IPTV players. The
editor is a Laravel 13 / Filament 5 application (`composer.json`:
`php ^8.4`, `laravel/framework ^13.0`, `filament/filament ^5.0`,
`laravel/horizon`, `predis/predis`, plus dev-master/dev-main
Composer dependencies pinned only by lockfile reference:
`sparkison/m3u-parser dev-master`,
`shuvroroy/filament-spatie-laravel-backup dev-main`). Streaming
itself — proxying, failover, transcoding, HLS segment caching — is
delegated to **M3U Proxy** (`m3ue/m3u-proxy` v0.5.3, 2026-11-25), a
separate Python/FastAPI service from a separate repository with its
own release train. The upstream docs describe the pair exactly so:
players talk only to M3U Editor; "M3U Proxy handles the streams
themselves".

## Evidence

Citations are against the pinned `v0.14.9` tree (GitHub source
tarball sha256
`82449c1b36d1fd8421453417d8d9a2b41df1eb9023db5d23471ce6c772df2ca2`,
computed locally), its `Dockerfile`, compose files, `docker/8.4/`
runtime templates, and the `m3ue/m3u-proxy` `v0.5.3` tag, inspected
locally at assessment time.

### 1. The supported install is Docker, and the image is the product

- The README's self-hosted prerequisites begin: "Docker installed
  and setup on your system", followed by Docker quick-starts only:
  modular proxy (recommended), modular+VPN, and all-in-one. The
  docs site's install chapter likewise says "Run M3U Editor and
  M3U Proxy with Docker Compose". No bare-metal, PHP-native, or
  package-manager install path is documented anywhere in the tree.
- Release `v0.14.9` publishes **zero assets** (GitHub API). There
  is no prebuilt archive a bottle could pin; the publish workflows
  build multi-arch Docker images (`sparkison/m3u-editor:0.14.9`
  exists on Docker Hub, likewise `sparkison/m3u-proxy:0.5.3`).
- The `Dockerfile` (382 lines) is a four-stage build: Composer
  builder, Node/Vite builder, a proxy builder that clones
  `m3ue/m3u-proxy` from a branch at image-build time (CI pins the
  branch tip at build time via `M3U_PROXY_COMMIT`; the tag
  `v0.5.3` happens to equal that tip at the editor's release date,
  verified — proxy commit
  `205c5de35aa232b00019a60bbb3292893e5af396`, 2026-11-25), and a
  Comskip builder (§4), assembled into an Alpine runtime on
  `ffmpeg@edge`, `php84@edge>=8.4.28`, `nginx>=1.30.7`,
  PostgreSQL 17 *and* 18 side by side (for in-place major upgrades
  of the embedded cluster), supervisor, redis, sqlite and cron.
  Mirroring the image build natively is possible in pieces (§3),
  but the result would be a reimplementation, not a repackaging —
  the same distinction the Saleor assessment (PR #216) drew for
  Compose-only stacks.

### 2. The runtime is a supervised container stack, not a service

`start-container` (546 lines) is the container entrypoint: it
generates the proxy token, Redis password and Reverb secrets when
unset (and prints the generated proxy token to the entrypoint log —
secret handling a tap launcher would have to redesign, not copy),
renders the nginx/PHP-FPM/Redis templates from `/etc/*.tmpl` with
`envsubst`, creates and symlink-wires a persistent
`/var/www/config` tree (env file, `database.sqlite` + `jobs.sqlite`,
EPG/logo/playlist/backup/plugin dirs, log dirs) into the
application tree, removes stale bootstrap caches, generates
`APP_KEY` (`php artisan app:generate-key`), runs
`artisan optimize` / `filament:optimize` / `app:up`, enables SQLite
WAL or prepares the embedded PostgreSQL cluster
(`docker/8.4/pg-cluster.sh`), and finally execs `supervisord`.
`docker/8.4/supervisord.conf` then runs eleven programs: embedded
PostgreSQL (`postgres -h 0.0.0.0`), `db-init` one-shot
(`docker/8.4/db-init.sh`, 178 lines: role/database/extension
bootstrap, `migrate --force` for both databases, sync-process
reset, stale-file cleanup, official-plugin sync, cache rebuild),
`crond` (per-minute Laravel scheduler), nginx, Redis, PHP-FPM,
Reverb websockets, Horizon queue workers, the embedded Python
m3u-proxy, an optional network-broadcast worker, and a one-shot
proxy-webhook registration.

A `brew services` block starts one process under the user's
service manager. Bottling this honestly therefore requires a
generated launcher that reimplements `start-container` (config
rendering, symlink surgery into a writable app tree, key
generation, migrations, plugin sync, HLS storage setup and disk
warnings) *and* a supervisor config for up to nine long-running
children — with the lock/readiness/secret-redaction lifecycle the
`runtime-packaging-review` skill requires proven by tests. That is
the entrypoint lifecycle upstream ships only as container
machinery; a formula inventing a second, divergent implementation
of it would strand users between the two, exactly as in the
Saleor/NocoBase assessments. `php artisan serve` is not a shortcut
around this: the only loopback serve command in the tree is the
Composer `dev` script (`artisan serve --host=127.0.0.1`, a
single-threaded development server bundled with a Vite dev server
and a log tailer) — a development topology, not the production
nginx + PHP-FPM shape every shipped template uses, and it provides
none of Horizon, Reverb, the scheduler, or the proxy.

### 3. PHP 8.4 is available — that is not the blocker

Fairness requires recording that the PHP floor is satisfiable:
Homebrew's `php@8.4` (8.4.28, bottled, keg-only) carries the
extensions the lockfile actually requires — every `ext-*` package
requirement in `composer.lock` (`ctype, curl, dom, fileinfo, intl,
mbstring, pcntl, pdo_sqlite, phar, posix, sodium, sqlite3,
tokenizer, xml, xmlreader, xmlwriter, zip`, …) is in the core PHP
build, the Redis client is pure-PHP `predis` (`REDIS_CLIENT=predis`),
and GD is built in for Intervention Image. The Alpine image's
extra PECL modules (imagick, redis, msgpack, igbinary) are
installed by the Dockerfile but required by no lockfile entry.
Likewise the database choice alone would not block: `.env.example`
defaults to SQLite (and `start-container` enables WAL for it),
while every shipped compose file sets `ENABLE_POSTGRES=true` with
the embedded PostgreSQL 17/18 cluster — the SQLite path is the
bare-metal/dev default, and `db-init.sh` notes the EPG
candidate-recall trigram search degrades to LIKE-only matching
without `pg_trgm`. What blocks is not any single dependency; it
is §2's stack plus §4's second/third builds. Externalising Redis
(precedent: `openregex`) and using SQLite would still leave nginx,
PHP-FPM, Horizon, Reverb, cron and the proxy to supervise from an
invented launcher, for a topology upstream does not ship or test.

### 4. The proxy and Comskip are separate builds with floating pins

- **M3U Proxy** is a second product: separate repo, separate
  releases (`v0.5.3` also publishes zero assets), separate Docker
  image, and a `requirements.txt` with open lower-bound pins only
  (`fastapi>=0.118.0`, `uvicorn[standard]>=0.24.0`,
  `yt-dlp[default]>=2026.3.17`, `streamlink>=8.0.0`,
  `redis>=5.0.0,<9.0.0`, …) and no lockfile. A bottle would resolve
  that Python closure (including native `uvloop`) at build time
  with no pin to reproduce — and the editor's Dockerfile does not
  even use the proxy tag, it clones `master`/`dev`/
  `experimental` branch tips per channel. Without the proxy, the
  editor loses stream proxying/failover/transcoding and HLS
  pooling, i.e. how players actually watch anything ("the external
  proxy setup is required for hardware acceleration"; AIO mode
  runs it embedded on the same host). Editor-only is a hollow
  subset, not the application issue 338 requests.
- **Comskip** (DVR commercial detection) is built in the
  Dockerfile from a SourceForge argtable2 tarball plus a Comskip
  `V0.83` git checkout with a `sed` patch, linked against Alpine
  `ffmpeg@edge` headers/libraries. `config/dvr.php` defaults
  `comskip_path` to `/usr/local/bin/comskip`
  (`DVR_COMSKIP_PATH` env). Omitting it silently drops a DVR
  feature; reproducing it is a second native C build (with
  ffmpeg-header ABI coupling) outside this tap's patterns.
  (`ffmpeg` itself is env-configurable via `DVR_FFMPEG_PATH` and
  available as a brew formula — not a blocker on its own.)

### 5. Every upstream bind is `0.0.0.0`; loopback exists only as container networking

Inside the image, nginx listens on `${APP_PORT}` (36400), PHP-FPM
on `0.0.0.0:${FPMPORT}` (9000, `docker/8.4/www.conf`), Redis binds
`0.0.0.0` (`docker/8.4/redis.conf`, embedded port 36790),
embedded PostgreSQL starts with `-h 0.0.0.0` (5432), Reverb runs
with `--host=0.0.0.0` (36800), and the optional Xtream-only nginx
instance takes 36401. Compose publishes the app port on all
interfaces so LAN players/TVs can reach M3U/Xtream outputs — the
product's purpose. The tap contract is the opposite shape (one
loopback `127.0.0.1` service on a reserved 18000–18099 port, fronted
by the operator's reverse proxy). Reaching it would require
rewriting five upstream templates to loopback, inventing internal
loopback ports for Redis/Reverb/proxy (upstream's 36790/36800/
8085 are neither tap-reserved nor disclosed as tap-internal), and
replacing the Docker-DNS proxy target logic in the nginx template
(`resolver 127.0.0.11`, `"${M3U_PROXY_NGINX_TARGET}"`) — more
evidence that the loopback service would be a new deployment
upstream does not define, not a configuration of theirs. This is
compounding, not the sole blocker: a loopback-only service with
a reverse-proxy caveat is precedented (`pgbackweb` binds
`127.0.0.1:18015` via `PBW_LISTEN_HOST`). `bluesky-pds` is not
that precedent — per CONTRIBUTING.md, when an upstream binary
exposes no host control the tap keeps the documented command and
records the limitation, so `bluesky-pds` binds all interfaces on
18017 behind its documented reverse-proxy and firewall fronting.
M3U Editor matches neither case: its `0.0.0.0` binds are the
by-design LAN-player shape, not a missing host knob, so the
exception does not apply here.

### 6. License fields contradict each other in-tree

The `LICENSE` file in both repositories is the full
**CC BY-NC-SA 4.0** text; the editor Dockerfile nevertheless labels
the image `org.opencontainers.image.licenses="MIT"`, and
`composer.json` declares the Laravel skeleton's `"license": "MIT"`.
GitHub reports `NOASSERTION` for both repos. Non-commercial terms
alone would not block (`gamevault` ships as `CC-BY-NC-SA-4.0` in
this tap), but a bottle's `license` field must state one honest
answer, and the tree gives three. Recorded as compounding; the
verdict rests on §§1–2 and 4.

## Port registry

No port was allocated, because no formula is proposed. Live
registries were checked at assessment time via the GitHub API:
`main` plus every open PR branch (bump-libosmos-0.30.0,
bump-nib-0.5.2, feat/claper-standalone, feat/dasharr-standalone,
feat/docker-transmission-op-standalone, feat/e2e-shadow-publish,
feat/error-pages-standalone, feat/get-iplayer-standalone,
feat/icecast-standalone, feat/itop-standalone,
feat/keila-standalone, feat/prefetcharr-standalone,
feat/redmine-standalone, feat/rybbit-analytics-standalone,
feat/soularr-standalone, feat/stremio-service-standalone,
feat/taggarr-standalone, feat/whisper-asr-webservice-standalone).
The chain above 18042 (taggarr) is:
18043 error-pages, 18044 kanidm (`main`), 18045 prefetcharr,
18046 whisper-asr-webservice, 18047 soularr, 18049 stremio-service,
18050 itop, 18051 get-iplayer, 18052 redmine, 18053 hickory-dns
(`main`), 18054 photoview (`main`). The first free port at or
above 18055 is therefore **18055** (no claimant and no mention on
any live registry) — recorded for a future formula attempt, but
**not reserved** here: upstream's supported listeners are
36400/36401 (app/Xtream), 36800 (Reverb), 36790 (embedded Redis),
9000 (FPM), 5432 (embedded PostgreSQL) and 8085/38085 (proxy),
none of which maps to a single loopback 180xx service without the
§2 launcher machinery.

## Supported installer alternative (ProxmoxVE, not Homebrew)

The correct vehicle for issue 338 is a ProxmoxVE LXC/VM installer
in Heretek-AI/ProxmoxVE following the Docker pattern already used
there (cf. `ct/docker.sh`, `install/gluetun-install.sh`; no
m3u-editor installer exists yet — community-scripts' Threadfin
and Dispatcharr installers are different products), using
upstream's supported compose deployments pinned to the assessed
images `sparkison/m3u-editor:0.14.9` and
`sparkison/m3u-proxy:0.5.3` (Docker Hub tags carry no `v` prefix):

1. **Modular (upstream-recommended `docker-compose.proxy.yml`):**
   Debian LXC/VM with Docker; editor service (embedded PostgreSQL
   17, `ENABLE_POSTGRES=true`), separate `m3u-proxy` service
   (hardware acceleration available), separate Redis, shared
   internal network; persistent `./data` → `/var/www/config`,
   `pgdata` volume, `./storage` → uploaded assets; operator
   secrets (`M3U_PROXY_TOKEN`, `PG_PASSWORD`, `REDIS_PASSWORD`)
   generated into a `0600` env file, never committed — without it
   Redis falls back to upstream's documented `changeme`
   (`--requirepass ${REDIS_PASSWORD:-changeme}`, reachable from
   every container on the shared internal network); app port
   published for LAN players by design, but only after the
   operator changes the default `admin` / `admin` login
   (upstream documents it for v0.8.x+ with no forced rotation);
   healthchecks on `/up` (editor) and the
   proxy `/health` endpoint as upstream defines them.
2. **All-in-one (`docker-compose.aio.yml`):** single
   `sparkison/m3u-editor:0.14.9` container (embedded PostgreSQL,
   Redis and m3u-proxy under the image's own supervisord) with
   the same data/storage volumes and env-file secrets — except
   its embedded-Redis password comes from `M3U_PROXY_TOKEN`
   (`REDIS_PASSWORD=${M3U_PROXY_TOKEN:-changeme}` in
   `docker-compose.aio.yml`), not `REDIS_PASSWORD`, so rotating
   only `REDIS_PASSWORD` does not rotate AIO Redis — the
   simpler LXC script, at the cost of upstream's documented
   no-hardware-acceleration caveat. Front either shape with the
   operator's TLS reverse proxy for anything beyond the LAN, per
   upstream's external-all nginx/Caddy variants.

## Recommendation

Keep issue 338 in Heretek-AI/ProxmoxVE as a Docker-pattern
LXC/VM installer request using the compose deployments above
(pinned `0.14.9`/`0.5.3` images, `/var/www/config` + `pgdata`
persistence, `0600` secret env file), and do not add an M3U
Editor formula, standalone package, or port reservation to this
tap. Building one would require reimplementing upstream's
546-line container entrypoint and eleven-program supervisor as
generated shell — across a second repository's floating Python
closure and a SourceForge-sourced C build — to produce a
loopback-only topology upstream neither defines nor tests, for a
product whose players reach it over the LAN by design.

The verdict would only change if upstream shipped a supported
non-Docker production deployment: a pinned, prefix-relocatable
artifact (or lockfile-complete source build) whose runtime
lifecycle (config rendering, migrations, queue/websocket/scheduler
supervision, secret generation) is defined outside a container
entrypoint, with loopback-bindable listeners and a proxy version
pinned by the editor release rather than by branch tip at image
build time. That is not the `v0.14.9` / `v0.5.3` design assessed
here.
