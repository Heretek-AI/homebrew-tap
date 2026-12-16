# ArchiveTeam Warrior packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 304, "[Upstream request] ArchiveTeam
Warrior" (synced from community-scripts/ProxmoxVE discussion 6490,
2025-08-02, by ginjugg). The request describes the Warrior as it is
documented upstream: "a virtual archiving appliance" — "a container
running inside a virtual machine" that downloads sites for Archive Team
projects, uploads the results, and takes tasks from and reports progress
to the Tracker.

Verdict: **BLOCKER — do not add a `Formula/archiveteam-warrior.rb`, a
`pkg/packages.json` entry, or a service port.** The requested artifact is
a virtual-machine appliance (OVA/qcow2/vmdk/vhdx disk images) whose guest
OS manages a prebuilt Docker image. The container-only form upstream also
documents is that same prebuilt Docker image
(`atdr.meo.ws/archiveteam/warrior-dockerfile`, built on the
`grab-base` project images), not a prefix-relocatable native binary: it
hardcodes web port 8001 and absolute `/home/warrior` paths, downloads its
project grab scripts and their dependencies at runtime, and is kept
current only by hourly Watchtower/self-update machinery. The
container-in-VM isolation is the product's safety story, and
ArchiveTeam's data-integrity rules forbid running modified grab scripts
against the public Tracker. Stripping all of that away leaves either a
disk image in a keg that no `brew services` unit can boot, or a native
re-implementation that runs runtime-downloaded project code directly on
the host — the opposite of what upstream ships and of what the issue
asks ProxmoxVE to install. The honest delivery vehicle is a ProxmoxVE
installer: import the official Warrior 4 qcow2 as a VM, or provision a
Docker host (VM preferred) running the upstream compose pair
(warrior + Watchtower). No formula was written.

## What a Warrior is

Upstream documents three layers, inside out:

1. **Grab scripts** — one per archiving project (e.g. youtube-grab). They
   do the actual DPoS (Distributed Preservation of Service) work:
   requesting items from the Tracker, downloading to WARC (via
   ArchiveTeam's custom `wget-lua`), reporting progress, and rsyncing
   results back.
2. **The Warrior container** — the seesaw-kit `run-warrior3` runner. It
   "automatically downloads grab scripts and their dependencies, isolates
   them while they're running", provides the web interface for choosing
   and configuring projects (default port 8001), and lets the operator
   pick a downloader name, a selected project (or `auto`), and item
   concurrency.
3. **The Warrior VM** — a custom Alpine Linux appliance (Warrior 4) that
   manages the Docker containers (creating/updating/starting
   `watchtower` and `warrior`, rebooting on failure) and "provides
   additional isolation".

Upstream is explicit that the VM "does not directly run what is listed
in the Dockerfile. The VM actually is an operating system shell that
runs and manages Docker containers"; layer 3 may be omitted by
command-line users in favour of layer 2, but layer 1 on bare metal
"is no longer supported due to the complexity of dependency management
without containerization".

## Evidence

### 1. The requested artifact is a VM disk image, not a bottleable binary

The release assets for the current stable appliance (Warrior 4.2.0,
2025-10-22, `ArchiveTeam/warrior4-vm`) are
`archiveteam-warrior-v4.2-*.ova` (165 MiB published as 173,847,040
bytes), `.qcow2.gz`, `.vhdx.zip`, and `.vmdk.zip` — a whole Alpine guest
expanding to a 60 GB disk, with shell services
(`warrior4-appliance`, its tty1 display, dnscrypt-proxy) that create and
supervise Docker containers and reboot the guest on failure. A Homebrew
formula can only pour files into a keg and start them with a per-user
`brew services` unit; no formula in this tap boots a guest OS, and a keg
containing a 165 MiB disk image passes no meaningful `test do` (it cannot
be started headlessly by test-bot, and `brew linkage` has nothing to say
about it). This is the GNS3-VM shape in this tap's assessments: the
requested thing is legitimately a hypervisor image, and the installer
that imports it is the packaging-in-ProxmoxVE answer.

### 2. The container-only form is a prebuilt Docker image with hardcoded port and paths

Upstream's supported no-VM path is the published image
`atdr.meo.ws/archiveteam/warrior-dockerfile` (plus a `nickfedor/watchtower`
companion). Its `Dockerfile` (label version `20261209.01` at assessment)
is a multi-stage copy assembly, not a build of one program:

- `FROM atdr.meo.ws/archiveteam/grab-base:nss`, itself
  `python:3.9-slim-bookworm` plus a copied custom `wget-lua`
  (v1.21.3-at-{openssl,gnutls,nss}) with its libraries and CA certs,
  `pledge` (OpenBSD-style sandbox binary, built from a pinned tarball),
  luarocks packages (a patched `luasocket` rockspec, `miniblooms`),
  rsync/git/gcc/tini, and `pip install … seesaw-kit` pinned to a
  specific git commit (`c4b92408328524abf3c3b770204804d7c6b80f40`).
- It then copies three differently-built `wget-lua` binaries into the
  data dir (`wget-at`, `wget-at-openssl`, `wget-at-gnutls`,
  `wget-at-nss`) so individual projects can select a TLS backend, clones
  `ArchiveTeam/warrior-code2` unpinned (`git clone --depth 1
  --recurse-submodules`), and adds a `start.py` whose only job is
  seeding `projects/config.json` from environment variables and exec'ing
  `run-warrior3 --projects-dir /home/warrior/projects --data-dir
  /home/warrior/data --warrior-hq https://warriorhq.archiveteam.org
  --port 8001 --real-shutdown`, under `tini`, with a wget healthcheck
  against `localhost:8001`.

There is no upstream host or port knob to renumber: `start.py` hardcodes
`--port 8001` and the absolute home directories, and the Dockerfile
`EXPOSE`s 8001. Renumbering exists only as Docker `--publish
<host>:8001` — a property of the container runtime on the host, which is
exactly the layer a ProxmoxVE installer owns and a `brew services` block
cannot express (§5). This tap's contract (`CONTRIBUTING.md`,
`scripts/port_registry.json`: every `service do` binds loopback on one
reserved `18000-18099` port — cf. the `pgbackweb` exemplar's
`PBW_LISTEN_HOST=127.0.0.1` / `PBW_LISTEN_PORT=18015`) would require
either patching upstream's launcher to move the port (see §4 on why
patching this stack is disallowed territory) or wrapping `docker run`,
which no formula in this tap does: every Docker-upstream app here
(bluesky-pds, crawlab, cal-com, whishper, …) is packaged by building its
real binary natively, because upstream ships buildable source for the
service itself. Warrior ships a Dockerfile for an image; there is no
equivalent single service binary to build.

### 3. Isolation is the product; a native service defeats it

The issue text itself sells the appliance on containment: "The warrior is
a container running inside a virtual machine, so there is almost no
security risk to your computer." Upstream repeats the point at every
layer: the container "isolates them while they're running", the VM
"provides additional isolation", grab scripts are sandboxed (the
`pledge` binary and per-project `wget-at` selection in grab-base), and
running grab scripts without a container was abandoned as unsupported.
Those grab scripts are not part of a pinned release: the warrior
downloads them (and their dependencies) at runtime from the projects
infrastructure, i.e. the service's working payload is code fetched after
install, executed continuously, and shaped by whichever project the
Tracker is running. A `brew services` unit running seesaw natively in an
LXC would execute that downloaded code directly on the host filesystem
as the service user — precisely the arrangement upstream's three-layer
design exists to avoid, and the opposite of the issue request.

### 4. The runtime is deliberately self-mutating and unpinned; ArchiveTeam forbids modified scripts

CONTRIBUTING.md requires bottleable defaults that are "non-interactive
and reproducible" with every source URL pinned by `sha256`, and the
runtime-packaging-review skill requires validated state, runtime
identity, and effective pins to agree before a service is "ready". The
Warrior is designed to violate each of those on purpose:

- The VM and container "fetch the latest updates" on boot, update their
  code every hour, and may reboot to apply updates; the recommended
  Docker setup pairs Watchtower (`--interval 3600`, mounting
  `/var/run/docker.sock`) to recreate the warrior container from the
  newest image hourly. A bottle poured today would be silently superseded
  by image/code fetched tomorrow — there is no stable keg content whose
  `brew test` certifies tomorrow's service.
- `warrior-dockerfile` publishes no GitHub releases or tags (only the
  Dockerfile `LABEL version`), clones `warrior-code2` at whatever
  `master`/`development` head exists at image-build time, and
  `warrior-code2` itself (Unlicense; last pushed 2025-07-05) is now mostly
  legacy VM boot scripts — the live runner is seesaw-kit's
  `run-warrior3` arriving via grab-base's pip requirements. Pinning "the
  Warrior" would mean inventing a composite of at least four upstream
  repositories (`grab-base-df`, `seesaw-kit`, `warrior-dockerfile`,
  `warrior-code2`) plus three TLS variants of a custom wget fork that
  has no Homebrew formula (`brew info wget-lua`: no available formula)
  and patched Lua rocks — none of it a depends_on set this tap can
  express honestly.
- Most decisively, ArchiveTeam's integrity rules prohibit the patching
  a native port would need: "it is imperative that users contributing to
  Archive Team projects do not modify the project scripts"; "running
  modified scripts against the public tracker or target is prohibited
  (no matter how small the change) and may result in a permanent ban",
  because data integrity (original HTTP headers in correct WARCs from
  real IP addresses) is the project's whole point. A tap formula that
  relocates paths, renumbers the port, or substitutes Homebrew
  python/lua/wget for the pinned grab-base userspace is modifying the
  stack that runs against the public Tracker. (The license picture is
  likewise composite: warrior4-vm and grab-base-df are MIT, warrior-code2
  is Unlicense, seesaw-kit carries no SPDX-detected license, and
  warrior-dockerfile declares none — another reason there is no single
  upstream artifact to pin.)

### 5. A Docker-wrapper formula fits neither the service model nor verification

The remaining formula shape — a launcher that shell-outs to `docker run
--publish 127.0.0.1:<180xx>:8001 atdr.meo.ws/archiveteam/warrior-dockerfile`
(upstream's own compose file publishes `8001:8001` and lets Watchtower
recreate the container hourly) — fails this tap's lifecycle rules:

- It depends on a system Docker daemon and a root-equivalent socket
  (Watchtower's whole function is controlling the daemon), outside the
  keg and outside the per-user unit model; `brew services` must remain a
  non-sudo unit with nothing upstream-supplied exposed beyond loopback.
- The image is mutable (`:latest`-style pulls at runtime), so the poured
  keg certifies neither the bytes nor the version that will run; the
  runtime-packaging-review requirement to verify the actual artifact
  (`brew test`, linkage, strict audit, headless) cannot be met — the
  honest test would need a Docker daemon, an image pull, Tracker
  reachability, and a grab project to scoop an item, none of which a
  bottle builder can or should do.
- Graceful shutdown is signal-based container lifecycle
  (`docker kill --signal=SIGINT`, no hard-kill deadline because items can
  take days to download and upload); a systemd/launchd user service
  wrapping `docker run` in the foreground mis-models stop/restart and
  loses in-flight WARCs on routine service restarts.

### 6. Network and platform preconditions are operator decisions

Upstream requires a "clean" connection for any warrior: unimpeded access
to Quad9 DNS (DNS interception fails the CheckIP task), no proxies, no
content-filtering firewalls, no VPNs (including VPNs elsewhere on the
same host), no Tor, no major censorship, and preference for public,
unshared IP addresses — plus explicit bandwidth/disk/CPU budgeting
(VM capped at 60 GB; Docker unbounded by default; concurrency up to 6
items per warrior, 20 rsync threads). It is also x86_64-only by policy:
upstream does not allow ARM because Wget-Lua's WARC behaviour under
different endianness is not trusted, so an arm64 bottle would be
unsupported by design. A default `brew services` warrior that starts
scooping at full bandwidth on a metered or VPN-routed homelab uplink
would silently produce rate-limited or banned results; surfacing and
acknowledging these preconditions ("Can I use whatever internet access
for the Warrior? No.") is installer UX, not caveats boilerplate.

## Paths considered and rejected

- **Native seesaw (`run-warrior3`) formula** in a Python venv with
  Homebrew-built wget-lua/Lua deps: runs runtime-downloaded grab scripts
  unisolated on the host (§3), requires patching the pinned grab-base
  userspace and the hardcoded port/paths (§2, §4), has no Homebrew
  `wget-lua` to depend on, and certifies a stack ArchiveTeam forbids
  modifying for Tracker use.
- **Docker-wrapper formula** (`depends_on "docker"`, service execs
  `docker run` + Watchtower): system-daemon and docker.sock
  root-equivalence outside the keg, mutable image, unverifiable by
  `brew test` (§5). No formula in this tap wraps Docker this way.
- **VM-image formula** (pour the `.ova`/`.qcow2` into the keg): a disk
  image no brew service can boot; certifies nothing (§1).
- **Per-project grab containers** (`atdr.meo.ws/archiveteam/<project>-grab`,
  the form upstream recommends for high concurrency): a different
  product — no web UI, one image per project, project chosen at
  `docker run` time. It belongs to the same ProxmoxVE installer scope
  (below) as an advanced option, not to a tap formula named
  archiveteam-warrior.

## Supported installer alternative (ProxmoxVE)

Implement issue 304 in ProxmoxVE, following upstream's own two supported
paths. The upstream discussion's only comment (excodex, 2026-04-16)
already points at the Docker form; either option below is a
hypervisor/host provisioning script, not a bottle.

1. **Warrior 4 VM appliance (the requested artifact):** download the
   official qcow2 (or convert the OVA) from `ArchiveTeam/warrior4-vm`
   v4.2.0 (`github.com/ArchiveTeam/warrior4-vm/releases`) or Warrior HQ,
   create a Proxmox VM (upstream's suggested defaults: 1024 MB RAM,
   2 CPUs, NAT; disk expands toward the 60 GB cap), import the disk
   (`qm importdisk` + attach), and forward a host port to guest 8001 for
   the web interface. The guest self-updates its containers and handles
   reboot/restart supervision itself. The installer should surface the
   clean-connection requirements (§6) and let the operator choose the
   forwarded host port.
2. **Docker on a VM (preferred over LXC — Docker-in-LXC wants a
   privileged container):** provision a Debian VM/LXC with Docker, then
   run upstream's compose pair: `atdr.meo.ws/archiveteam/warrior-dockerfile`
   published as `127.0.0.1:<installer-chosen port>:8001` with a
   persistent projects volume, environment config
   (`DOWNLOADER=<operator nickname>`, `SELECTED_PROJECT=auto`,
   `CONCURRENT_ITEMS=…`; note env seeding is ignored once
   `projects/config.json` exists), plus `nickfedor/watchtower`
   (`--label-enable --cleanup --interval 3600`, docker.sock mounted —
   dedicated VM/LXC only, since the socket is root-equivalent).
   Optionally offer single-project grab containers
   (`atdr.meo.ws/archiveteam/<project>-grab --concurrent N <username>`)
   for higher concurrency instead of the web-UI warrior.

In both, the downloader name appears on public Archive Team leaderboards,
so the installer should ask for it rather than inventing a default, and
should warn that shutdown must be graceful (web-UI shutdown button or
SIGINT) to avoid losing in-flight items.

## Recommendation

Keep issue 304 in Heretek-AI/ProxmoxVE as a VM/Docker installer request
(Warrior 4 qcow2 import, or a Docker VM running the upstream
warrior+Watchtower compose pair with installer-chosen loopback port
mapping, persistent projects storage, and operator-supplied downloader
name). Do not add an ArchiveTeam Warrior formula, standalone package, or
port reservation to this tap.

Live port census for the record (checked 2026-12-16 against `main` and
every open PR head registry; **no port is allocated by this
assessment**): main holds 18001 gufo, 18003 gufo-ds41, 18005
project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb, 18016
whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab, 18020
cal-com, 18021 openregex, 18023 peergos, 18024 gamevault, 18025
yac-reader-library, 18026 fider, 18027 stump, 18029 mermaid-live-editor,
18032 phanpy, 18036 lemmy, 18039 nutify, 18044 kanidm, 18053 hickory-dns,
18054 photoview; open PRs claim 18028 photo-gallery (#184), 18030
dasharr (#191, internal backend 18031), 18033 mybibliotheca (#206),
18034 icecast (#197), 18035 rybbit (#199, internal 18037/18038), 18040
keila (#207), 18041 claper (#209), 18042 taggarr (#208). The first free
sequential tap-facing port after that chain would be 18043, but it is
deliberately **not reserved here**: allocating it to a product that
cannot be a loopback service would repeat the renumbering churn this
registry keeps paying for.

Revisit only if upstream ships the warrior as a single versioned,
prefix-relocatable native release (pinned source tarball with license,
a documented loopback bind/port knob, and a supported no-container mode
whose grab-script isolation and Tracker integrity rules survive
repackaging) — i.e. a different delivery model from the appliance/image
assessed here, not a packaging variant of it.

## Verification performed

- Read issue 304 (`gh issue view 304 --repo Heretek-AI/ProxmoxVE`) and
  upstream discussion 6490 including its Docker-pointer comment.
- Read this tap's `AGENTS.md` and `CONTRIBUTING.md`, the
  runtime-packaging-review skill, and the `pgbackweb` formula as the
  loopback-service exemplar; read `tests/test_repo_consistency.py`'s
  service-port registration invariant.
- Read the ArchiveTeam wiki pages "ArchiveTeam Warrior" and "Running
  Archive Team Projects with Docker" (three-layer architecture, Docker
  and Podman install flows, clean-connection and shutdown rules).
- Read `ArchiveTeam/warrior-dockerfile` (Dockerfile, `start.py`,
  entrypoint, README, compose file), `ArchiveTeam/grab-base-df`
  (Dockerfile, pinned seesaw-kit requirement), `ArchiveTeam/warrior4-vm`
  (README, `dev.md`, v4.2.0 release assets), `ArchiveTeam/seesaw-kit`
  (`run-warrior3`) and `ArchiveTeam/warrior-code2` contents.
- Verified live port census (above) from `main` and all open-PR head
  registries; confirmed no archiveteam-warrior/warrior/seesaw formula,
  registry entry, pin, or standalone package exists in this tap
  (`brew info archiveteam-warrior` and `brew info wget-lua`: no available
  formula; `docker` exists in homebrew-core but no tap formula wraps it).
- This change is documentation-only.
