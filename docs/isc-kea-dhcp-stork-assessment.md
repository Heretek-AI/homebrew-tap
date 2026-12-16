# ISC Kea DHCP + Stork packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 334, "[Upstream request] isc-kea-dhcp +
Stork" (synced from community-scripts/ProxmoxVE discussion 7938). The
request asks for "a script for a LXC container with isc-kea packets +
Stork", ideally accepting a downloaded/uploaded Kea configuration
(dhcp4 and/or dhcp6, control agent, …) or asking key questions and
leaving the files for manual editing.

Verdict: **BLOCKER — do not add a `Formula/isc-kea-dhcp-stork.rb` (or
`Formula/kea.rb`/`Formula/stork.rb`), a `pkg/packages.json` entry, or a
service port.** Kea is a privileged LAN system daemon: it listens for
link-local broadcast/multicast DHCP traffic on named network interfaces
using raw sockets by default, and ISC's own documentation states it
"must be run as root" or carry root-set file capabilities. Stork is a
two-daemon monitoring system (server + agent, PostgreSQL-backed,
cross-host TLS registration) whose components listen on all interfaces
by default. Neither fits this tap's contract — a per-user loopback
service on one reserved `180xx` port, bottled unprivileged, with a
headless test that needs no special host state — and Kea itself is
already bottled by homebrew-core. The honest delivery vehicle is a
ProxmoxVE installer that provisions a Debian LXC/VM and installs ISC's
native packages (`isc-kea*`, `isc-stork-server`, `isc-stork-agent`)
from Cloudsmith. No formula was written.

## What Kea + Stork are

- **Kea DHCPv4/DHCP6 servers** (`kea-dhcp4`, `kea-dhcp6`, current stable
  3.2.1 released Sep 2026; 3.0.5 is the LTS line) hand out addresses to
  clients that by definition have no IP address yet. The DHCPv4 server
  therefore uses **raw sockets by default**: it receives raw Ethernet
  frames and builds the outgoing IP/UDP stack itself so it can inject
  the client's hardware address at the data-link layer. A consequence
  ISC documents explicitly is that raw-socket traffic bypasses the
  kernel IP stack, including firewall rules. A UDP socket type
  (`dhcp-socket-type: udp`) exists as an alternative, but the server
  still opens the privileged ports 67 (v4) / 547 (v6), still binds to
  the configured LAN interfaces, and still cannot serve directly
  connected, addressless clients the way the raw path can. The DHCPv6
  server listens on the multicast address `ff02::1:2` on every
  configured interface by default.
- **Privileges are a documented precondition, not a tuning knob.** The
  Kea Administrator Reference Manual states for both daemons: "Since
  the DHCPv4 server opens privileged ports, it requires root access;
  this daemon must be run as root" (likewise DHCPv6). The manual's
  unprivileged-user path requires root to stamp file capabilities on
  the installed binaries —
  `setcap 'cap_net_bind_service,cap_net_raw=+ep' …/sbin/kea-dhcp4` and
  `setcap 'cap_net_bind_service=+ep' …/sbin/kea-dhcp6` — re-applied
  from a systemd `ExecStartPre=` hook. ISC's packages ship system-wide
  systemd units (`isc-kea-dhcp4-server` on Debian, `kea-dhcp4` on
  RPM/Alpine) with configuration under `/etc/kea/` and lease/state
  files under `/var/lib/kea/`.
- **Interface and subnet configuration is per-network operator data.**
  The servers open sockets on the interfaces listed in the
  configuration and require a unique, stable subnet ID per subnet,
  address pools, and (typically) router/DNS options; reservations,
  DDNS, and HA are further operator decisions. ISC splits the
  distribution into packages (`isc-kea-dhcp4`, `isc-kea-dhcp6`,
  `isc-kea-dhcp-ddns`, `isc-kea-hooks`, `isc-kea-mysql`,
  `isc-kea-pgsql`, `isc-kea-admin`, `isc-kea-perfdhcp`, …) because
  lease backends and hook libraries are deployment choices. The Kea
  control agent package was deprecated in 3.0 and removed in 3.2; the
  daemons expose their control sockets directly (with optional TLS /
  basic-auth). Legacy uploaded `ctrl-agent` configurations are
  therefore obsolete for a 3.x install.
- **Stork** (2.7.0 documentation checked 2026-12-16) is ISC's graphical
  monitoring/management dashboard for Kea (and BIND 9), in two Go
  components:
  - `stork-server` — needs a PostgreSQL ≥ 10 database with the
    `pgcrypto` extension; `stork-tool db-create` creates the database
    and user with a generated password; the server runs schema
    migrations itself and refuses to start if they fail; it generates
    TLS keys/certificates on first startup and stores them in the
    database. Its REST/UI listens on `STORK_REST_HOST`/`STORK_REST_PORT`
    (default all interfaces, port 8080), and its unauthenticated
    Prometheus `/metrics` endpoint is explicitly warned to be kept
    away from external access.
  - `stork-agent` — runs on each monitored Kea host, defaults to
    listening on `0.0.0.0:8080` for connections from the server (plus
    Prometheus exporters on 9547/9119 by default), registers with the
    server by an agent token approved in the web UI or a server token
    pasted interactively, and needs read access to the Kea control
    API credentials file and the `host_cmds`/`subnet_cmds` hook
    libraries loaded on the Kea instances to manage reservations and
    subnets. Both components may co-install on one machine (with
    non-default ports for the second).
  - Upstream ships deb/RPM/APK packages from Cloudsmith
    (`isc-stork-server`, `isc-stork-agent`), systemd units, and
    `/etc/stork/server.env` / `/etc/stork/agent.env`. ISC states macOS
    "is not and will not be officially supported" for Stork.

## The tap contract this would have to satisfy

- `CONTRIBUTING.md` ("Unique service ports"): "Every `service do` block
  must bind loopback and use a port from
  `scripts/port_registry.json`", and "The tap reserves `18000-18099`".
  The registry declares `"bind_host": "127.0.0.1"`.
- `pgbackweb` is the exemplar: its service sets `PBW_LISTEN_HOST:
  "127.0.0.1"` and `PBW_LISTEN_PORT: "18015"` on a non-sudo user
  service, with secrets supplied through the per-service environment
  file (which Homebrew ignores for root/`sudo` services — hence the
  instruction to keep the default user service). Nothing is exposed
  beyond loopback, and no privilege, interface, or external database
  provisioning is required to start it.
- The runtime-packaging-review skill requires the artifact to be
  installed from source in a disposable tap and verified headlessly
  (`brew test`, linkage, strict audit), with read-only commands
  working without special host state. A DHCP server test that means
  anything needs root or file capabilities, a named LAN interface,
  and a DHCP client on the segment — the opposite of that model.
- `CONTRIBUTING.md` also requires collision avoidance: do not link
  generic command names already provided elsewhere.

Live registry state checked for this assessment (for the record; no
port is allocated by this assessment): 18001 gufo, 18003 gufo-ds41,
18005 project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb,
18016 whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab,
18020 cal-com, 18021 openregex, 18023 peergos, 18024 gamevault,
18025 yac-reader-library, 18026 fider, 18027 stump, 18028 photo-gallery,
18029 mermaid-live-editor, 18032 phanpy, 18033 mybibliotheca,
18036 lemmy, 18039 nutify, 18044 kanidm, 18045 prefetcharr,
18053 hickory-dns, 18054 photoview.

## Evidence

- **Loopback defeats the product.** A DHCP server bound to `127.0.0.1`
  serves no clients: DHCPDISCOVER is a link-layer broadcast to
  255.255.255.255:67 (DHCPv6 solicits go to `ff02::1:2` UDP 547) from
  hosts with no address, on a physical/virtual LAN interface. Kea's
  interface configuration exists precisely to name those interfaces.
  A loopback Kea that starts cleanly in a bottle test would certify a
  server that the network cannot use — the fake-it path this
  assessment exists to refuse.
- **Root or root-set capabilities are unavoidable.** Even the
  UDP-socket fallback needs `cap_net_bind_service` for ports 67/547;
  the default raw path on DHCPv4 additionally needs `cap_net_raw`
  (`AF_PACKET`). File capabilities cannot be carried by a Homebrew
  bottle (they are set by root on the installed binary, per the ARM
  `setcap` + `ExecStartPre` recipe), and a `brew services` user unit
  cannot grant them. macOS has no Linux file-capability mechanism at
  all. The tap's non-sudo user-service model (see `pgbackweb`) cannot
  express either ISC deployment mode.
- **Homebrew core already bottles Kea.** Verified locally with
  `brew info kea`: stable 3.2.1, bottled, MPL-2.0, from
  `downloads.isc.org/isc/kea/3.2.1/kea-3.2.1.tar.xz`, with build deps
  (bison, meson, ninja, pkgconf, python@3.15) and runtime deps (boost,
  log4cplus, openssl@4). Its test is only `keactrl status` and it
  ships no service block — core itself does not pretend an
  unprivileged `brew test` can exercise a DHCP service. A tap build
  from the same tarball would duplicate core, collide on the linked
  command names (`kea-dhcp4`, `kea-dhcp6`, `keactrl`, …), and still
  not deliver a runnable service. ISC's split packages additionally
  cover pieces a single core-style build does not select for
  (MySQL/PostgreSQL lease backends, perfdhcp, the full hook set).
- **Operator configuration cannot be defaulted.** Interface names,
  subnet IDs/prefixes, pools, options, reservations, lease backend,
  DDNS, and HA placement are answers only the network operator has —
  exactly the "upload existing files or ask key questions" flow issue
  334 requests. Inventing bottleable defaults is worse than useless
  here: a Kea that auto-starts with a guessed pool on a homelab LAN
  becomes a second, competing DHCP authority and can break the
  segment. This is provisioning-time questionnaire/upload
  configuration, not formula defaults.
- **Stork is multi-daemon, multi-port, and cross-host by design.**
  Server (PostgreSQL + pgcrypto, generated DB credentials, TLS
  material in the database, UI/REST on 8080, unauthenticated metrics
  endpoint) and agent (0.0.0.0:8080 gRPC listener, Prometheus
  exporters, token registration approved in a web UI, read access to
  Kea's control-API password file) cannot be expressed as one
  loopback `180xx` service. Binding STORK_REST to loopback is
  documented only behind a reverse proxy with agents pointed at the
  proxy; a co-located loopback-only Stork would monitor only a Kea
  this tap cannot legitimately run (above), while still needing an
  externally provisioned PostgreSQL with `pgcrypto` and admin-level
  database creation — host state a bottle cannot provision (compare
  `pgbackweb`, which merely connects to an operator-supplied
  PostgreSQL). ISC also does not support macOS for Stork, so a
  tap-wide bottleable service is not achievable upstream.
- **Upstream already ships the system packages this request names.**
  ISC publishes deb/RPM/APK packages and systemd units for both Kea
  3.2 and Stork via Cloudsmith, with `/etc/kea/` and `/etc/stork/`
  configuration conventions, hook/lease-backend package splits, and
  the privilege/capability handling packaged units already perform.
  Kea and Stork material was checked for this assessment on
  2026-12-16 (Kea 3.2.1 / Stork 2.7.0 documentation).

## Loopback paths considered and rejected

- **Kea-only keg duplicating homebrew-core `kea` (no service).**
  Installs the same binaries core already bottles, collides on their
  names, and still cannot run unprivileged. Users who want the
  binaries for `kea-dhcp4 -t` config checks or perfdhcp experiments
  on their own hosts can `brew install kea` today; a tap copy adds
  nothing and claims a service deliverable it cannot provide.
- **Kea with `dhcp-socket-type: udp` on loopback.** Avoids raw
  sockets but still needs a privileged bind, still binds named
  interfaces rather than loopback in any useful deployment, and
  cannot answer addressless directly-connected clients as the raw
  path does. On loopback there are no DHCP clients at all.
- **Stork-server-only on a reserved `180xx` port.** The one
  loopback-bindable component, but it needs an operator-provisioned
  PostgreSQL (with `pgcrypto`), generated credentials/certificates,
  and an agent-registration flow — and it would monitor a Kea
  delivered by core or apt, not by this tap. Shipping it as
  "isc-kea-dhcp-stork" would mislabel the request.
- **Combined Kea + Stork formula.** Two products, at least four
  listeners (67/udp, 547/udp, server REST, agent gRPC — both Stork
  components default to 8080), an external database, hook libraries,
  and root/capability requirements, forced into the tap's
  one-service-one-loopback-port registry practice. Not a packaging
  variant; a contract violation on every axis.
- **Standalone `.tar.zst` package instead of a bottle.** The
  standalone pipeline packages formula kegs for root consumption in
  LXCs, so it inherits every problem above: it would duplicate
  core's Kea build, cannot carry root-set file capabilities or
  systemd units, and cannot invent the per-network `/etc/kea` and
  `/etc/stork` configuration. ISC's native packages already are the
  root-consumable LXC artifact.

## Supported installer alternative (ProxmoxVE LXC/VM, native ISC packages)

Implement issue 334 in ProxmoxVE as a Debian LXC/VM installer script,
following ISC's Kea packages knowledge base and the Stork
installation guide. This is also the shape the request itself asks
for (an LXC script, downloadable/uploadable configuration, or
questionnaire-then-manual-edit).

- **Topology first.** Create a Debian LXC (privileged, or unprivileged
  with `CAP_NET_RAW` and `CAP_NET_BIND_SERVICE` granted — the
  installer should make this an explicit choice, since raw-socket
  DHCPv4 serving needs `cap_net_raw`) with its NIC on the LAN
  bridge/VLAN where DHCP service is wanted — never behind NAT. The
  installer must warn and confirm before enabling anything: exactly
  one DHCP authority per segment; the router's/other servers' DHCP
  must be disabled or scopes kept disjoint.
- **ISC repositories and packages.** Add the ISC Cloudsmith
  repositories (`kea-3-2` and `stork`) per ISC's setup instructions,
  then install `isc-kea` (or only the needed `isc-kea-dhcp4` /
  `isc-kea-dhcp6` components), `isc-kea-hooks`, and — only if a
  database lease backend is chosen — `isc-kea-pgsql` / `isc-kea-mysql`.
  Install PostgreSQL (with the `pgcrypto`-providing contrib package),
  `isc-stork-server`, and `isc-stork-agent`.
- **Configuration by upload or questionnaire (never invented
  defaults).** Accept uploaded Kea 3.x configurations for
  `/etc/kea/kea-dhcp4.conf` (and/or `kea-dhcp6.conf`) — noting the
  control agent was removed in 3.2, so legacy ctrl-agent files must
  be translated to per-daemon control-socket configuration — or
  prompt for the serving interfaces, subnet(s) with IDs, pools,
  router/DNS/NTP options, and lease backend; write the files, load
  the `host_cmds` and `subnet_cmds` hooks Stork needs, configure the
  control-socket/TLS/basic-auth credentials the agent reads (password
  file readable only by the `stork-agent` user), and validate with
  `kea-dhcp4 -t` / `kea-dhcp6 -t` **before** first start. Leave the
  files editable for manual follow-up, as requested.
- **Stork server.** Run `stork-tool db-create` to create the database
  and generated credentials, put them in `/etc/stork/server.env`
  (restricted permissions), enable `isc-stork-server`, complete the
  first-run super-admin setup, and prefer serving the UI behind a
  TLS reverse proxy with the metrics endpoint restricted.
- **Stork agent.** Set `STORK_AGENT_SERVER_URL`, `STORK_AGENT_HOST`
  (a LAN-reachable address/FQDN the server can dial back), and a free
  `STORK_AGENT_PORT` in `/etc/stork/agent.env`; register with an
  agent token and approve the machine in the UI (token comparison),
  or use the server-token scripted registration; then enable
  `isc-stork-agent`.
- **Start and verify.** Enable the Kea units
  (`isc-kea-dhcp4-server` / `isc-kea-dhcp6-server` on Debian) only
  after config validation; verify from the journal and lease files
  under `/var/lib/kea/`, lease a test client on the segment, and
  confirm the machine and daemons appear healthy in the Stork UI.

## Recommendation

Close (or re-scope) Heretek-AI/ProxmoxVE#334 as a ProxmoxVE installer
request — a Debian LXC/VM provisioning ISC's Cloudsmith `isc-kea*` and
`isc-stork-*` packages with operator-supplied/uploaded Kea
configuration, capability-aware container privileges, PostgreSQL for
Stork, and explicit single-DHCP-authority confirmation. Do not allocate
a tap service port for Kea or Stork, and do not add a standalone package
for either. Revisit a formula only if the tap contract is deliberately
redesigned to admit root-managed, multi-port LAN system daemons with
operator-provisioned network interfaces and databases — a separate
design decision, not a packaging variant.

## Verification performed

- Read issue 334 (`gh issue view 334 --repo Heretek-AI/ProxmoxVE`),
  this tap's `AGENTS.md` and `CONTRIBUTING.md`, the
  runtime-packaging-review skill, and the `pgbackweb` formula as the
  loopback-service exemplar.
- Read `scripts/port_registry.json` after syncing the branch to
  `origin/main` (bind host `127.0.0.1`, reserved range 18000–18099,
  live assignments listed above) and the service-port registration
  invariant in `tests/test_repo_consistency.py`.
- Read ISC's Kea ARM (DHCPv4/DHCP6 server interface and raw-socket
  sections, installation/capabilities section), the ISC knowledge
  base pages on Kea packages and Stork quickstart, and the Stork
  2.7.0 installation documentation (server/agent ports, PostgreSQL
  and `pgcrypto` prerequisites, registration flows, platform support).
- Verified current upstream versions against
  `downloads.isc.org/isc/kea/3.2.1/` (HTTP 200) and the Stork 2.7.0
  reference guide; checked Kea 3.2.1's status as current stable
  (3.0.5 LTS) on isc.org.
- Verified homebrew-core `kea` 3.2.1 via `brew info kea` and its
  formula source (meson build, `keactrl status`-only test, no service
  block).
- Confirmed no formula, registry entry, pin, validation spec, or
  standalone package for kea/stork exists in this tap; this change is
  documentation-only.
