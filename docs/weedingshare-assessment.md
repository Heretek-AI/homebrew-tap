# WeedingShare (WeddingShare → Memtly) packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 331, "[Upstream request] WeedingShare"
(synced from community-scripts/ProxmoxVE discussion 7736 by
@DJKatastrof, 1 upvote). The synced issue names no website or source
repository and misspells the product throughout ("WeedingShare",
"pictures of the weeding"); the upstream discussion body supplies the
website <https://docs.wedding-share.org/>. By that link the product is
**WeddingShare** (upstream: `Cirx08/WeddingShare`, "A place for guests
to view and drop pictures of the big day", C#, GPL-3.0, 912 stars) —
which upstream has since **rebranded to Memtly**
(`Memtly/Memtly.Community`, "Front end code available for community
use", C#, GPL-3.0, 312 stars; latest release `1.0.7.7`, 2026-11-21).
`docs.wedding-share.org` itself now announces the move and warns that
"Memtly is not directly upgradable from WeddingShare".

Verdict: **BLOCKER — do not add a `Formula/weedingshare.rb` (or
`weddingshare.rb`/`memtly.rb`), a `pkg/packages.json` entry, or a
service port for this issue.** Two tempting grounds are explicitly
*not* blockers here: the database is embedded SQLite by default
(§3), and upstream ships a single-container Docker form plus
bare-metal .NET instructions, so this is not the usual multi-service
Compose verdict. What blocks a formula is the combination in §§1–3 and
5: the requested product line is EOL and renamed upstream (§1);
upstream ships no pinned production artifact and the GitHub source
tarball alone cannot build because the application code lives in a
git submodule the tarball excludes (§2); and there is no genuine
loopback path — the listen address is hardcoded to `http://*:5000`
in source and verifiably overrides both the `ASPNETCORE_URLS`
environment variable and the `--urls` flag, so no supported knob can
bind a tap-reserved loopback port (§3). The npm/NuGet/.NET build
machinery and the insecure shipped secret defaults a keg would have
to invent around are compounding (§5). No formula was written, and no
port was reserved (§"Port check"). The correct vehicle is a
ProxmoxVE LXC installer using the pinned official Docker image
(§"Supported installer alternative").

## What WeddingShare/Memtly is

An ASP.NET Core photo/video sharing site for events: guests open a
gallery link or QR code, view uploads, and upload their own pictures
and videos, with an admin review panel, audit logs, and per-gallery
settings. The runnable unit is a .NET web application
(`net9.0` on the WeddingShare line, `net10.0` on Memtly) whose real
code — Razor views, wwwroot assets, Entity Framework Core with
SQLite/MySQL/Postgres/SqlServer migration projects, and an npm
frontend build — lives in the `Memtly.Core` submodule on the Memtly
line (§2). The upstream issue asks for a self-hosted ProxmoxVE
service; that is the deployment this assessment evaluates against
the tap contract (one prefix-relocatable keg, one loopback
`service do` on a reserved 18000–18099 port, state under
`var/<formula>`, pinned `url`/`sha256`, per `CONTRIBUTING.md`).

## Evidence

All upstream citations are against Memtly release `1.0.7.7`
(2026-11-21) unless an older WeddingShare line is named, inspected
via the GitHub API and a locally downloaded source tarball
(53,684 bytes, sha256
`8df9e70320ca1a4e716eee5f89338701901b4bdf001b6d62c4a148c31c0d0cf4`),
plus the live docs site and a listen-address probe (§3), on
2026-12-16.

### 1. The requested product line is EOL and renamed

- **WeddingShare is abandoned upstream in favour of Memtly.**
  `Cirx08/WeddingShare@main:readme.md` is a rebranding banner ("Due to
  high demand from non-wedding events `WeddingShare` is rebranding to
  `Memtly`", developed at `Memtly/Memtly.Community`), and
  `docs.wedding-share.org` carries the same notice, the move of all
  open issues to the new repository, sponsor-link changes, and the
  explicit warning quoted above. The last WeddingShare release is
  `1.8.2` (2026-02-20); Memtly releases `1.0.0`–`1.0.7.7` then
  restructure frontend and backend, by upstream's own account.
- **Either formula name therefore misstates the product.** A
  `weedingshare`/`weddingshare` formula would pin the dead `1.8.2`
  line that the requested website now redirects away from; a
  `memtly` formula packages a renamed successor that this issue
  never names. That rename is a maintainer decision (new request
  under the Memtly name), not something to settle silently inside a
  "WeedingShare" formula. Compounding only: a third-party PoC
  repository asserts missing-authorization gallery-file access
  against WeddingShare `<= 1.8.2` (CVE-2026-134679; its claimed fixed
  version `1.8.3` does not appear in the release list) — recorded as
  unverified and not relied on for the verdict.

### 2. There is no pinned production artifact; the source tarball alone cannot build

- **Both releases publish zero assets** (`gh release view` for
  Memtly `1.0.7.7` and WeddingShare `1.8.2`: `assets: []`). There is
  no prebuilt archive to pin with a `sha256`, the artifact this tap's
  bottleable-defaults rule prefers (`CONTRIBUTING.md`: every source
  URL pinned; prefer a pinned upstream prebuilt archive).
- **The supported production distribution is the Docker image.**
  Docs (`docs.memtly.com/docs/Setup/docker`) lead with
  `docker run`/`docker compose` against `memtly/memtly` (Docker Hub
  tag `1.0.7.7` verified live, alongside `latest`/`ce`), recommend
  pinning the release tag, and give MariaDB as the recommended
  Compose database with MySQL/Postgres/MSSQL/SQLite variants. The
  image is built by GitLab CI (`.gitlab-ci.yml`:
  `GIT_SUBMODULE_STRATEGY: recursive`, `docker buildx` multi-arch
  from the Dockerfile) — upstream's own production build starts from
  a recursive git checkout, never from the GitHub tarball.
- **The tarball excludes the application.** The `1.0.7.7` archive
  downloaded for this assessment has 37 entries: a thin frontend
  shell (`Program.cs`, `Startup.cs`, `appsettings.json`, one logo)
  plus `Memtly.Core/` as a single *empty directory entry*. All
  application code is in the submodule `Memtly/Memtly.Core`
  (`.gitmodules`: relative URL `../memtly.core.git`,
  `branch = master`; recorded commit
  `68c883bdda78c5413bdb00d8dc4b515db838bb8e`), which the archive
  does not carry. The frontend project hard-errors without it:

  ```xml
  <Target Name="CheckMemtlyCoreExists" BeforeTargets="BeforeBuild">
    <Error Condition="!Exists('..\Memtly.Core\Memtly.Core\Memtly.Core.csproj')"
      Text="Memtly.Core project not found. Please clone all submodules by running: git submodule update --init --recursive --remote." />
  </Target>
  ```

  So the tap-standard `url` + `sha256` tarball formula — the only
  shape the upstream-pins ledger, livecheck, autobump, and bottle
  pipelines here consume — cannot build this product from the tarball alone.
- **A pinned `Memtly.Core` archive staged as a resource is expressible
  in principle and still rejected.** The recorded submodule commit
  (`68c883bdda78c5413bdb00d8dc4b515db838bb8e`, `branch = master`)
  resolves to a downloadable pinned archive
  (`Memtly/memtly.core` codeload tarball for that SHA, HTTP 200),
  and the expected project path resolves inside it
  (`Memtly.Core/Memtly.Core.csproj`, `net10.0`). A resource stage
  into `buildpath/Memtly.Core` would satisfy the frontend
  `CheckMemtlyCoreExists` hard-error path — but the submodule build
  still shells out to `npm ci`: upstream's `Memtly.Core.csproj`
  (`NpmInstall`, `BuildAssetsProd`) runs `npm ci` inside the staged
  Core directory during `dotnet build` (§5). A formula CAN shape that
  fetch via `npm_config_maxsockets` / `npm_config_fetch_retries` /
  `npm_config_fetch_retry_mintimeout` in the install env (MSBuild
  `Exec` inherits process env), so the fetch is not inherently
  unhardened — but the hardening test scans `Formula/*.rb` for
  literal flags and cannot inspect that process, so env-var shaping
  does not satisfy the test's literal flag requirement (honest
  limitation, same class as `tap_pkg_update` latest-resolution).
  Combined with the tap's first `.NET` runtime
  precedent, the un-anchored loopback port (§3), and the
  secret-refusing launcher invention (§4), this is rejected alongside
  the git-clone shape — not as a genuine standalone path, and the
  npm fetch is not itself the standalone rejection reason.
- **A git-clone formula is mechanically possible and still rejected.**
  Homebrew's `GitDownloadStrategy` does recurse submodules when
  `.gitmodules` is present (verified in the installed brew source,
  `download_strategy/git_download_strategy.rb`:
  `update_submodules(timeout:) if submodules?`), so mild honesty
  requires conceding the mechanism. But this tap has no git-URL
  formula precedent (grep: no `using: :git` and no `.git` URL in
  `Formula/*.rb`), and a tag/revision git URL has no `sha256` to pin
  in the ledger the way every accepted formula here is pinned.
  Inventing this tap's first git+submodule build — for a renamed
  product (§1) that still has no loopback knob (§3) — is rejected.

### 3. No genuine loopback path: the listen address is hardcoded to `*:5000`

Conceded first: the *deployment shape* is tap-compatible in other
respects. `appsettings.json` defaults to embedded SQLite
(`"Type": "sqlite"`, `Data Source=./config/memtly.db`), the docs'
SQLite Compose variant is a single `memtly` service, and the
bare-metal page (`.NET Core`) documents `dotnet run` with
`DATABASE_TYPE='sqlite'`. An operator-supplied or embedded database
is precedented here (`pgbackweb`, `fider`) and is not the blocker.

The listen address is not expressible, however:

- **Source hardcodes it.** `Memtly.Community/Program.cs` (tarball
  line 22; identical on WeddingShare `1.8.2`):

  ```csharp
  WebHost.CreateDefaultBuilder(args)
      .UseKestrel()
      .UseIISIntegration()
      .UseIIS()
      .UseContentRoot(Directory.GetCurrentDirectory())
      .UseStartup<Startup>()
      .UseUrls("http://*:5000");
  ```

  Explicit code-set `UseUrls` is not an environment, flag, or config
  knob: the docs' configuration pages list env vars for title,
  database, encryption, gallery, and notifications — no host or port
  anywhere — and a code search of both repositories finds no other
  `UseUrls`/`ASPNETCORE_URLS` handling.
- **Verified live (2026-12-16):** a minimal app built in isolated
  TMPDIR scratch with the local .NET 8 SDK replicating this exact
  builder pattern ignores both override channels:
  `ASPNETCORE_URLS=http://127.0.0.1:18055` still listened only on
  `*:5000` (`ss`: `LISTEN *:5000`; curl `127.0.0.1:18055` refused,
  `127.0.0.1:5000` HTTP 200), and `--urls http://127.0.0.1:18055`
  likewise. (Probe app: `net8.0`; the `UseUrls`-over-configuration
  precedence is the hosting-builder mechanism Memtly inherits on
  `net9.0`/`net10.0`, and Memtly itself adds no further config.)
- **Tap contrast.** `bluesky-pds`, `gamevault`, and `photoview`
  shipped despite binding all interfaces — but each can at least set
  a unique reserved tap port (`PDS_PORT`, `SERVER_PORT`,
  `PHOTOVIEW_LISTEN_PORT`), so the registry port is the real
  listening port and only the bind address needs proxy/firewall
  mitigation in caveats. Memtly cannot change the port at all
  without patching `Program.cs` in `install`. No formula here
  patches a hardcoded listen URL, and a source-patched port has no
  *anchored declaration* (service flag/env, shipped config template,
  or launcher default — `CONTRIBUTING.md`, "Unique service ports")
  for `test_formula_ports_match_port_registry` to agree with the
  registry; writing a ritual caveat string to fake that anchor is
  precisely the machinery invention the registry rule exists to
  prevent. Every tap service on a shared host would also collide on
  the same public `*:5000`.

### 4. Secrets and first-boot shape (compounding)

`appsettings.json` ships `Encryption.Key`/`Salt` as `"ChangeMe"`, the
seeded administrator as `admin@example.com`/`admin`, `Force_Https:
true`, and `AllowedHosts: "*"`; the Docker docs give the default
login `admin`/`admin` and sample Compose files set
`ACCOUNT_ADMIN_PASSWORD: 'admin'`, `ENCRYPTION_KEY: 'ChangeMe'`.
Unlike `pgbackweb` (whose binary exits when its required env vars
are unset), Memtly runs silently on these defaults, and the Basic
configuration docs note env vars are imported *only at initial
boot*. A keg would need a launcher that refuses the shipped
defaults before first start — generated-shell lifecycle machinery
(the `runtime-packaging-review` contract: locks, failure state,
secret redaction) that upstream defines only inside its image
entrypoint flow, not as a bare-metal foreground contract. Recorded
for the installer alternative; not the sole verdict.

### 5. Build machinery a keg would have to invent (compounding)

- **First .NET formula in this tap** (grep: no `dotnet` in
  `Formula/*.rb` or `.github/upstream-pins.json`). The build needs
  the .NET 10 SDK (`global.json`: `10.0.0`, `rollForward:
  latestMinor`; projects target `net10.0`) — brew's `dotnet@10`
  (10.0.405, keg-only, bottled; verified via `brew info`) as build
  dep, and, for a framework-dependent publish, as a runtime dep
  behind `DOTNET_ROOT`, or a self-contained publish that bundles a
  runtime's ELF payloads into the bottle's linkage scope.
- **The submodule build shells out to npm.** `Memtly.Core.csproj`
  targets run `npm ci` (`NpmInstall`) and `npm run production`
  (`BuildAssetsProd`) in the Core project directory during
  `dotnet build` — upstream's Dockerfile installs Node 22 for
  exactly this. A formula CAN shape that fetch via
  `npm_config_maxsockets` / `npm_config_fetch_retries` /
  `npm_config_fetch_retry_mintimeout` in the install env (MSBuild
  `Exec` inherits process env, no upstream-file patch needed) — but
  the hardening test scans `Formula/*.rb` for literal flags and
  cannot inspect that process, so env-var shaping does not satisfy
  the test's literal flag requirement (same class as
  `tap_pkg_update` latest-resolution). NuGet restore
  (`--locked-mode` in the Dockerfile, lockfiles
  shipped) and npm both need build-time network.
- **State is content-root-relative** (`UseContentRoot(cwd)`;
  `./config/memtly.db`, uploads/thumbnails under the working
  directory). A service `working_dir var/...` handles this —
  conceded, precedented — but it must be combined with §§3–4
  launcher invention (secret refusal, `DOTNET_ROOT`, content root)
  before the service is tap-honest.

## Loopback paths considered and rejected

- **Tarball source build (§2):** impossible from the tarball alone —
  the archive's `Memtly.Core/` is empty and the csproj hard-errors
  without the submodule. This is the tap-standard shape; its
  insufficiency is the first blocker. A pinned `Memtly.Core` archive
  staged as a resource would supply the missing sources, and the
  submodule `npm ci` fetch CAN be shaped from the formula via
  `npm_config_*` env (see §2) — it is not inherently unhardened and
  is not the standalone rejection reason. What still blocks is the
  combination of the first-`.NET` precedent, the un-anchored port,
  and the secret-refusing launcher (§§3–5), plus the honest
  limitation that env-var shaping does not satisfy the hardening
  test's literal flag requirement.
- **Git clone + submodule build + `ASPNETCORE_URLS` loopback env:**
  the clone mechanism exists in brew, but the env override is
  verified ignored (§3). No supported loopback bind exists.
- **Git + submodule build + patch `UseUrls` in `install`:**
  expressible in the abstract, rejected in fact — it combines this
  tap's first git+submodule formula (no `sha256` pinning story),
  a source-patched listen port with no registry-anchorable
  declaration, the submodule `npm ci` whose env-var shaping does not
  satisfy the hardening test's literal flag requirement, the
  first `dotnet@10` runtime dependency, and a secret-refusing
  launcher upstream does not define (§§2–5). That is inventing a
  loopback path, not finding a genuine one.
- **WeddingShare `1.8.2` tarball build:** the old line is a single
  repo (no submodule) with SQLite default, so it builds in
  principle — rejected because upstream has abandoned and renamed
  it (§1), its `Program.cs@1.8.2` hardcodes the same
  `http://*:5000`, and packaging the dead line under the requested
  name would ship users onto a product whose own docs site tells
  them it has moved and does not upgrade in place.
- **Repacking the Docker image into a keg:** no mechanism or
  precedent in this tap; the pinned image is the installer
  alternative below.

## Port check (no port reserved)

Live census on 2026-12-16 (every remote branch's
`scripts/port_registry.json` parsed, plus `18055` grepped across
remote `Formula/`, `pkg/packages.json`, and registries): on
`origin/main`, 18044 kanidm, 18045 prefetcharr, 18053 hickory-dns,
and 18054 photoview are registered; open branches claim 18040
keila, 18041 claper, 18042 taggarr, 18043 error-pages, 18046
whisper-asr-webservice, 18047 soularr, 18049 stremio-service, 18050
itop, 18051 get-iplayer, and 18052 redmine. **No branch claims
18055**,
so the first free port at or above the current wave floor is
**18055** — but nothing is reserved: registering a port for a
non-existent loopback service would only block the range, and a
future genuine candidate must recompute the first free port once
in-flight renumbering settles.

## Supported installer alternative (ProxmoxVE, not Homebrew)

No installer exists yet for this issue: code searches of both
`community-scripts/ProxmoxVE` and `Heretek-AI/ProxmoxVE` for
`memtly`/`weddingshare` return zero hits (2026-12-16). The correct
resolution of issue 331 is a new ProxmoxVE LXC installer following
upstream's documented Docker deployment, hardened as follows:

1. **Shape:** Debian LXC with Docker, running upstream's SQLite
   Compose variant as a single service — `memtly/memtly:1.0.7.7`
   (pinned tag, never `latest`, per upstream's version-pinning
   guidance), `DATABASE_TYPE=sqlite`, named volumes for
   `/app/config`, `/app/thumbnails`, `/app/uploads`,
   `/app/custom_resources`. (Upstream's recommended MariaDB Compose
   variant — `mariadb` + `memtly` on a shared network with
   `DATABASE_CONNECTION_STRING` — is the scale-out alternative.)
2. **Secrets before first start:** generate `SECURITY_ENCRYPTION_KEY`
   and `SECURITY_ENCRYPTION_SALT` (never the shipped `ChangeMe`) and
   set `ACCOUNT_ADMIN_PASSWORD` to an operator-supplied value via the
   installer's env file (mode 600). The `SECURITY_` names are the ones
   Memtly reads: `MemtlyConfiguration` maps the encryption settings at
   `Memtly:Security:Encryption:{Key,Salt}` (source:
   `Memtly.Core/Constants/MemtlyConfiguration.cs`), whose env-mapped
   names are `SECURITY_ENCRYPTION_KEY`/`SECURITY_ENCRYPTION_SALT` per
   the encryption settings reference; the bare `ENCRYPTION_KEY` /
   `ENCRYPTION_SALT` names from upstream's sample Compose files and
   the predecessor product are not read, so an installer that sets
   only those would boot on the shipped `ChangeMe` values. Env
   settings are imported only at initial boot, so they must be right
   the first time — verify the generated values are present before
   first boot. Change
   any seeded `admin`/`admin` credential immediately after first
   login regardless.
3. **Exposure:** the container listens on `*:5000` internally
   (§3 — there is no upstream knob to change this), so publish the
   host port only where intended (upstream Compose maps
   `${HTTP_PORT:-8080}:5000`; bind the host side to loopback or the
   proxy host in the installer unit), and front it with the
   existing TLS reverse proxy on its own hostname. Redirect HTTP to
   HTTPS at the reverse proxy and keep the container port reachable
   only from the proxy — do not rely on `FORCE_HTTPS`: the container
   listens only on HTTP port 5000, so ASP.NET Core's `UseHttpsRedirection`
   (wired behind the `Force_Https` setting in `StartupExtensions.cs`)
   has no HTTPS endpoint to redirect to and the plain-HTTP exposure
   would not reliably redirect.
4. **Operate:** upgrades by bumping the pinned image tag in the
   Compose file (with the config volume backed up first — Memtly
   is *not* directly upgradable from WeddingShare data, §1);
   back up the config volume (`memtly.db`), the uploads volume,
   and the custom resources volume (`/app/custom_resources`) together.

If the maintainer prefers the bare-metal form, upstream's
`.NET Core` page (`dotnet run` with `DATABASE_TYPE='sqlite'` and
the same generated secrets) is documented — but the Docker form is
upstream's supported production path and the one its CI builds.

## Recommendation

Keep Heretek-AI/ProxmoxVE issue 331 as a ProxmoxVE LXC installer —
new, following the pinned-image SQLite Compose shape above —
citing this assessment; do not add a WeedingShare/WeddingShare/
Memtly formula, standalone package, or port reservation to this
tap. The requested name is an EOL line upstream renamed to Memtly
(§1); the supported artifact is a Docker image built from a
recursive git checkout, while the pinnable source tarball excludes
the submodule containing the entire application and cannot build
from the tarball alone (§2); and the application hardcodes
`http://*:5000` in a way that
verifiably overrides env and flag overrides, leaving no genuine
loopback path a tap service could honestly declare (§3).

The verdict would only change if upstream shipped a pinned
production artifact that builds from its tarball (release assets,
or a tarball that includes `Memtly.Core`), removed or made
configurable the hardcoded `UseUrls("http://*:5000")`, and the
maintainer accepted the Memtly name and this tap's first .NET
packaging precedent — at which point a loopback
`127.0.0.1:<port>` service on SQLite with secrets via the
brew-services env file would apply, on the then-first-free port
(18055 at assessment time).

## Verification performed

- Read issue 331 (`gh issue view`), this tap's `AGENTS.md` and
  `CONTRIBUTING.md`, the `runtime-packaging-review` skill, and the
  `pgbackweb` formula as the external-DB/service exemplar; audited
  the working tree first (branch `feat/weedingshare-standalone`
  clean at `origin/main` `917fb50`, no diff — no partial prior leaf
  work) and confirmed no `wedding`/`memtly` string anywhere in the
  tap's formulae, pins, registry, or docs.
- Identified the product from the upstream discussion (GitHub API:
  `community-scripts/ProxmoxVE` discussion 7736, website
  `docs.wedding-share.org`), fetched the docs site (Memtly rebrand
  + non-upgradability notice), and queried both repositories
  (`Cirx08/WeddingShare` latest `1.8.2`, `Memtly/Memtly.Community`
  latest `1.0.7.7`; both zero release assets; GPL-3.0), the Docker
  Hub tags (`memtly/memtly:1.0.7.7` live), and the docs' Docker,
  .NET Core, and Basic-configuration pages.
- Downloaded the `1.0.7.7` source tarball (53,684 bytes, sha256
  above) into isolated TMPDIR scratch and inspected it: 37 entries,
  `Memtly.Core/` a single empty directory, `UseUrls("http://*:5000")`
  at `Program.cs:22`, the `CheckMemtlyCoreExists` hard-error target
  in the csproj, `.gitmodules` (relative URL, `branch = master`,
  recorded commit `68c883bdda78c5413bdb00d8dc4b515db838bb8e`),
  `Dockerfile`/`.gitlab-ci.yml` recursive-submodule image build,
  and `appsettings.json` (`sqlite`, `./config/memtly.db`,
  `ChangeMe` secrets, `Force_Https`, `AllowedHosts "*"`). Inspected
  `Memtly.Core`'s csproj via the API (`npm ci`/`npm run production`
  build targets) and WeddingShare `1.8.2`'s `Program.cs` (same
  hardcoded `UseUrls`) and csproj (`net9.0`, single repo).
- Ran the listen-address probe in TMPDIR scratch (local .NET 8 SDK,
  minimal app replicating the exact `CreateDefaultBuilder` +
  `UseUrls("http://*:5000")` pattern): with
  `ASPNETCORE_URLS=http://127.0.0.1:18055` and separately with
  `--urls http://127.0.0.1:18055`, the app listened only on
  `*:5000` (`ss` + curl evidence for both runs).
- Verified tap-side mechanics: no `dotnet` string in `Formula/` or
  `.github/upstream-pins.json`; no git URL/`using: :git` precedent in
  `Formula/*.rb`; Homebrew's git download strategy does recurse
  submodules (installed brew source); `brew info dotnet@10` shows
  10.0.405 bottled and keg-only.
- Checked the port registry live against `origin/main` and every
  fetched remote branch (parsed each branch's
  `scripts/port_registry.json`; grepped remote `Formula/`,
  `pkg/packages.json`, and registries for `18055`): no claim on
  18055 (chain 18040–18054 claimed as listed above, 18048 open), and
  nothing was reserved.
- Confirmed no upstream or Heretek-AI ProxmoxVE installer exists yet
  (code search `memtly`/`weddingshare` in both repositories: 0 hits).
