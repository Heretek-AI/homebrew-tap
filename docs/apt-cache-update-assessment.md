# APT Cache Update utility assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 565, "[Upstream request] Utility
script - apt-cache update" (synced from community-scripts/ProxmoxVE
discussion 14749, which was converted from issue 14748 on 2026-05-27).
The synced issue body has no Application Name, Official Website or
Source Repository; the upstream discussion text is the entire
specification:

> add apt-cache to existing containers ... have a script that can add
> apt-cache settings to existing containers, or even update the
> apt-cache-ng server address/URL. a sort of utility script if you will.
> ... present you with a list of containers to update the apt proxy
> settings say - add, edit and remove from selected containers

Verdict: **BLOCKER — no `Formula/apt-cache-update.rb`, no
`pkg/packages.json` entry, no `.github/validation-specs.json` entry, and
no reserved port.** This is not a third-party application, release
tarball or service to package. It is a feature request for Proxmox VE
itself to gain a **host-side utility script** that lists existing LXC
containers with `pct` and edits their APT proxy configuration. No
upstream project, source repository, version, release asset or checksum
exists to pin. Writing a formula here would require inventing an
upstream URL/version/checksum and would package a Proxmox host tool that
has no standalone application meaning on Linux or macOS.

## Evidence (live, 2026-12-16)

- `gh issue view 565 --repo Heretek-AI/ProxmoxVE` → title above, labels
  `upstream-request`, `upstream-unanswered`, `upstream-unverified`, body
  carrying marker `<!-- upstream-discussion:14749 -->`; Website,
  Repository and Description fields are `_Not provided._`.
- `gh api repos/community-scripts/ProxmoxVE/issues/14748/timeline` →
  `labeled` (2026-05-27T01:29:35Z), `locked`, `converted_to_discussion`
  (2026-05-27T05:14:08Z). The resulting discussion 14749 has zero
  comments and no attached code or PR.
- GitHub code search on both `community-scripts/ProxmoxVE` and
  `Heretek-AI/ProxmoxVE` for `aptproxy`, `00aptproxy` and
  `apt-cache-update` returns only the existing
  `install/apt-cacher-ng-install.sh` (plus its fork `misc/install.func`),
  which writes `/etc/apt/apt.conf.d/00aptproxy.conf` with
  `Acquire::http::Proxy "http://localhost:3142";` during a new
  apt-cacher-ng LXC install. There is no host utility, no container
  picker and no repository named `apt-cache-update`.
- GitHub repository search for `apt-cache-update` finds no Proxmox APT
  proxy manager. The only similarly named project
  (`AciDev/Apt-Cacher-NG-Updater`, MIT, last push 2024-07) is a tool
  that runs *on* an apt-cacher-ng server, not a Proxmox host utility.

## Installer alternative (implemented in ProxmoxVE)

Implemented in Heretek-AI/ProxmoxVE PR #1046:

- `tools/pve/apt-cache-update.sh` — host utility run on the Proxmox VE
  host. Default interactive `whiptail` flow lists LXC containers
  (VMID, name, status), lets the operator select containers and
  add/edit/remove/inspect the APT proxy; non-interactive flags
  `--set URL | --remove | --status --containers LIST|all` support
  automation. It validates the proxy URL (http only, optional port
  defaulting to 3142) and VMIDs before touching anything, writes the
  same managed `/etc/apt/apt.conf.d/00aptproxy.conf`
  `Acquire::http::Proxy` line the apt-cacher-ng installer uses, skips
  stopped containers with a warning (never starts them), and never
  creates or starts a container.
- `tests/heretek/test_apt_cache_update.py` — stdlib-only behavioral and
  structural tests against a fake `pct`/`whiptail`.

Because the deliverable is a host tool rather than an LXC application,
no `ct/apt-cache-update.sh`, `install/apt-cache-update-install.sh` or
`frontend/public/json/apt-cache-update.json` is added: `pct` exists only
on the Proxmox VE host, so running this inside a new unprivileged LXC
would not let it manage other containers, and upstream's catalog has no
`tools/pve` entries.

## Why no formula

- **No upstream product to bottle.** The feature request asks the
  ProxmoxVE script collection itself to add a utility. Packaging
  a script authored here as a Homebrew formula would require
  fabricating an upstream repository/version/tarball URL and checksum;
  this leaf must not fabricate upstream URLs, versions or SHA-256
  values.
- **Not a service or standalone app.** A formula would expose a
  Proxmox-host-only command (it requires `pct` and root/PVE permissions)
  with no daemon port, no `brew test` path that is meaningful on a
  non-PVE machine, and no `pkg/packages.json` standalone runtime that
  could serve an LXC installer. The existing `install/apt-cacher-ng-install.sh`
  already configures new apt-cacher-ng containers; the requested gap is
  managing existing containers from the host, which belongs in
  `tools/pve/`.
- **Ports.** No formula and no listening socket, so no entry is added to
  `scripts/port_registry.json`; the wave-briefed port 18105 is not
  reserved (and lies outside the tap's current 18000-18099 range in
  `scripts/port_registry.json` / `test_repo_consistency.py`).

## Verification

- `git diff --check` — clean
- `python3 -m unittest discover -s tests` — full tap suite
- `python3 -m unittest tests.test_repo_consistency -v` — 23 tests OK
  (formula/registry/pins/specs 1:1 invariants unchanged; no formula
  added)
- `python3 scripts/generate_readme.py --check` (isolated tap copy) —
  README is up to date (no generated block changed)
- No formula was built, so isolated `brew install` / `brew test` /
  `brew audit` verification is not applicable; the ProxmoxVE PR #1046
  carries the host-utility behavior tests and static checks.
