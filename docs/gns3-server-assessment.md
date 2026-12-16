# GNS3 Server packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 258, "[Upstream request] GNS3-Server"
(synced from community-scripts/ProxmoxVE discussion 4688, e.g.
"GNS3.VM.KVM.2.2.54"). The request asks for GNS3-VM-KVM — "a widely
used virtual platform for network simulation, enabling the creation of
complex and realistic network environments" — as a Proxmox VE helper
script.

Verdict: **BLOCKER — do not add a `Formula/gns3-server.rb`, a
`pkg/packages.json` entry, or a service port.** The REST API itself is
loopback-bindable (`--host`/`--port`), but that is not the product.
GNS3 Server is a remote emulator host: it spawns QEMU/KVM, Dynamips,
VirtualBox, VMware, and Docker nodes, interconnects them through the
`ubridge` helper — which for Ethernet/TAP/cloud attachments *requires*
root, a setuid/setgid binary, or the `CAP_NET_RAW` file capability —
and allocates console, VNC, and inter-node UDP port ranges so remote
clients can reach the topologies. None of that fits this tap's
contract (per-user loopback service on one reserved `180xx` port,
bottled unprivileged, no system mutation). A keg that starts the API
but can never start a node that touches a real or virtual adapter is
not a packaging of GNS3 Server. No formula was written.

## What GNS3 Server is

Upstream (`GNS3/gns3-server`, GPL-3.0, assessed at 2.2.63,
2026-12-06) is the Python backend for the GNS3 network emulator (the
issue title's "GNS3-VM-KVM.2.2.54" is the release train of the
prebuilt GNS3 VM appliance that wraps this same server). The server
manages emulators — Dynamips (Cisco IOS images), QEMU/KVM (Cisco
IOSv, Arista vEOS, most appliance nodes), VPCS, VirtualBox, VMware,
Docker, IOU — and exposes them over an HTTP REST API (default
`0.0.0.0:3080`) that the `gns3-gui` desktop client and `gns3-web-ui`
drive. `ubridge` is a *required* companion binary that interconnects
the nodes (`bridge add_nio_*` commands carrying UDP, Ethernet, and
TAP attachments). The GUI is a separate client product; the server
alone is useless without emulators, images, and `ubridge` beside it.

## Evidence

### 1. The supported deployment is a remote host on the LAN, not a loopback service

This tap's contract (`CONTRIBUTING.md`, `scripts/port_registry.json`)
is a per-user service bound to `127.0.0.1` on one reserved port in
`18000-18099`, with state under `var/<formula>`. GNS3 Server's
documented network surface is the opposite:

- `host = 0.0.0.0`, `port = 3080` are the shipped defaults
  (`conf/gns3_server.conf`; `run.py` falls back to the same values).
  The `--host`/`--port` knobs exist, but renumbering the API to
  `127.0.0.1:180xx` only loopback-wraps the control plane.
- Every started node also allocates **console ports**
  (`console_start_port_range = 5000` to `10000`), **VNC console
  ports** (`5900-10000`), and **two UDP ports per link for
  inter-device communication** (`20000-30000`
  `udp_start/end_port_range`) — all in the sample config. Remote
  GUIs and web clients connect to the server host for these, which
  is the entire point of a remote GNS3 server (the `--allow` flag
  exists precisely to "allow remote connections to local console
  ports").
- HTTP authentication is **off by default** (`auth = False`, sample
  user/password `gns3`/`gns3`); `--local` mode, which the docs warn
  gives "clients … full control on your filesystem", is the mode
  that unlocks the compute operations. Binding this API to loopback
  and calling it done would ship a service whose documented
  operating modes are inherently LAN-facing and unauthenticated.

Loopback-binding the API to a renumbered `180xx` port while the
console/VNC/UDP ranges stay wide open (or broken) does not produce
a tap-conformant service; it produces a control plane for a data
plane the tap cannot host.

### 2. The interconnection helper requires root or Linux capabilities a bottle cannot grant

`gns3server/compute/base_manager.py::has_privileged_access()` is
the gate, and its own docstring states the requirement: it checks
whether an executable can "attach to Ethernet and TAP adapters" —
true only if the server process is root (`os.geteuid() == 0`), the
helper is setuid/setgid-root-owned, or the helper carries the
`CAP_NET_RAW` file capability (`security.capability` xattr, bit 13).
The failure paths raise, verbatim:

- `base_node.py::_start_ubridge()`: "uBridge requires root access
  or the capability to interact with network adapters"
- `builtin/nodes/cloud.py`: "uBridge requires root access or the
  capability to interact with Ethernet and TAP adapters" — raised
  for every Ethernet or TAP cloud attachment.
- `docker/docker_vm.py` and `vmware/vmware_vm.py` call
  `_start_ubridge(require_privileged_access=True)` unconditionally,
  so Docker and VMware nodes *always* need the privileged helper.

A Homebrew formula cannot satisfy any of the three branches:
bottles are built and poured unprivileged, Homebrew does not
preserve setuid bits or apply `setcap`, and `brew services` runs
per-user units (never root). The `CAP_NET_RAW` check reads the
helper's file capability, which would have to be set on the
installed `ubridge` binary with administrator rights outside the
keg — precisely the privileged host mutation this tap forbids
(cf. the OPSI assessment's prohibition on system-level setup).
And the one environment this tap targets — an unprivileged LXC —
drops `CAP_NET_RAW`/`CAP_NET_ADMIN` by default, so even a
hand-setcap'd helper fails there; a privileged LXC or VM is
required, which is the ProxmoxVE installer's job, not a bottle's.

### 3. The required companion binaries are not Homebrew-installable as a set

The README's dependency list is explicit: `ubridge` "is required,
it interconnects the nodes"; Dynamips is required for IOS routers
and the internal switches/hubs; QEMU is "strongly recommended";
libvirt is needed for the NAT cloud node; VPCS, Docker, mtools,
and i386 libc/libcrypto are recommended/optional. Against the
local Homebrew installation (verified):

- **`ubridge`: no formula exists** ("No available formula with the
  name ubridge"). The one strictly-required helper cannot be a
  `depends_on`; shipping it would mean packaging a second upstream
  project (GNS3/ubridge, C/pcap) plus solving §2's capability bit
  on it — neither expressible in this tap.
- `dynamips` (0.2.26), `vpcs` (0.8.6), `qemu` (11.1.4), and
  `libvirt` (12.10.0) exist as formulae, but as *system* tools
  they do not compose into a keg: QEMU nodes default to KVM
  hardware acceleration and **raise** when `/dev/kvm` is absent
  (`qemu_vm.py::_run_with_hardware_acceleration`: "KVM acceleration
  cannot be used (/dev/kvm doesn't exist)"), and macOS has no KVM
  at all. The NAT node shells to a running `libvirtd` with a
  `virbr0` bridge.
- Dynamips nodes need real Cisco IOS images and QEMU appliances
  need vendor disk images — operator-supplied files the server
  manages under `images_path`, not anything a bottle can contain
  or a `test do` block can exercise headless.

### 4. Upstream's own service model is a system account and a system unit

The README's daemon instructions create a dedicated system user
(`sudo adduser gns3`), install the sample unit to
`/lib/systemd/system/gns3.service` (`sudo chown root …`,
`systemctl start gns3`), and the shipped unit runs
`User=gns3`/`Group=gns3` with `ExecStart=/usr/local/bin/gns3server`;
the dev `Dockerfile`/`compose.yaml` likewise publish `3080` with
`qemu-system-x86`, `qemu-kvm`, `libvirt-daemon-system`, `vpcs`,
`ubridge`, and `dynamips` installed by apt. This is the same
shape as the OPSI rejection in this tap: the product's supported
form is a privileged system service with host-level companions,
while `brew services` must remain a non-sudo per-user unit.

### 5. What a formula could ship is not the product

Strip away QEMU/KVM, Dynamips, ubridge-with-capabilities, and
libvirt, and what remains is a Python REST API over an empty
emulator fleet: `--version`/`--help` plus an unauthenticated HTTP
listener (contrasted with the tap exemplar `Formula/pgbackweb.rb`,
a single Go binary talking to an operator-provided PostgreSQL and
binding loopback on a reserved port — there the loopback service
*is* the product). GNS3's own test suite has to fake the helpers
(`tests/conftest.py` installs a fake `ubridge` and stub
`dynamips_path` into a temp config) to exercise the compute layer
at all. A `test do` block here could only assert the entry points
exist and `--version` prints — the Weasis pattern in this tap,
where an artifact-existence test would certify a service that can
never do the job it is installed for. The runtime-packaging-review
lifecycle rule (validated state, identity, and configuration must
all agree before a service is "ready") cannot be met: the server
would report up while every node start fails on a missing binary
or a missing capability.

### 6. Partial subsets do not satisfy the request

- The REST API alone (`gns3server` in a venv): unverifiable as a
  service, and node creation fails at the first emulator or
  `ubridge` call (§2, §3).
- `gns3-gui` / `gns3-web-ui`: the *clients* of a remote server;
  the issue asks for the server/VM that runs topologies.
- The GNS3 VM appliance: that is the requested artifact
  ("GNS3.VM.KVM"), and it is a system image, not a formula —
  see the alternatives below. Upstream distributes it from
  gns3.com for VirtualBox/VMware/Hyper-V and as a KVM image
  ("KVM support for GNS3 VM on Proxmox VE… disk files already in
  the QEMU format — GNS3.VM.KVM"), i.e. precisely a Proxmox VM.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 258 is a ProxmoxVE community script /
VM installer in the ProxmoxVE repository, following upstream's own
supported paths (upstream documents the PPA at
`ppa:gns3/ppa` and the VM downloads at gns3.com/software):

1. **Official GNS3 VM (KVM image) imported into Proxmox — the
   requested artifact:** download the GNS3 VM KVM image
   (`GNS3.VM.KVM.*`, qcow2) from gns3.com, create a Proxmox VM
   with nested virtualization host-passthrough CPU (the guest
   needs `/dev/kvm` for its QEMU nodes), import the disk
   (`qm importdisk` / `qm set` + `convert from raw` as the image
   requires), attach it to the lab LAN/VLAN, and point `gns3-gui`
   or `gns3-web-ui` at `http://<vm-ip>:3080`. Preconfigured
   companion binaries (Dynamips, ubridge, VPCS, QEMU) and the
   `gns3` system user/unit come with the image; set a static IP,
   strong server credentials (`auth = True`), and SSL if the
   console/API will cross anything but a trusted lab network.
2. **Ubuntu VM/LXC from packages:** create a Debian/Ubuntu VM
   (nested-virt KVM passthrough for QEMU nodes; a privileged LXC
   only if Ethernet/TAP cloud attachments are not needed, since
   unprivileged LXCs lack the capabilities in §2). Install
   `python3-pip`, the `ppa:gns3/ppa` → `gns3-server` packages plus
   `ubridge`, `dynamips`, `vpcs`, `qemu-system-x86`, and
   `libvirt-daemon-system` per upstream's Linux instructions,
   grant the helper its capability
   (`sudo setcap cap_net_raw,cap_net_admin=ep $(which ubridge)`),
   install `init/gns3.service.systemd` after creating the `gns3`
   user, place operator IOS/appliance images under
   `/home/gns3/GNS3/images`, and enable the service. Package from
   upstream's apt/PPA path as documented — do not hand-roll the
   setcap or unit steps in a bottle.
3. **Docker (upstream dev image) on a Docker-capable host:** the
   repo's `compose.yaml` publishes `8001:3080`, but a useful
   deployment additionally needs `/dev/kvm` passthrough,
   `NET_ADMIN`/`NET_RAW` capabilities (or `--privileged`), and
   the apt-installed companions from the `Dockerfile`. Suited to
   a Docker host, not to a plain LXC or a Homebrew service.

In all three, topologies, images, and packet captures live on the
VM/host disk (default `~/GNS3/{images,projects,appliances,symbols}`
under the service account), and clients connect to the host's LAN
address across the API and console/VNC ranges — the deployment
model the issue is actually asking ProxmoxVE to script.

## Recommendation

Keep issue 258 in Heretek-AI/ProxmoxVE as a VM-installer script
request (official `GNS3.VM.KVM` image import, or the Ubuntu
package path with a privileged helper), and do not add a GNS3
Server formula, standalone package, or port reservation to this
tap. The tap's live registry already has `18024`–`18030` claimed
by open branches (gamevault, yac-reader-library, photo-gallery,
mermaid-live-editor, dasharr), but no port is being reserved here
in any case: building one would require faking the
capability-granted helper, the emulator fleet, and the LAN-facing
console/UDP ranges that define the product, and the resulting
"service" could pass a bottle test while being unable to start a
single node.

The verdict would only change if upstream shipped GNS3 Server as
a self-contained, prefix-relocatable bundle with its helpers,
configurable paths, no file-capability or root requirements, and
a genuinely useful loopback-only mode. That is not the 2.2.x
server design assessed here.
