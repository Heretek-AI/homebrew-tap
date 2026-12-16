# Docusaurus packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 356, "[Upstream request]
Docusaurus" (synced from community-scripts/ProxmoxVE discussion 8533,
3 upvotes). The issue names no website or source repository; the
product it describes is **Docusaurus**, upstream `meta/docusaurus`
(formerly `facebook/docusaurus`), https://docusaurus.io — MIT-licensed
framework code (the website documentation under `website/` carries
its own Creative Commons license, `LICENSE-docs`). The decisive fact:
Docusaurus is not a server application upstream ships, it is a
static-site *generator* whose supported unit of deployment is a
separate website project the operator scaffolds and authors.

Verdict: **BLOCKER — do not add a `Formula/docusaurus.rb`, a
`pkg/packages.json` entry, or a service port.** Upstream's own
deployment guide states the boundary plainly: "The only
responsibility of Docusaurus is to build your site and emit static
files in `build`. It is now up to you to choose how to host those
static files" (`website/docs/deployment.mdx` at the pinned tag). The
only finished application inside the upstream tree is `website/` —
Meta's own documentation site for Docusaurus itself, already public
at https://docusaurus.io with upstream's analytics and search
identifiers baked in. Bottling that would ship a stale local mirror
of the framework's own docs and call it the product; bottling the
framework would have to invent the operator's site workspace,
authoring lifecycle, and rebuild-on-content-change loop inside a
read-only keg. On top of that, the upstream site build (40
`packages/`, a Yarn 1 monorepo whose root `build` runs
`build:packages` via lerna and then builds the full versioned-docs
website) does not fit the tap's hosted bottle builders the way the
bounded single-app builds in this tap do. No formula was written.
Upstream's own supported vehicle — a ProxmoxVE LXC that scaffolds
the operator's site, builds it, and serves the resulting static tree
— covers the request (see "Supported installer alternatives").

What is *not* the blocker, stated honestly so the map is accurate:
the mechanics that the `phanpy` and `mermaid-live-editor` formulae
precedent are fine here. A built Docusaurus site is a static tree;
upstream even ships a `docusaurus serve [siteDir]` command (default
host `localhost`, default port 3000) that serves one such tree, and
an nginx launcher of the `phanpy` shape could serve it on loopback
with no database and no server-side state. Unlike the Spotify
Backstage case (assessment PR #218), the buildable app in this tree
is not an insecure demo: `website/` is a finished production docs
site with no accounts and no data store, so there is no
guest-auth/security-veneer problem. The verdict rests on product
identity and content ownership (§§1–3) and build fit (§4), not on
invented port, data-path, or security problems.

Note on naming: the GitHub repository now resolves as
`meta/docusaurus` (the `facebook/docusaurus` name redirects);
`website/docusaurus.config.ts` still says `organizationName:
'facebook'`, `projectName: 'docusaurus'`. "Docusaurus" below is that
project.

## What Docusaurus is at the pinned release

Assessment pin: latest non-prerelease release **`v3.10.2`**
(2026-07-10; GitHub release publishes **zero assets**; codeload
source tarball 47,579,681 bytes, sha256
`6fde918d01211cff3857286b1a1463ce460307114e530f6aec550a8947857404`,
downloaded and inspected locally). The extracted tree is a
framework monorepo: 40 packages under `packages/`
(`@docusaurus/core`, `preset-classic`, theme/plugin packages,
`create-docusaurus`, …), the `website/` docs site, `examples/`
(`classic`, `classic-typescript`), and a 19,370-line Yarn 1
`yarn.lock` (883 KB). Root `package.json`: `packageManager:
yarn@1.22.22`, `postinstall: patch-package && yarn lock:update &&
yarn build:packages`. `.nvmrc` at the tag pins Node 22;
`@docusaurus/core@3.10.2` declares `engines.node >=20.0` and bin
`docusaurus: bin/docusaurus.mjs`. No `Dockerfile` or
`docker-compose` file exists anywhere in the extracted tree, and no
container image is published with the release. The `main` branch
already diverges (package versions `4.0.0`, pnpm workspace,
Node >=26.13 per `@docusaurus/core` engines and `.nvmrc` 26) — an
unreleased development line, strictly worse as a formula pin than
the tagged release. The README's installation instruction is the
whole product shape in one line: "Use the initialization CLI to
create your site: `npm init docusaurus@latest`".

## Evidence

### 1. The supported product is a scaffolded site the operator owns

The installation guide (`website/docs/installation.mdx` at the tag)
walks through `npx create-docusaurus@latest my-website classic`:
the wizard copies one of the `classic` / `classic-typescript`
templates (`packages/create-docusaurus/templates/`) into a new
operator-named directory with `docs/`, `blog/`, `src/`, and
`docusaurus.config.js`, and the operator then authors content,
picks plugins/themes, and sets `url`/`baseUrl` in that config. The
CLI in `@docusaurus/core` (`packages/docusaurus/src/commands/`) is
a set of project operations, every one taking a `siteDir` argument
defaulting to the operator's project: `start` (dev server),
`build` (emit the static tree), `serve` (preview the built tree of
that project on `localhost:3000` by default), `deploy`, `clear`,
`swizzle` (eject theme components into the operator's `src/`),
`write-translations`, `write-heading-ids`. There is no mode in which
the framework runs its own content: `serve` loads the site config
of the directory it is pointed at and serves *that* project's
`build/` output (`packages/docusaurus/src/commands/serve/serve.ts`).

Contrast the tap exemplars: `pgbackweb` is one Go binary,
`phanpy`/`mermaid-live-editor` are one fixed, finished static app
each whose pinned release this tap mirrors. Docusaurus's pinned
release `3.10.2` versions the *generator*; the artifact a user
actually deploys (their site) has no upstream version to pin, is
legitimately different for every operator, and is produced by
running the generator inside the operator's repo, not by installing
the generator into a keg. A `livecheck`-able, sha256-pinned formula
would be pinning the tool and implying the operator's future site
is version `3.10.2` by association.

### 2. Customization is the operator's repo, which a read-only keg cannot host

A Docusaurus site is customized by files in the scaffolded project,
not by environment variables:

- **Site identity and integrations are config-file code.**
  `docusaurus.config.js` carries `url`, `baseUrl`, `organizationName`,
  `projectName`, presets/plugins/themes (blog, docs, pages, sitemap,
  PWA, gtag, Algolia search, …), navbar/footer, and `customFields`.
  The deployment guide's own table makes `url`/`baseUrl` required
  per-deployment values — they bake into every emitted URL at build
  time and cannot be changed at runtime.
- **Content is the operator's markdown.** `docs/`, `blog/`, `src/pages/`
  (MDX/React), `static/` assets, and optional `versioned_docs/` are
  authored and committed in the operator's repository.
- **Upgrades are dependency bumps in the operator's repo.** The
  supported lifecycle is: edit content/config, `npm run build`,
  redeploy the new `build/` tree; framework upgrades are
  `package.json` dependency bumps (`@docusaurus/core`,
  `@docusaurus/preset-classic`, …) plus the generator's own
  versioning docs, then a rebuild. The readiness/invalidation
  lifecycle the `runtime-packaging-review` skill requires a formula
  to prove here belongs to the operator's git repo and build loop,
  not to a keg.

A formula could host that lifecycle only by inventing a writable
per-install site workspace (scaffold or clone the operator's repo,
first-run `npm install` over the network, `npm run build`, serve
the output, rebuild on change) — reimplementing `create-docusaurus`
plus a docs CI pipeline as a Homebrew first-use bootstrap. No
formula in this tap does that.

### 3. The only finished app in the tree is upstream's own docs site — a mirror, not the product

`website/` *is* buildable into a finished static site, and serving
it with the `phanpy` nginx pattern is mechanically precedented.
That is precisely why this section, not feasibility, decides the
verdict. What that site is, at the pinned tag
(`website/docusaurus.config.ts`):

- `url: 'https://docusaurus.io'` (line 179), `organizationName:
  'facebook'`, `projectName: 'docusaurus'` — the canonical public
  site is the upstream property itself, deployed by upstream to
  Netlify/Vercel (README deploy badges; `netlify:build:production`
  runs the Crowdin translation pipeline before `yarn build`).
- Content is Docusaurus's own documentation and blog: `docs/`,
  `versioned_docs/` (2.x through 3.10.2, ~15 MB), `blog/`,
  `community/`, plus extensive `_dogfooding/` test fixtures.
- Third-party backends are baked to upstream's accounts:
  `gtag.trackingID: ['G-E5CR2Q1NRE']` (line 599 — every visitor to a
  local mirror would report to upstream's Google Analytics
  property) and Algolia DocSearch `appId: 'X1Z85QJPUV'`,
  `indexName: 'docusaurus-2'` (lines 670–672 — local search would
  query upstream's index, which contains docusaurus.io's content,
  not the operator's).

Hosting that build answers a question nobody asked: issue 356 asks
for the tool that builds *a* documentation site ("focus on your
content and just write Markdown files"), not for a self-hosted copy
of docusaurus.io. The mirror would lag the canonical site by
construction (it only changes when someone rebuilds the formula),
diverge in `url`/`baseUrl` from every real deployment, and still
give the requester no way to publish their own pages — editing
content would mean forking upstream's `website/` and rebuilding a
formula. Honest difference from Backstage, restated: this is not a
security-vulnerable demo; it is a *useless* product for the
request — a stale duplicate of a public website, with upstream's
analytics/search identity baked in.

### 4. The source build does not fit the bottle builders

Every production path begins with the whole monorepo build — at
the tag, root `build` is `yarn build:packages && yarn
build:website`, where `build:packages` is `lerna run build
--no-private` over 40 packages, `postinstall` already runs
`patch-package && yarn lock:update && yarn build:packages` at
install time, and `build:website` then builds the full versioned
documentation site (every archived version under `versioned_docs/`,
all locales the config enables). The launch path is no smaller:
root `start` is `yarn build:packages && yarn start:website`.
Yarn 1 (not the tap's npm/pnpm hardened paths; the
`--maxsockets`/fetch-retry standard in `CONTRIBUTING.md` is written
for `npm ci`/`npm install` and does not cover `yarn install`), a
883 KB lockfile, native-adjacent bundler packages
(`docusaurus-bundler`, MDX loaders, image loaders), and a website
build over 15 MB of versioned docs sit poorly with the tap's
GitHub-hosted builders (`ubuntu-latest` / `macos-26` in
`.github/workflows/build-hosted.yml`, default 45-minute job
timeout; the longest existing formula budget is `cal-com`'s 180
minutes in `.github/upstream-pins.json`). This is a build-fit
mismatch stacked on the product-identity mismatch, not a flag to
tune: lowering the website build to "just the current version,
English only" (`build:fast`/`build:website:en` exist) would ship a
truncated mirror of §3, still not the requester's site.

The `main` branch does not rescue the build: it has moved to a
pnpm workspace requiring Node >=26.13 with unreleased `4.0.0`
packages — pinning that would bottle a moving development tree
instead of a release.

### 5. Partial subsets do not satisfy the request

- **`website/` static build served by nginx (phanpy pattern):**
  §3's stale mirror of docusaurus.io, with upstream's GA property
  and Algolia index baked in. Mechanically precedented, wrong
  product.
- **`create-docusaurus` / `@docusaurus/core` CLI only:** a
  scaffolding/build tool that operates on an external project
  directory whose own `node_modules` (preset, theme, plugins)
  provide the code it loads. Bottling the bin duplicates upstream's
  supported `npm init docusaurus@latest` / `npx
  create-docusaurus@latest` paths, needs a Node runtime dependency
  for a tool whose first act is a network install into the
  operator's directory, and gives the requester a generator with
  no site — in a tap whose three service-less formulae
  (`libosmos`, `nib`, `rocm-runtime`) are runtime libraries
  consumed by other formulae, not operator CLIs.
- **`examples/classic` template bottled:** the scaffold demo
  (sample `doc1.md`/`doc2.md`/`mdx.md`, welcome blog posts) served
  as if it were the product — the file-existence-test fake the
  Backstage assessment (§2) rejected.
- **A `docusaurus serve` wrapper:** `serve` serves the `build/`
  directory of the `siteDir` it is pointed at; with no operator
  project there is nothing to serve, and a `brew test` could only
  certify a stub the way it would for §3's mirror.
- **Framework libraries only:** 40 publishable npm packages, not a
  service; a formula wrapping them would have no executable
  contract, no service, and no test beyond `require()`.

## Port registry

No port was allocated. Live census verified at assessment time
against `main` and every open PR branch registry in
Heretek-AI/homebrew-tap: `main` runs 18001 gufo, 18003 gufo-ds41,
18005 project-maya, 18010 kyojin, 18011 hipfire, 18015 pgbackweb,
18016 whishper, 18017 bluesky-pds, 18018 mcaptcha, 18019 crawlab,
18020 cal-com, 18021 openregex (18022 internal), 18023 peergos,
18024 gamevault, 18025 yac-reader-library, 18026 fider, 18027
stump, 18028 photo-gallery, 18029 mermaid-live-editor, 18032
phanpy, 18033 mybibliotheca, 18036 lemmy, 18039 nutify, 18044
kanidm, 18045 prefetcharr, 18053 hickory-dns, 18054 photoview;
open PRs claim 18030 dasharr (#191; 18031 internal), 18034 icecast
(#197), 18035 rybbit (#199), 18040 keila (#207), 18041 claper
(#209), 18042 taggarr (#208), 18043 error-pages (#222), 18046
whisper-asr-webservice (#223), 18047 soularr (#224), 18049
stremio-service (#229), 18050 itop (#228), 18051 get-iplayer
(#227), 18052 redmine (#230). The first free tap-facing port at or
above 18055 is therefore **18055** — but no port is reserved here,
because there is no honest tap-facing service to point it at: the
operator's built site is content, not a keg artifact, and its
serving belongs to the installer path below (whose LXC-side port is
the operator's choice, not a tap registry entry). Reserving 18055
for a docs mirror would squat the chain's next slot on a
non-product.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 356 is a ProxmoxVE script that sets
up an LXC following upstream's own scaffold → build → host-static
path, because the deliverable is the operator's site repository:

1. **Provision the LXC:** Debian with Node >=20 (use the current
   LTS line; upstream's tag `.nvmrc` is 22), git, and nginx (or
   Caddy) for the serving step. No database, no application
   process to supervise beyond the static file server.
2. **Scaffold or clone the operator's site:** `npx
   create-docusaurus@latest my-site classic` (add `--typescript`
   for the TS template), or clone the operator's existing site
   repo. Set `url`/`baseUrl` in `docusaurus.config.js` to the
   public URL the LXC will serve (required build-time values per
   the deployment guide), remove upstream's sample
   gtag/Algolia/preset integrations or replace them with the
   operator's own IDs, and commit the content.
3. **Build:** `npm install && npm run build` inside the site repo;
   the static tree lands in `build/`. (For a quick local check,
   `npm run serve` previews that same tree on
   `http://localhost:3000/` — upstream positions it as a build
   test, not production hosting.)
4. **Serve the built tree (the tap's static-hosting pattern,
   applied to operator content):** point nginx at the operator's
   `build/` directory — a writable location such as
   `/srv/my-site/build`, *not* a read-only keg — with the
   `phanpy`/`mermaid-live-editor` launcher shape: loopback or
   LXC-address bind, index fallback consistent with the site's
   `trailingSlash` setting (upstream warns each static host
   behaves differently here), fronted by the operator's TLS
   reverse proxy. Content updates are `git pull && npm install &&
   npm run build` in the LXC (a rebuild hook or cron), then nginx
   serves the new tree atomically enough for a docs site.
5. **Skip the LXC entirely (upstream's documented alternatives):**
   `docusaurus deploy` publishes to GitHub Pages, and the standard
   static hosts (Netlify, Vercel, Render, Surge) build from the
   same repo with no server to maintain. For most documentation
   sites this is the honest default; the LXC path above is for
   operators who need the site on their own network.

Ongoing ownership is the part a bottle cannot do: the operator
keeps the site repo, bumps `@docusaurus/*` dependencies per
upstream versioning, and rebuilds/redistributes `build/` on every
content change. A ProxmoxVE script can bootstrap steps 1–4; it
cannot turn the resulting site into a versioned tap package,
because every operator's site legitimately diverges from every
other's.

## Recommendation

Keep issue 356 in Heretek-AI/ProxmoxVE as a ProxmoxVE LXC script
request using the upstream scaffold → build → host-static paths
above (`create-docusaurus` for a new site or clone of the
operator's repo; nginx/Caddy serving the built `build/` tree in
the LXC, or a managed static host), and do not add a Docusaurus
formula, standalone package, or port reservation to this tap.
Building one would require bottling a stale mirror of
docusaurus.io — upstream's content, analytics property, and search
index — as if it were the product, or inventing a writable
scaffold/author/build/rebuild lifecycle for a site that does not
exist until the operator writes it, on hosted runners the
monorepo website build does not fit.

The verdict would only change if upstream shipped a finished,
prefix-relocatable server artifact — a supported application (not
the `website/` docs site) whose content is configurable by
configuration alone (site directory and config supplied by the
operator, no code changes required), with no upstream-identifying
third-party integrations baked in and a bounded build (single app
lockfile, documented resources within hosted-runner limits). That
is not the `v3.10.2` design assessed here; Docusaurus's own docs
describe it as a generator that builds the operator's site and
leaves the hosting — and the content — to the operator.
