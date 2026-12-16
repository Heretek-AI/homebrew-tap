# Spotify Backstage packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 313, "[Upstream request] Spotify
Backstage" (synced from community-scripts/ProxmoxVE discussion 6896,
1 upvote). The issue names no website or source repository; the
product it describes is **Backstage**, upstream
`backstage/backstage`, https://backstage.io — Apache-2.0, created by
Spotify and now a CNCF incubation project. The brief's shape guess
(Node platform + database) is correct as far as it goes, but it
misses the decisive fact: Backstage is not a server product upstream
ships, it is a framework for building your own portal.

Verdict: **BLOCKER — do not add a `Formula/spotify-backstage.rb` (or
`Formula/backstage.rb`), a `pkg/packages.json` entry, or a service
port.** Upstream's own upgrade guide says it plainly: "Backstage is
more of a library than an application or service; similar to
`create-react-app`, the `@backstage/create-app` tool gives you a
starting point that's meant to be evolved"
(`docs/getting-started/keeping-backstage-updated.md` at the pinned
tag). The supported unit of deployment is a *new app scaffolded by
the operator* (`npx @backstage/create-app@latest`), then customized
in code (auth sign-in page, backend plugin list, catalog locations,
integrations), built into that operator's own Docker image, and run
against an external PostgreSQL behind an HTTPS entry point
(`docs/golden-path/deployment/004-deploying.md`). The only runnable
app inside the upstream repo is its `example-app`/`example-backend`
demo: guest-only auth with the default auth policy explicitly
disabled, demo catalog files, and example integration tokens. A
formula bottling that demo would ship a fake portal; a formula
bottling the framework would have to invent the operator's app
workspace, first-run `yarn install`/`tsc`/build lifecycle, and
upgrade-by-codemod process inside a read-only keg. On top of that,
the full-monorepo build (85 `packages/` + 162 `plugins/`, 4,047
lockfile resolutions, upstream scripts budgeting an 8 GB Node heap
for `tsc` alone, 20 GB disk / 6 GB RAM documented for the far
smaller scaffolded app) does not fit the tap's hosted bottle
builders. No formula was written.

What is *not* the blocker, stated honestly so the map is accurate:
the mechanics that doomed some other assessments are fine here.
Production Backstage is a single Node process (the app-backend
plugin serves the built frontend from the backend port), its listen
port and public base URLs are YAML configuration, and external
PostgreSQL is precedented in this tap (`cal-com`, `fider`,
`pgbackweb`). The verdict rests on product identity (§§1–3) and
build fit (§4), not on invented port or data-path problems.

## What Backstage is at the pinned release

Assessment pin: latest non-prerelease release **`v1.58.0`**
(2026-12-15; source tarball 198.7 MB, sha256
`6c683647e297422e890cb628f69be1c77951ccb7dad1252bb37f84740e21de32`,
downloaded and inspected locally; extracted tree 317 MB). The GitHub
release publishes **zero assets** — there is no upstream binary,
tarball-of-binaries, or container image to bottle, only the
framework source (85 packages under `packages/`, 162 under
`plugins/`, a 46,617-line `yarn.lock` with 4,047 resolutions) and,
inside it, the example app. Root `package.json`: `engines.node`
`^24.15.0 || ^26.13.0`, `packageManager: yarn@4.18.1` (Yarn Berry,
`nodeLinker: node-modules`), workspaces `packages/*` + `plugins/*`.
The README headline is "Backstage is an open source framework for
building developer portals", and the getting-started guide is
titled, without euphemism, "How to create your own Backstage
customizable app".

## Evidence

### 1. The supported product is a scaffolded app the operator owns

`docs/getting-started/index.md` ("Standalone Installation") walks
through `npx @backstage/create-app@latest`: an interactive wizard
prompts for the application name, generates a new directory
(`app-config.yaml`, `packages/app`, `packages/backend`), fetches a
seed `yarn.lock`, then runs `yarn install` and `yarn tsc` inside
that new tree. It warns in the same breath that the result "is not
a production-ready installation, and it does not contain information
specific to your organization until you set up integrations with
your specific data sources". Prerequisites for even this demo
path: 20 GB disk, 6 GB memory, a GNU build environment
(`make`/`build-essential` or Xcode CLT), Docker, git,
`curl`/`wget`, Node 24/26 via nvm, Yarn 4, and ports 3000 + 7007
open. The production path (`docs/golden-path/deployment/`) starts
from "You have a Docker image, a database, and authentication
configured" — i.e. an image built from *your* repository
(`yarn install && yarn tsc && yarn build:backend`, then
`docker build -f packages/backend/Dockerfile` on the host; the
Dockerfile packages the resulting `skeleton.tar.gz`/`bundle.tar.gz`
with production dependencies via `yarn workspaces focus --all
--production`) — pushed to a registry and deployed to Kubernetes,
ECS/Fargate, Cloud Run, Container Apps, a traditional VM, or
Docker Compose for small proofs of concept, typically as multiple
replicas behind a load balancer with `app.baseUrl`/
`backend.baseUrl` set to the public HTTPS URL.

Contrast the tap exemplars: `pgbackweb` is one Go binary,
`cal-com` is one fixed Next.js standalone server, `bluesky-pds` is
one fixed `service/` entrypoint — each a finished product whose
pinned release this tap can mirror. Backstage's pinned "release"
is a library release line (every `@backstage/*` package versioned
together monthly); there is no corresponding finished portal to
pin. A `livecheck`-able, sha256-pinned formula would be pinning
the framework and calling the operator's future app version
`1.58.0` by association.

### 2. Customization is code changes, which a read-only keg cannot host

A Backstage portal is customized by editing the scaffolded source,
not by setting environment variables:

- **Auth is code.** The authentication guide has the operator add
  packages (`yarn --cwd packages/app add @backstage/core-plugin-api
  @backstage/plugin-app-react`), then edit `packages/app/src/App.tsx`
  to insert a `SignInPageBlueprint` loader for their OAuth
  provider, and wire the matching backend auth module. The shipped
  default is only the guest sign-in resolver, which "makes all
  users share a single 'guest' identity and is only intended as a
  minimum requirement to quickly get up and running".
- **Plugins are code.** `packages/backend/src/index.ts` statically
  imports its plugin set (`backend.add(import('@backstage/plugin-…'))`
  for auth, catalog, scaffolder, search, techdocs, kubernetes,
  notifications, signals, and more — 46 backend dependencies in all,
  55 frontend dependencies in the example app). Adding/removing a
  plugin means editing these imports and re-running the build.
- **Upgrades are code changes in the operator's repo.**
  `keeping-backstage-updated.md`: bump with
  `yarn backstage-cli versions:bump` in your app, manually follow
  create-app template changes (your scaffolded `app`/`backend`
  packages "won't automatically get these template updates"), then
  apply versioned codemods. The upgrade lifecycle the
  `runtime-packaging-review` skill requires a formula to prove —
  readiness, invalidation on mutation, repair — here belongs to
  the operator's fork, not to a keg.

Shipping the example app instead does not dodge this; it changes
the product to a demo. The repo's own `app-config.yaml` is titled
"Backstage Example App" (`example-app` 0.0.42 / `example-backend`
0.0.57 in their `package.json` files), sets
`backend.auth.dangerouslyDisableDefaultAuthPolicy: true` alongside
the allow-all permission module and the guest provider, loads demo
catalog locations by repo-relative path
(`../catalog-model/examples/all.yaml`, the techdocs example
component, the scaffolder sample templates), and references a
dozen integration tokens (`${GITHUB_TOKEN}`, `${GITLAB_TOKEN}`,
Azure, AWS S3, PagerDuty proxy, …). Bottled as-is, the service
would present a shared guest identity with permissions wide open
over somebody else's demo catalog — the file-existence-test fake
the ever-gauzy/sim-studio assessments warn against, with a
security veneer problem on top. Making it honest would require
inventing a writable per-install app workspace (scaffold or copy,
first-run `yarn install` over the network, `tsc`, backend bundle
build, lock/readiness semantics, upgrade invalidation) — i.e.
reimplementing `create-app` plus the dev loop as a Homebrew
first-use bootstrap. No formula in this tap does that, and the
runtime-packaging-review skill is explicit that generated-runtime
lifecycles must be proven, not assumed.

### 3. The database/deployment shape adds a stack beyond the process

Production data lives in PostgreSQL; the demo's
`client: embedded-postgres` is explicitly ephemeral ("each new
`yarn start` session starts with an empty database", requires a
non-root-native binary + `postinstall` script) and the production
guide's whole point is configuring a dedicated server "so your
data persists across deployments" (`client: pg` with
`POSTGRES_HOST/PORT/USER/PASSWORD` in `app-config.production.yaml`,
which otherwise adds only that one block). External PostgreSQL
alone is precedented and not the blocker — but upstream's own
dockerized reference stack (`docker-compose.deps.yml` +
`app-config.docker.yaml`) surrounds the process with more:
PostgreSQL 17.12 on 5432, Redis 8.2.1-alpine cache on 6379
(`cache.store: redis`), and OpenSearch 2.19.8 on 9200/9600
(`search.elasticsearch.provider: opensearch`, published
`admin`/`admin` credentials in the sample). TechDocs generation in
the example config runs `generator.runIn: 'docker'` with a local
publisher, and the backend Dockerfile apt-installs
`libsqlite3-dev python3 python3-pip python3-venv build-essential`
and pip-installs `mkdocs-techdocs-core==1.1.7` into `/opt/venv` —
system packages and a Python venv lifecycle are not bottleable
from a user keg. A minimal external-PostgreSQL-only subset is
mechanically constructible; it is also §2's demo with a real
database, still missing the operator's auth, plugins, and catalog
that make it a portal. The dev shape compounds this: `yarn start`
runs frontend (3000, dev server) and backend (7007) as two
processes with CORS pinned to `http://localhost:3000`, while the
production shape folds the frontend into the backend on 7007 —
either way the public `baseUrl` pair (3000/7007, or the single
public URL behind a proxy) must agree with the OAuth callback URLs
baked into the operator's auth provider registration. There is no
upstream-supported "one loopback port, no code changes" deployment
to bottle.

### 4. The source build does not fit the bottle builders

Every production path begins the same way (`packages/backend/Dockerfile`
header, golden-path Docker guide): on the host, with the same Node
major as the `node:24-trixie-slim` runtime image (mismatched
versions "break native modules"; `better-sqlite3` is a native addon
in the closure),

```shell
yarn install
yarn tsc
yarn build:backend
```

over the whole monorepo. Upstream budgets the typecheck alone at
`NODE_OPTIONS=--max-old-space-size=8192` (root `tsc` and
`build:api-reports` scripts), the lockfile carries 4,047
resolutions across 85 framework packages and 162 plugins, and the
standalone-app guide's floor — for the much smaller scaffolded app,
before any operator plugins — is 20 GB of disk and 6 GB of RAM.
The tap's bottle builders are GitHub-hosted `ubuntu-latest` /
`macos-26` runners (`.github/workflows/build-hosted.yml`) and the
longest existing formula timeout is 180 minutes (`cal-com` in
`.github/upstream-pins.json`). Lowering the 8 GB heap until the
monorepo `tsc` fits a hosted runner would be an unproven change to
upstream's documented build, risking OOM-killed or truncated
bundles — and a completed build would still only produce §2's
example portal. This is a build-contract mismatch stacked on a
product-identity mismatch, not a flag to tune. (Cal.com clears
this bar because upstream ships one fixed app with a Dockerfile
builder stage that produces a standalone server in one bounded
build; Backstage ships a framework whose buildable app is created
per-operator at scaffold time.)

### 5. Partial subsets do not satisfy the request

- **Example app + example backend, bottled:** the §2 demo —
  guest auth, disabled default auth policy, allow-all permissions,
  demo catalog, unset integration tokens. It would start and
  render pages, which is precisely what makes it a fake.
- **`@backstage/create-app` only:** a scaffolding CLI, not a
  portal. Bottling the wizard (interactive name prompt, unpinned
  `@latest` fetch, network `yarn install` into a user-chosen
  directory) gives the requester a project generator in a tap
  whose contract is pinned, non-interactive, bottleable defaults.
- **Backend only / frontend only:** the frontend is served by the
  backend's app-backend plugin from the built app package; either
  half alone is not the developer portal issue 313 asks for.
- **Framework libraries only:** publishable npm packages, not a
  service; a Homebrew formula wrapping them would have no
  executable, no service, and no test beyond `require()`.

## Port registry

No port was allocated. Live registry (`scripts/port_registry.json`)
verified at assessment time against `main` and every open PR
branch: 18001 gufo, 18003 gufo-ds41, 18005 project-maya, 18010
kyojin, 18011 hipfire, 18015 pgbackweb, 18016 whishper, 18017
bluesky-pds, 18018 mcaptcha, 18019 crawlab, 18020 cal-com, 18021
openregex (18022 its internal backend), 18023 peergos, 18024
gamevault (PR #175), 18025 yac-reader-library (#181), 18026 fider,
18027 stump, 18028 photo-gallery (merged from PR #184 during this
assessment), 18029 mermaid-live-editor
(#185), 18030 dasharr (#191; 18031 its internal backend), 18032
phanpy (#198), 18033 mybibliotheca (#206), 18034 icecast (#197),
18035 rybbit (#199; 18037/18038 internal), 18036 lemmy, 18039
nutify, 18040 keila (#207), 18041 claper (#209), 18042 taggarr
(#208), 18044 kanidm, 18053 hickory-dns, 18054 photoview (#187).
The next free sequential tap-facing port would be **18043** — but
no port is reserved here because no formula is proposed:
Backstage's loopback mechanics (`backend.listen.port` in YAML)
could be pointed at any reserved port, yet there is no honest
single tap-facing service to point it at without §2's operator
code. Reserving 18043 for a demo bundle would squat the chain's
next slot on a non-product.

## Supported installer alternatives (ProxmoxVE, not Homebrew)

The correct vehicle for issue 313 is a ProxmoxVE script that sets
up a VM/LXC following upstream's own supported paths, because the
deliverable is the operator's forked Backstage app repo:

1. **Evaluate the demo (upstream quick-start):** Debian VM/LXC
   with Node 24/26 (nvm), Yarn 4 (`corepack enable`), Docker, git,
   and a GNU build toolchain; `npx @backstage/create-app@latest`,
   name the app, `yarn start`. Frontend on 3000, backend on 7007,
   ephemeral embedded PostgreSQL, guest sign-in, demo catalog.
   Upstream is explicit this "is not a production-ready
   installation" — suitable for a look, not for real data. Budget
   upstream's stated 20 GB disk / 6 GB RAM floor.
2. **Production on a VM/LXC (upstream Docker path):** create the
   app as above, configure the auth provider (code + OAuth app)
   and catalog providers/integrations, provision PostgreSQL
   (container, VM, or managed; `POSTGRES_*` env per
   `app-config.production.yaml`), then host-build the image —
   `yarn install && yarn tsc && yarn build:backend &&
   docker build -f packages/backend/Dockerfile` — and run it as
   upstream's `CMD` does (`node packages/backend --config
   app-config.yaml --config app-config.production.yaml`), behind
   an HTTPS reverse proxy/LB exposing 7007 with `app.baseUrl` /
   `backend.baseUrl` set to the public URL. For local deps,
   `docker compose -f docker-compose.deps.yml up` adds PostgreSQL,
   Redis, and OpenSearch with `app-config.docker.yaml` (change
   the published `postgres`/`admin` sample passwords first).
3. **Kubernetes / managed container platforms:** upstream's
   reference path is Kubernetes (`docs/deployment/k8s.md`:
   namespace, secrets, deployment, service, in-cluster
   PostgreSQL), with ECS/Fargate, Cloud Run, and Container Apps
   as documented alternatives, and a traditional VM running the
   Node bundle behind a reverse proxy for non-container setups.
   Multiple replicas against one PostgreSQL are the documented
   scaling shape.
4. **Ongoing ownership (the part a bottle cannot do):** the
   operator keeps the scaffolded repo, bumps the framework with
   `yarn backstage-cli versions:bump`, applies template diffs and
   codemods per release, and rebuilds/redeploys their image. A
   ProxmoxVE script can bootstrap steps 1–2; it cannot turn the
   resulting fork into a versioned tap package, because every
   user's portal legitimately diverges from every other's.

## Recommendation

Keep issue 313 in Heretek-AI/ProxmoxVE as a ProxmoxVE VM/LXC script
request using the upstream scaffold-and-build paths above
(create-app for evaluation; operator-owned repo + Docker image +
external PostgreSQL + configured auth for production), and do not
add a Backstage formula, standalone package, or port reservation
to this tap. Building one would require bottling the example demo
as if it were the product — guest identity, disabled auth policy,
demo catalog — or inventing a writable scaffold/build/upgrade
lifecycle for an app that does not exist until the operator
creates it, on hosted runners the monorepo build does not fit.

The verdict would only change if upstream shipped a finished,
prefix-relocatable server artifact — a supported portal
application (not `example-app`) with configurable data/config
paths, a real auth provider selectable by configuration alone, no
operator code changes required, and a bounded build (single app
lockfile, documented heap/disk within hosted-runner limits). That
is not the `v1.58.0` design assessed here; Backstage's own docs
describe it as a library with which operators build that artifact
themselves.
