# OpenVoiceOS packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 309, "[Upstream request]
OpenVoiceOS" (synced from community-scripts/ProxmoxVE discussion
6714). The request asks for OpenVoiceOS as a free, privacy-respecting
alternative to proprietary cloud voice assistants (Amazon, Google,
Apple), whose voice commands are sent to and stored in the cloud.

Verdict: **BLOCKER — do not add a `Formula/openvoiceos.rb`, a
`pkg/packages.json` entry, or a service port.** OpenVoiceOS (OVOS) is
not a single program with a loopback web/service port. It is a
multi-service voice-assistant platform — message bus, skill/intent
core, microphone/listener with wake-word and speech-to-text, audio/TTS
service, GUI, hardware abstraction (PHAL), and one container/process
per skill — that upstream distributes only as (a) a family of Python
packages pinned together by external constraints files and installed
by an interactive, sudo, per-distro installer into
`~/.venvs/ovos` with generated systemd units and a
`~/.config/mycroft/mycroft.conf`, or (b) a set of OCI images run as
host-networked, in part privileged, Docker/Podman compose services
with `/dev/snd`, PipeWire/PulseAudio, and D-Bus passthrough. A keg
that starts one Python entry point on `127.0.0.1:180xx` would have no
microphone, no speaker, no bus peers, no models, and no skills: it
could pass a bottle test while being unable to hear or answer a
single utterance. No formula was written.

## What OpenVoiceOS is

The name names an ecosystem, not an artifact:

- **`OpenVoiceOS/OpenVoiceOS`** (the repository a reader lands on
  first) is the *release tracker / constraints* repository. Its
  README says it "hosts the **constraints files**, version-pinning
  files that ensure all OVOS packages install together" and "You do
  not need to clone or understand this repo to use OVOS." It has no
  GitHub releases (`GET /repos/OpenVoiceOS/OpenVoiceOS/releases/latest`
  is 404, verified 2026-12-15).
- **Core services** are separate Python packages/repositories:
  `ovos-messagebus` (the WebSocket bus every service talks over,
  port 8181), `ovos-core` (skills and intent matching),
  `ovos-dinkum-listener` (microphone, wake word, STT),
  `ovos-audio` (TTS/audio output), `ovos-gui`, and `ovos-PHAL`
  (hardware abstraction: LEDs, buttons, Mark I/II devices). The
  tracker README's own "Build Your Own Stack" table lists exactly
  this split and notes a satellite may need only the listener.
- **Skills** are further separate packages (`skills-essential`,
  `skills-audio`, `skills-gui`, `skills-internet`, `skills-media`,
  `skills-desktop`, …), each its own process/container.
- **Supported distributions** are `ovos-installer` (the reference,
  interactive installer; `OpenVoiceOS/ovos-installer` v12.0.0),
  `raspOVOS` (a Raspberry Pi image), and `ovos-buildroot` (on
  hiatus). Container images are built by `OpenVoiceOS/ovos-docker`
  (v2.2.0) and published as `docker.io/smartgic/ovos-*` (mirrored at
  `ghcr.io/openvoiceos/ovos-docker`) in `alpha`/`testing`/`stable`
  channels.
- **Speech models** (Vosk/ONNX-ASR STT, Piper/Phoonnx TTS, Precise
  wake-word, NLTK data) are downloaded at install/first use into
  per-user state, not shipped in the packages.

All upstream citations below are against the pinned release trees
`ovos-installer` v12.0.0 (source tarball 1,169,569 bytes, sha256
`149b45e33ed4f197d383f18e0b004ee9d1ac2a5b3e88c609b59b6b12b49984cf`)
and `ovos-docker` v2.2.0 (69,617 bytes, sha256
`90418f8bae3d4e38b703b08068c5830ab3e1023d647618dbfec6c9462948f5da`),
downloaded and inspected locally. Core components are
Apache-2.0 (`ovos-core`, `ovos-docker`, `ovos-messagebus`, …); the
`ovos-installer` v12.0.0 tarball itself ships no `LICENSE` file at
its root (verified in the tree listing).

## Evidence

### 1. There is no single upstream artifact or version to pin

A tap formula needs one pinned source tarball (or prebuilt archive)
with a `sha256`, the way `Formula/pgbackweb.rb` pins pgbackweb
v0.5.2. OVOS has none:

- The tracker repo ships no releases at all (above). The installable
  definition of a working OVOS is a *constraints file*
  (`constraints-stable.txt` / `-testing.txt` / `-alpha.txt`) in a
  third repository, `OpenVoiceOS/ovos-releases`, pinning dozens of
  independently versioned Python packages. Upstream's documented
  manual install is
  `pip install ovos-core[mycroft,plugins,skills-essential] -c https://raw.githubusercontent.com/OpenVoiceOS/ovos-releases/main/constraints-stable.txt`
  (tracker README) — a moving `main`-branch URL unless the operator
  deliberately pins a commit.
- The container path has the same shape: `ovos-docker`'s
  `docker-bake.hcl` builds base layers plus one image per service
  and one per skill, each Dockerfile fetching
  `constraints-${CHANNEL}.txt` from `ovos-releases` at build time
  (e.g. `docker/messagebus/Dockerfile`:
  `ADD …/ovos-releases/${OVOS_RELEASES_REF}/constraints-${OVOS_CHANNEL}.txt /tmp/constraints.txt`
  then `uv pip install ovos-messagebus -c /tmp/constraints.txt`).
  Its CI even rebuilds hourly when a constraints line changes
  (`on-constraints.yml`, per the v2.2.0 README). There is no
  "OpenVoiceOS  X.Y.Z" tarball whose contents are the assistant.
- The installer's own architecture doc
  (`docs/architecture.md:60-69` in v12.0.0) states the containers
  role "installs Docker, then clones another repository and runs
  its compose files out of it. It builds no image and ships no
  compose file of its own," pinning `OpenVoiceOS/ovos-docker` by an
  installer variable and running compose from
  `/tmp/ovos-docker/compose`. A formula would have to re-pin and
  freeze that whole cross-repository matrix (installer tag × docker
  tag × constraints commit × channel × skill set) — i.e. invent a
  release upstream does not ship.

### 2. The supported installs are a sudo, per-distro, per-user installer — or host-networked privileged containers

Upstream's recommended path is `ovos-installer`, run as:

```shell
sudo sh -c "$(curl -fsSL https://raw.githubusercontent.com/OpenVoiceOS/ovos-installer/main/installer.sh)"
```

(`installer` README, v12.0.0). The 71-line `installer.sh` resolves
the target user from `SUDO_USER` (`installer.sh:3-7`), `rm -rf`s
and `git clone`s itself into `$RUN_AS_HOME/ovos-installer`
(`installer.sh:40-47`), deletes that clone again on success
(`installer.sh:68-71`), and hands off to an Ansible-driven
`setup.sh`. The installer then:

- **Installs distro packages with the host package manager** —
  `apt` (`installer/utils/common.sh:929`, Debian family), `dnf`
  (`common.sh:936,943`), `zypper` (`common.sh:950`), `pacman`
  (`common.sh:957`) — python3, pip/venv, libffi, `jq`, `expect`,
  `newt`/`whiptail`, plus per-profile extras. The v12 README's
  tested matrix is distro install tests (Debian/Ubuntu derivatives,
  Fedora/EL, Arch, openSUSE, WSL2, macOS 15+ Apple Silicon), not a
  prefix-relocatable build.
- **Creates a virtualenv at `~/.venvs/ovos`** and installs the
  package set with `uv` (`ansible/roles/ovos_virtualenv/`, venv
  path default in `ovos_services/defaults/main.yml:27-30`:
  `ovos_installer_user_home + '/.venvs/ovos'`).
- **Writes generated configuration** — `~/.config/mycroft/mycroft.conf`
  (mode `0600`, `ansible/roles/ovos_config/defaults/main.yml:108`),
  persona config, and per-service state under
  `~/.local/state/mycroft`, `~/.local/share/mycroft`, `~/.cache/mycroft`.
- **Installs systemd (or launchd) units** — user-scope by default,
  system-scope optional — for the whole stack:
  `ovos.service`, `ovos-messagebus.service`, `ovos-core.service`,
  `ovos-listener.service`, `ovos-audio.service`, `ovos-phal.service`,
  `ovos-gui.service`, `ovos-gui-websocket.service`, HiveMind
  units, Mark I hardware units (`ovos_services/defaults/main.yml:31-34,106-117`;
  units land in `~/.config/systemd/user/` or `/etc/systemd/system`).
  It even writes `/usr/local/bin/wrapper-ovos-phal-admin.sh`
  (`ovos_services/defaults/main.yml:22-23`). The services doc is
  explicit: "`ovos.service` is the whole assistant"
  (`installer/docs/services.md:36`).
- **Tunes the host sound server** — dedicated Ansible roles
  `ovos_sound`, `ovos_audio_tuning` (PipeWire/WirePlumber tuning,
  `installer/docs/architecture.md:45,51`), and a calibration script
  that runs `systemctl --user restart pipewire wireplumber
  pipewire-pulse` (`installer/scripts/audio-calibrate.sh:131-132`).

The container alternative is the same appliance split into
containers, not a simplification into one service. In
`ovos-docker` v2.2.0 `compose/docker-compose.yml`:

- **Every service uses `network_mode: host`** (messagebus
  `compose/docker-compose.yml:123`, phal `:139`, listener `:196`,
  audio, core, cli, …) and talks to the others over the host's
  message-bus port 8181 (`docker/messagebus/Dockerfile` healthcheck:
  `http://127.0.0.1:8181/core`).
- **`ovos_phal` and `ovos_phal_admin` are `privileged: true`** with
  `SYS_ADMIN`/`DAC_OVERRIDE` (`compose/docker-compose.yml:141-145,170-174`);
  phal-admin additionally mounts `/sys` and `/dev` read-only
  (`:180-181`).
- **`ovos_listener`, `ovos_audio`, and `ovos_core` pass through
  `/dev/snd`** (`:197-198`, `:228-229`, …) and mount the host user's
  `${XDG_RUNTIME_DIR}/pulse` and `pipewire-0` sockets plus the
  PulseAudio cookie (`:152-153`, `:208-209`); `ovos_audio` also
  gets the session D-Bus socket (`:226`).
- **Models and records live in named volumes** mounted at the
  per-user paths above — `ovos_vosk`, `ovos_models` (Precise-lite),
  `ovos_stt_models`, `ovos_tts_models` (Phoonnx cache),
  `ovos_listener_records`, `ovos_nltk`
  (`compose/docker-compose.yml:84-109,202-206`).

None of this is expressible — or permissible — in a Homebrew
formula: bottles are built unprivileged in headless builders,
`brew services` emits per-user units with no device passthrough, no
privileged containers, no host networking, and no writes to
`~/.venvs`, `~/.config/systemd/user`, or `/usr/local/bin`.

### 3. It is a hardware appliance, not a loopback service

This tap's contract (`CONTRIBUTING.md`,
`scripts/port_registry.json`) is a per-user service bound to
`127.0.0.1` on one reserved port in `18000-18099`, with state under
`var/<formula>`. OVOS's defining inputs and outputs are outside
that contract entirely:

- **Audio hardware is the product.** The listener records from a
  microphone (ALSA/PipeWire/PulseAudio), runs wake-word detection
  and STT; the audio service plays TTS through a speaker; PHAL
  drives LEDs/buttons (Mark I/II). Upstream's own marketing is
  "Run it on a Raspberry Pi, a desktop, or a server" with a
  microphone — and its fallback for microphone-less machines is a
  *separate interactive terminal client* (`ovos-tui`, run with
  `docker exec -it`, `ovos-docker` README), i.e. an admission that
  the headless server case is the satellite/server profile below,
  not a local assistant.
- **There is no HTTP service to renumber.** The services speak the
  proprietary message-bus WebSocket protocol to each other on the
  host network; nothing in the default stack is a web app that
  could bind `127.0.0.1:180xx` and thereby *be* OpenVoiceOS. The
  GUI stack (`ovos_gui` + `ovos_gui_websocket` + homescreen skill,
  `contract.yml:18-21` in ovos-docker v2.2.0) is a touchscreen
  display surface, again host-networked.
- **Speech is not fully offline or fully local by default.** The
  installer README (v12.0.0) states that on-device speech runs
  locally on capable hardware on the alpha channel, "Failed or
  empty recognition sends the recording to public servers. If a
  local model cannot run, that part uses public speech instead.
  This is not a fully offline mode." A bottle `test do` cannot
  assert privacy, wake-word, or STT behaviour headless; it would
  need a sound server, a microphone, model downloads, and network
  access — the opposite of a bottle test.

Loopback-binding any one component to a reserved `180xx` port
while the bus, listener, audio, PHAL, and skills stay absent (or
broken) produces a control plane for an assistant that cannot
hear, speak, or act.

### 4. Fixed per-user paths, generated state, and install-time downloads

Beyond §2's installer mutations, the runtime itself assumes paths
a keg cannot relocate without upstream support:

- Config is `mycroft.conf` under `~/.config/mycroft` (generated by
  the installer's `ovos_config` role, hand-edited by users, backed
  up before upgrades per the installer README); state, skills'
  data, logs, and caches live under `~/.local/{state,share}` and
  `~/.cache/mycroft` — all keyed to the *invoking user's home*,
  not to a formula prefix or `var/<formula>`.
- Models are fetched at runtime/install time into those trees
  (Vosk models, ONNX-ASR STT models, Phoonnx/piper TTS voices,
  Precise-lite wake-word models, NLTK corpora — the compose volume
  list in §2). `ovos-docker`'s per-image healthchecks and the
  installer's `speech` role exist precisely to detect and repair
  this downloaded state. None of it fits a reproducible bottle
  build, where `brew test-bot` builds offline from a pinned
  tarball, and a text-only or ELF-scanned keg (per `AGENTS.md`'s
  standalone contract: every ELF `$ORIGIN`-relocated, no
  Homebrew-prefix references) is the wrong shape for a `uv`-built
  Python venv full of wheels (onnxruntime, vosk, portaudio,
  sounddevice, …) plus hundreds of MB of model downloads.

### 5. Partial subsets do not satisfy the request

- **`ovos-messagebus` alone:** a Python WebSocket bus on fixed
  port 8181 (`ENTRYPOINT ["ovos-messagebus"]`,
  `docker/messagebus/Dockerfile`). With no core, listener, audio,
  or skills connected it is an empty bus — the tap equivalent of
  shipping a database server with no database.
- **`ovos-core` alone:** the ovos-core README's quickstart is
  "Start the messagebus, then the service: `ovos-messagebus &`
  then `ovos-core`," and it points at the installer for "a full
  assistant [which] needs audio, a listener and a GUI as well."
  Alone it has no input or output.
- **The server compose profile** (`docker-compose.server.yml`:
  messagebus + core + HiveMind listener/CLI) is a legitimate
  *headless* deployment — but it is a multi-container,
  host-networked stack whose listener exists to serve HiveMind
  satellites elsewhere; it is not a single loopback service, and
  its HiveMind credential/configuration lifecycle is its own
  subsystem.
- **`ovos-cli` / `ovos-tui`:** an interactive terminal client
  (`-it` required, host networking to reach the bus). A client of
  a server that does not exist in the keg.
- **One skill / the GUI:** a skill with nothing to talk to, or a
  touchscreen face with no brain, ears, or mouth behind it.

Contrast the tap exemplar `Formula/pgbackweb.rb`: a single Go
binary that talks to an *operator-provided* PostgreSQL via two
environment variables and binds loopback on a reserved port; even
its one fixed upstream path (`/backups`) is demoted to a caveat.
OVOS instead *provisions* its venv, sound server, systemd units,
configuration, models, and (in containers) privileged device
access as part of normal installation. Packaging only
`ovos-core` into a venv under `var/` would still leave the bus,
listener, audio, PHAL, skills, models, and sound server absent —
failing the runtime-packaging-review lifecycle rule that
validated state, runtime identity, and effective configuration
must all agree before a service is "ready". (That skill's
venv-under-`var/` pattern, as used by kyojin, assumes the formula
*owns* the bootstrap lifecycle; OVOS's bootstrap is upstream's
Ansible installer + constraints matrix, §1–§2.)

### 6. Port verification (live) — deliberately no reservation

Verified live on 2026-12-15 against `main`'s
`scripts/port_registry.json` in Heretek-AI/homebrew-tap and every
open PR branch's registry patch:

- `main` claims (tap-facing): 18001 gufo, 18003 gufo-ds41,
  18005 project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb,
  18016 whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab,
  18020 cal-com, 18021 openregex, 18023 peergos, 18024 gamevault,
  18025 yac-reader-library, 18026 fider, 18027 stump,
  18029 mermaid-live-editor, 18032 phanpy, 18036 lemmy,
  18039 nutify, 18044 kanidm, 18053 hickory-dns, 18054 photoview.
- Open branches claim: 18028 photo-gallery (#184), 18030 dasharr
  (#191; 18031 internal backend), 18033 mybibliotheca (#206),
  18034 icecast (#197), 18035 rybbit (#199; 18037/18038 internal),
  18040 keila (#207), 18041 claper (#209), 18042 taggarr (#208).

The first free sequential tap-facing port is therefore **18043**.
**No reservation is made**: there is no service to bind it, and
reserving a port for a non-existent formula would only squat the
next sequential slot other formulae need. If this verdict were
ever revisited (§Recommendation), 18043 was the next free port at
assessment time and must be re-verified then — claims move fast
(18040–18042 were taken by branches opened after 18039 merged).

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 309 is a ProxmoxVE community script /
VM-or-LXC installer in the ProxmoxVE repository, following
upstream's own supported paths. The honest prerequisite to state
in the script: **a voice assistant needs audio hardware near the
user.** A Proxmox host in a rack has no microphone or speaker;
upstream's consumer devices are a Pi/desktop with mic attached.
Choose the profile that matches where the ears and mouth are:

1. **Full local assistant on audio hardware (upstream-recommended):**
   run `ovos-installer` (download `installer.sh` from the pinned
   v12.0.0 tag, read it, then `sudo sh installer.sh` — do not pipe
   an unreviewed `main` script to a root shell) on the machine
   that owns the microphone/speaker: a Debian 12/13 or Ubuntu
   22.04+ VM/LXC *on a host with audio hardware passed through*
   (`/dev/snd` and the user's PipeWire/PulseAudio session socket
   must reach the guest; an unprivileged LXC with no sound device
   cannot hear or speak), or — upstream's intended appliance —
   a Raspberry Pi running the raspOVOS image. Answer the wizard
   (install method virtualenv or containers, channel
   stable/testing/alpha, profile, speech skills); it provisions
   `~/.venvs/ovos` or the Docker compose stack, generates
   `~/.config/mycroft/mycroft.conf`, installs the systemd units,
   and tunes PipeWire. Manage with `systemctl --user status
   ovos.service` (virtualenv) or `docker ps` (containers); talk
   with "Hey Mycroft, …" or the `ovos-tui` terminal client when
   there is no microphone. Back up `mycroft.conf` before re-running
   the installer to update.
2. **Headless server + satellites (the Proxmox-native shape):**
   if the Proxmox host itself has no audio, deploy only the
   server profile where the compute is — `ovos-docker`'s
   `docker-compose.server.yml` (messagebus + core + HiveMind,
   host-networked, from the pinned v2.2.0 compose files and
   `smartgic/*:${VERSION}` images) or the installer's
   `server`/`listener` profiles — and put a listener-only
   satellite/self-contained device (Pi + raspOVOS or a desktop
   running the installer with profile `listener`) in each room.
   This is upstream's designed split ("a HiveMind satellite only
   needs the listener", tracker README) and the only way the
   assistant is actually audible/answerable from a rack. The
   containers in this profile still want host networking for the
   bus (8181) and, for the full (non-server) compose, privileged
   PHAL — run them only on a trusted host, and say so in the
   script.
3. **Manual pip install (upstream-documented, for tinkerers):**
   a venv of the operator's own, `pip install
   ovos-core[mycroft,plugins,skills-essential] -c
   <pinned constraints file>`, messagebus started first, services
   run by hand or under the operator's own systemd user units.
   Upstream documents this for people managing their own Python
   environment; it is not a tap formula either, for the same
   reasons as §1–§5.

In all three, conversation audio, models, and skills' state live
on the device/host disk under the installing user's home
(`~/.local/share/mycroft`, `~/.cache/mycroft`, container volumes),
and (per the installer README) failed/empty recognition may be
sent to public speech servers unless local speech is configured
and working — option wording in any ProxmoxVE script should not
promise "fully offline" by default.

## Recommendation

Keep issue 309 in Heretek-AI/ProxmoxVE as a VM/LXC installer
script request using upstream's `ovos-installer` (or raspOVOS on
a Pi satellite), and do not add an OpenVoiceOS formula, standalone
package, or port reservation to this tap. Building one would
require faking the multi-service provisioning (venv + constraints
matrix, message bus, listener/audio/PHAL with `/dev/snd` +
PipeWire + privileged hardware access, generated `mycroft.conf`,
downloaded speech models, systemd unit fleet) that defines the
product, and the resulting "service" could pass a bottle test
while being unable to hear or answer a single wake word.

The verdict would only change if upstream shipped OpenVoiceOS as
a single-machine, prefix-relocatable bundle with configurable
config/data/model paths, no device or privilege requirements, no
install-time downloads, and a genuinely useful loopback-only
(headless) mode — or if a future request scoped itself to one
component (e.g. the message bus) honestly named as that component
rather than as OpenVoiceOS. That is not the installer/compose
appliance assessed here.
