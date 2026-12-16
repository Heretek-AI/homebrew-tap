# RoboSats packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 355, "[Upstream request] Robosats"
(synced from community-scripts/ProxmoxVE discussion 8527). The issue
names no website, repository, or install notes; its full description
is: "Let you buy bitcoin P2P. At today the only easy way to deploy
an instance is using Umbrel." The product is **RoboSats**, upstream
`RoboSats/robosats` (https://github.com/RoboSats/robosats), a
Tor-first, Lightning-escrowed peer-to-peer bitcoin exchange,
assessed at latest release `v0.8.9-alpha` (2026-12-04). The branch
audited at assessment time (`feat/robosats-standalone`) was clean,
fast-forwarded to `main` with no prior formula or assessment work
for this application.

Verdict: **BLOCKER — do not add a `Formula/robosats.rb`, a
`pkg/packages.json` entry, or a service port.** Issue 355 is
ambiguous between two different products sharing one name, and
neither reading has a genuine single-service loopback deployment
path this tap can bottle honestly:

1. **Coordinator** (run your own exchange instance): upstream's
   supported production deployment is a 15-plus-service Docker
   Compose stack (`RoboSats/robosats-deploy`) in which Django,
   PostgreSQL, Redis, Celery, nginx, Tor, Bitcoin Core and LND/CLN
   share Tor's network namespace, and the Lightning node must be a
   real, funded mainnet node (upstream federation rules: minimum
   6M sats capacity, minimum 3 channels, a direct channel to the
   DevFund node) whose wallet the coordinator spends from. A
   `brew services` unit cannot provide, fund, or test any of that,
   and operating a coordinator is a regulated, funds-at-risk,
   dispute-resolving operator role — not a home service.
2. **Client** (the Umbrel app the issue actually cites): upstream's
   sovereign-node client (`nodeapp/`) is an Alpine Docker image
   running nginx + socat + a Tor proxy container that serves the
   static frontend locally and proxies every API call over Tor to
   *existing public coordinators*. There is no headless server
   artifact to bottle — the `v0.8.9-alpha` release assets are
   desktop and Android client builds — and bottling the client
   would mean inventing an nginx/socat/Tor supervision lifecycle
   upstream defines only as container machinery.

No formula was written, and no port was reserved. Two tempting
grounds are explicitly *not* blockers and are recorded so the
verdict rests on the real ones: the license is clean AGPL-3.0
(GitHub SPDX `AGPL-3.0`), and Python/Django packaging per se is
precedented in this tap (`pgbackweb`). What blocks is the stack,
the funded external nodes, and the operator role (§§1–3).

## What RoboSats is

RoboSats is a simple and private way to exchange bitcoin for
national currencies: a buyer (Alice) publishes an order locked by
a Lightning hold-invoice bond (the maker bond), a seller (Bob)
takes it with a taker bond, posts the traded satoshis as a hold
invoice, the parties settle fiat over the in-app chat, and the
Lightning network releases the satoshis to Alice while returning
both bonds. Upstream's own terminology (`federation.md`) splits
the system in two, and the split is the whole assessment:

- **Coordinator** (aka Host): "The party in charge of allowing
  matchmaking and communication. Creates the invoices. Maintains
  the RoboSats backend and lightning infrastructure. Source of
  trust. Collects the trade revenue… Solves disputes."
- **Client**: the web/Android/desktop app end users run against
  any coordinator. The `nodeapp/` "client app for sovereign
  nodes (Umbrel, Citadel, Start9…)" serves that frontend from
  your own node and "redirects all API requests to RoboSats P2P
  market coordinator through your node's TOR proxy"; upstream
  says plainly it has "no special integration with your local
  lightning wallet (e.g. LND)".

A ProxmoxVE LXC request that says "deploy an instance… only easy
way is Umbrel" most plausibly means the client (that is what the
Umbrel app is). But community-scripts requests are also routinely
read as "self-host the server", so §1 assesses the coordinator
reading in full: even the server reading is a BLOCKER, and the
installer alternative below therefore offers both tracks with
their very different weights labelled.

## Evidence

Citations are against `RoboSats/robosats` `main` and release
`v0.8.9-alpha`, `RoboSats/robosats-deploy`, and the in-tree
`Dockerfile`, `docker-compose.yml`, `scripts/entrypoint.sh`,
`development/setup.md`, `federation.md`, `nodeapp/`, and
`.env-sample`, inspected via the GitHub API at assessment time.

### 1. The coordinator is a supervised multi-service stack, not a service

Upstream's production orchestration lives in
`RoboSats/robosats-deploy` (`compose/docker-compose.yml`). Its
services are: `tor`, `bitcoind`, `daphne`, `redis`, `robosats`,
`postgres`, `nginx`, `clean-orders`, `follow-invoices`,
`telegram-watcher`, `celery`, `celery-beat`, `blossom`, `relay`
(a strfry nostr relay) and `backup` — plus, via
`docker-compose.override-lnd.yml` or the CLN equivalent, `lnd`
(or `cln`), `thub` (ThunderHub), `lit` (Lightning Terminal) and
`lndg`. Nearly every service (all but Tor itself and the
`backup` job) runs with `network_mode: service:tor`: the whole
stack lives inside Tor's network namespace behind a hidden
service, which is the product's privacy design, not an accident
of the dev setup. The in-repo development compose
(`RoboSats/robosats/docker-compose.yml`, 249 lines) is the same
shape with build-from-source containers: backend Django
(`manage.py runserver 0.0.0.0:8000`), `clean-orders`,
`follow-invoices`, `telegram-watcher`, Celery worker and beat,
PostgreSQL 14.2, Redis 6.2.6, Tor, I2P, strfry, LND, CLN and
Bitcoin Core. Upstream's setup guide opens the full-stack
section: "Running the full stack is not easy, since RoboSats
needs of many services."

The coordinator image itself (`Dockerfile`, `python:3.13.14-slim`
plus `libsecp256k1-dev`, `libpq-dev`, build tools, gRPC codegen
via `scripts/generate_grpc.sh` for the LND/CLN APIs) rewrites its
own tree on every start: `scripts/entrypoint.sh` runs
`manage.py migrate`, `collectstatic`, and copies freshly
generated pb2/gRPC files over the attached volume before exec-ing
the command. Behind nginx the entrypoint set is at least three
long-running processes (gunicorn/Daphne web, Celery worker +
beat, and the `clean_orders` / `follow_invoices` /
telegram-watcher management commands) plus PostgreSQL, Redis,
Bitcoin Core, an LN node and Tor.

A `brew services` block starts one process under the user's
service manager. Bottling this honestly would require a generated
launcher reimplementing the entrypoint lifecycle (migrations,
static collection, gRPC generation into a writable app tree) *and*
a supervisor for a dozen children — with the lock, readiness and
secret-redaction lifecycle the `runtime-packaging-review` skill
requires proven by tests — for a funds-holding topology upstream
defines only in Compose. That is the invented-supervisor pattern
the Saleor, Shuffle, Ever Gauzy and M3U Editor assessments
(`docs/saleor-assessment.md` and siblings) already rejected;
RoboSats adds real money to it (§2). Note also the tap precedent
for the innermost dependency: Tor on its own was assessed here as
a BLOCKER (`docs/tor-node-assessment.md`); a coordinator formula
would embed that rejected shape as the network namespace owner
for every service.

### 2. The coordinator needs funded mainnet Bitcoin/Lightning nodes a bottle cannot supply or test

The coordinator does not merely *talk to* a Lightning node; it
spends from one. `.env-sample` (18 variables) wires
`LNVENDOR`, `LND_DIR`, `MACAROON_PATH`, `LND_GRPC_HOST` /
`CLN_GRPC_HOST` + `CLN_GRPC_HOLD_HOST`, `AUTO_UNLOCK_PWD`, and the
PostgreSQL/Redis endpoints, with the macaroon granting invoice
creation/settlement, hold-invoice, channel-balance and payment
RPCs (upstream's restricted-macaroon recipe in
`development/setup.md` bakes 14 method URIs; it still
"authorizes operations involving the coordinator's Lightning
wallet, invoices and payments"). First run is a manual ceremony:
LND starts in a restart loop until an operator creates and funds
a wallet on the host (`lncli create`, uncomment the
auto-unlock password file, restart) — lifecycle upstream defines
only inside containers.

Federation admission makes the funding concrete: before
production "your LN node should have: minimum of a total 6M sats
capacity; minimum 3 channels; a direct channel of any size to
robosats devfund node", and the operator duties are to "keep a
well maintained LN node (Note: Sats at risk, Lightning and the
RoboSats backend are not hack proof)", resolve user disputes,
maintain jurisdiction compliance and top OpSec. `federation.md`
is explicit that a coordinator "expose[s] to the public many of
the critical functionality of your node (e.g., create invoice,
pay invoices, send Sats onchain, etc)".

No `brew test` can create a funded mainnet wallet, open three
channels, or settle disputes; a test that stubs all of that
proves only that Django imports. A testnet/regtest variant would
be a second, invented deployment (testnet Bitcoin Core + testnet
LND + faucet-funded channels) that upstream's production compose
does not define — the deploy repo's `lndtn`/`clntn` env flavours
exist precisely as separate Compose environments, not as a
single-binary mode. And unlike `pgbackweb`, where the external
PostgreSQL is a commodity operator dependency served by its own
formula, here the external dependency is the operator's wallet:
shipping a service whose documented first step is "fund my
Lightning node and accept dispute liability" is not a Homebrew
formula, it is a custody business. This tap has no
bitcoin/lnd/cln formula precedent to lean on (no such formula
exists in `Formula/`).

### 3. The Umbrel reading is a Docker client image, and the releases are client apps

The path issue 355 actually cites — "the only easy way to deploy
an instance is using Umbrel" — is the `nodeapp/` sovereign-node
client. Its `Dockerfile` is Alpine with nginx, socat and openssl
added by `apk`; its `robosats-client.sh` launches socat forwards
exposing each coordinator's `.onion` API over HTTP on localhost
through the Tor SOCKS proxy, and nginx serves the static
frontend (with TLS from a self-signed certificate "generated
automatically on the first start") on port 12596 behind a
`tor` service — the example orchestration
(`nodeapp/docker-compose-example.yml`) is exactly two services:
`recksato/robosats-client` and Tor, with `12596:12596` published.

Release `v0.8.9-alpha` (the latest at assessment time) publishes
14 assets and none of them is a server package: desktop client
zips for Linux/macOS/Windows (206–455 MB, signed) and Android
APKs. There is no Linux tarball, binary, or OCI-pinned server
artifact a bottle could pin — upstream's coordinator and client
images on Docker Hub (`recksato/robosats`,
`recksato/robosats-client`) are the artifacts, matching
`federation.md` ("The easiest way to run a RoboSats coordinator
is by using our Docker image releases… there are no more guides
at the moment") and its pointer to `RoboSats/robosats-deploy`
for "a well-tested docker-compose orchestration".

Bottling the client would still mean inventing the supervisor:
nginx config templating per coordinator, socat forwards through
a Tor SOCKS proxy the formula would also have to run, first-start
certificate generation, and a LAN-facing HTTPS listener — to
proxy a static frontend to *other people's* coordinators. The
tap contract is a loopback `127.0.0.1` service on a reserved
18000–18099 port (CONTRIBUTING.md, "Unique service ports"); the
client's product shape is a LAN/VPN-reachable app on 12596 whose
whole purpose is replacing Tor Browser with a local Tor proxy.
Rewriting it loopback-only behind the operator's reverse proxy
is possible in principle (loopback-only precedents exist), but
it remains a reimplementation of container machinery for a
frontend proxy, not a configuration of an upstream server.

### 4. What is *not* a blocker

Fairness, as in sibling assessments: the license is
AGPL-3.0-only with no contradiction found in-tree (the Docker
images carry no competing license field that was found);
Python 3.13 and the Django dependency closure are ordinary
source-build material, and `libsecp256k1` is available in
Homebrew; an operator-supplied PostgreSQL is precedented
(`pgbackweb`); and connecting to an *external* LND/CLN could in
isolation resemble an external-runtime caveat. None of that
rescues §§1–3: the blockers are the supervised stack, the funded
wallet + operator liability, and (client reading) the absent
server artifact. Recording this so a future revisit does not
re-litigate licensing or interpreter availability.

## Port registry

No port was allocated, because no formula is proposed. Live
registries were checked at assessment time against `main` and
every open PR branch in Heretek-AI/homebrew-tap. `main` tops out
at 18053 (`hickory-dns`) and 18054 (`photoview`), with 18044
(`kanidm`) and 18045 (`prefetcharr`, merged PR #226) below them.
Open branches hold: 18040 `keila` (#207), 18041 `claper` (#209),
18042 `taggarr` (#208), 18043 `error-pages` (#222), 18046
`whisper-asr-webservice` (#223), 18047 `soularr` (#224), 18048
`gamehub-backlog` (#239), 18049 `stremio-service` (#229), 18050
`itop` (#228), 18051 `get-iplayer` (#227), 18052 `redmine`
(#230) — and **18055 `lightrag` (#241)**, whose branch registry
now claims 18055 as a pushed reservation. Several sibling docs
PRs (#231, #234, #240) named 18055 as the first free port and
explicitly candidate-not-reserved before #241; that was true when
they were written and is stale now. Re-censused live (main plus
every open-PR diff grepped for 18056–18065 claims: none), the
first free tap-facing port at or above 18055 is therefore
**18056** — recorded here for any future formula attempt, but
**not reserved**: neither upstream listener shape maps onto it
(coordinator: hidden-service-only behind Tor, API reachable only
inside the Tor namespace / via nginx `.onion`; client:
12596/HTTPS + Tor SOCKS 9050), and no formula is proposed to
claim it.

## Supported installer alternative (ProxmoxVE, not Homebrew)

The correct vehicle for issue 355 is a ProxmoxVE installer in
Heretek-AI/ProxmoxVE following the Docker pattern already used
there (cf. `ct/docker.sh`, `install/gluetun-install.sh`; no
robosats installer exists yet), offering the two tracks upstream
actually ships — labelled honestly, because they are not the
same commitment:

1. **Client (the Umbrel-equivalent; default).** Debian LXC/VM
   with Docker, upstream's `nodeapp/docker-compose-example.yml`
   shape pinned by digest (not the example's floating
   `recksato/robosats-client:latest`): `robosats-client` +
   `tor` services, `TOR_PROXY_IP`/`TOR_PROXY_PORT` env, `./ssl`
   volume for the first-start self-signed certificate, port
   12596 published for LAN/VPN use, healthcheck on the client's
   `/selfhosted` endpoint as the image defines it. State what
   this is in the installer output: a local frontend that
   proxies to public coordinators over Tor — no wallet, no
   custody, nothing to fund.
2. **Coordinator (operator role; explicit opt-in with
   warnings).** A VM (not an unprivileged LXC: Bitcoin Core,
   LND/CLN, a Tor hidden service and a funded wallet want real
   isolation and storage) running `RoboSats/robosats-deploy`'s
   compose orchestration with the `lndmn` (mainnet LND) env
   flavour by default — `clntn`/`lndtn` testnet flavours only
   behind an explicit testnet flag — services pinned by the
   digests the compose file already carries
   (`recksato/robosats:${ROBOSATS_TAG}` etc., operator-bumped),
   Tor hidden-service config, `0600` `.env`/`compose.env`/
   `robosats.env` files holding the restricted-macaroon and
   Postgres secrets (never committed, never logged), the
   `backup` service's scheduled backups, and a pre-flight that
   refuses to start trading until the LN node meets federation
   minimums (≥6M sats, ≥3 channels). The installer must surface
   upstream's own framing before offering this track: the
   operator creates/settles invoices from their node, resolves
   disputes, and is responsible for their jurisdiction's rules;
   "Sats at risk". Front clearnet access, if any, with the
   operator's own TLS reverse proxy per upstream's nginx
   variants; the `.onion` hidden service is the supported
   public endpoint.

Either track keeps issue 355 in Heretek-AI/ProxmoxVE as a
Docker-pattern installer request; the tap-side answer is this
assessment.

## Recommendation

Keep issue 355 in Heretek-AI/ProxmoxVE as a Docker-pattern
LXC/VM installer request (client track by default per the
Umbrel wording; coordinator track only as a warned opt-in on a
VM), and do not add a RoboSats formula, standalone package, or
port reservation to this tap. Building one would require
reimplementing a 15-service Compose orchestration — Tor network
namespace, Bitcoin Core, funded LND/CLN wallet behind a
restricted macaroon, PostgreSQL, Redis, Celery and three
management-command workers — as generated shell under
`brew services`, or (client reading) inventing nginx/socat/Tor
supervision for a frontend proxy whose releases are desktop/
Android apps. Neither is a bottleable single service, and the
coordinator variant additionally makes the installing user a
funds-holding exchange operator, which no formula test can
honestly exercise.

The verdict would only change if upstream shipped a supported
non-Docker production deployment: a pinned server artifact
whose runtime lifecycle (migrations, static collection, worker
supervision, wallet connection) is defined outside Compose/
container entrypoints, with Bitcoin/Lightning endpoints as
operator configuration (not bundled funded nodes), loopback- or
hidden-service-bindable listeners documented for single-host
installs, and a regtest/testnet mode a formula test could run
end-to-end without mainnet funds. That is not the
`v0.8.9-alpha` / `robosats-deploy` design assessed here.
