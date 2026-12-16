# Wishthis packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 287, "[Upstream request] Wishthis"
(synced from community-scripts/ProxmoxVE discussion 5962). The issue
names no website or source repository; the upstream discussion names
**Wishthis**, upstream `wishthis/wishthis` —
"https://github.com/wishthis/wishthis" — "a simple, intuitive and
modern wishlist platform to create, manage and view your wishes for
any kind of occasion" (https://wishthis.online, AGPL-3.0).

Verdict: **BLOCKER — do not add a `Formula/wishthis.rb`, a
`pkg/packages.json` entry, or a service port.** Wishthis is a classic
PHP-FPM/Apache + MySQL web application: there is no single binary, no
`--help`/`--version` CLI, and no headless server artifact to bottle.
Its only documented deployment paths are (a) git-clone or upload the
`stable` tree onto an Apache/Nginx + PHP 8.1–8.2 + MySQL/MariaDB host
with a writable tree, and (b) the official Docker image
(Apache + PHP extensions + a separate MariaDB container). The pinned
release `v1.2.3` refuses PHP ≥ 8.4 in its own installer page — the
current Homebrew `php` is 8.6 — so an honest bottle would pin the
keg-only, security-only `php@8.3` (active support ended 31 Dec 2025),
and it would still need a writable copy of the tree in `var/`
(config, cache, and generated `service-worker.js` are written in
place), a pre-provisioned MySQL/MariaDB schema it cannot create
headlessly, and an Apache (rewrite rules) or PHP built-in-server
process invented by the formula. That is a Compose/web-stack
deployment, not a single-service formula. No formula was written.
Upstream's own supported vehicle — the ProxmoxVE LXC/Docker installer
in §"Supported installer alternatives" — covers the request.

Note on naming: the upstream repository is `wishthis/wishthis`
(default branch `develop`; installs track `stable`, which at
assessment time is the `v1.2.3` commit `8de804e46c1c`), homepage
https://wishthis.online. "Wishthis" below is that project.

## What Wishthis is

Wishthis (v1.2.3) is a PHP front-controller application:
`index.php` dispatches on `?page=` (with `.htaccess` rewrite rules
for pretty URLs such as `wishlist/<40-hex-hash>`,
`wishlists/<id>/add`, `api/<module>`), classes live under
`src/classes/wishthis/`, pages under `src/pages/`, Composer
dependencies are committed under `vendor/` (embed, mjml-php,
gettext, crawler-detect, slim/psr7, parsedown), and the CSS/JS
assets are committed trees: `semantic/dist/` (Fomantic UI) plus
`node_modules/` (jQuery, html2canvas — see Evidence §4). It is
server-side-rendered PHP with no build step and no CLI entry point
(no `bin/`, no artisan/console; `$_SERVER`/`$_GET` throughout).
Translations are 101 committed `.po` files parsed at runtime by
gettext/gettext; there are no compiled `.mo` files.

## Evidence

All upstream citations are against the pinned release tree `v1.2.3`
(latest tag; release published 2025-03-10 with **zero assets**;
source tarball 49,289,153 bytes, sha256
`a53c56479b2cbb03dc25448252dccef65804fa7907e0fb878c4e5cccacc5156e`,
downloaded and inspected locally), cross-checked against the
`stable` branch (commit `8de804e46c1c`, "chore: update to v1.2.3",
whose `index.php` is identical: `VERSION 1.2.3`) and the official
Docker repo `wishthis/docker` (default branch `main`, AGPL-3.0).

### 1. The requirements are a PHP/Apache/MySQL web stack, on an old PHP

The README's own Requirements section states:

- Apache or Nginx
- PHP 8.1 – PHP 8.2, with `intl`
- MySQL/MariaDB
- MJML api keys (optional, for rendering emails) and sendmail

and the Installation section is `git clone -b stable … .` on a
server, "setup via a domain directly and not running inside a
sub-folder". There is no supported headless/single-binary path.

The PHP ceiling is enforced in code, not just documented:
the installer page's prerequisite check (`src/pages/install.php`,
step 2) requires `PHP Version < 8.4` (`version_compare(PHP_VERSION,
'8.4', '<')`) alongside `>= 8.1` and the `intl` extension. At
assessment time Homebrew's `php` is stable **8.6.0** (bottled), so
the default formula would fail upstream's own installer gate. The
only Homebrew PHP versions inside the allowed window are the
keg-only `php@8.3` (8.3.37, bottled) — `php@8.2` also exists — and
per php.net's supported-versions table, PHP 8.3's active support
ended **31 Dec 2025** (security-only until 31 Dec 2027); PHP 8.2
active support ended 31 Dec 2024. An honest bottle would therefore
pin users to an end-of-active-support PHP for an internet-facing
wishlist app, and would break the day upstream or Homebrew drops
it. That is a version-contract mismatch, not a dependency to tune.

### 2. The database is external MySQL/MariaDB, created only by a web installer

`src/classes/wishthis/Database.php` hardcodes the PDO MySQL DSN:

```php
$dsn = 'mysql:host=' . $this->host . ';dbname=' . $this->database
     . ';port=3306;charset=utf8mb4';
```

The host/name/user/password come only from constants defined in
`src/config/config.php` (no environment or CLI knob). The schema
(tables `users`, `wishlists`, `wishlists_saved`, `wishes`,
`products`, `options`, …) is created exclusively by the browser
installer (`src/pages/install.php`, step 3: `SET foreign_key_checks
= 0`, `DROP TABLE IF EXISTS`, `CREATE TABLE …`, then writes
`config.php` and sets `isInstalled`). There is no migration CLI, no
seed script, and no SQLite mode.

External MySQL/MariaDB is precedented in this tap (`fider`,
`cal-com`, `pgbackweb` all require operator-provisioned PostgreSQL),
so the database alone would not block. What blocks is the
combination: the schema can only be created by driving the web
installer against a pre-provisioned database, and until it runs
every page redirects to that installer (verified in §3). A
`brew test` therefore cannot exercise the application beyond
"the installer page renders" — the same file-existence-grade test
the Ever Gauzy assessment (§5) rejected — without provisioning a
MariaDB server inside the test.

### 3. The built-in-server experiment: installable page, broken app paths

Because the tap's `php` (8.6) violates the §1 ceiling, the runtime
was smoke-tested with the host PHP 8.6.0 binary purely to map
behaviour (deprecation noise aside, the mechanics are
version-independent). From a scratch copy of the `v1.2.3` tree
(`index.php`, `src/`, `vendor/`, `semantic/`, `translations/`,
`.htaccess`, plus a writable `src/cache/`):

- `php -S 127.0.0.1:<port>` with **no router script** serves
  `/?page=install` correctly: `GET /` → 302 to the installer,
  following the redirect renders "Welcome to the wishthis
  installer / Step 1 / Database", and the pretty URL `/install`
  resolves (via `URL.php`'s `.htaccess` parsing) to the same page.
  Static assets (`/semantic/dist/semantic.min.css`) serve fine.
- But the pretty wishlist URL
  `/wishlist/<40-hex>` returns **HTTP 500**
  (`Uncaught Error: Call to a member function query() on false`
  in `src/classes/wishthis/Wishlist.php:45`), and the JSON API
  `?page=api&module=statistics…` likewise 500s
  (`src/api/statistics.php:62`) — expected with no database
  configured, but it means the "standalone service" cannot serve
  a single wishlist or API call until the §2 web installer has
  run against a provisioned MySQL.

So even under the friendliest possible supervisor (PHP's built-in
server, which upstream does not document), the product is
inert-until-installed. Serving it honestly would mean shipping
Apache + `php@8.3` (mod_php) or a router-script fronted
`php@8.3 -S` — machinery the formula would have to invent, pin to
an end-of-active-support PHP, and supervise, for an app whose
supported deployment is a full web server in front of a database.

### 4. The tree must be writable — a read-only keg cannot run it

Upstream writes into its own tree at runtime in four places:

- `src/pages/install.php` step 3 writes
  `src/config/config.php` (relative path, `file_put_contents`)
  and creates `src/cache/`; its prerequisite check explicitly
  requires `/src/config` and `/src/cache` to be **writeable** and
  `config.php` to not yet exist.
- `src/classes/wishthis/Cache/Cache.php` writes JSON cache files
  under `ROOT/src/cache/<md5(url)>` (mkdir + `file_put_contents`).
- `src/assets/js/service-worker.js.php` (invoked from the update
  page) writes `ROOT/service-worker.js`.
- `src/api/save-preview.php` writes screenshot previews under
  `src/assets/img/screenshots/<page>.png`.

The Docker image confirms the model: it `chown`s the whole tree to
`www-data`, mounts `config.php` as a volume, and the vhost is a
plain Apache `DocumentRoot` + rewrite. A Homebrew bottle is
read-only once installed, so the formula would have to copy the
tree (~50 MB source, including the committed `node_modules/` —
jQuery and html2canvas are referenced by `Page.php` at runtime —
and `semantic/dist/`) into `var/wishthis/` on first launch, track
it across upgrades, and keep the generated config pointing at the
copy. That copy-on-first-launch lifecycle (locks, upgrade
invalidation, failure states) is exactly what the
`runtime-packaging-review` skill requires be proven before it is
shipped, and no existing tap formula does it for a PHP web tree.
(The tap's precedents are narrower: `cal-com` rewrites placeholders
in packaging, and `fider` runs its binary from a keg layout with
external PostgreSQL — neither copies a writable application tree
into `var/` and serves it.)

### 5. No binary, no CLI, no testable headless surface

The `v1.2.3` release publishes zero assets. There is no compiled
binary, no `--help`/`--version`, no health endpoint, and no CLI
mode: `rg argv` finds nothing outside `vendor/`. Every tap
exemplar (`pgbackweb`, `fider`, `lemmy`, `cal-com`) has a binary
whose `--help`/startup-without-secrets behaviour a `test do` block
can assert headlessly; Wishthis's only headless behaviour is the
§3 installer render, which additionally trips upstream's PHP < 8.4
gate under Homebrew's current `php`. A formula's test could only
assert that files exist and (on `php@8.3`) that the installer
renders — it could not prove the service can create a wishlist,
which is the product the issue asks for.

### 6. The official supported path is Docker + MariaDB

`wishthis/docker` builds `php:8.3-apache-trixie` (builder stage
installs `intl`, `pdo_mysql`, `gd`, …) with an Apache vhost
(`DocumentRoot /var/www/html/`, `RewriteRule ^(.*)$ index.php`),
then runs `apache2ctl -D FOREGROUND` as `www-data` after a
sendmail-starting entrypoint; its sample Compose adds a separate
`mariadb` container (port 3306) and mounts `config.php` as a
volume. Images are published to Docker Hub (`hiob/wishthis`) and
`ghcr.io/wishthis/docker`. Sections §1–§5 above are why this is
the deployment upstream ships: a web server, a PHP runtime inside
its supported window, a writable tree, and an external database —
none of which collapses to one loopback process in a keg.

Contrast the tap exemplars: `pgbackweb` is one Go binary talking
to operator-provided PostgreSQL on a reserved loopback port;
`cal-com` is one Next.js standalone server with external
PostgreSQL. Wishthis at its smallest honest size is apache-or-php
+ `php@8.3` + writable tree copy + external MariaDB + a
browser-driven install step. That is a ProxmoxVE LXC script, not a
formula.

## Port registry

No port was allocated. Live registry (`scripts/port_registry.json`
on `main`) in use at assessment time: 18001 gufo, 18003 gufo-ds41,
18005 project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb,
18016 whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab,
18020 cal-com, 18021 openregex (18022 its internal backend), 18023
peergos, 18024 gamevault, 18026 fider, 18027 stump, 18036 lemmy,
18044 kanidm, 18053 hickory-dns. Open PR branches claim 18025
(yac-reader-library, PR #181), 18028 (photo-gallery, PR #184;
**also** rybbit tap-facing, PR #199 — rybbit's internal client is
18030), 18029 (mermaid-live-editor, PR #185; **also** rybbit's
internal backend, PR #199), 18030 (dasharr, PR #191, internal
backend 18031; **also** icecast, PR #197), 18031 (dasharr internal,
PR #191), 18032 (phanpy, PR #198), and 18054 (photoview, PR #187).
The first free sequential tap-facing port is therefore **18033**
— but no port is reserved here, because no formula is proposed:
Wishthis's supported deployments publish the web server's port
(80 in Docker) in front of MySQL on 3306, and mapping that onto a
single loopback `180xx` service is precisely the invented
supervisor of §§3–4. (Note also that open PRs #184/#199 and
#191/#197 currently double-claim 18028 and 18030; that collision
is for those PRs to resolve, and is recorded here only so a
future Wishthis port choice does not inherit it.)

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 287 is a ProxmoxVE community script /
LXC installer in the ProxmoxVE repository, following upstream's
own supported paths:

1. **Official Docker image + MariaDB (recommended):** Debian
   LXC/VM with Docker Compose; use upstream's sample
   (`wishthis/docker`, `sample/docker-compose.yml.sample`):
   `ghcr.io/wishthis/docker` (or `hiob/wishthis:stable`) publishing
   port 80, a `mariadb` container with `MARIADB_DATABASE` /
   `MARIADB_USER` / `MARIADB_PASSWORD` set, `./config.php`
   mounted to `/var/www/html/src/config/config.php`, and a
   reverse proxy (`VIRTUAL_HOST` / your own) in front. Complete
   the web installer once against the MariaDB service, keep the
   mounted `config.php` and the MariaDB data volume backed up.
   Use the per-version image tag for reproducibility; the
   `stable`/`release-candidate` branch tags track upstream
   branches.
2. **Bare-metal Apache/Nginx + PHP + MySQL (upstream Git path):**
   `git clone -b stable https://github.com/wishthis/wishthis.git`
   into the web root, PHP **8.1–8.2** with `intl` (per the README;
   8.3 also satisfies the installer's < 8.4 check today but is
   outside the documented window), MySQL/MariaDB reachable on
   3306, `src/config` and `src/cache` writable by the web user,
   then run the browser installer. Updates are `git pull` plus
   any schema prompt in the UI; serve from a dedicated domain
   (upstream explicitly warns against sub-folder installs).
3. **Hosted demo:** https://wishthis.online is upstream's own
   instance — suitable to evaluate the product before installing
   anything.

## Recommendation

Keep issue 287 in Heretek-AI/ProxmoxVE as a ProxmoxVE LXC script
request using the upstream Docker (image + MariaDB container) or
Git/Apache paths above, and do not add a Wishthis formula,
standalone package, or port reservation to this tap. Building one
would require pinning an end-of-active-support `php@8.3`,
inventing an Apache/built-in-server supervisor, copying a
writable PHP tree into `var/`, and gating first use on a
browser-driven MySQL install — and the resulting "service" could
pass a file-existence test while being unable to serve a single
wishlist (§3).

The verdict would only change if upstream shipped a supported
single-process server artifact (a prefix-relocatable binary or
standalone server) on a currently-supported PHP, with
configurable config/cache paths outside the install tree, an
environment/CLI-driven install path (or embedded migrations), and
a documented headless mode. That is not the `v1.2.3` design
assessed here.
