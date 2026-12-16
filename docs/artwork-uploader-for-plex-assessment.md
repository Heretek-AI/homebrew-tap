# Artwork Uploader for Plex packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 351, "[Upstream request] Artwork
Uploader for Plex" (synced from community-scripts/ProxmoxVE discussion
8470, upvotes: 1). The synced issue names no website or source
repository; the upstream discussion names
https://github.com/mscodemonkey/artwork-uploader-plex, which is the
upstream assessed here ("A tool to help upload sets of posters from
ThePosterDB and MediUX to your Plex server in seconds!", 46 stars).

Verdict: **BLOCKER — do not add a
`Formula/artwork-uploader-for-plex.rb`, a `pkg/packages.json` entry, or
a service port.** Two independent defects each block an honest bottle.
First, upstream ships **no license at all**: the repository reports
`license: null`, the `v1.7.0` tree contains no `LICENSE`/`COPYING` file
anywhere, and a Homebrew formula cannot declare a `license` field it
cannot substantiate — bottling and redistributing this code through
GHCR under an invented SPDX identifier would misstate the governing
terms (the same reasoning that rejected the unlicensed Orborus agent in
the Shuffle assessment). Second, there is **no genuine loopback bind
path**: the web host is hardcoded to `0.0.0.0` in
`core/constants.py:19` (`DEFAULT_WEB_HOST = "0.0.0.0"`), passed straight
to SocketIO in `artwork_uploader.py` (`setup_web_sockets`), and the
only upstream knob is `--port` (`models/arguments.py`). A live run
confirmed the process listening on `0.0.0.0:18055` with `--port 18055`.
Making the bottle loopback-only would require patching upstream's
bind default at build time — forking behaviour upstream does not offer
— and even that patch cannot cure the missing license. The app is
otherwise a single Python/Flask program that runs natively (verified
live, §5), so the correct vehicle is a ProxmoxVE LXC installer (Docker
Compose or native venv), not a Homebrew formula. No formula was
written, and no build is claimed. No port was reserved (§"Port
registry").

## What Artwork Uploader for Plex is

Artwork Uploader applies custom artwork (posters, title cards,
season/show covers, backgrounds, square art, collection posters) from
ThePosterDB or MediUX sets/URLs — or uploaded ZIP files — to matching
items in a Plex library, or saves the assets locally (Plex local media
assets or a Kometa asset directory). It has a Flask + Socket.IO web UI,
a bulk-import scheduler with missed-run catch-up, Sonarr/Radarr
webhooks, optional basic/OIDC authentication, Apprise notifications,
and optional Kometa auto-run. Settings, the Plex token, the webhook
token, the OIDC client secret and the basic-auth password hash all
live in `config/config.json`. The assessment is pinned at release
`v1.7.0` (published 2026-12-14; tag commit
`272e89534d7d7369a882a73da2d424329bcab5ce`; GitHub archive tarball
1,561,098 bytes for the release source asset, archive-download sha256
`30302dbf349996b5cad5c19e74bd6b054223394c1beae6f3f7ebf7841cdd8f43`,
downloaded and inspected locally). Release assets are source-only
(`artwork-uploader-plex-1.7.0-source.tar.gz`/`.zip`); there is no
binary asset to pin.

## Evidence

### 1. No license — the bottle cannot be declared honestly

- `gh api repos/mscodemonkey/artwork-uploader-plex` reports
  `"license": null`; the App license endpoint returns 404.
- A recursive tree listing of tag `v1.7.0` contains no path matching
  `*licen*` or `*copying*`; the root listing has no `LICENSE` file, and
  `README.md`/`RELEASE.md` mention no license or copyright grant.
- Every formula in this tap declares a substantiated `license` (see the
  `license "…"` assertions throughout `tests/test_standalone_pkg.py`),
  and `brew audit --strict` requires one. With no upstream grant, any
  SPDX value in a formula would be invented, and publishing bottles to
  GHCR would redistribute all-rights-reserved code.

This defect is not fixable from the packaging side: only upstream can
add a license. It alone blocks the formula regardless of §2.

### 2. No upstream loopback knob — `--port` only, host hardcoded `0.0.0.0`

- `core/constants.py:19`: `DEFAULT_WEB_HOST = "0.0.0.0"` (port default
  `DEFAULT_WEB_PORT = 4567` on the line above).
- `artwork_uploader.py` imports `DEFAULT_WEB_HOST` and
  `setup_web_sockets()` calls
  `web_routes.start_web_server(web_app, DEFAULT_WEB_HOST, port or DEFAULT_WEB_PORT, …)`;
  `start_web_server` in `web_routes.py` passes `host=web_host` to
  `socketio.run(..., allow_unsafe_werkzeug=True)`.
- `models/arguments.py` defines `--port` but no `--host`, and no
  environment variable for the bind host exists anywhere in the tree
  (the only `HOST` environment reads are Docker/Kometa related).
- Live verification (Python 3.13 venv from the pinned tarball,
  `python artwork_uploader.py --port 18055`): `GET /api/health` →
  200 `{"status":"healthy",…,"version":"1.7.0"}`, `GET /` → 200, and
  `ss` showed the listener as `0.0.0.0:18055`. `--port` works; the
  host does not move.

Contrast the `pgbackweb` exemplar: `PBW_LISTEN_HOST`/`PBW_LISTEN_PORT`
env knobs let its service block bind `127.0.0.1:18015` with no source
changes. Here, loopback requires editing upstream source
(`inreplace core/constants.py … "127.0.0.1"`). `CONTRIBUTING.md` says
that where a binary exposes no host control, the documented command is
kept and the limitation recorded — it does not authorise silently
forking the bind default — and this assessment's gate is a *genuine*
(upstream-offered) loopback path. A patched bottle would also diverge
from every other way users run the binary (Docker, venv, PyInstaller
spec), with no upstream test covering the patched constant. The patch
question is academic anyway: §1 blocks the bottle even if the bind is
patched.

### 3. State layout is source-tree relative, not keg relative

Upstream assumes it owns its working tree (Docker `WORKDIR
/artwork-uploader`, or a `git clone` + venv):

- CWD-relative: `config/config.json` (`DEFAULT_CONFIG_PATH`), the
  stable Plex client id `config/.plex_client_id` (created at import in
  `artwork_uploader.py`), `config/run_history.json`,
  `config/asset_index.db`, and `logs/` (`DEFAULT_LOG_PATH`,
  `logging_config.setup_logging`).
- Exe-relative: `BulkFileService(get_exe_dir())` resolves bulk imports
  under `<source tree>/bulk_imports/` (`services/bulk_file_service.py`,
  base from `UtilityService.get_exe_dir()`, i.e. the directory above
  `services/`).

A keg would need both bases redirected into `var/` (symlinked
`config`/`logs`/`bulk_imports` in libexec plus a launcher `cd`, the
`mybibliotheca` data-symlink pattern) before any secret-bearing
`config.json` (Plex token, OIDC secret, auth hash, webhook token,
schedules) could survive an upgrade. That is buildable — but it is
compounding surgery on top of §§1–2, not a reason to ship.

### 4. Docker-centric extras and dead GUI dependencies

- The canonical install is Docker: `Dockerfile` (`python:3.14-slim-bookworm`
  plus the `docker.io` CLI, `ENTRYPOINT ["python", "artwork_uploader.py"]`,
  healthcheck on `localhost:4567/api/health`) and
  `docker-compose.example.yml` publishing `4567:4567` on all interfaces
  with `./config`, `./bulk_imports`, `./logs` bind mounts.
- The optional Kometa auto-run (`kometa/kometa_runner.py`, settings
  `kometa_auto_run`/`kometa_container_name`) shells out to Docker
  (container exec via the socket or `DOCKER_HOST`); in the Compose
  file it needs the host `/var/run/docker.sock` or a socket-proxy
  sidecar. An unprivileged brew service cannot offer that feature.
- `requirements.txt` includes `customtkinter==5.2.2` and
  `darkdetect==0.8.0`, which nothing in the tree imports (no
  `customtkinter`/`tkinter`/`darkdetect` references in any `.py` file)
  — dead weight from the pre-web-UI era that a venv install drags in
  for nothing.

None of §4 is fatal on its own (Kometa auto-run is opt-in; the core
Plex-upload path needs no Docker), but it confirms upstream's supported
deployment shape is a container or a hand-run venv, not a keg service.

### 5. What does work natively

The core is a single Python ≥3.12 program and it runs headless: a
Python 3.13 venv from the `v1.7.0` tarball installed
`requirements.txt` cleanly, booted with no Plex server configured
(web UI still serves; Plex connection failures are warnings in web
mode), created `config/config.json`, `config/.plex_client_id` and
`bulk_imports/bulk_import.txt` on first run, and answered
`/api/health` and `/` with 200. So an LXC installer has a real,
supported native path (§"Supported installer alternatives") — the
blocker is the tap contract (license + genuine loopback keg service),
not the application.

## Loopback paths considered

- **Upstream knob (`--host`/env/config):** does not exist (§2). Only
  `--port` is configurable. Rejected — this is the gate.
- **Build-time `inreplace` of `DEFAULT_WEB_HOST` to `127.0.0.1`:**
  would make the shipped bottle bind loopback, but it forks upstream
  behaviour with no upstream knob or test coverage, contrary to the
  tap's "do not invent flags" rule — and §1 (no license) still blocks
  bottling. Rejected.
- **`bluesky-pds`-style `0.0.0.0` bind with a proxy/fronting caveat:**
  the tap has shipped that exception with registry notes, but it is
  not a genuine loopback path, and the missing license blocks it
  regardless. Rejected.
- **Wrapping the upstream Docker image from a launcher:** a
  `service do` block supervising `docker compose up` inside a keg is
  the ProxmoxVE installer vehicle, not a formula. Rejected here;
  recommended below instead.

## Port registry

No port was allocated or reserved. Live census performed 2026-12-16
against `scripts/port_registry.json` on `main` and on every open-PR
branch head in Heretek-AI/homebrew-tap: `main` tops out at 18054
(photoview; also 18053 hickory-dns, 18044 kanidm), and open-PR heads
claim up to 18052 (redmine; 18040 keila, 18041 claper, 18042 taggarr,
18043 error-pages, 18045 prefetcharr on the enshrouded/m3u-editor
branches, 18046 whisper-asr-webservice, 18047 soularr, 18049
stremio-service, 18050 itop, 18051 get-iplayer). No open-PR head claims
any port ≥18055, so the first free tap-facing port at or above 18055
is **18055** — recorded here for accuracy, but deliberately **not
reserved**: there is no loopback service to bind it to, and upstream's
supported deployments listen on `0.0.0.0:4567` (Docker or venv). A
future candidate must recompute the port once the open-PR claims
settle.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 351 is a ProxmoxVE community-script LXC
installer following upstream's two supported paths at the pinned
release (`v1.7.0`, tag commit `272e8953…` above):

1. **Docker path (upstream-recommended):** a Debian LXC/VM with Docker
   Engine + Compose v2 (real nested Docker, not a brew service). Use
   upstream's `docker-compose.example.yml` with the
   `ghcr.io/mscodemonkey/artwork-uploader` image **pinned by digest**
   at install time instead of floating `:latest`, with `./config`,
   `./bulk_imports` and `./logs` directories owned by the container
   user, `TZ` set, and `RUNNING_IN_DOCKER=1`. Restrict the published
   port before first start: rebind to `127.0.0.1:4567:4567` (or the
   proxy host only) in a `docker-compose.override.yml`, or filter with
   `DOCKER-USER` firewall rules — upstream's example publishes
   `4567:4567` on all interfaces. Only if Kometa auto-run is wanted,
   add the `/assets`/`/kometa_config` mounts and the socket-proxy
   sidecar (or the read-only Docker socket mount) from the example.
2. **Native venv path:** Debian LXC with `python3` ≥3.12, fetch the
   pinned `v1.7.0` source tarball (sha256 in §"What … is"), create a
   venv, `pip install -r requirements.txt`, and run
   `python artwork_uploader.py --port 4567` under a systemd unit with
   `WorkingDirectory` set to the install tree (config, bulk imports
   and logs are relative to it, §3). Bind-restrict with the host
   firewall or a loopback reverse proxy, since the host is hardcoded
   `0.0.0.0` (§2) — do not expose 4567 directly.
3. **First-run configuration:** open the web UI, set the Plex base URL
   and token and pick TV/movie libraries in Settings (written to
   `config/config.json` — back this file up; it holds the Plex token,
   webhook token and any OIDC secret), and enable basic or OIDC
   authentication before fronting it with a TLS reverse proxy
   (upstream recommends auth for any externally reachable instance;
   the webhook token protects the Sonarr/Radarr endpoints).
4. **Verify end to end:** `curl http://127.0.0.1:4567/api/health` →
   200 with `"version":"1.7.0"`, load the web UI, connect a real Plex
   library in Settings, and run one small upload (ZIP or single set)
   before scheduling bulk imports.
5. **Upgrades/backups:** `docker compose pull && docker compose up -d`
   (pin/record digests) or re-extract the new pinned tarball into the
   venv path; back up `config/` (secrets + schedules + asset index),
   `bulk_imports/` and `logs/` together.

## Recommendation

Keep issue 351 in Heretek-AI/ProxmoxVE as a Docker-Compose (or native
venv) LXC installer script following upstream's install guide at
`v1.7.0`, citing this assessment; do not add an
Artwork Uploader for Plex formula, standalone package, or port
reservation to this tap. The application is a single Python/Flask
program whose core path runs natively, but upstream publishes it with
no license whatsoever — so no formula `license` can be declared
honestly and no bottle can be redistributed — and with its bind host
hardcoded to `0.0.0.0` (`--port` only), so there is no genuine
loopback service path for a keg to offer without forking upstream
source.

The verdict would only change if upstream (a) added an SPDX license
grant (a `LICENSE` file the tap can declare), and (b) shipped a
loopback-bindable host knob (a `--host` flag or environment variable,
documented like `pgbackweb`'s `PBW_LISTEN_HOST`), ideally with the
state directories relocatable under one data root. Neither exists at
`v1.7.0`.
