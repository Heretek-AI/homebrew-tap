# docker-transmission-openvpn packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 321, "[Upstream request]
docker-transmission-openvpn" (synced from upstream discussion 7402;
"docker-transmission-openvpn is a popular Docker image that bundles
the Transmission BitTorrent client with OpenVPN, ensuring all torrent
traffic is routed securely through a VPN tunnel").

Verdict: **BLOCKER — do not add a `Formula/docker-transmission-openvpn.rb`
(or `Formula/transmission-openvpn.rb`), a `pkg/packages.json` entry, or
a service port.** Upstream (`haugene/docker-transmission-openvpn`) is
a Docker image, not a host program: its product is a container
network namespace in which OpenVPN owns the tunnel device, the
default route, DNS, and firewall rules, and Transmission is started
only after the tunnel is up. That requires `CAP_NET_ADMIN`, a
`/dev/net/tun` device the entrypoint creates with `mknod`,
root-level route/`resolv.conf`/iptables mutation, and several
non-loopback peer/proxy ports — none of which an unprivileged,
loopback-only `brew services` unit in this tap can provide, and a
loopback RPC wrapper without them would leak torrent traffic outside
the VPN, i.e. silently defeat the one property the image exists for.
The honest delivery vehicle is the ProxmoxVE Docker-pattern
installer (see "Supported installer alternative" below). No formula
was written.

## What docker-transmission-openvpn is

Upstream `haugene/docker-transmission-openvpn` (GPL-3.0, 4,581 stars
at assessment time, default branch `master`) publishes a Docker
image, `haugene/transmission-openvpn`. The latest release checked
live was **v5.5.2** (2026-08-17) with **zero release assets** — there
is no host binary, tarball, or package to bottle. Its own text
states the design: "This container contains OpenVPN and
Transmission with a configuration where Transmission is running only
when OpenVPN has an active tunnel", with "built-in support for many
popular VPN providers".

The pinned source tarball (`v5.5.2.tar.gz`, 78K,
sha256 `f8ea4dd605784173ec55713b56c4d561b6ff96f7ca92c62c13000c381431533e`,
computed from the GitHub archive for this assessment) contains only
the image build inputs: `Dockerfile`, `docker-compose.yml`, the
`openvpn/` provider configs and scripts, `transmission/` settings
and scripts, `privoxy/` glue, UI staging, and docs. The
`Dockerfile` (at v5.5.2):

- builds some stages from `haugene/transmission-base:4.1.3-ubuntu26.04`
  (a prebuilt Docker base image carrying Transmission) and downloads
  six third-party web UIs (Shift, Flood for Transmission, Combustion,
  kettu, Transmissionic, Transmission Web Control) at image-build
  time;
- `apt-get install`s `dumb-init openvpn privoxy tzdata dnsutils
  iputils-ping ufw iproute2 openssh-client git jq curl wget unrar
  unzip bc natpmpc` **inside the image**, creates user `abc`
  (uid 911), and switches iptables to the legacy alternatives;
- declares `VOLUME /data` and `VOLUME /config`, exposes `9091`
  (Transmission RPC) and `8118` (Privoxy), and runs
  `CMD ["dumb-init", "/etc/openvpn/start.sh"]` as container PID 1.

## The tap contract this would have to satisfy

- `CONTRIBUTING.md` ("Unique service ports"): "Every `service do`
  block must bind loopback and use a port from
  `scripts/port_registry.json`", and "The tap reserves
  `18000-18099`". The registry declares `"bind_host": "127.0.0.1"`.
  Every registered service here binds loopback on one tap-facing
  port (internal backends such as openregex's 18022 sit behind the
  registered port and are not tap-facing).
- The `pgbackweb` exemplar follows exactly this shape: its service
  block sets `PBW_LISTEN_HOST: "127.0.0.1"` and
  `PBW_LISTEN_PORT: "18015"`, with required secrets supplied through
  the per-service `brew services` env file, never committed.
- Bottles are built and poured **unprivileged**; formulae may not
  perform root-level system mutation (no `mknod`, no route/DNS/
  firewall rewrites, no system users, no writes outside the prefix
  and `var/<formula>`). `brew services` runs per-user units.
- The runtime-packaging-review skill requires the installed
  artifact to be verified headlessly (`brew test`, linkage, strict
  audit) as a working lifecycle, not merely an installing keg. An
  offline bottle-builder test cannot establish the property this
  product lives by — that peer traffic egresses only via `tun0` —
  so a green loopback test here would certify a service whose
  central guarantee it never exercised (and, run unprivileged,
  cannot).

Live registry state checked for this assessment (2026-12-16; main
registry plus every open standalone branch's registry fetched via
the GitHub API — no port is allocated by this assessment): main
uses 18001 gufo, 18003 gufo-ds41, 18005 project-maya, 18010 kyojin,
18011 hipfire, 18015 pgbackweb, 18016 whishper, 18017 bluesky-pds,
18018 mcaptcha, 18019 crawlab, 18020 cal-com, 18021 openregex (18022
is its internal backend), 18023 peergos, 18024 gamevault, 18025
yac-reader-library, 18026 fider, 18027 stump, 18028 photo-gallery,
18029 mermaid-live-editor, 18032 phanpy, 18033 mybibliotheca,
18035 rybbit (18037/18038 internal), 18036 lemmy, 18039 nutify,
18042 taggarr, 18043 error-pages, 18044 kanidm, 18045 prefetcharr,
18052 redmine, 18053 hickory-dns, 18054 photoview, 18055 lightrag,
18056 overtalkerr, 18057 inbox-zero; open branches claim
18030 dasharr (#191; 18031 internal), 18034 icecast (#197),
18040 keila (#207), 18041 claper (#209),
18046 whisper-asr-webservice (#223), 18047 soularr (#224),
18048 gamehub-backlog (#239), 18049 stremio-service (#229),
18050 itop (#228), 18051 get-iplayer (#227),
18058 immich-power-tools (#252), 18059 mantisbt (#250),
18060 timetracker (#253), 18061 notifuse (#255), 18062 tryton
(#254), 18063 vaultls (#257), and 18064 lampa (#244). Following
the sequential allocation convention used in the recent registry
notes (fider, stump, nutify), the **first free tap-facing port is
18065** (bounded above by lampa on 18064 across the open branches;
the low holes such as 18000/18012–18014 are not recycled by that
convention). 18065 is recorded here only
as the candidate that *would* be next if a formula were ever
sane; this assessment recommends allocating nothing for it.

## Evidence

### 1. The supported deployment is a privileged container, not a host service

Every upstream quick-start requires elevated container privileges:

- Docker run/compose: `--cap-add=NET_ADMIN` (compose `cap_add:
  - NET_ADMIN`, `devices: - /dev/net/tun` in the shipped
  `docker-compose.yml`).
- Podman: the README itself warns "Beware: container is run as
  privileged, meaning it has full access to host OS" (`--privileged`).

The entrypoint then uses those privileges as its normal operating
mode, not as an edge case (all at v5.5.2):

- `openvpn/start.sh` (default `CREATE_TUN_DEVICE=true`):
  `rm -f /dev/net/tun; mkdir -p /dev/net; mknod /dev/net/tun c 10 200;
  chmod 0666 /dev/net/tun`, installs OVERRIDE_DNS entries into
  `/etc/resolv.conf`, and passes OpenVPN `--route-up
  /etc/openvpn/tunnelUp.sh --route-pre-down
  /etc/openvpn/tunnelDown.sh`.
- `openvpn/tunnelUp.sh`: `ip route replace "$r" dev "${dev}"` for
  each VPN DNS server, rewrites `/etc/resolv.conf` with the
  VPN-provided DNS, and only then execs `/etc/transmission/start.sh`
  (and Privoxy if enabled). Transmission therefore starts *after*
  the tunnel and dies with it. The shipped
  `scripts/healthcheck.sh` (v5.5.2) is only a liveness probe, **not**
  proof of that invariant: it checks DNS resolution (`nslookup` of
  `HEALTH_CHECK_HOST`, default `google.com`), a ping to that host,
  and that exactly one `openvpn` and one `transmission` process are
  running (warning/restarting `privoxy` only when the web proxy is
  enabled). It never checks the `tun0` route, the exit IP, or peer
  egress — a ping/DNS success via a surviving untunnelled `eth0`
  default route would pass it. VPN confinement cannot be inferred
  from this script.
- `start.sh` additionally patches the system UFW Python module
  (`sed -i 's/return caps/return []/g'
  /usr/lib/python3/dist-packages/ufw/util.py`) when UFW is enabled,
  and the image sets `iptables-legacy`/`ip6tables-legacy` as system
  alternatives at build time.

A Homebrew formula cannot do any of this: bottles pour
unprivileged, `brew services` units are per-user, and no formula
may `mknod` device nodes, add capabilities, or rewrite the host's
routes, DNS, or firewall. The container network namespace is what
makes this safe to do at all — the route/DNS/iptables mutation is
confined to the container. Run host-natively in a shared LXC, the
same scripts would hijack that LXC's own management network (its
default route and `resolv.conf`), breaking upgrades, monitoring,
and every other service in the guest.

### 2. A loopback RPC mapping is mechanically possible and semantically false

Transmission's RPC port is configurable (`TRANSMISSION_RPC_PORT`,
default 9091), so a formula could bind the daemon's RPC to
`127.0.0.1:18065` and pass a superficial "loopback service test".
That would not be this product:

- The guarantee being bought is about the **peer** plane, not the
  RPC plane: peer port (default 51413, with randomised-port
  options), DHT/uTP/PEX, tracker announces, and the provider
  port-forward obtained via `natpmpc` are generated inside the
  container netns, intended to egress only via `tun0`. The shipped
  `transmission/default-settings.json` even binds
  `bind-address-ipv4: 0.0.0.0`. That bind is safe **only** when the
  deployment actually confines egress to `tun0`; the namespace
  alone does not. The container still has an `eth0` and can retain
  (or be given, e.g. via `LOCAL_NETWORK`) a non-tunnel route to the
  host/LAN/internet, and upstream UFW is off by default
  (`ENABLE_UFW=false` in the v5.5.2 `Dockerfile`; `start.sh` enables
  it only when `ENABLE_UFW=true`). A provider config that does not
  install a tunnel default route therefore leaves an untunnelled
  exit the `0.0.0.0` bind will happily use. Required confinement,
  named explicitly in the installer sketch below: a provider
  config that redirects the default route via `tun0` (e.g.
  `redirect-gateway def1`, which keeps the original `0.0.0.0/0`
  via `eth0` in the table but supersedes it with more-specific
  `0.0.0.0/1` + `128.0.0.0/1` via `tun0`, so there is no
  *effective* untunnelled default beyond the scoped route to
  the VPN server endpoint needed to establish the tunnel (and
  any deliberate `LOCAL_NETWORK` exceptions) — the residual
  `0.0.0.0/0` remains as a fallback if the tunnel drops, which
  is why the firewall backstop below is required), **plus** a
  default-deny-outbound firewall on
  non-tunnel interfaces (`ENABLE_UFW=true` alone is not that —
  upstream's UFW block only allows inbound peer/RPC/proxy ports;
  the installer must additionally deny outbound on `eth0` and
  allow it only on `tun0`, e.g. UFW `default deny outgoing` +
  `allow out on tun0`, or the equivalent iptables/nft `OUTPUT`
  policy, with a narrowly scoped `eth0` exception permitting
  only the VPN server endpoint (proto/port) so the tunnel can
  establish and reconnect — deny-by-default otherwise (where
  the endpoint is a hostname rather than a literal IP, the
  `eth0` exception must additionally permit UDP/TCP 53 to the
  configured bootstrap resolver only — the `OVERRIDE_DNS_1/2`
  address, or the provision-time upstream resolver — for the
  sole purpose of resolving the VPN endpoint hostname before
  `tun0` exists (startup's `nslookup` of `HEALTH_CHECK_HOST`
  and OpenVPN itself both resolve before `tun0` exists, and
  reconnects re-resolve, so the resolver rule is persistent
  rather than a one-shot provision-time hole). That
  persistence covers bootstrap resolution only: tracker and
  all other application DNS must leave solely through `tun0`.
  In particular, `OVERRIDE_DNS_1/2` must never name a
  LAN/outside-tunnel resolver — upstream keeps the override
  after tunnel startup (`tunnelUp.sh` skips both the VPN DNS
  update and the VPN DNS route pinning when `OVERRIDE_DNS`
  is set), so Transmission's tracker lookups would egress via
  `eth0` outside the VPN. Leave `OVERRIDE_DNS` unset so the
  tunnel installs VPN-provided DNS with per-server routes
  pinned via `tun0` (or point it only at a tunnel-reachable
  resolver); all other DNS remains denied on `eth0`). The
  confinement must cover IPv6 as well as IPv4 — IPv6 egress
  deny (or disabled IPv6), since Transmission binds IPv6 by
  default and a v4-only rule set leaves v6 peer traffic
  unconfined). Without that route+firewall configuration the
  namespace is not a kill-switch.
- An unprivileged host daemon has no kill-switch: with no
  `NET_ADMIN`, no route control, and no firewall it cannot confine
  peer connections to `tun0`, and it cannot restrict outbound
  traffic to the tunnel either. Its peer/DHT traffic would egress
  via the host default route, exposing the home IP to trackers and
  peers — precisely the failure the image exists to prevent. A
  `brew test` that only asserts "RPC answers on loopback" would
  certify a leaking service, which is worse than shipping nothing.
- The remaining surface cannot be expressed in the one-port
  loopback contract: Privoxy (`WEBPROXY_PORT`, default 8118) is a
  LAN-facing proxy other containers/hosts are meant to reach
  *through* the tunnel; `LOCAL_NETWORK` exists to route the LAN
  back in alongside the tunnel; provider port-forwarding reports
  back an inbound peer port chosen by the VPN provider. These are
  data-plane features of a network appliance, not internal
  backends behind a loopback UI.

### 3. There is no host artifact to bottle without reimplementing the image as a root daemon

Reproducing the Dockerfile host-natively would mean becoming a
second, rootful distribution of the product, not packaging the
first one:

- apt-level system packages (`openvpn`, `privoxy`, `ufw`,
  `iptables-legacy`, `natpmpc`, `dumb-init`, …) are image layers,
  managed by the container's package manager in a disposable
  rootfs; Homebrew bottles do not apt-install system daemons.
- Hardcoded absolute paths pervade the scripts and settings:
  `/etc/openvpn/`, `/etc/transmission/`,
  `TRANSMISSION_HOME=/config/transmission-home` (with an explicit
  startup warning if it is not under `/config`),
  `/data/completed|incomplete|watch`, `/opt/transmission-ui`,
  `/opt/privoxy/`, user `abc` uid 911. Relocating these under a keg
  and `var/<formula>` is a rewrite of upstream's lifecycle, and the
  mutation set (routes, DNS, firewall, device nodes) remains
  root-only regardless of where the text lives.
- The standalone `.tar.zst` pipeline does not rescue this either:
  a text-only keg of shell scripts still assumes apt-installed
  OpenVPN/Transmission/Privoxy in the rootfs, `/etc` paths, and
  root route mutation, and consuming it as root inside an LXC
  still hijacks that LXC's management netns rather than creating
  the nested namespace the design relies on. That provisioning
  decision belongs to an installer, not a bottle.
- The Homebrew-core pieces do not compose into the product either
  (verified live): core `transmission-cli` 4.1.5 provides
  `transmission-daemon` as a plain user service with no VPN
  confinement (and a macOS cask `transmission` GUI beside it), and
  core `openvpn` 2.7.10's own caveats direct users to
  `sudo brew services start openvpn`. Declaring both as
  `depends_on` provides two unprivileged binaries and none of the
  privileged glue — tunnel-up ordering, kill-switch, DNS rewrite,
  provider port-forwarding, health coupling — that is the actual
  upstream value. This tap's own `rtorrent` formula is the nearby
  precedent: deliberately **no** `service do` block and no registry
  port, because torrent peer/DHT ports are operator-chosen network
  settings, not a loopback web service the tap can pin.

Secrets are not the blocker (VPN and RPC credentials could follow
the pgbackweb per-service env-file pattern, and upstream defaults
`OPENVPN_USERNAME`/`OPENVPN_PASSWORD` to `**None**` with RPC
defaults that must be overridden), but they underline the shape:
`OPENVPN_PROVIDER`/`OPENVPN_CONFIG` select from dozens of bundled
provider configs under `openvpn/<provider>/`, and the service
cannot start usefully without operator-supplied provider
credentials — unlike a loopback web UI, there is no safe default
that is still the requested product. The whole construct is also
Linux-only (`mknod c 10 200`, `ip route`, iptables-legacy, UFW);
no macOS bottle or service could ever provide it.

## Loopback paths considered and rejected

- **RPC-only loopback wrapper on 18065** (transmission-daemon via
  core `transmission-cli` + OpenVPN as user processes):
  mechanically bindable, but without `NET_ADMIN`/route/firewall
  control there is no kill-switch and peer traffic leaks via the
  host route. Rejected: it ships the name and forfeits the
  guarantee (§2).
- **`transmission-cli` alone under a transmission-openvpn name:**
  duplicates homebrew-core's user service, contains no VPN at all,
  and mislabels a plain torrent client as the requested
  VPN-confined appliance. Rejected.
- **Root `brew services` unit** (`sudo brew services …`): Homebrew
  ignores service env-file overrides for root/sudo services (per
  the pgbackweb caveats), bottle builders and `brew test` run
  unprivileged and could never exercise the tunnel path, and the
  unit would still rewrite the shared host/LXC netns. Rejected.
- **Docker-launcher formula** (keg shelling out to
  `docker run --cap-add=NET_ADMIN --device=/dev/net/tun …`):
  this is the correct deployment shape, but as a *formula* it
  would make `brew install` depend on a running Docker daemon,
  `/dev/net/tun` passthrough, a pulled privileged image, and live
  VPN credentials for its test — none of which a bottle builder
  can provide, and no formula in this tap is a thin
  privileged-container launcher. That shape belongs in the
  ProxmoxVE installer. Rejected for the tap; adopted below for
  ProxmoxVE.

## Supported installer alternative (ProxmoxVE #321, Docker pattern)

Implement issue 321 in ProxmoxVE as a Docker-pattern installer,
following the existing Docker host pattern (`ct/docker.sh` — a
Debian/Alpine LXC with Docker) and upstream's own compose file.
This complements, and does not replace, the existing plain
(no-VPN) `ct/transmission.sh`; VPN-tunnel-in-LXC installers
already live in the ProxmoxVE `install/` layer (cf.
`install/gluetun-install.sh`).

- Provision a Debian LXC/VM with Docker, with `/dev/net/tun`
  passed through to the guest and `NET_ADMIN` available to
  containers (the installer must verify the guest's
  Docker-in-LXC requirements at provision time; upstream's
  compose requires `cap_add: NET_ADMIN` and the tun device, and
  its Podman variant documents `--privileged`).
- Deploy `haugene/transmission-openvpn` **pinned** (v5.5.2 or
  newer at implementation time, never implicit `latest` via the
  floating major tags) with upstream's compose shape: volumes for
  `/data` and `/config` on host storage, published RPC port
  (upstream 9091, on the LXC/LAN address the operator chooses,
  ideally behind auth and a firewall/reverse proxy), optional
  Privoxy 8118, JSON-file log rotation (`max-size=10m` per
  upstream quick-start), restart policy.
- Collect `OPENVPN_PROVIDER`, `OPENVPN_CONFIG`,
  `OPENVPN_USERNAME`, `OPENVPN_PASSWORD`, `LOCAL_NETWORK`, and
  Transmission RPC credentials via installer prompts into a
  `0600` env file; never commit them, and never ship upstream's
  default RPC username/password. Upstream
  `transmission/default-settings.json` defaults
  `rpc-authentication-required` to `false`, and supplying RPC
  credentials alone does not change that (the settings are only
  honoured because `transmission/updateSettings.py` overrides
  each default from the matching `TRANSMISSION_*` environment
  variable with bool coercion) — so the deployed environment
  must also set
  `TRANSMISSION_RPC_AUTHENTICATION_REQUIRED=true`. Upstream
  v5.5.2 also mishandles RPC credentials containing shell
  metacharacters: `openvpn/start.sh` line 235 runs
  `persistEnvironment.py` on
  `/etc/transmission/environment-variables.sh`, which writes
  every `TRANSMISSION_*` (and `TR_*`/`WEBPROXY_*`) value
  unescaped inside double quotes
  (`export {env_var}="{env_var_value}"`, lines 46-52), and
  `transmission/start.sh` line 6 sources that file (as do
  `transmission/stop.sh`, `openvpn/tunnelUp.sh`,
  `openvpn/tunnelDown.sh`, and `privoxy/scripts/start.sh`).
  Sourcing expands `$` and backticks, consumes `\` before those
  characters or `"`/newline, breaks quoting on `"`, and starts a
  new command on a newline: e.g. a password `p$word` is written
  as `export TRANSMISSION_RPC_PASSWORD="p$word"` and becomes `p`
  when sourced with `word` unset, while a backtick expression
  executes as command substitution (verified against the same
  double-quoted `export` form under `bash`; `;`, `&`, `|`, `*`,
  `(`, `)` stay literal inside double quotes). This applies
  whether the secret came from env or from
  `/run/secrets/rpc_creds`, since `start.sh` lines 224-231
  export it before persisting. The installer must therefore
  either deploy a patched image whose env-persistence script
  shell-quotes values, or reject RPC usernames/passwords
  containing `$`, backtick, `\`, `"`, CR, or newline before
  starting the container. Finally, the installer must verify
  the real auth state before declaring success: an
  unauthenticated RPC request is rejected (HTTP 401) **and** an
  RPC request authenticated with the supplied username/password
  succeeds (HTTP 200 through the
  `X-Transmission-Session-Id` handshake, not merely that the
  anonymous one fails), which also catches credentials mangled
  by upstream's persistence.
- Configure the egress confinement named in §2 (tunnel default
  route via `tun0` with no effective untunnelled default route
  beyond the scoped VPN-endpoint/`LOCAL_NETWORK` exceptions, plus
  default-deny outbound on `eth0`/allow-out-on-`tun0` only with a
  narrowly scoped `eth0` exception for the VPN server endpoint
  (tunnel establishment + reconnects), with the DNS bootstrap
  from §2 (persistent resolver-scoped 53 on `eth0` where the
  endpoint is a hostname via the configured bootstrap resolver;
  tracker and all other application DNS egress only through
  `tun0` — hence leave `OVERRIDE_DNS` unset or tunnel-reachable
  only, never a LAN/outside resolver), and a config-bundle bootstrap:
  `OPENVPN_PROVIDER=IPVANISH` downloads its bundle over HTTPS
  (`configure-openvpn.sh` fetches `configs.zip` from
  `configs.ipvanish.com`) before OpenVPN starts, so on a fresh
  install the installer must pre-stage the bundle as the
  `custom` provider (mount a directory of `.ovpn` files at
  `/etc/openvpn/custom/` with `OPENVPN_PROVIDER=custom` and
  `OPENVPN_CONFIG` naming the config without its `.ovpn`
  extension (a staged `foo.ovpn` is selected as `foo` —
  upstream appends `.ovpn` itself and `foo.ovpn` would resolve
  to a nonexistent `foo.ovpn.ovpn`) — a single-file mount
  fails) rather than widening `eth0` for the download. Two
  upstream v5.5.2 selection traps require the installer to
  control both files: `openvpn/start.sh` lines 83-86 set
  `CHOSEN_OPENVPN_CONFIG=$VPN_PROVIDER_HOME/default.ovpn`
  whenever the `custom` directory contains `default.ovpn`,
  skipping the `OPENVPN_CONFIG` block entirely (lines 93 and
  130-180), so a directory holding both `default.ovpn` and
  `foo.ovpn` silently runs `default.ovpn` even with
  `OPENVPN_CONFIG=foo`; and when an env selection is present
  (as here), lines 132-136 read a saved
  `/data/openvpn/OPENVPN_CONFIG` and overwrite `OPENVPN_CONFIG`
  from it before resolving
  `${VPN_PROVIDER_HOME}/${OPENVPN_CONFIG}.ovpn` (lines
  165-175; the sequential multi-config path writes that file at
  lines 158-161), so a stale saved selection can override the
  env selection. The installer must therefore stage only the
  named `.ovpn` file(s) together with any certificate, key or
  CRL files those configs reference (e.g. a `ca.crt` required by
  a provider's `Austria-Graz-P2P.ovpn` config — `.ovpn` alone
  leaves the CA absent and OpenVPN cannot start), rewriting any
  relative `ca`/`cert`/`key`/`crl-verify`/`tls-auth`/`tls-crypt`
  paths to the staged absolute files (OpenVPN resolves relative
  directives from its working directory `/`, not the config
  file's directory — but upstream v5.5.2 then modifies the
  selected config by default and rewrites staged nested paths
  such as `/etc/openvpn/custom/certs/ca.crt` to
  `/etc/openvpn/custom/ca.crt`, with nested `tls-crypt` paths
  affected the same way, breaking the staged file: the installer
  must disable those two upstream path modifications or stage the
  referenced files where those rewrites expect them, and verify
  the final config after upstream modifies it), while
  excluding competing `.ovpn` files, remove/omit `default.ovpn`
  when selecting a named config, remove or write the intended
  contents of `/data/openvpn/OPENVPN_CONFIG`, and verify the
  staged `foo.ovpn` is actually selected as `foo` (upstream
  logs `Starting OpenVPN using config foo.ovpn` at line 167 and
  passes `--config /etc/openvpn/custom/foo.ovpn` to `openvpn` at
  line 353; confirm that config, not `default.ovpn`, is active);
  `OPENVPN_CONFIG_URL` single-config fetches likewise require
  `eth0` HTTPS at provision time and must not become a standing
  exception: upstream `openvpn/start.sh` (which runs under `set
  -e`, v5.5.2 lines 7/87-90) downloads that URL with
  `curl -o downloaded_config.ovpn -sSL` (no `--fail`, no result
  check) on *every* container start, not just provisioning. Under
  default-deny `eth0` egress that re-download cannot succeed: a
  refused/timed-out connection makes curl exit non-zero and `set
  -e` aborts `start.sh` before OpenVPN launches — and where some
  middlebox answers HTTP instead, `-sSL` without `-f` still exits
  0 and OpenVPN proceeds with a corrupt config. A recreated
  container additionally has no surviving `downloaded_config.ovpn`
  (provider homes live outside the `/data`/`/config` volumes), so
  either way startup cannot establish the tunnel. The
  installer must therefore pre-stage the single config as a
  `custom`-provider file as above and drop `OPENVPN_CONFIG_URL`
  from the deployed environment (the `custom` branch never runs
  the URL download), so restarts need no `eth0` HTTPS
  exception. External-provider configs are pre-staged the same
  way: providers with no bundled `configure-openvpn.sh` in the
  image (at v5.5.2 only `custom`, `ipvanish`, `nordvpn`, `pia`,
  and `vyprvpn` ship one — e.g. `OPENVPN_PROVIDER=PROTONVPN`
  selects the external source and
  `openvpn/fetch-external-configs.sh` clones
  `haugene/vpn-configs-contrib` over HTTPS, defaulting to
  `github_clone` with a zip-download `github_zip` variant) take
  the `VPN_CONFIG_SOURCE=external` branch, which likewise
  requires `eth0` HTTPS at every container start; the installer
  must pre-stage those provider configs as `custom` too, so the
  deployed configuration never fetches configs at startup. No
  peer traffic leaves outside the tunnel in any
  case. Covering both IPv4 and
  IPv6 (IPv6 egress deny or disabled) —
  upstream-default `ENABLE_UFW=false`, and even
  `ENABLE_UFW=true`, does not by itself provide the outbound
  deny), then verify the kill-switch end to end before declaring
  success: routing table shows peer traffic via `tun0`, no peer
  egress via `eth0`; with the tunnel down the container must not
  download/upload or leak the host IP (no transmission process /
  no peer egress on either address family — verify both IPv4 and
  IPv6 peer traffic are blocked); and with it up the container's exit IP must be
  the VPN provider's. The image's bundled healthcheck
  (`scripts/healthcheck.sh`) may be used only as a liveness probe
  (DNS + ping + `openvpn`/`transmission` processes, §1) — it does
  not verify confinement, exit IP, or peer egress, and must not
  be presented as the post-install kill-switch probe; the
  route/exit-IP/peer-egress checks above are the probe.

## Recommendation

Close (or re-scope) Heretek-AI/ProxmoxVE#321 as a ProxmoxVE
Docker-pattern installer request, as sketched above. Do not add
`Formula/docker-transmission-openvpn.rb`, a standalone package, or
a port-registry entry (candidate 18065 recorded above, allocated
to nothing). Revisit a tap formula only if the tap contract is
deliberately redesigned to admit privileged, multi-port,
network-namespace daemons with root-managed routes/firewall/DNS —
a separate design decision, not a packaging variant — or if
upstream ships a host-native artifact whose tunnel confinement
works unprivileged. Neither holds today.

## Verification performed

- Read issue 321 (`gh issue view 321 --repo Heretek-AI/ProxmoxVE`),
  this tap's `AGENTS.md` and `CONTRIBUTING.md`, the
  runtime-packaging-review skill, and the `pgbackweb` formula as
  the loopback-service exemplar.
- Read upstream `haugene/docker-transmission-openvpn` at v5.5.2 via
  the GitHub API: repo metadata (GPL-3.0, 4,581 stars), latest
  release (v5.5.2, 2026-08-17, zero assets), `README.md`,
  `Dockerfile`, `docker-compose.yml`, `openvpn/start.sh`,
  `openvpn/tunnelUp.sh`, `scripts/healthcheck.sh`, and
  `transmission/default-settings.json`; computed the v5.5.2
  tarball sha256 quoted above.
- Verified homebrew-core `transmission-cli` 4.1.5 and `openvpn`
  2.7.10 via `brew info` (plain user service / `sudo brew
  services` respectively), and this tap's `rtorrent` formula's
  deliberate no-service-block precedent.
- Read `scripts/port_registry.json` on main and fetched the same
  file from all seventeen open standalone branches (dasharr,
  icecast, keila, claper, whisper-asr-webservice, soularr,
  gamehub-backlog, stremio-service, itop, get-iplayer,
  immich-power-tools, mantisbt, timetracker, notifuse, tryton,
  vaultls, lampa)
  via the GitHub API; first free sequential tap-facing port is
  18065 (see registry paragraph above). No port was allocated.
- Confirmed no formula, registry entry, pin, or standalone package
  for transmission-openvpn exists in this tap; this change is
  documentation-only.
