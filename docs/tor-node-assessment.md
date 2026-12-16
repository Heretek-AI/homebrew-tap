# Tor node/bridge/relay packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 252, "[Upstream request] Tor node /
Bridge / Relay" (synced from community-scripts/ProxmoxVE discussion 4544;
upstream website given there as the Tor Project relay setup guide).

Verdict: **BLOCKER — do not add a `Formula/tor-node.rb` (or
`Formula/tor.rb`), a `pkg/packages.json` entry, or a service port.** A Tor
relay or bridge is a publicly reachable system daemon, not a loopback web
service. Binding its ORPort to `127.0.0.1` as this tap's contract requires
makes it unreachable and therefore useless as a relay or bridge; binding it
publicly breaks the tap contract and still does not provide the host
firewall/NAT, public address, bandwidth accounting, and operator identity
the role requires. The honest delivery vehicle is a ProxmoxVE installer
that provisions a Debian LXC/VM and installs `tor` (plus `obfs4proxy` for
bridges) from apt. No formula was written.

## What a Tor node/bridge/relay is

"Tor node" in issue 252 covers three server roles, plus a client role that
was not requested:

- **Guard/middle relay** — relays encrypted traffic between clients and
  other relays. The Tor Project's Debian/Ubuntu guard guide configures
  `/etc/tor/torrc` with `ORPort 443`, `ExitRelay 0`, and `SocksPort 0`,
  then restarts the daemon with `systemctl restart tor@default`. The
  guide's setup page recommends ORPort 443 (or 9001), and asks the
  operator to decide in advance the nickname, the published `ContactInfo`
  email, the external ORPort, the bandwidth/monthly traffic allowance,
  whether an exit is wanted, and IPv6 availability. Its install commands
  are stated to require root privileges.
- **Exit relay** — additionally originates connections to destinations
  under an exit policy. The relay requirements page warns: do not run an
  exit relay from home; it requires handling legal notices and abuse
  complaints, roughly 1.5 GB RAM per instance, and far more concurrent
  connections than a non-exit relay.
- **obfs4 bridge** — an unlisted relay for censored users. The Tor Project
  bridge guide requires 24/7 connectivity and "the ability to expose TCP
  ports to the Internet (make sure that NAT doesn't get in the way)".
  Its Debian/Ubuntu configuration sets `BridgeRelay 1`, an externally
  reachable `ORPort`, `ServerTransportPlugin obfs4 exec
  /usr/bin/obfs4proxy`, and a second, different externally reachable port
  via `ServerTransportListenAddr obfs4 0.0.0.0:<port>`, with `ExtORPort
  auto` for local tor↔transport communication. Both ports must be opened
  through any firewall/NAT; if a privileged transport port (80/443) is
  chosen, the guide needs `setcap cap_net_bind_service=+ep` on
  `obfs4proxy` and a systemd `NoNewPrivileges=no` override.
- **Client (not requested)** — the default `tor` mode exposes a local
  SOCKS proxy (historically `SocksPort 9050`) and an optional control
  port for the operator's own applications. That mode is a loopback
  service, but it is not a node, bridge, or relay (see "Loopback paths
  considered and rejected" below).

## The tap contract this would have to satisfy

- `CONTRIBUTING.md` ("Unique service ports"): "Every `service do` block
  must bind loopback and use a port from
  `scripts/port_registry.json`", and "The tap reserves `18000-18099`".
  The registry itself declares `"bind_host": "127.0.0.1"`.
- `tests/test_repo_consistency.py:64-83` enforces only that registry
  ports are unique across services and that every formula with a
  `service do` block is registered in `scripts/port_registry.json`;
  it does not count listeners or prohibit additional ports.
  (One tap-facing registry port per service is the tap's contract and
  registry practice — e.g. `openregex`'s unregistered internal backend
  on 18022 behind its registered 18021 — not a limit this test enforces.
  A bridge's public ORPort/obfs4 ports would be tap-facing, not internal,
  so they do not fit even that practice.)
- The `pgbackweb` exemplar follows exactly this shape: its service block
  sets `PBW_LISTEN_HOST: "127.0.0.1"` and `PBW_LISTEN_PORT: "18015"`,
  with credentials supplied through the per-service environment file.
  Nothing upstream-supplied is exposed beyond loopback.
- The runtime-packaging-review skill requires the installed artifact to
  be verified headlessly (`brew test`, linkage, strict audit) and
  read-only commands to work without special host state. An offline
  bottle-builder test cannot establish the one property a relay lives
  by — reachability from the public internet — so a loopback test would
  certify a relay that the network cannot use.

Live registry state checked for this assessment (for the record; no port
is allocated by this assessment): 18001 gufo, 18003 gufo-ds41, 18005
project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb, 18016
whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab, 18020
cal-com, 18021 openregex, 18023 peergos, 18026 fider, 18027 stump, 18036
lemmy, 18044 kanidm, 18053 hickory-dns.

## Evidence

- **Reachability is the product.** The Tor Project post-install guide
  states: open the ORPort in the firewall, allow outgoing connections,
  and verify with the log line "Self-testing indicates your ORPort is
  reachable from the outside. Excellent. Publishing server descriptor."
  A freshly started relay appears in Relay Search only after that
  self-test passes and its descriptor is distributed. An ORPort bound to
  `127.0.0.1` fails that test by construction: no other relay or client
  can connect to it, so the published descriptor points at an address
  nobody can reach. For a bridge the failure is total — a bridge line
  handed to a censored user contains the bridge's obfs4 endpoint
  (public IP and obfs4 port, not its ORPort) plus its fingerprint and
  obfs4 certificate; `127.0.0.1` in that line connects the user to
  their own machine. The Tor Project bridge post-install guide is
  explicit: in `Bridge obfs4 <IP>:<PORT> ...`, `<PORT>` "is the obfs4
  port you chose — and not the OR port".
- **Public IPv4 is a stated requirement, not a deployment nicety.** The
  relay requirements page: "Every relay needs a public IPv4 address —
  either directly on the host (preferred) or via NAT and port
  forwarding", stable for at least 3 hours, with at most eight relays
  per public IPv4. A `brew services` user service inside an LXC cannot
  create the host-side NAT/port-forward or Proxmox firewall rule that
  makes an ORPort reachable; only the ProxmoxVE provisioning layer owns
  that context.
- **Operator configuration cannot be defaulted away.** Post-install
  guidance covers `BandwidthRate`/`BandwidthBurst`/`RelayBandwidthRate`
  and `AccountingMax`/`AccountingRule`/`AccountingStart` for metered
  links, family declaration (`FamilyID`, formerly `MyFamily`) when
  operating more than one relay, DDoS connection limits in the host
  firewall, IPv6 ORPort configuration (an explicitly configured but
  unreachable IPv6 ORPort stops descriptor publication entirely), and
  backup of the long-lived identity keys in the data directory because
  a new identity restarts the relay's multi-week reputation ramp-up.
  These are per-operator, per-host decisions that Tor's own setup pages
  present as questions to clarify before configuring — not values a
  bottleable default install can invent.
- **Resource and abuse commitments.** Minimum relay requirements per
  the Tor Project: at least 10 Mbit/s up/down (16 Mbit/s recommended)
  and 100 GByte/month outbound traffic for a guard/middle relay (bridges
  need at least 1 Mbit/s), at least 7,000 concurrent connections handled,
  512 MB–1 GB RAM, 24/7 uptime preferred, a working published
  `ContactInfo` email, and automatic security updates (relays running a
  downgraded/insecure tor are rejected from the network). A formula
  whose default service starts an unlimited-bandwidth relay on a
  metered homelab uplink would be irresponsible; one with invented
  caps would still need the operator's numbers.
- **Upstream already ships the daemon as a system package, with an
  apt security channel.** The Tor Project installation guide recommends
  its own Debian repository (`deb.torproject.org`, explicitly not
  Ubuntu's universe, "in the past they have not reliably been updated"
  with "stability and security fixes"), `apt install tor
  deb.torproject.org-keyring`, and the Debian-packaged `tor` service
  (`tor@default`, system user, `/etc/tor/torrc`, `/var/lib/tor`). Tor
  Project material was checked for this assessment on 2026-12-15; the
  current stable per Homebrew is 0.4.9.18 (below).
- **Homebrew core already packages the client daemon.** `brew info tor`
  (verified locally): stable 0.4.9.18, bottled, from
  `dist.torproject.org/tor-0.4.9.18.tar.gz`, license BSD-2-Clause AND
  BSD-3-Clause AND MIT AND NCSA. The core formula's service block runs
  `tor` as the (client-mode) user service with logs at `var/log/tor.log`,
  and its test exercises `tor-gencert`. A tap formula named `tor` or
  `tor-node` linking the same `tor` command would collide with core;
  `CONTRIBUTING.md` requires collision avoidance and says not to link
  generic command names into `PATH`.

## Loopback paths considered and rejected

- **Client-only SOCKS proxy on a reserved 180xx port.** This is a
  genuine loopback tor service, but it is not what issue 252 requests
  (node/bridge/relay), and it duplicates homebrew-core `tor`, which
  already provides the binary and a `brew services` service. Shipping
  the client under a "tor-node" name would mislabel it as a relay.
- **Controller-only.** A loopback `ControlPort` is the management plane
  for a tor daemon that still needs its OR/SOCKS configuration; on its
  own it routes no relay traffic and fulfils no part of the request. A
  controller wrapper (e.g. Nyx/Stem tooling) would be a different
  product needing its own request, and still depends on an externally
  provided tor daemon.
- **Relay/bridge bound to `127.0.0.1:<180xx>`.** Satisfies the letter of
  the port registry while defeating the software: unreachable ORPort
  (and unreachable obfs4 transport port for bridges), no usable
  descriptor, no bridge line anyone can dial. This is the fake-it path
  this assessment exists to refuse.
- **Relay/bridge bound publicly on a reserved 180xx port.** Violates
  the loopback contract outright. It also tries to fit a daemon that
  needs at least a public ORPort plus (bridge) a distinct public obfs4
  port, optionally a second IPv6 ORPort line, and host NAT/firewall
  rules the formula cannot create, into the tap's one-tap-facing-port
  registry practice (as noted above, a registry/contract mismatch, not
  a limit `test_repo_consistency.py` itself enforces) — while still
  lacking the operator identity, bandwidth/accounting, exit-policy,
  and family settings a real relay needs.

## Supported installer alternative (ProxmoxVE LXC, native apt)

Implement issue 252 in ProxmoxVE as an LXC/VM installer script,
following the Tor Project's Debian/Ubuntu guides. The accepted answer
to upstream discussion 4544 (tremor021, 2026-06-13) already points this
way: add the Tor Project apt repository and `apt-get install -y tor
deb.torproject.org-keyring` — i.e. the community expectation is a
system package plus configuration, not a tap bottle.

- **Guard/middle relay:** create a Debian LXC/VM with a reachable
  public IPv4 (directly, or via Proxmox host port-forwarding/firewall
  to the LXC); enable the Tor Project apt repository and automatic
  security updates; `apt install tor`; write `/etc/tor/torrc` with the
  operator's `Nickname`, published `ContactInfo`, chosen external
  `ORPort` (443 recommended), `ExitRelay 0`, `SocksPort 0`, and — on a
  metered link — the operator's `RelayBandwidthRate`/`AccountingMax`
  (et al.) limits **before** starting the relay (Tor does not limit
  bandwidth by default, so a relay that starts unlimited can burn a
  metered allowance before its ~3-hour-later Relay Search listing);
  restart `tor@default`; verify the "ORPort is reachable" self-test
  and Relay Search listing; back up `/var/lib/tor/keys`.
- **obfs4 bridge:** additionally `apt install obfs4proxy`, configure
  `BridgeRelay 1`, externally reachable `ORPort`, `ServerTransportPlugin
  obfs4 exec /usr/bin/obfs4proxy`, a distinct externally reachable
  `ServerTransportListenAddr obfs4 0.0.0.0:<port>`, `ExtORPort auto`,
  `ContactInfo`, and `Nickname`; open both ports (host firewall/NAT and
  the bridge reachability scan); use `setcap` + systemd override only
  if a privileged transport port is chosen. Per Tor guidance, converting
  an existing relay into a bridge calls for a fresh IP, name, and
  fingerprint.
- **Exit relay:** do not offer as a homelab default; if offered at all,
  it needs explicit abuse/legal acknowledgement, a chosen exit policy,
  and a published contact — the opposite of a bottleable default.
- **Snowflake standalone proxy** (raised in a later comment on upstream
  discussion 4544) is likewise a host-network daemon configuration
  (unrestricted NAT/outbound connectivity via Docker), not a loopback
  180xx web service; it would belong in the same ProxmoxVE installer
  scope under its own scoping, not in this tap.

## Recommendation

Close (or re-scope) Heretek-AI/ProxmoxVE#252 as a ProxmoxVE installer
request — a Debian LXC/VM provisioning `tor` (and `obfs4proxy` for
bridges) from the Tor Project apt repository with operator-supplied
nickname, contact, ORPort(s), relay type (non-exit by default), and
bandwidth/accounting limits, plus host firewall/port-forward wiring.
Do not allocate a tap service port for tor. Revisit a formula only if
the tap contract is deliberately redesigned to admit publicly bound,
multi-port system daemons with root-managed identity and firewall
state — a separate design decision, not a packaging variant — or if a
new request is explicitly scoped to the client SOCKS proxy already
available as homebrew-core `tor`.

## Verification performed

- Read issue 252 (`gh issue view 252 --repo Heretek-AI/ProxmoxVE`),
  upstream discussion 4544, this tap's `AGENTS.md` and
  `CONTRIBUTING.md`, the runtime-packaging-review skill, and the
  `pgbackweb` formula as the loopback-service exemplar.
- Read `scripts/port_registry.json` (bind host `127.0.0.1`, reserved
  range 18000–18099, live assignments listed above) and
  `tests/test_repo_consistency.py` service-port registration invariant.
- Read the Tor Project relay setup, guard (Debian/Ubuntu), bridge
  (Debian/Ubuntu), relay requirements, post-install, and Debian/Ubuntu
  installation pages (community.torproject.org / support.torproject.org).
- Verified homebrew-core `tor` 0.4.9.18 via `brew info tor` and its
  formula source (client service block, `tor-gencert` test).
- Confirmed no formula, registry entry, pin, or standalone package for
  tor exists in this tap; this change is documentation-only.
