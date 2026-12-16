# OPSI packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 241, "[Upstream request] OPSI"
(synced from community-scripts/ProxmoxVE discussion 4252). The request
asks to manage Windows, Linux, and macOS devices with OPSI: automatic
OS installation, software deployment, patch and configuration
management, and hardware/software inventory.

Verdict: **BLOCKER — do not add a `Formula/opsi.rb`, a
`pkg/packages.json` entry, or a service port.** OPSI is not a single
program. It is a LAN-facing, multi-daemon client-management appliance
(config server plus depot server) that upstream distributes only as
per-distribution OS packages or a four-container Docker Compose stack,
and whose own setup command creates system users, patches
`/etc/sudoers`, Samba and DHCP configuration, rewrites permissions on
`/etc/shadow`, writes under `/proc/sys`, and enables system systemd
units. A Homebrew formula here could only fake a loopback daemon that
is not the product, and its `test do` block cannot pass in a headless,
unprivileged bottle builder or LXC. No formula was written.

## What OPSI is

Upstream (uib GmbH, <https://opsi.org>, documentation at
<https://docs.opsi.org/opsi-docs-en/4.3/>) splits every installation
into two server roles:

- **Config server** — the single central control unit. It stores all
  configuration and status data in a MySQL/MariaDB database and serves
  it through the `opsiconfd` HTTPS/JSON-RPC service (plus WebDAV).
- **Depot server** — the file server clients actually pull software,
  boot images, and OS installation media from. It may additionally run
  the PXE boot configuration service (`opsipxeconfd`), a TFTP server,
  file sharing (Samba/CIFS or WebDAV), and optionally the DHCP server.
  Depots register with the config server over the OPSI message bus.

Managed clients (Windows, Linux, macOS endpoint agents) are separate
per-OS products deployed on the devices being managed; the admin
interfaces (`opsi-configed`, a Java desktop GUI, and the browser-based
OPSI-WebGUI) are separate clients of the config server. None of those
subsets is "the OPSI server" the issue asks for.

## Evidence

### 1. The supported installs are OS packages or a four-service stack

- The Debian/Ubuntu installation guide adds the OPSI apt repository
  (Open Build Service, `home:uibmz:opsi:4.3`) plus the Grafana apt
  repository under `/usr/local/share/keyrings` and
  `/etc/apt/sources.list.d`, then runs
  `sudo apt --yes install opsi-server-full`. The RHEL-family, SLES, and
  Univention guides are the equivalent distro packages. There is no
  single upstream release tarball of "OPSI" to pin in a formula.
- The official Docker installation (`opsi-org/opsi-docker`) is a
  Compose file with **four services**: `mariadb:10.7`, `redis:8.10`
  (started with the RedisTimeSeries module loaded), `grafana:13.2`,
  and `uibmz/opsi-server:4.3`, which the README describes as containing
  "the latest opsiconfd, opsipxeconfd, opsi-tftpd-hpa and opsi-utils".
  Ports `4447:4447` and `69:69/udp` are published on the container.
- `opsi-server-full` is a metapackage choice: the docs note that the
  leaner `opsi-server` / `opsi-server-expert` variants exist for
  running MySQL, Redis, or Grafana on separate servers — i.e. those
  services are part of the product, not optional extras.
- Upstream publishes the components as separate repositories under
  `opsi-org` (`opsiconfd`, `opsipxeconfd`, `opsi-tftp-hpa`,
  `opsi-atftpd`, `python-opsi`, `opsi-webgui`, `opsi-configed`,
  `opsi-cli`, client agents, and more), versioned and released
  together per distribution, plus separately delivered boot images and
  OPSI products from the package repository at
  `opsipackages.43.opsi.org`.

### 2. It is a privileged LAN appliance, not a loopback service

This tap's contract (`CONTRIBUTING.md`, `scripts/port_registry.json`)
is a per-user service bound to `127.0.0.1` on a reserved port in
`18000-18099`, with state under `var/<formula>`. OPSI's documented
network surface is the opposite:

- `4447/tcp` — `opsiconfd` HTTPS; "all clients, depot servers, and
  admin devices need access to this port".
- `4441/tcp` — HostControl communication from server to client agents.
- `445/tcp` — Samba/CIFS depot shares (or WebDAV over 4447), and
  `22/tcp` — SSH used to deploy the Linux/macOS client agents.
- `69/udp` — TFTP for PXE boot, with per-transfer dynamic TID ports;
  the TFTP server is "automatically installed as a dependency of
  `opsi-server-full`" and runs as the `opsi-tftpd-hpa` system service.
- DHCP/PXE: the depot either runs ISC DHCP itself or an external DHCP
  server must hand out option 66 (boot server) and option 67 (boot
  file, `opsi/loader/opsi-netboot.x64.efi` / `.x86.bios` /
  `.arm64.efi` per architecture) on the client LAN. `opsipxeconfd`
  then generates per-client GRUB configurations under
  `/tftpboot/opsi/cfg` (named by system UUID or MAC address).

Loopback-binding `opsiconfd` to a renumbered `180xx` port would break
the product's purpose: PXE-booting clients, depot registration, and
client agents must reach the server by its FQDN at fixed ports, with
TLS certificates issued for that FQDN. A keg that starts but serves
nobody on the LAN is not a packaging of OPSI.

### 3. Fixed system paths and root-level system mutation

`opsiconfd` (v4.3 branch) hardcodes its layout in
`opsiconfd/config.py`: configuration in `/etc/opsi` (config file,
backends, SSL, licenses, passwd file), data in `/var/lib/opsi`
(`depot`, `repository`, `workbench`, `ntfs-images`, `boot`, `backup`,
`tmp`, `public`), `/var/lib/opsiconfd` (home, addons, Let's Encrypt
state), logs in `/var/log/opsi`, and the boot tree at `/tftpboot`.
The installation guide recommends "at least 60 GByte of storage space
in the `/var/lib/opsi` directory" for production depots.

Its `opsiconfd setup` command (run automatically from the package
postinst script, and manually by admins) mutates the host OS:

- creates/adjusts system groups and users (`groupadd`, `useradd`,
  `usermod -a -G`, primary-group changes, including membership of the
  `shadow` group) for the run-as user and the depot user;
- patches `/etc/sudoers` (`SUDOERS_CONF`) with NOPASSWD entries,
  including a DHCP reload command;
- writes Samba shares for `/var/lib/opsi/{depot,ntfs-images,workbench,repository}`
  and `/var/log/opsi` into the Samba configuration and reloads the
  `smbd` system service;
- manages the ISC DHCP configuration file (default
  `/etc/dhcp/dhcpd.conf`) and restarts `isc-dhcp-server`;
- sets `/etc/shadow` to mode `0640` group `shadow` and recursively
  re-rights `/etc/opsi`, the depot tree, and the DHCP config;
- writes `/proc/sys/net/ipv4/ip_unprivileged_port_start` so the
  daemon can bind low ports, adjusts limits, and runs
  `systemctl daemon-reload` / `systemctl enable opsiconfd.service`.

The packaged systemd unit is a system unit
(`WantedBy=multi-user.target`, `ExecStart=/usr/bin/opsiconfd start`,
ordered `After=redis-server.service` and `mysql.service` /
`mariadb.service`). None of this is expressible — or permissible — in
a Homebrew formula: bottles are built unprivileged, `brew services`
runs per-user units, and a formula must not create system accounts or
rewrite `/etc`.

### 4. Mandatory external stateful services it provisions itself

- **MariaDB/MySQL:** the config server "requires access to a MySQL
  server". `opsiconfd setup --configure-mysql` interactively or
  automatically creates the `opsi` database and user and runs the
  schema migrations; the default config lives in
  `/etc/opsi/backends/mysql.conf`.
- **Redis with the RedisTimeSeries module:** since OPSI 4.2 the server
  "depends on a running Redis server" (default `6379`, configured in
  `/etc/redis/redis.conf` with the module loaded) for inter-worker
  communication. Plain Homebrew `redis` has no RedisTimeSeries module.
- **Certificates and licenses:** setup provisions the server's TLS
  material under `/etc/opsi/ssl`, and the server expects a license
  file (the free annual OPSI Basic License for the open components;
  extensions are license-gated) uploaded through the admin interface.

Contrast the tap exemplar `Formula/pgbackweb.rb`: a single Go binary
that talks to an *operator-provided* PostgreSQL via two environment
variables and binds loopback on a reserved port; even its one fixed
upstream path (`/backups`) is demoted to a caveat. OPSI instead
*provisions* its database, cache, shares, DHCP, certificates, users,
and system services as part of normal installation. Packaging only
`opsiconfd` and pointing it at an external database would still leave
the PXE/Samba/DHCP/user/unit machinery — most of the product — absent,
failing the runtime-packaging-review lifecycle rule that validated
state, identity, and configuration must all agree before a service is
"ready".

### 5. The build artifact does not fit the bottle/standalone contract

`opsiconfd` is built with PyInstaller via uib's `opsi-dev-tool`
(`opsi-dev-tool.yml`, v4.3): the bundle is installed to
`/usr/lib/opsiconfd` behind a `/usr/bin/opsiconfd` wrapper, with the
package depending on system `xmlsec1`, `libmariadb3` (or distro
equivalent), `librsync`, and `pigz`. The build deliberately *removes*
the bundled `libmariadb.so.3` and `libpam.so.0`/`libpam_misc.so.0` so
the system libraries are used, and the postinst copies the host's
OpenSSL 1.1 libraries into the bundle on old distros. That is a
per-distribution OS package tuned to host libraries and absolute
`/usr`, `/etc`, and `/var` paths — the opposite of this tap's
relocatable standalone contract (every ELF carries `$ORIGIN` RPATH,
nothing references the build prefix, `DT_NEEDED` resolves inside the
package or the host loader path; see `AGENTS.md`).

### 6. Partial subsets do not satisfy the request

- `opsiconfd` alone: a daemon that never reaches readiness without
  MariaDB, Redis(+time-series), backend configs, certificates, depot
  directories, and (for OS installation) `opsipxeconfd`, TFTP, DHCP
  options, Samba/WebDAV shares, and boot-image products. Its test
  block could only assert `--help`.
- `opsi-configed`: the Java Swing admin GUI client that connects to a
  remote config server. Without a display it cannot run headless;
  this is the same dead end as the Weasis assessment in this tap.
- `opsi-webgui`: the browser frontend; meaningless without a running
  `opsiconfd` behind it.
- `opsi-cli` / `opsiclientd` client agents: tools for talking to, or
  running on, an already-managed endpoint. The issue asks for the
  server that manages the fleet.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 241 is a ProxmoxVE community script /
LXC or VM installer in the ProxmoxVE repository, following upstream's
own supported paths:

1. **Debian package install (full feature set, incl. Samba and PXE):**
   create a Debian 12/13 (or Ubuntu 24.04) LXC/VM on the LAN/VLAN
   where the clients to be managed PXE-boot, with a static IP whose
   FQDN resolves to the server and a dedicated disk of at least
   60 GB mounted at `/var/lib/opsi`. Add the Grafana and OPSI OBS apt
   repositories exactly as upstream's Debian/Ubuntu guide specifies
   (keyrings under `/usr/local/share/keyrings`,
   `/etc/apt/sources.list.d/opsi*`), then
   `sudo apt update && sudo apt install opsi-server-full`. Open
   `4447/tcp`, `4441/tcp`, `69/udp` (plus the TFTP TID range), and
   `445/tcp` (Samba) or WebDAV-only. Configure DHCP options 66/67 for
   BIOS/UEFI/ARM64 bootloaders — either on the existing DHCP server or
   by installing ISC DHCP on the depot and letting `opsiconfd` manage
   it. Run/verify `opsiconfd setup`, upload the free Basic license
   file, install the standard bootimage/products, and create clients
   from `opsi-configed` or the WebGUI at `https://<FQDN>:4447`.
2. **Docker Compose (upstream `opsi-org/opsi-docker`):** clone the
   repository, edit `docker-compose.yml` (set hostname/domain to the
   real FQDN, choose `OPSI_HOST_ROLE=configserver|depotserver`, and
   **change every example password committed upstream** —
   `MYSQL_*`, `REDIS_PASSWORD`, `GF_SECURITY_ADMIN_PASSWORD`,
   `OPSI_ADMIN_PASSWORD`), then `./opsi-server.sh start`. Caveats
   from upstream: the image's depot protocol is WebDAV only (no
   Samba), and TFTP/PXE still needs UDP 69 reachable from the client
   LAN (disable with `OPSI_TFTPBOOT=false` if unused). Better suited
   to a Docker host than to a plain LXC.
3. **Preconfigured VM:** uib distributes a ready-made virtual machine
   (see upstream "Preconfigured VM" guide) for evaluation; import it
   into Proxmox and adjust network identity/storage.

Admin workstations then run `opsi-configed` or the WebGUI against the
server, and managed endpoints receive the per-OS OPSI client agents as
OPSI products — none of that belongs in a server keg either.

## Recommendation

Keep issue 241 in Heretek-AI/ProxmoxVE as an LXC/VM script request
using the Debian `opsi-server-full` install (or the upstream Docker
Compose stack), and do not add an OPSI formula, standalone package, or
port reservation to this tap. Building one would require faking the
system-level provisioning (users, sudoers, Samba, DHCP, TFTP, system
units, `/tftpboot`, `/var/lib/opsi`) that defines the product, and the
resulting "service" could pass a bottle test while being unable to
manage a single client.

The verdict would only change if upstream shipped a single-machine,
prefix-relocatable server binary with configurable data/config paths,
no system mutation, and a loopback-bindable mode. That is not the
OPSI 4.3 server design assessed here.
