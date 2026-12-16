# Perplexica packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 284, "[Upstream request] Perplexica"
(synced from community-scripts/ProxmoxVE discussion 5919, 2 upvotes). The
issue names no website or source repository; the product it describes is
upstream `ItzCrazyKns/Perplexica` — which has since been **renamed to
Vane** (`ItzCrazyKns/Vane`; the old URL redirects, `package.json` at the
pinned tag names the app `vane`, and the README headline is "Vane: a
privacy-focused AI answering engine"). MIT licensed. "Perplexica" below
means that project in its current Vane form; no formula name is proposed,
because none should be added.

Verdict: **BLOCKER — do not add a `Formula/perplexica.rb` (or
`Formula/vane.rb`), a `pkg/packages.json` entry, or a service port.**
Upstream ships exactly two supported shapes, and neither maps honestly
onto this tap's loopback, single-service, bottle-from-pinned-source
contract:

- The **full** image bundles the SearxNG metasearch engine *inside the
  same container*, built at image-build time from an **unpinned
  `git clone` of `searxng/searxng` master**, installed editable into a
  Python venv under a dedicated system user, and started by the
  entrypoint via `sudo` as a Flask development server bound to
  `0.0.0.0:8080`. None of that — moving git HEAD, system users, `/etc`
  config, sudoers grants, apt system packages — is bottleable by a
  Homebrew formula that runs as the installing user from a read-only
  keg with sha256-pinned sources.
- The **slim** image (upstream's own `Dockerfile.slim`) externalizes
  SearxNG behind `SEARXNG_API_URL`. That would be precedented for a
  *store* (external PostgreSQL in `cal-com`/`pgbackweb`/`fider`), but
  SearxNG is not a store: it is Vane's bundled search backend, the thing
  every search calls first, and **Homebrew carries no `searxng`
  formula** (verified: `brew info searxng` → "No available formula"),
  so a slim formula could not be installed standalone — the operator
  would still have to provision a second application (in practice the
  SearxNG Docker image, at which point the canonical full Vane image
  does both jobs in one `docker run`).

Compounded by Playwright: the full image downloads a Chromium headless
shell at image-build time for the scraper; the slim image ships without
a browser at all, and both scrape paths fail soft without one, so a
formula either bundles browser ELF payloads (no tap precedent) or
ships degraded deep-research scraping next to a dead-by-default search.

What is *not* the blocker, stated honestly so the map is accurate: the
Vane Next.js app itself is loopback- and data-path-friendly (see §3).
The verdict rests on the SearxNG coupling (§§1–2) and the browser (§4),
not on invented build-size or data-path problems.

## What Perplexica/Vane is at the pinned release

Assessment pin: latest non-prerelease release **`v1.12.2`**
(2026-04-10; source tarball 34.1 MB, sha256
`6adc7448e6ccd062c5810626dcbc20f1c3ae17e04528e719345e2ce2c0ff79e8`,
downloaded and inspected locally; the release publishes **zero assets**
— `gh release view` lists none — so there is no upstream binary to
bottle, only source and Docker images).

One correction to the task brief's shape: at `v1.12.2` there is **no
separate FastAPI backend** in the tree (no `*.py` files outside the
bundled SearxNG config copy, no `fastapi` references). Older Perplexica
had a Python backend; current Vane is a single **Next.js 16**
application (`output: 'standalone'` in `next.config.mjs`, producing
`.next/standalone/server.js`) plus, in the full image only, the
SearxNG Python service. The app's own state is SQLite
(`better-sqlite3` + Drizzle migrations in `drizzle/`), chat history in
SQLite, provider/API-key configuration in `data/config.json`, and
uploads under `data/uploads`. Chat/search/embeddings call an
operator-configured LLM provider (Ollama/LM Studio/Lemonade locally, or
OpenAI/Anthropic/Gemini/Groq keys entered in the setup screen); an
optional in-process Transformers embedding provider downloads its
model from the Hugging Face hub on first use. There is **no
authentication middleware** (`src/middleware.ts` does not exist): the
first-run setup screen is open to whoever can reach the port, which
the loopback premise of this tap mitigates but a public bind would not.

## Evidence

### 1. The canonical full deployment is a two-process container built around an unpinned SearxNG clone

`docker-compose.yaml` (v1.12.2) is a single service — `vane` from
`itzcrazykns1337/vane:latest`, publishing `3000:3000` with volume
`data:/home/vane/data` — but the image it runs supervises **two**
processes. The `Dockerfile`'s runtime stage:

- apt-installs `python3-dev python3-babel python3-venv uwsgi
  uwsgi-plugin-python3 git build-essential libxslt-dev zlib1g-dev
  libffi-dev libssl-dev curl sudo`;
- creates a `searxng` system user, `/usr/local/searxng`, and
  `/etc/searxng`, copies in `searxng/settings.yml` + `limiter.toml` +
  `uwsgi.ini`, and appends `searxng ALL=(ALL) NOPASSWD: ALL` to
  `/etc/sudoers`;
- **clones SearXNG unpinned at image-build time**:
  `git clone "https://github.com/searxng/searxng" "/usr/local/searxng/searxng-src"`
  then `pip install --use-pep517 --no-build-isolation -e .` into a
  venv at `/usr/local/searxng/searx-pyenv` — no tag, no branch, no
  checksum, i.e. whatever master is that day, co-versioned with
  nothing (upstream publishes no Vane↔SearXNG version pair);
- downloads Playwright Chromium (see §4);
- `entrypoint.sh` starts SearXNG with
  `sudo -H -u searxng bash -c "... flask run --host=0.0.0.0 --port=8080"`,
  health-waits on `localhost:8080`, then `exec node server.js`.
  `EXPOSE 3000 8080`; `ENV SEARXNG_API_URL=http://localhost:8080`.

Against this tap's contract (`CONTRIBUTING.md`: pin every source URL
with a `sha256`, bottleable non-interactive defaults; `service do`
runs one user command; kegs are read-only once installed):

- A formula cannot `git clone` a moving HEAD at bottle-build or
  install time and remain reproducible or auditable, cannot create a
  system user, write `/etc/searxng`, grant passwordless sudo, or
  apt-install build/system libraries. Pinning a SearXNG release
  tarball as a Homebrew `resource` instead would *diverge* from
  upstream's design (master-at-build, editable install) and invent a
  second project's pinned packaging — a Python venv lifecycle
  (first-run bootstrap, secret seeding, lock/readiness semantics
  under `var/perplexica/`) of exactly the kind the
  `runtime-packaging-review` skill requires to be proven, for a
  payload upstream ships only as a container entrypoint.
- The entrypoint binds SearXNG to `0.0.0.0:8080` via the Flask
  **development server** — outside the tap's loopback contract and
  not production serving. Rebinding to an internal `127.0.0.1:180xx`
  in a generated launcher is mechanically possible (the
  `openregex`/`dasharr` supervision precedent covers two-process
  launchers generally), but it does not cure the clone/venv/sudo
  problem above.
- The bundled `searxng/settings.yml` ships a **published, hardcoded**
  `secret_key` whose comment says it is overwritten by
  `${SEARXNG_SECRET}` — yet `entrypoint.sh` never sets
  `SEARXNG_SECRET`, so the full image runs with the known key. A
  formula would have to generate and rotate that secret per install
  inside its invented SearXNG lifecycle. (The official SearXNG image
  has the same knob and expects the operator to set it; see
  installer alternatives.) Enabling the JSON format Vane needs is
  also a settings-file obligation (`formats: [html, json]`, plus
  WolframAlpha enabled) that the formula would own.

Supervising two processes is precedented and is not, alone, the
blocker. Building the second process the way upstream builds it is.

### 2. The slim variant externalizes the search backend to something Homebrew cannot install

`Dockerfile.slim` is upstream-supported (published as
`itzcrazykns1337/vane:slim-latest`; the workflow
`.github/workflows/docker-build.yaml` builds `full` and `slim`
variants for amd64/arm64 on every release). It is the same Next
standalone server with `CMD ["node", "server.js"]` and no SearXNG;
the README's slim recipe is
`docker run ... -e SEARXNG_API_URL=http://your-searxng-url:8080`,
and the non-Docker recipe likewise starts "Install SearXNG and
allow `JSON` format … Wolfram Alpha … also enabled; clone; `npm i`;
`npm run build`; `npm run start`".

A tap formula mirroring slim would set `SEARXNG_API_URL` (it seeds
`search.searxngURL` in `data/config.json` at startup;
`src/lib/config/index.ts`, `src/lib/config/serverRegistry.ts`) or
leave it for the setup screen. Every web search then calls
`searchSearxng()` → `GET ${searxngURL}/search?format=json&q=…`
(`src/lib/searxng.ts`, 10 s abort), which **throws** when SearXNG is
absent, misconfigured (JSON format off), or unreachable. Speed and
balanced modes have no other web source (Tavily/Exa are "coming
soon"/sponsor integrations, not a fallback backend). So the slim
formula's headline function — the web search issue 284 asks for —
is dead until the operator separately provisions SearxNG.

Precedent calibration (the `sim-studio` assessment's §2 line):
external *stores* are precedented and not blockers — `cal-com`,
`fider`, `pgbackweb`, `dasharr` all require operator PostgreSQL,
which Homebrew itself ships (`postgresql@17`) or, for `pgbackweb`'s
clients, OS packages document in caveats. SearxNG differs on both
axes: (a) it is a co-equal application process, not a database, and
in the canonical distribution it is *bundled by upstream itself*;
(b) **no Homebrew formula provides it** (verified against the local
Homebrew at assessment time: `brew info searxng` → no available
formula; `brew search searx` finds nothing relevant), so the
dependency cannot be satisfied with `brew install` at all — the
practical route is the `searxng/searxng` Docker image or a manual
git-clone + venv + uWSGI install, i.e. running the Docker deployment
the formula was supposed to replace. A keg whose service starts
cleanly but cannot search is the file-existence-test fake the
ever-gauzy/sim assessments warn against.

### 3. What does work — the Next app alone is not the problem

For the record, these parts of a hypothetical slim formula would
have been straightforward, and none is cited as a blocker:

- **Loopback bind.** Next standalone `server.js` honors `PORT` and
  `HOSTNAME`; `HOSTNAME=127.0.0.1 PORT=18033` (say) satisfies the
  tap contract for the Vane process itself, exactly as `cal-com`'s
  launcher does. The 0.0.0.0 problem is SearXNG's in §1, not Vane's.
- **Data paths.** Config and DB honor `DATA_DIR` (`config.json` at
  `$DATA_DIR/data/config.json`, SQLite at `$DATA_DIR/data/db.sqlite`),
  migrations auto-run at every boot (`src/instrumentation.ts`
  imports `src/lib/db/migrate.ts`, which expects a `drizzle/`
  directory under `DATA_DIR`), and uploads use
  `process.cwd()/data/uploads` (ignoring `DATA_DIR`). A
  cal-com-style launcher staging `var/perplexica/` as cwd with
  `DATA_DIR=var/perplexica` and the keg's `drizzle/` linked in
  satisfies all three conventions at once. State under
  `var/perplexica/` (config with provider API keys, `db.sqlite`,
  `data/uploads/`) backs up as one tree.
- **Secrets.** Provider keys are operator-supplied (setup UI or
  provider env vars) and persisted in `var/perplexica/data/config.json`;
  the `pgbackweb` service-env-file pattern covers env-supplied keys,
  and the file itself is the operator's to permission. No shipped
  default credential exists in the app (the SearXNG `secret_key` of
  §1 aside).
- **Build scale (not verified by building).** One Next workspace:
  34 MB source tarball, `yarn.lock` with 874 resolved entries, no
  `NODE_OPTIONS` heap setting in either Dockerfile (contrast Gauzy's
  30 GB). `cal-com` proves a Next standalone build fits this tap's
  builders (at a 180-minute pin timeout). This assessment does **not**
  claim the build fails; it was not attempted, because §§1–2 already
  decide the verdict and a green build would still ship the §2 fake.
- **Optional runtime downloads are precedented.** The Transformers
  embedding provider fetches `Xenova/all-MiniLM-L6-v2` on first use;
  `whishper`'s first-run model/runtime downloads under `var/` are the
  tap precedent. Caveat-grade, not a blocker.

### 4. Playwright/Chromium: bundled (un-bottleable here) or absent (degraded)

`src/lib/scraper.ts` launches Playwright's `chromium-headless-shell`
(`--no-sandbox` etc.) to scrape result pages. The full Dockerfile
installs it at image-build time (`yarn playwright install --with-deps
--only-shell chromium`, plus apt libraries); `Dockerfile.slim` does
not install any browser. Both call sites fail soft without one:
`scrape_url` catches and returns a "Failed to fetch content" chunk,
and quality-mode `baseSearch` `.catch`es scrape errors and skips the
result — so slim Vane searches via SearXNG snippets but its
explicit-URL reading and deep-research page scraping silently return
nothing.

No formula in this tap references Playwright or Chromium (verified
by grep over `Formula/`). Downloading a platform Chromium build into
the keg at bottle-build time means shipping large foreign ELF
payloads with system-library expectations (`brew linkage` scans
every ELF in the keg; the standalone validator requires every
`DT_NEEDED` to resolve from the package layout or the host loader),
and there is no precedent path for it here. Mirroring slim instead
means documenting that a headline-adjacent feature (scrape a URL /
Quality mode's reading) does not work — acceptable as a caveat in
isolation (`photoview` ships without `darktable-cli` similarly), but
stacked on §2 the formula is then missing its search backend *and*
its scraper out of the box. Compounding, not the sole verdict.

### 5. Partial subsets do not satisfy the request

- **Next app only, no SearxNG configured:** setup screen loads;
  every search throws (§2). Not the product issue 284 describes.
- **Next app + cloned-SearXNG launcher:** §1's unpinned-clone,
  venv, sudo/system-user, `/etc`, and Flask-dev-server machinery,
  reimplemented as generated shell with a first-run lifecycle —
  inventing deployment machinery upstream ships only as a container
  entrypoint, for a second upstream project it does not co-version.
- **Next app + operator's Docker SearXNG:** functional, but the
  operator is already running Docker for the backend; the canonical
  full image (`itzcrazykns1337/vane:latest`) bundles that same
  backend *and* the Chromium scraper for one `docker run`. The
  formula would be a strictly worse reassembly of the image.
- **SearXNG only:** that is `searxng/searxng`, a different product
  with its own image/upstream; packaging it alone (if it were
  brew-installable, which it is not) is not Perplexica.

Contrast the tap exemplars: `pgbackweb` is one Go binary plus
operator PostgreSQL; `cal-com` is one Next standalone server plus
operator PostgreSQL. Vane at its smallest *self-contained* size is
Next process + Python SearXNG process + Chromium + an unpinned
clone at build time. That is a container image, not a formula.

## Port registry

No port was allocated, intentionally: reserving one would imply a
formula path this assessment rejects, and the bundled variant would
need a tap-facing port *plus* an internal SearXNG port in any case.
Live state at assessment time, for the record:

- `main` (`scripts/port_registry.json`): 18001 gufo, 18003 gufo-ds41,
  18005 project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb,
  18016 whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab,
  18020 cal-com, 18021 openregex (18022 its internal backend), 18023
  peergos, 18024 gamevault, 18026 fider, 18027 stump, 18036 lemmy,
  18044 kanidm, 18053 hickory-dns.
- Open PRs claim: 18025 yac-reader-library (#181), 18028 photo-gallery
  (#184), 18029 mermaid-live-editor (#185), 18030 dasharr (#191;
  18031 its internal backend), 18032 phanpy (#198), 18054 photoview
  (#187).
- Renumbering collisions in flight (verified from the PR diffs):
  rybbit (#199) drafts tap-facing **18028** with internal backend
  18029 and internal client 18030 — colliding with photo-gallery,
  mermaid, and dasharr respectively; icecast (#197) also drafts
  **18030**. These will need renumbering regardless. (The brief's
  "nutify" was checked: no open PR or remote branch by that name
  exists at assessment time.)
- The next free sequential tap-facing port would be **18033** (after
  phanpy 18032; photoview's 18054 is an out-of-sequence claim) — but
  nothing is reserved on it here.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 284 is a ProxmoxVE community script /
LXC or VM installer in the ProxmoxVE repository, following upstream's
own supported paths at `v1.12.2` (README "Installation" — "Using
Docker is highly recommended"):

1. **Full image (recommended, smallest supported stack):** Debian
   LXC/VM with Docker; `docker run -d -p 3000:3000 -v
   vane-data:/home/vane/data --name vane itzcrazykns1337/vane:latest`
   (pin `:v1.12.2` for reproducibility; Docker Hub also publishes
   `slim-v1.12.2`, `full-latest`, and per-arch tags). This is the
   only turnkey path: SearXNG (JSON + WolframAlpha preconfigured)
   and the Chromium scraper are inside the image. Publish only
   3000, behind a reverse proxy or host firewall — the app has no
   login, and the in-container SearXNG on 8080 must not be published.
   Then complete the setup screen at `:3000` (LLM provider: local
   Ollama/LM Studio/Lemonade or cloud keys; on Linux, a container
   reaching host Ollama needs the host's reachable IP bind, per
   upstream's troubleshooting notes).
2. **Compose from source:** clone `ItzCrazyKns/Vane`, `docker
   compose up -d` — builds the full `Dockerfile`, single `vane`
   service, same named volume. Equivalent to (1) when a pinned
   prebuilt image is not wanted.
3. **Slim + own SearXNG:** run `searxng/searxng` (enable JSON format
   and WolframAlpha in its settings, set a strong `SEARXNG_SECRET`),
   then `itzcrazykns1337/vane:slim-latest` with
   `SEARXNG_API_URL=http://<searxng-host>:8080`. Search works;
   URL scraping / Quality-mode reading degrade (no Chromium in
   slim, §4). Only sensible when a SearXNG instance already exists.
4. **Non-Docker bare metal (upstream-documented, not recommended):**
   install SearXNG manually with JSON enabled, clone, `npm i`,
   `npm run build`, `npm run start`. This is upstream's own text;
   the tap should not reimplement it as a formula for the §1
   reasons (the SearXNG half is the same clone+venv problem).

Data note for any installer: chats, `config.json` (provider keys),
SQLite history, and uploads all live under the `vane-data` volume
(`/home/vane/data`); back it up as a unit.

## Recommendation

Keep issue 284 in Heretek-AI/ProxmoxVE as a ProxmoxVE Docker
LXC/VM script request scoped to upstream's full-image `docker run`
(or Compose-from-source) path, and do not add a Perplexica/Vane
formula, standalone package, or port reservation to this tap.
Building one would require either shipping a service whose search
backend does not exist until the operator hand-provisions a second
application Homebrew cannot install, or reimplementing the
container's unpinned-clone SearXNG + sudo/Flask entrypoint and
Chromium browser install as generated shell inside a read-only keg —
and the resulting "service" could pass a file-existence test while
being unable to search the web.

The verdict would only change if upstream shipped a
prefix-relocatable, single-artifact server (search backend
co-versioned and pinned as a keg-buildable payload, or search
implemented without a second Python service), with a
per-install-generated SearXNG secret, a configurable bind for every
process, and scraping that does not require bundling a downloaded
browser — or if Homebrew gained a `searxng` formula, making the
slim + external-store pattern honest. Neither is the `v1.12.2`
design assessed here.

## Verification performed

- Read issue 284, this tap's `AGENTS.md` and `CONTRIBUTING.md`, the
  `runtime-packaging-review` skill, and the `pgbackweb` and
  `cal-com` formulae as exemplars.
- Queried upstream via the GitHub API (repo redirect
  `ItzCrazyKns/Perplexica` → `ItzCrazyKns/Vane`, MIT, latest release
  `v1.12.2` with zero assets) and Docker Hub (full/slim tags
  `latest`, `slim-latest`, `v1.12.2`, `slim-v1.12.2` published).
- Downloaded the `v1.12.2` source tarball (sha256 above) and
  inspected `Dockerfile`, `Dockerfile.slim`, `docker-compose.yaml`,
  `entrypoint.sh`, `searxng/settings.yml`, `package.json`,
  `next.config.mjs`, `yarn.lock` (874 resolutions),
  `src/instrumentation.ts`, `src/lib/{config,db,scraper,searxng}.ts`,
  the researcher search/scrape actions, and
  `.github/workflows/docker-build.yaml`; confirmed no FastAPI
  backend exists in the tree and `SEARXNG_SECRET` is never set by
  the entrypoint.
- Verified `brew info searxng` has no available formula, and that no
  tap formula references SearxNG, Playwright, or Chromium.
- Checked `scripts/port_registry.json` on `main` and the open PRs
  #181/#184/#185/#187/#191/#197/#198/#199 for 180xx claims and the
  rybbit/icecast collisions noted above; searched for any nutify
  PR/branch (none found).
- Confirmed the working tree was clean on
  `feat/perplexica-standalone` at `origin/main` before writing.
