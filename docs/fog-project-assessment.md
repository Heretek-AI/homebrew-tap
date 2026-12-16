# FOG Project packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 242, "[Upstream request] FOG
Project" (synced from community-scripts/ProxmoxVE discussion 4309).
The request asks for a free open-source network computer cloning
and management solution: capture, deploy, and manage Windows, macOS,
and Linux images over PXE with a web GUI.

Verdict: **BLOCKER — do not add a `Formula/fog-project.rb`, a
`pkg/packages.json` entry, or a service port.** FOG is not a single
program. It is a root-installed, LAN-facing imaging appliance — a
PHP web tier plus thirteen PHP worker services, a provisioned
MariaDB/MySQL database, Apache or nginx with PHP-FPM, and DHCP,
TFTP, FTP, and NFS servers — that upstream distributes only as a
source tree plus a 2,200-line root installer (`bin/installfog.sh`)
for Debian-family and RHEL-family distributions. That installer
creates a system account, installs distro packages with
`apt-get`/`dnf`, rewrites Apache, PHP-FPM, DHCP, FTP, NFS, SSH, and
sudoers configuration, drops system systemd units, compiles a
SELinux policy module and the udpcast multicast tool, downloads
boot kernels and iPXE binaries at install time, and reconfigures
the host firewall. A Homebrew formula here could only fake a
loopback web page that never images a client, and its `test do`
block cannot pass in a headless, unprivileged bottle builder or
LXC. No formula was written.

## What FOG is

Upstream (<https://fogproject.org>, source
<https://github.com/FOGProject/fogproject>, GPL-3.0) is a network
imaging server: clients PXE-boot, register through the web GUI,
and are captured to or deployed from image/snapin storage.

- **Web tier** — PHP (`packages/web`, 662 PHP files) served by
  Apache with PHP-FPM (default) or nginx, holding the management
  UI, the client check-in API, and the iPXE boot scripts/kernels
  (`service/ipxe/`). It talks to a MariaDB/MySQL database whose
  schema the installer provisions and upgrades.
- **Worker services** — thirteen PHP daemons under
  `packages/service/` (`FOGMulticastManager`, `FOGScheduler`,
  `FOGSyncReplicator`, `FOGSnapinHash`, `FOGPingHosts`,
  `FOGImageSize`, `FOGImageVerify`, `FOGFileDeleter`,
  `FOGPluginRunner`, `FOGRetentionRunner`,
  `FOGAgentReleaseSync`, `FOGWebhookSender`,
  `FOGNetworkServices`), each shipped as a system systemd unit
  under `packages/systemd/`.
- **Boot and image services** — a DHCP server (ISC DHCP, Kea, or
  FOG's own `fog-dnsmasq` instance), a TFTP server serving iPXE
  loaders from `/tftpboot`, vsftpd for replication, and the NFS
  kernel server exporting the image store (`/images` by default).
- **Clients** — the FOG service agent (`FOGService.msi`,
  SmartInstaller) runs on the Windows endpoints being managed;
  it is downloaded by the installer, not part of the server.

None of those subsets is "the FOG server" the issue asks for.

All upstream citations below are against the pinned release tree
`1.7.2` (source tarball 15,026,310 bytes, sha256
`9e7ca5fd6bcd87ddda96c67146f096c9457adb4976499eb79c01c18d6bed7ca2`,
downloaded and inspected locally; `FOG_VERSION` is defined in
`packages/web/src/Base/System.php:71`).

## Evidence

### 1. The supported install is a root, per-distro installer

- The 1.7.2 GitHub release carries **no release assets**; the
  tag is source only. There is no single upstream tarball or
  binary of "FOG" to pin in a formula the way the tap pins other
  projects.
- `bin/installfog.sh` refuses to run unless it is root
  (`bin/installfog.sh:23-26`, "FOG Installation must be run as
  root user") and exits on any non-Linux OS
  (`bin/installfog.sh:90-94`). The README install steps are
  `sudo -i`, unpack, `./installfog.sh` as root.
- The installer selects a distro package list per family and
  installs it with the host package manager:
  `lib/ubuntu/config.sh:48` lists Apache/PHP-FPM/PHP extensions,
  `isc-dhcp-server`, `nfs-kernel-server`, `tftpd-hpa`, `vsftpd`,
  MariaDB/MySQL client and server, compilers, `isolinux`,
  `genisoimage`, `htmldoc`, and more, installed via
  `apt-get -yq install` (`lib/ubuntu/config.sh:55`);
  `lib/redhat/config.sh` is the `dnf`/`yum` equivalent, plus
  EPEL/Remi repository setup. `installPackages()`
  (`lib/common/functions.sh:5838`) further adds `jq`, `unzip`,
  `sudo`, Secure Boot tools (`sbsigntool`, `efitools`), and
  rewrites `/etc/ssh/sshd_config` for internal SFTP. Upstream's
  own validation matrix (README release badges) is distro
  install tests: Debian 12/13, Ubuntu 22.04, Fedora 40-42,
  AlmaLinux 9/10, Rocky 9/10 — not a prefix-relocatable build.
- The main install flow in `bin/installfog.sh` is a sequence of
  host-mutating steps: `configureUsers`,
  `installSELinuxModule`, `configureHttpd`, `configureStorage`,
  `configureDHCP`/`configureDHCP6`, `configureTFTPandPXE`,
  `configureFTP`, `configureSnapins`, `configureUDPCast`,
  `installInitScript`, `installFOGServices`,
  `configureFOGService`, `configureNFS`, `configureFirewall`,
  `installUtilities`, `configureMySql`, `setupFogReporting`.
  A keg install cannot run any of them.

### 2. It is a privileged LAN appliance, not a loopback service

This tap's contract (`CONTRIBUTING.md`,
`scripts/port_registry.json`) is a per-user service bound to
`127.0.0.1` on a reserved port in `18000-18099`, with state under
`var/<formula>`. FOG's documented network surface is the
opposite. `_firewallPortList()` (`lib/common/functions.sh:6703`)
opens, for a standard full-server install:

- `80/tcp` and `443/tcp` — web UI, client check-in, and iPXE
  boot over HTTP/HTTPS.
- `69/udp` — TFTP (PXE boot loaders and boot scripts).
- `21/tcp` plus passive FTP `65000-65100/tcp`
  (`lib/common/config.sh:196-197`) — image/snapin replication.
- `2049/tcp`, `111/tcp+udp`, `20048/tcp+udp` — NFS and mountd
  for image capture/deploy.
- `67/udp` DHCP (and `4011/udp` proxyDHCP) when FOG runs DHCP,
  `547/udp` DHCPv6 with an IPv6 pool, `53/tcp+udp` when
  `fog-dnsmasq` serves DNS.
- `63100-63228/udp` multicast (`lib/common/config.sh:201-202`)
  — udpcast image deployment sessions.

Loopback-binding the web tier to a renumbered `180xx` port and
dropping everything else would break the product's purpose:
unregistered machines must receive DHCP options and reach TFTP,
HTTP, FTP, and NFS on the LAN by the server's address, and
storage nodes replicate over those same ports. A keg that
starts a web page but cannot PXE-boot, capture, or deploy a
single client is not a packaging of FOG.

### 3. Fixed system paths and root-level system mutation

The installer hardcodes host layout in `lib/common/config.sh`
and the per-family `lib/ubuntu/config.sh` /
`lib/redhat/config.sh`:

- **System account:** `configureUsers()`
  (`lib/common/functions.sh:9602`) creates the `fogproject`
  system user and group (`adduser --system` / `useradd --system`
  at `lib/common/functions.sh:9632`, `lib/common/config.sh:16`),
  sets its password, writes its home-directory warnings, and
  refuses to proceed over a pre-existing non-system account.
- **Program tree:** `/opt/fog` by default
  (`lib/common/config.sh:72`), with the service tree at
  `/opt/fog/service`, logs at `/opt/fog/log`, the iPXE build
  tree under `/opt/fog/ipxe`, and the persisted install record
  at `/opt/fog/.fogsettings`.
- **Web tree:** `/var/www/html/fog/` on Debian-family hosts
  (`lib/ubuntu/config.sh:78-94`), served from the Apache vhost
  at `/etc/apache2/sites-available/001-fog.conf`
  (`lib/ubuntu/config.sh`); RHEL-family uses
  `/etc/httpd/conf.d/fog.conf`. `configureHttpd()`
  (`lib/common/functions.sh:17726`) stops the web service,
  `rm -rf`s the whole webdirdest, re-lays it from source,
  generates `commons/config.class.php` with this install's
  database credentials and schema token, rewrites the PHP-FPM
  pool (`/etc/php/<version>/fpm/pool.d/www.conf`,
  `lib/common/functions.sh:17417`), and generates the TLS
  certificate/CA material.
- **Boot and image trees:** `/tftpboot`
  (`lib/ubuntu/config.sh:110`) and `/images`
  (`lib/ubuntu/config.sh:106`), with the TFTP daemon forced to
  run as root (`TFTP_USERNAME="root"`,
  `lib/common/functions.sh:5302`).
- **System configuration:** `/etc/fog` (service config, SSH keys,
  PKI, `dnsmasq.conf`), `/etc/dhcp/dhcpd.conf` or the Kea
  config, `/etc/vsftpd.conf`, `/etc/exports.d/fog.exports` plus
  `/etc/nfs.conf.d/fog-nfs.conf` (mountd pinned to port 20048),
  `/etc/sudoers.d/fog-pki`, `fog-pki-admin`, and `fog-secureboot`
  drop-ins (`lib/common/functions.sh:8034`, `:8164`, `:19812`),
  and a `sed -i` on `/etc/ssh/sshd_config`
  (`lib/common/functions.sh:888`).
- **System units and firewall:** the thirteen FOG units are
  installed to `/lib/systemd/system` (Debian family) or
  `/usr/lib/systemd/system` (`lib/common/config.sh:127-130`) —
  or, without systemd, to `/etc/init.d` — each with
  `ExecStart=/usr/bin/env php /opt/fog/service/...` and
  `WantedBy=multi-user.target`. The installer then runs
  `systemctl enable/start/restart` throughout (30 call sites in
  `lib/common/functions.sh`), writes its own `fog-tftp.service`
  socket unit under `/etc/systemd/system`, builds and loads a
  SELinux policy module from source (`installSELinuxModule()`,
  `lib/common/functions.sh:6382`), anchors its CA in the host
  trust store, and opens the section-2 port list in
  firewalld/ufw (`configureFirewall()`,
  `lib/common/functions.sh:6601`).

None of this is expressible — or permissible — in a Homebrew
formula: bottles are built unprivileged, `brew services` runs
per-user units, and a formula must not create system accounts,
rewrite `/etc`, install system units, or load kernel policy.

### 4. Mandatory provisioned services and install-time downloads

- **Database:** `configureMySql()` creates the database and
  users (`CREATE DATABASE IF NOT EXISTS`,
  `lib/common/functions.sh:7629`; `CREATE USER` for the web
  user and `fogstorage` at `:7643`/`:7651`), enables the distro
  MariaDB/MySQL system service, and the schema is then applied
  over HTTP against the just-installed web tier
  (`schemaupdate=1` POST, `lib/common/functions.sh:2451`)
  using a per-install token written into the generated
  `config.class.php`. MariaDB/MySQL is provisioned by the
  installer, not an operator-supplied external service.
- **Web stack:** Apache (or nginx) plus PHP-FPM with the distro
  PHP version, its `php.ini` limits raised (e.g. 3000M uploads),
  and the FPM pool user rewritten to the web account.
- **Thirteen workers:** every `packages/systemd/*.service`
  unit runs a PHP daemon from `/opt/fog/service/`; they load
  `/opt/fog/etc/config.php` and poll the database. There is no
  single-process mode.
- **Downloads at install time:** `downloadfiles()`
  (`lib/common/functions.sh:18695`) fetches the FOS kernels and
  inits (`bzImage`, `init.xz`, ARM images) from
  `FOGProject/fos` releases and the Windows client installers
  from `FOGProject/fog-client` (pinned `FOG_CLIENT_VERSION`
  0.13.0, `packages/web/src/Base/System.php:108`), verifying
  bundled `.sha256` files fetched over the same connection.
  `configureTFTPandPXE()` additionally downloads the pinned
  iPXE release tarballs (`FOG_IPXE_VERSION` `v2.0.0-fog.11`,
  `System.php:114`), plugin bundles (`FOG_PLUGINS_VERSION`
  `v1.6.35`, `System.php:120`), and the udpcast release
  (`FOG_UDPCAST_VERSION` `v20250223-fog.1`, `System.php:123`),
  which it then **compiles with gcc** (`configureUDPCast()`,
  `lib/common/functions.sh:3743`). Optional modes rebuild iPXE
  from source with a custom CA (10-25 minutes) and sign kernels
  for Secure Boot with generated MOK keys (`sbsigntool`).
  None of this network fetch, host compilation, or key
  generation fits a reproducible bottle build, where `brew
  test-bot` builds offline from a pinned tarball.

### 5. Partial subsets do not satisfy the request

- **Web UI alone:** `packages/web` needs Apache/nginx +
  PHP-FPM, the generated `config.class.php`, a provisioned
  MariaDB schema, and the thirteen workers behind it. Served
  any other way it is a login form over an empty database.
- **One worker alone:** each daemon requires
  `/opt/fog/etc/config.php`, the database, and the web tier's
  service endpoints; its test could only assert `php -l`.
- **`utils/` helpers** (backup, DHCP import, updater, reporting
  scripts): operator tools for an already-running server, not
  the server the issue asks for.
- **FOG client/agent:** `FOGService.msi` for Windows endpoints
  is a client artifact the server distributes; packaging it
  would not create a server to manage any fleet.

Contrast the tap exemplar `Formula/pgbackweb.rb`: a single Go
binary that talks to an *operator-provided* PostgreSQL via two
environment variables and binds loopback on a reserved port;
even its one fixed upstream path (`/backups`) is demoted to a
caveat. FOG instead *provisions* its web stack, database,
accounts, boot services, firewall, certificates, and system
units as part of normal installation. Packaging only
`packages/web` and pointing it at an external database would
still leave DHCP/TFTP/FTP/NFS, the kernels, and all thirteen
workers — most of the product — absent, failing the
runtime-packaging-review lifecycle rule that validated state,
identity, and configuration must all agree before a service is
"ready".

### 6. The build artifact does not fit the bottle/standalone contract

Upstream's artifact is a PHP source tree (no ELF anywhere in
the release tree) that its installer copies, `rm -rf`s, and
regenerates in place, then mutates at runtime: generated
`config.class.php` and version stamps written into the served
tree, downloaded kernels stamped and re-signed in
`/tftpboot` and the web root, and images captured into
`/images/dev` owned by the service account. The standalone
contract in `AGENTS.md` (every ELF carries `$ORIGIN` RPATH,
nothing references the build prefix, `DT_NEEDED` resolves
inside the package or the host loader path) has nothing to
attach to: there is no binary to relocate, the payload is
distro-PHP-version-specific, and the installer's own update
path (`bin/updatefog.sh`, `bin/revertfog.sh`) is a git working
copy driven by `.fogsettings` records, not a keg upgrade. A
`test do` block honest enough to prove imaging works would
need root, distro packages, a LAN with PXE clients, and
network downloads — the opposite of a bottle test.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 242 is a ProxmoxVE community
script / LXC-or-VM installer in the ProxmoxVE repository,
following upstream's own supported path:

1. **Full server (upstream-supported):** create a Debian
   12/13 or Ubuntu 22.04 VM (preferred) on the LAN/VLAN where
   clients PXE-boot, with a static IP, a dedicated disk for the
   image store, and disk/network sizing for captured images.
   A privileged LXC with systemd is not drop-in equivalent
   to a VM for this server: FOG's image serving depends on the
   kernel NFS server (`nfs-kernel-server`, section 3), and
   Proxmox's default container AppArmor profile can deny
   mounting `/proc/fs/nfsd`, leaving `nfs-kernel-server` to
   fail on a dependency error. The reported host-side fix is
   `lxc.apparmor.profile: unconfined` in
   `/etc/pve/lxc/<CTID>.conf`
   (<https://github.com/turnkeylinux/tracker/issues/1750>, fix
   confirmed there), but that disables AppArmor
   confinement for the whole container — state that security
   cost if the LXC route is kept, so the VM route above is
   the safer default. Prefer a `git clone` of the `stable`
   branch for the initial install (see the upgrade path
   below), or unpack the pinned FOG release; then enter the
   root shell and the source directory in that order — run
   `sudo -i`, then `cd <unpacked-source-directory>` (`sudo -i`
   changes to the target user's home directory, so a relative
   `cd bin` from wherever the source was unpacked outside
   root's home will not reach the installer), then `cd bin`,
   `./installfog.sh` as root and answer the prompts (or preset
   answers with the documented flags, e.g. `--install-mode`,
   `--dhcp-engine`, storage/static-IP options; choices persist
   in `/opt/fog/.fogsettings`).
   Open the section-2 port list to the client VLAN, let FOG
   run DHCP (ISC/Kea/`fog-dnsmasq`) or hand out DHCP options
   66/67 from the existing server, and manage hosts from the
   web GUI at `http(s)://<server>/fog/`. Plan for upstream's
   upgrade path (`bin/updatefog.sh`): it first fetches and
   checks out a Git working copy (`gitUpdateToBranch()`,
   `lib/common/update.sh:43,51`) and only then re-runs the
   root installer; if the fetch fails it stops with "Git
   update failed -- nothing was installed."
   (`bin/updatefog.sh:359`). An archive/tarball install has
   no Git checkout — and records no update channel, which
   `lib/common/config.sh:214-217` leaves unset for a tarball
   install — so that upgrade path cannot work from the
   archive tree alone. Prefer the initial `git clone` above;
   for an existing archive install, clone the repository to
   a persistent checkout and run the updater with
   `--git-path <checkout>` (and `--channel stable` if no
   channel is recorded; `bin/updatefog.sh:72,239,259`), which
   fetches in that checkout and runs its installer.
2. **Storage node only:** the same installer in storage-node
   mode (`FOG_install_type` node flow in `bin/installfog.sh`)
   adds image/NFS/FTP capacity to an existing master server;
   it still runs as root, installs distro packages, and
   writes system units, so it belongs in the same LXC/VM
   script, not a keg.
3. **No upstream container image exists.** Unofficial Docker
   repackagings circulate, but they are not upstream-supported
   and still need privileged networking for DHCP/TFTP on the
   client LAN; do not present one as the supported path.

Endpoints then receive the Windows FOG service agent (or
PXE-boot the FOS Linux environment for imaging) — managed
clients are not part of the server install either.

## Recommendation

Keep issue 242 in Heretek-AI/ProxmoxVE as an LXC/VM script
request using upstream's root `installfog.sh` on a
Debian/Ubuntu guest, and do not add a FOG formula, standalone
package, or port reservation to this tap. Building one would
require faking the system-level provisioning (accounts,
distro packages, Apache/PHP-FPM, MariaDB, DHCP/TFTP/FTP/NFS,
system units, firewall, SELinux, `/opt/fog`, `/tftpboot`,
`/images`) that defines the product, and the resulting
"service" could pass a bottle test while being unable to
image a single client.

The verdict would only change if upstream shipped a
single-machine, prefix-relocatable server with configurable
data/config paths, no system mutation, no install-time
downloads, and a loopback-bindable mode. That is not the FOG
1.7.2 server design assessed here.
