# GNU Health packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 296, "[Upstream request] GNU Health"
(synced from community-scripts/ProxmoxVE discussion 6207). The issue
names no website or source repository and says only: "Because GNU
health is built on top of Tryton. Also is awesome app for hospitals/
clinics". The product it describes is **GNU Health HIS** (Hospital
Information System), upstream `gnuhealth/his` on Codeberg (PyPI:
`gnuhealth` 5.0.6, `gnuhealth-control` 5.0.4, `gnuhealth-client`
5.0.2), docs at https://docs.gnuhealth.org. It is the Tryton-based
free/libre HMIS/EMR for hospitals and health centres.

Verdict: **BLOCKER — do not add a `Formula/gnu-health.rb`, a
`pkg/packages.json` entry, or a service port.** GNU Health 5.0 has no
single-service deployment path that this tap can bottle honestly.
Upstream's only supported server install is the interactive curses
installer `gnuhealth-control` (`ghcontrol`): it requires root-created
system state (a dedicated `gnuhealth` OS user, `/opt/gnuhealth`,
PostgreSQL ≥ 15 with peer authentication and a
`createuser --createdb` database role), creates its own virtualenv
and directory tree, prompts for the database name and admin
credentials, and then manages packages, instance refresh, and
start/stop from its own menu. A Homebrew formula would have to
reimplement that installer — non-interactively, inside a read-only
keg, with lock/readiness/repair semantics proven — and would still
ship only the Tryton server: the usable client is a separate GTK
application (`gnuhealth-client`, its own venv, its own system GTK
requirements) or the optional Sao web client, neither of which is a
loopback `brew services` daemon. Compounding this, the pinned
5.0 / Tryton 7.0 stack cannot even be resolved by pip on a plain
host: both `gnuhealth-control` and `trytond[postgresql]` pull the
source-only `psycopg2`, whose build fails without a system
`pg_config` (evidence in §3). Packaging only the server subset
would be a hollow, unsupported slice — no UI, no database instance,
no CI-smoke-testable start — and inventing the ghcontrol bootstrap
is a reimplementation, not a wrapper. No formula was written.

Note on naming: "GNU Health" below means GNU Health HIS 5.0.x, the
current series. The GNU FTP archive still lists the older 4.4.1
tarball series; 5.0 is distributed as PyPI/Codeberg packages and is
the series the current documentation describes.

## What GNU Health is

GNU Health HIS is a set of Tryton modules: the core `gnuhealth`
package (demographics, patient management/EMR, health centre,
laboratory and imaging orders) plus **50+ optional packages** the
operator chooses per institution (lab, surgery, inpatient,
paediatrics, imaging, insurance, socioeconomics, ICD-10, …). The
docs are explicit that the initial install activates only the core
package, that extra packages are installed later at OS level with
ghcontrol, then registered by "refreshing" the instance, then
activated per-database in the client's Modules wizard — and that
the special `all` package is "mostly used for training or
evaluation purposes, and rarely in production systems".

The runtime is the Tryton server (`trytond`, here the 7.0 LTS
series) against PostgreSQL, served by the built-in werkzeug server
in development or by gunicorn behind nginx in production. There is
no single-process "app" binary and no bundled web UI in the core
install: the operator's client is the GTK `gnuhealth-client`
(separate install), and the Sao web client is an optional add-on
whose static root must be wired into `trytond.conf` (`[web] root =
…/sao/package`) when installed.

## Evidence

Citations are against the current upstream documentation
("Vanilla Installation", docs.gnuhealth.org/his) and the pinned
PyPI releases at assessment time: `gnuhealth` 5.0.6 (sdist sha256
`7ed0f8f73ca041126a14fed542b827610091337baa40ca6ea344fc6bc103b0a3`),
`gnuhealth-control` 5.0.4 (sdist sha256
`8b8b01c857893efa…`), `trytond` 7.0.63 (latest 7.0.x patch).

### 1. The supported install is an interactive installer, not a package

The vanilla-installation chapter states the requirements and flow
verbatim in structure:

- Server OS: "GNU/Linux or BSD family (FreeBSD, openBSD, …)";
  tested systems are FreeBSD 14.3, Debian 13 (Trixie), Void Linux,
  openSUSE Leap 15.6, and Ubuntu 22.04 LTS — a GUI-less server with
  OpenSSH. macOS appears only for the *client*, and upstream
  recommends free operating systems for it too.
- Database: "PostgreSQL >= 15.x", Python ">= 3.10", gunicorn, Bash.
  The documented setup expects `local all all peer` in
  `pg_hba.conf`, a PostgreSQL restart, and — **as root** —
  `su - postgres -c "createuser --createdb --no-createrole
  --no-superuser gnuhealth"`.
- A dedicated OS user (`adduser gnuhealth`) and the base directory
  `/opt/gnuhealth` created and chowned **as root** before anything
  installs. Patient data encryption (LUKS/ZFS for PGDATA and the
  attachment filesystem) and NTP sync are called out as part of a
  proper installation.
- "Since GNU Health HIS 5.0, all the installation and management
  of the server is done through **GNU Health Control**": pip-install
  `gnuhealth-control` into a throwaway venv, run the curses menu
  `ghcontrol`, choose "0: Install GNU Health HIS", wait for it to
  create the directory structure, virtualenv, configuration and log
  files, then **log out and back in** to activate the environment
  (aliases `cdbase`, `cdlogs`, `editconf` are shell-profile
  machinery). Instance creation is a second ghcontrol menu flow
  ("1: Create a new DB instance") prompting for DB name, admin
  password, and admin email, with a typed "yes" confirmation; it
  creates the database, initialises Tryton resources, installs the
  core health package, currencies, and countries. Starting and
  stopping the server is ghcontrol menu work, or the generated
  `start_gnuhealth` script under a systemd unit with
  `User=gnuhealth`, `WorkingDirectory=/opt/gnuhealth/his-50`.

None of this maps to `brew install`: the steps are interactive
(prompts, curses menus, re-login), privileged (root-created user,
directories, and database role), located outside any keg
(`/opt/gnuhealth/his-50`), and stateful across five separate
operator flows (install server, create instance, add packages,
refresh instance, start server). A formula reproducing them
non-interactively would be `gnuhealth-control` reimplemented as
generated shell — exactly the lifecycle the tap's
`runtime-packaging-review` skill requires to be proven (readiness
identity, pins, lock contention, failure/reset semantics, upgrade
invalidation) before it can be called a package. Upstream already
ships that lifecycle as its own curses application; wrapping a
second, divergent implementation in a bottle would strand users
between the two.

### 2. Even running it is multi-component deployment

- **External PostgreSQL init is part of the product.** `trytond.conf`
  (as generated by ghcontrol) points `[database] uri =
  postgresql://localhost:5432` with an attachments `path` under the
  base directory. There is no embedded-database mode in the
  supported install. External PostgreSQL is precedented in this tap
  (`pgbackweb`, `cal-com`, `fider`) and is not by itself the
  blocker — but here the database *instance* (schema, modules,
  admin user, currencies/countries) is created by the installer
  flow of §1, not by pointing the server at an empty database.
- **Two serving modes, neither loopback-by-default.** The generated
  config's `[web] listen = 0.0.0.0:8000` uses the werkzeug server;
  the docs' production path is gunicorn (`trytond.application:app`,
  unix socket, 2 workers in the sample) with nginx terminating
  HTTPS on 443 in front ("For production servers and large
  deployments, GNU Health HIS will benefit from a WSGI server …
  and a web server that supports reverse proxy, like nginx" — the
  sample config is the community federation server's). A tap
  service binding only 127.0.0.1 on an 180xx port would be neither
  the documented development shape nor the documented production
  shape.
- **The client is separate software.** "Installation of the GNU
  Health client" is its own section: system GTK requirements per
  OS, its own `python -m venv ghclientenv`, `pip install
  gnuhealth-client`, launched as `gnuhealth-client` on the
  operator's workstation. The Sao web client is optional extra
  wiring (§"What GNU Health is"). A LXC/`brew services` server with
  no client is not the hospital application the issue asks for,
  and the GTK client cannot be a server-side service at all.

Upstream's Ansible deployment (`gnuhealth/ansible`, Codeberg)
confirms the shape from the automation side: playbooks that
"Install and configure PostgreSQL & Nginx", configure gunicorn,
create systemd services and the database user/database, install
the client "on any number of machines", and optionally deploy
Thalamus (federation), Orthanc (DICOM), and DHIS2 — with the
README's own warning that it "is not intended to work in a
dockerized environment but is rather expected to be used in
Virtual Machines", optionally split across machines. The
maintainers' automation treats GNU Health as a VM fleet
deployment, not a single service.

### 3. The pinned stack does not resolve or build as a bottle input

`gnuhealth` 5.0.6 declares `trytond<7.1,>=7.0` (plus
`trytond-company/currency/party/product` in the same series,
`gnuhealth-control<5.1,>=5.0.0`, and unpinned `pillow`,
`matplotlib`, `pytz`). The current `trytond` 7.0.x (7.0.63) declares
for its postgresql extra: `psycopg2>=2.7.0; extra == "postgresql"`
— the source-only driver, not the `psycopg[binary]` wheel line
Tryton 8.x later adopted — and `gnuhealth-control` 5.0.4 likewise
depends on plain `psycopg2`.

Verified locally at assessment time (scratch Python 3.12 venv,
pip dry-run resolution, trimmed output):

```text
$ pip install --dry-run "gnuhealth==5.0.6" "gnuhealth-control==5.0.4" \
    "trytond[postgresql]>=7.0,<7.1" gunicorn
  Downloading psycopg2-2.9.13.tar.gz (378 kB)
    Getting requirements to build wheel: finished with status 'error'
      Error: pg_config executable not found.

      pg_config is required to build psycopg2 from source. Please add the directory
      containing pg_config to the $PATH or specify the full executable path with the
      option:

          python setup.py build_ext --pg-config /path/to/pg_config build ...

ERROR: Failed to build 'psycopg2' when getting requirements to build wheel
```

The same failure occurs without `gnuhealth-control` in the set
(`gnuhealth` + `trytond[postgresql]`), so it is the 7.0-series
driver requirement, not the installer alone. A Homebrew build
could point `pg_config` at a `libpq`/`postgresql` keg, but that
only moves the problem: the populated venv (psycopg2 and other
native extensions — `lxml`, `pillow`, `matplotlib` — built against
the build machine) may not live in the keg for `brew linkage` to
approve, which is why this tap's heavy-Python precedent
(`kyojin`, 829 lines of formula) keeps the venv under
`var/<formula>/<variant>` and bootstraps it on first use with
pinned, locked, health-checked state — for a single-purpose
inference runtime with no database, no installer prompts, and no
module-activation lifecycle. GNU Health would need that entire
bootstrap *plus* a non-interactive reimplementation of
ghcontrol's install/create-instance/refresh flows (§1), with
unpinned transitive dependencies (`matplotlib`, `pillow`) resolved
at first run on the user's machine. That is not a bottle; it is an
unreviewed second installer with a keg attached.

### 4. Partial subsets do not satisfy the request

- **Server only (`trytond` + core `gnuhealth`):** requires the §1
  PostgreSQL role/instance provisioning to do anything, binds
  0.0.0.0:8000 by default rather than loopback, and has no user
  interface at all — the GTK client is a separate install and Sao
  is optional wiring. It is not the hospital/clinic application
  the issue requests, and its `test do` block could only assert
  `--help`-grade behaviour, since a meaningful smoke test would
  need PostgreSQL ≥ 15, a created instance, and an admin login.
- **Server + Sao:** adds the optional web-client static root and
  its `trytond.conf` wiring on top of the above; upstream presents
  Sao as an add-on to a ghcontrol-managed install, not as the
  packaged product, and production serving still wants
  gunicorn+nginx (§2).
- **Server + all 50+ packages ("all"):** the docs reserve this for
  "training or evaluation … rarely in production"; pinning it
  would contradict upstream guidance and maximise the §3 build
  surface. Pinning the core only contradicts the request the
  other way: a clinic needs the packages for its departments,
  chosen by the operator through ghcontrol (§"What GNU Health
  is").
- **Client only:** `gnuhealth-client` is a desktop GTK app for a
  workstation, not a service; there is no server to point it at.

Contrast the tap exemplars: `pgbackweb` is one Go binary talking
to operator-provided PostgreSQL, binding loopback on a reserved
port, with its setup documented as honest caveats; `cal-com` is
one standalone server process. GNU Health at its smallest
*supported* size is PostgreSQL + a ghcontrol-managed Tryton
server (werkzeug, or gunicorn+nginx in production) + a separately
installed client, installed by an interactive curses program as a
dedicated system user under `/opt`. That is a VM/LXC deployment,
not a formula.

## Port registry

No port was allocated. Live registries were checked at assessment
time (main plus every open `feat/*-standalone` branch:
claper, dasharr, icecast, keila, mybibliotheca, photo-gallery,
rybbit-analytics, taggarr). Union of tap-facing service ports:
18001 gufo, 18003 gufo-ds41, 18005 project-maya, 18010 kyojin,
18011 hipfire, 18015 pgbackweb, 18016 whishper, 18017 bluesky-pds,
18018 mcaptcha, 18019 crawlab, 18020 cal-com, 18021 openregex,
18023 peergos, 18024 gamevault, 18025 yac-reader-library,
18026 fider, 18027 stump, 18028 photo-gallery (PR #184), 18029
mermaid-live-editor, 18030 dasharr (PR #191), 18032 phanpy,
18033 mybibliotheca (PR #206), 18034 icecast (PR #197), 18035
rybbit (PR #199), 18036 lemmy, 18039 nutify, 18040 keila (PR
#207), 18041 claper (PR #209), 18042 taggarr (PR #208), 18044
kanidm, 18053 hickory-dns, 18054 photoview. Internal-only ports
mentioned in registry notes and not available as tap-facing:
18022 (openregex backend), 18031 (dasharr backend), 18037/18038
(rybbit internal). The next free sequential tap port would be
**18043** (after taggarr 18042, before kanidm 18044; verified
unmentioned on every live registry above) — but it is **not
reserved** here, because no formula is proposed: GNU Health's
supported deployments listen on 0.0.0.0:8000 (werkzeug) or
443/unix-socket behind nginx (production), neither of which maps
to a single loopback 180xx service without the §1 config
machinery.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 296 is a ProxmoxVE LXC/VM installer
in the ProxmoxVE repository, following upstream's supported paths
(docs.gnuhealth.org/his, "Vanilla Installation"; pinned PyPI
series 5.0 / Tryton 7.0):

1. **Vanilla ghcontrol install (the supported server path):**
   Debian 13 (or Ubuntu 22.04 LTS) LXC/VM; PostgreSQL ≥ 15 with
   peer auth in `pg_hba.conf`; as root create the `gnuhealth` OS
   user, `/opt/gnuhealth`, and the database role
   (`createuser --createdb gnuhealth`); as `gnuhealth`, pip-install
   `gnuhealth-control` into a temporary venv and run `ghcontrol`:
   install the server, re-login, create the DB instance (name,
   admin password/email), then add the health packages the
   institution needs, refresh the instance, and start the server.
   Harden per the docs: LUKS/ZFS encryption for PGDATA and
   attachments, NTP sync on server and clients, and for real use
   the documented gunicorn + nginx HTTPS production shape instead
   of the default werkzeug listener. Staff workstations run
   `gnuhealth-client` from its own venv (system GTK requirements
   per OS), or Sao where a web client is wanted.
2. **Ansible VM deployment:** upstream's `gnuhealth/ansible`
   playbooks automate the same steps — PostgreSQL, nginx,
   gunicorn, systemd units, DB user/instance, optional Thalamus /
   Orthanc / DHIS2, client installs — and are explicitly aimed at
   VMs ("not intended to work in a dockerized environment"),
   with services optionally split across machines. This is the
   better base if a ProxmoxVE script should provision more than
   one node.
3. **openSUSE:** `opi gnuhealth` plus `postgresql-server` from the
   openSUSE wiki is a distribution-packaged route to the same
   ghcontrol-managed stack.

Two older community routes are **stale for 5.0** and should not
anchor a new script: the Debian Tryton apt-repository page
(its series table stops at GNU Health 3.0 / Tryton 3.8, © 2013–
2022) and the `mbehrle/docker-gnuhealth-demo` Docker demo based
on it (last pushed 2020-04-24). They predate the ghcontrol/PyPI
5.0 packaging entirely.

## Recommendation

Keep issue 296 in Heretek-AI/ProxmoxVE as a ProxmoxVE LXC/VM
script request using upstream routes 1 or 2 above (vanilla
ghcontrol for a single-node install, Ansible for a fleet), and do
not add a GNU Health formula, standalone package, or port
reservation to this tap. Building one would require faking
ghcontrol's interactive, privileged, `/opt`-based lifecycle —
plus a source-built `psycopg2` stack the pinned series cannot
resolve without a system `pg_config` — inside a read-only keg on
hosted runners, and the resulting "service" would have no client
and no database instance: a server-shaped object that cannot be
used to run a hospital.

The verdict would only change if upstream shipped a
single-machine, prefix-relocatable server artifact with
non-interactive, idempotent instance bootstrap (config, database,
packages), configurable data/config paths, a wheel-based
PostgreSQL driver (no source `psycopg2`), and either a bundled
web client or a documented supported server-only mode. That is
not the 5.0.6 / Tryton 7.0.63 design assessed here.
