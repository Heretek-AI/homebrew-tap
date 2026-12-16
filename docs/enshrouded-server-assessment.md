# Enshrouded Server packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 345, "[Upstream request] Enshrouded
Server" (synced from community-scripts/ProxmoxVE discussion 8278). The
request names `jsknnr/enshrouded-server` as a repository that "provides a
way to run an Enshrouded dedicated server in a container".

Verdict: **BLOCKER — do not add a `Formula/enshrouded-server.rb`, a
`pkg/packages.json` entry, or a service port.** The named upstream is not
a server-manager application and contains no Enshrouded server code at
all: it is Docker packaging (a `Dockerfile`, an `entrypoint.sh`, compose
files, and a Helm chart) around Keen Games' proprietary Windows dedicated
server binary, which is downloaded from Steam at container start and run
under GE-Proton/Wine. The product's network surface is two LAN/WAN-facing
UDP ports for remote game clients — the opposite of this tap's contract
(per-user loopback service on one reserved `180xx` port, bottled
unprivileged, no system mutation). There is no genuine loopback path:
a loopback-only Enshrouded server cannot be joined by any player. No
formula was written.

## What Enshrouded Server is

Verified identification (issue text, upstream README/metadata, Steam):

- `jsknnr/enshrouded-server` (MIT, assessed at tag `v2.4.0`, commit
  `a06a798`, 2026-10-18) describes itself as "Run Enshrouded dedicated
  server in a container. Optionally includes helm chart for running in
  Kubernetes." It is **not** a web UI, manager panel, or application
  server. Its tree is `container/Dockerfile`, `container/entrypoint.sh`,
  two compose files, two example JSON configs, `helm/`, raw Kubernetes
  manifests, and a `makefile`.
- *Enshrouded* is Keen Games' proprietary game (Steam parent app
  `1203620`, Windows). Its dedicated server is Steam app `2278520`
  ("Enshrouded Dedicated Server", free to download, `oslist: windows`).
  The actual server program is the Windows binary
  `enshrouded_server.exe`, distributed only through Steam — the MIT
  license of the wrapper repo does not cover it.
- The wrapper's `Dockerfile` (Debian 13 slim) prepares the environment,
  and its `entrypoint.sh` performs the real work on every start: it
  downloads/validates the Windows server via SteamCMD anonymous login
  (`+@sSteamCmdForcePlatformType windows … +app_update 2278520
  validate`), generates `enshrouded_server.json` from environment
  variables with `jq`, then launches the `.exe` through GE-Proton:
  `proton run enshrouded_server.exe`.

## Evidence

### 1. There is no bottleable upstream artifact — only a Docker image and shell scripts

`CONTRIBUTING.md` requires bottleable defaults: a non-interactive,
reproducible install from a pinned `sha256` URL so `brew test-bot` can
build a bottle. Upstream offers nothing of the kind:

- The `v2.4.0` GitHub release has **zero release assets**; the tags
  version only the wrapper scripts. There is no source tarball of a
  server (there is no server source), no Linux binary tarball, and no
  prebuilt package a formula could pin.
- The only published runnable artifact is the Docker Hub image
  `sknnr/enshrouded-dedicated-server:latest` — a single `amd64` Linux
  image of 773,896,829 bytes. A container image is not a Homebrew bottle
  (cf. the Docker-only `docker-transmission-openvpn` assessment in this
  tap): pouring it would require a Docker daemon, which `brew services`
  does not provide.
- Both runtime downloads in the `Dockerfile` are unpinned
  download-and-extract with no checksum: `curl -sqL
  …/steamcmd_linux.tar.gz | tar zxvf -` and the same pattern for the
  GE-Proton tarball, followed by a `sed -i` patch of GE-Proton's
  `proton` script (to re-enable `lsteamclient`, which the server needs
  for Steamworks). A formula that copied this would be an unpinned
  installer script, not a reproducible bottle.

### 2. The payload is a proprietary, ~8 GB Windows depot that Steam updates independently

- SteamCMD depot `2278521` for app `2278520` has a manifest size of
  8,049,338,143 bytes (~8.0 GB). The entrypoint re-runs
  `steamcmd … +app_update 2278520 validate` on **every** container
  start, so the keg contents would silently change underneath any
  pinned `sha256` whenever Keen Games ships a server update — and
  every `brew test` / bottle build would need multi-GB Steam CDN
  egress plus an anonymous Steam login.
- Redistributing that depot inside a GHCR bottle would also be wrong
  on its face: it is Keen Games' proprietary Windows executable plus
  Valve's SteamCMD and GE-Proton binaries, none of which this tap
  may re-host, and none of which its license (MIT, wrapper only)
  covers. Homebrew bottles here publish tap-owned builds of upstream
  code (see the exemplar `Formula/pgbackweb.rb`, built from its pinned
  source tarball), not third-party game payloads fetched at runtime.

### 3. No genuine loopback path exists — the product is a LAN/WAN UDP game server

This tap's contract is a service bound to `127.0.0.1` on one port in
the reserved `18000-18099` range (`scripts/port_registry.json`,
enforced by `tests/test_repo_consistency.py`). Enshrouded's surface
is the inverse:

- Defaults bind **all interfaces**: `"ip": "0.0.0.0"` and
  `"queryPort": 15637` in the shipped `enshrouded_server.json`, and
  `SERVER_IP=0.0.0.0` / `PORT=15637` in the entrypoint and compose
  file. The second port, Steam query `27015`, is published alongside
  it: compose maps `"15637:15637/udp"` and `"27015:27015/udp"`, and the
  Helm chart renders both as UDP `LoadBalancer` services.
- The upstream README's troubleshooting section tells operators to
  open those UDP ports on their router and port-forward them to the
  host — i.e. the documented, intended deployment is reachable by
  remote players over the Internet. `SERVER_IP` is technically
  configurable, but binding `127.0.0.1` produces a server no client
  can join (the game client is a Windows/Steam desktop or console
  title, not something running on the server host), defeating the
  product entirely. Renumbering `queryPort` into `18000-18099` would
  still leave the second UDP port and the all-interfaces bind; it
  would loopback-wrap nothing and satisfy no user.
- Contrast `pgbackweb`: there a loopback HTTP service on `18015`
  *is* the product. Here the loopback variant would be a TLS-free
  control-less game exe listening where nobody can play.

### 4. The required runtime is apt/Wine/Proton machinery Homebrew cannot express

The `Dockerfile`'s system contract, none of which a per-user
`brew service` can perform:

- `dpkg --add-architecture i386` plus apt packages (`winbind`, `dbus`,
  `libvulkan1`, `libfreetype6`, `lib32gcc-s1`, `procps`, locales),
  a dedicated `steam` user/group (uid/gid `10000`), locale generation,
  and `dbus-uuidgen --ensure=/etc/machine-id` — system-level mutation
  of exactly the kind this tap forbids (cf. the OPSI and GNS3
  assessments).
- A persistent `savegame` volume whose ownership must be exactly
  `10000:10000` (checked by the entrypoint before start), log
  symlinking to `/proc/1/fd/1`, and an 8 GB Steam-managed install tree
  under the service account — lifecycle state well outside
  `var/<formula>` keg semantics, with the runtime-packaging-review
  readiness contract (validated state, identity, pins) unenforceable
  because the payload self-updates via Steam on every start (§2).
- The Homebrew dependency set does not exist (verified against the
  local Homebrew installation): **`wine` has no formula** ("No
  available formula with the name wine"), **`proton-ge-custom` has
  no formula**, and **`steamcmd` is a macOS-only cask** (`Required:
  macOS`) — so on Linux, where GE-Proton can actually run, none of
  the three legs can be a `depends_on`; on macOS, where the cask
  exists, GE-Proton and the Windows-exe-via-Proton path do not run
  at all. The image is `amd64`-only, so arm64 bottles are impossible
  on every platform.

### 5. An honest `test do` block cannot exercise the product

Per the runtime-packaging-review skill, a green `brew install` is not
enough; the lifecycle must be exercised. A truthful test here would
need: an anonymous Steam login, an ~8 GB depot download, a GE-Proton
launch of a Windows executable, and a wait for the UDP query port
(the entrypoint itself polls `/proc/net/udp` for up to 150 × 2 s
before declaring the server up) — inside hosted/macOS bottle builders
that either cannot run Proton or would need Steam CDN egress and
exactly the unpinned runtime fetch §1–§2 reject. What remains
testable without the payload is artifact existence
(`entrypoint.sh` is executable, the example JSON parses) — the
"Weasis pattern" already rejected in this tap, certifying a service
that can never do the job it is installed for.

### 6. Partial subsets do not satisfy the request

- The `entrypoint.sh` alone in a keg: an unpinned runtime installer
  for a proprietary Windows binary (§1, §2, §4), not a bottle.
- The `Dockerfile`/compose files in a keg: a launcher that requires
  a Docker daemon and publishes UDP ports on all interfaces — the
  deployment ProxmoxVE already knows how to script, not a
  `brew service`.
- The Helm chart / Kubernetes manifests: cluster packaging with
  `LoadBalancer` UDP services; equally inapplicable to a per-user
  loopback tap.

## Port census (live-verified, nothing reserved)

Checked 2026-12-16 against `main`'s `scripts/port_registry.json` and
every open pull-request branch of Heretek-AI/homebrew-tap via the
GitHub API. On `main`, tap-facing ports in use run from `18001`
(gufo) to `18054` (photoview), including `18015` (pgbackweb), `18033`
(mybibliotheca), `18036` (lemmy), `18039` (nutify), `18044` (kanidm),
and `18053` (hickory-dns). Open branches additionally hold: `18030`
dasharr (#191), `18034` icecast (#197), `18035` rybbit (#199),
`18040` keila (#207), `18041` claper (#209), `18042` taggarr (#208),
`18043` error-pages (#222), `18045` prefetcharr (#226), `18046`
whisper-asr-webservice (#223), `18047` soularr (#224), `18049`
stremio-service (#229), `18050` itop (#228), `18051` get-iplayer
(#227), and `18052` redmine (#230). The next free sequential
tap-facing port after the highest claim (`18054`) would be **18055**,
and `18048` is also unclaimed in the registry — but **no port is
reserved here**: §3 shows there is no loopback service for a reserved
port to describe, and Enshrouded's real ports (`15637`/`27015` UDP)
sit outside the tap range by design.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 345 is a ProxmoxVE community script in
the ProxmoxVE repository, following upstream's own documented paths:

1. **Docker/Podman on a Docker-capable VM or privileged LXC host
   (upstream's preferred path):** install Docker, pin the upstream
   image (`sknnr/enshrouded-dedicated-server:v2.4.0` or
   `proton-v2.4.0` rather than a floating `latest`), create the
   persistent volume mounted at `/home/steam/enshrouded/savegame`,
   publish `15637:15637/udp` and `27015:27015/udp`, and set
   `SERVER_NAME`, a strong `SERVER_PASSWORD` (unset means a public
   server, per the entrypoint warning), `SERVER_SLOTS` (max 16), and
   `SERVER_IP` deliberately. Add Proxmox firewall rules for the two
   UDP ports and, for Internet play, router NAT forwarding to the
   host; back up the savegame volume. Upstream's compose file and
   Quadlet unit are ready-made templates for the script to adapt.
2. **Native Debian LXC/VM without Docker (replicating the
   Dockerfile as an installer):** on an x86_64 Debian host, create
   the `steam` user (10000:10000), enable `i386`, install the apt
   set from upstream's `Dockerfile`, fetch SteamCMD and GE-Proton
   11-9 (applying upstream's `lsteamclient` patch), let SteamCMD
   install app `2278520` as Windows, and run the game config
   (`enshrouded_server.json`: name, `ip`, `queryPort`, password in
   `userGroups`, slot count) under a systemd unit as the `steam`
   user with `savegame/` persisted outside the install tree. This
   is precisely apt + Steam + Wine system setup that belongs in a
   ProxmoxVE script, not a bottle.
3. **Kubernetes (upstream Helm chart):** for existing clusters,
   `helm install enshrouded jsknnr/enshrouded-dedicated-server`
   with values for name/password/ports and a persistent volume
   claim; the chart's UDP `LoadBalancer` services are the
   cluster-native equivalent of option 1.

In all three, players connect to the host's LAN/WAN address on
`15637` UDP with the server password, and world saves live on the
persistent volume — the deployment model the issue is asking
ProxmoxVE to script.

## Recommendation

Keep issue 345 in Heretek-AI/ProxmoxVE as a container/LXC installer
request (upstream Docker image or the native Debian replication
above), and do not add an Enshrouded Server formula, standalone
package, or port reservation to this tap. The blocker is structural,
not a missing knob: the only upstream artifact is a Docker image
around an ~8 GB proprietary Windows depot fetched unpinned from
Steam at every start and executed through GE-Proton — no
prefix-relocatable binary, no loopback mode, no bottleable revision.
The verdict would only change if Keen Games (or the wrapper project)
shipped a native Linux dedicated server as a pinned, prefix-installable
tarball with a configurable bind address and no SteamCMD/Wine runtime
fetch. That is not the product assessed here.
