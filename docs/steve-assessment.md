# SteVe packaging assessment — BLOCKER (no formula)

Request: Heretek-AI/ProxmoxVE issue 353, "[Upstream request] SteVe"
(synced from community-scripts/ProxmoxVE discussion 8502). The issue
names no website or source repository; by its description verbatim
("SteVe is an opensource electric vehicle charging point manager
using the almost universal OCCP 1.6j protocol, avoiding owners to
subscribe to the 'necessary' propriety cloud" — *OCCP* is the
issue's typo for OCPP) and the discussion's Website field, the
product is **SteVe** ("Steckdosenverwaltung" — socket
administration), upstream `steve-community/steve`
(https://powerfill.io), an OCPP 1.2/1.5/1.6 charge-point management
system (CSMS) in Java (Spring Boot WAR), assessed at latest release
`steve-3.15.0` (2026-11-10). It is not a media/video tool of any
kind. The branch audited at assessment time
(`feat/steve-standalone`) was clean at `main` with no prior formula
or assessment work; this assessment fast-forwarded it to current
`main` (`772c6dd`, the prefetcharr merge) before writing.

Verdict: **BLOCKER — do not add a `Formula/steve.rb`, a
`pkg/packages.json` entry, or a service port.** SteVe's build is
coupled to a live production database in a way no Homebrew bottle
build here can reproduce: upstream runs Flyway migrations and then
jOOQ code generation *at build time* against the operator's
MySQL/MariaDB server (`generate-sources` phase, §2), publishes no
prebuilt artifact (§1), and — decisively — the resulting WAR
contains **zero migration SQL and no Flyway runtime at all**, so a
bottle built against any database would still hand operators an
artifact with no supported schema-creation path (§3). The tap's
bottle builders (`build-hosted.yml`: GitHub-hosted `ubuntu-latest`
and `macos-26`, no service containers, plus a weekly full-rebuild
cron) cannot run that build, which the tap's
`CONTRIBUTING.md` reproducibility contract ("The default install
path must be non-interactive and reproducible so `brew test-bot`
can build a bottle") forbids shipping around.

Two tempting grounds are explicitly *not* blockers, and are
recorded so the verdict rests on the real one: the runtime
loopback bind is genuine and was verified live (§5), and Java 25 /
an external MariaDB are both precedented in this tap (§6). No
formula was written, and no port was reserved.

## What SteVe is

SteVe is an open-source Central System (CSMS) for EV charge
points, in operation since 2013 (RWTH Aachen University origin;
now steve-community, GPL-3.0, ~1159 stars at assessment time).
Charge points speak OCPP 1.2S/J, 1.5S/J or 1.6J (including the 1.6
security extensions) to it over SOAP (`/steve/services/CentralSystemService`)
or JSON-over-WebSocket (`/steve/websocket/CentralSystemService`);
operators manage charge points, RFID/OCPP tags, users, charging
profiles, reservations and transactions in a Thymeleaf web UI at
`/steve/manager`. It is a single runnable WAR (embedded Jetty via
Spring Boot 4.1.2, `spring-boot-starter-webmvc`/`-jetty`,
`java.version = 25`, `pom.xml:7,11,42`) backed by an external
MySQL/MariaDB database — there is no embedded-database mode.
Powerfind/Powerfill's certified commercial backend reuses SteVe's
OCPP implementation, but that certification explicitly does not
cover standalone SteVe builds.

## Evidence

Citations are against the pinned `steve-3.15.0` tree (GitHub source
tarball sha256
`40b8f20c2d2f3b42e81ee8b8202b6f1faa705f43799f24ef607ea9c743b82fed`,
computed locally), its `pom.xml`, `src/main/resources/application-*.properties`,
`Dockerfile`/`docker-compose.yml` and CI workflow, plus two local
builds made at assessment time (§2, §5).

### 1. No prebuilt artifact exists to bottle

Release `steve-3.15.0` publishes **zero assets** (GitHub API);
every listed release (3.5.1–3.15.0) is likewise asset-free. The
`steve-community` org publishes no GHCR container packages
(verified via the packages API). Distribution is source-only:
`git clone` / tarball, edit
`src/main/resources/application-prod.properties`, then
`./mvnw package -Pprod,mariadb` and `java -jar target/steve.war`
(README installation steps 2–5). Docker Hub images named
`steve`/`ocpp-steve` (`rainmakers/steve`, `joehe/ocpp-steve-server`,
`lucho9903/steve-ocpp`, …) are third-party rebuilds, not upstream
artifacts, and upstream's own `Dockerfile` likewise builds from
source. Unlike Peergos — whose pinned release jar this tap bottles
verbatim (`Formula/peergos.rb:4,20-28`) — there is no upstream
binary to pin.

### 2. The build requires a live database (Flyway → jOOQ codegen)

Both code-generation steps run in the `generate-sources` phase
against a reachable MySQL/MariaDB (`pom.xml:269-330` Flyway,
`pom.xml:332-437` jOOQ; "Must be in the same phase as Jooq"):

- `flyway-maven-plugin:migrate` applies
  `src/main/resources/db/migration/V*.sql` to the database named
  by `${jdbcUrl}` / `${db.schema}` — i.e. it **creates the
  production schema during the build**.
- `jooq-codegen-maven-plugin:generate` then introspects that live
  schema over JDBC and generates the `jooq.steve.db.*` classes the
  application compiles against (`target/generated-sources/jooq`).
  The generated sources are **not committed** to git (no
  `jooq.steve.db` source exists in the tree), so there is no
  DB-free compilation path, no `-D…skip` route to a working WAR,
  and no DDL-file codegen mode configured.

The `db.*` coordinates themselves are read from
`application-${envName}.properties` by
`properties-maven-plugin` at the `initialize` phase — the build
machine's properties file selects the build database by design.
Upstream CI provisions MySQL 8.0/8.4 and MariaDB
10.6.25/10.11.16/11.4.10 service containers for exactly this
reason (`.github/workflows/main.yml` matrix), and upstream's
Dockerfile waits for the linked MariaDB (`dockerize -wait
tcp://mariadb:3306`) before packaging.

Verified locally at assessment time (Java 25.0.5.1 from
`openjdk@25`, `./mvnw -B -Dmaven.javadoc.skip=true -Pprod,mariadb clean package`):

- **Without a reachable database the build fails in
  `generate-sources`** (16.672 s):
  `Failed to execute goal org.flywaydb:flyway-maven-plugin:12.4.0:migrate (default) on project steve: … Unable to obtain connection from database (jdbc:mariadb://localhost:3306/stevedb?useSSL=false&serverTimezone=UTC) for user 'steve'`.
- **With an ephemeral MariaDB 11.4.14 (throwaway container) the
  identical build succeeds** (18.125 s, `BUILD SUCCESS`,
  `target/steve.war` 93.8M, jOOQ classes generated from the
  migrated schema).

### 3. The artifact carries no schema-creation path

This is the decisive incompatibility, independent of how a bottle
builder might obtain a database. Inspecting the locally built WAR:

- `jar tf` shows **0 `.sql` entries** — the `<resources>` model
  (`pom.xml:131-147`) ships only filtered
  `application.yml`/`application*.properties`/`logback-spring*.xml`
  plus `webapp/static/**`; `db/migration/*.sql` stays in the
  source tree.
- The WAR's `WEB-INF/lib` contains **no Flyway classes at all**
  (no `flyway` entry in `jar tf` output): Flyway is a Maven
  plugin dependency only, there is no `spring-boot-starter-flyway`
  dependency, and `application.yml` carries no `spring.flyway`
  configuration. At runtime nothing migrates anything.

Upstream's model is therefore *build against the production
database*: README steps 1–5 create the empty `stevedb` database,
point the build's `db.*` at it, build (Flyway creates the schema
as a side effect), then run the WAR. A Homebrew bottle — built
once by CI against whatever database the builder conjured, then
poured onto machines with their own MariaDB — would invert that
model and strand operators: the bottled WAR would run jOOQ SQL
against tables nobody created, with the migration SQL left behind
in the source tarball and only manual, out-of-order, history-table
(`schema_version`) application — a path upstream neither documents
nor tests — to create them. Shipping the SQL in the keg with
"apply these yourself" caveats (the `pgbackweb` goose pattern)
does not cure it: `pgbackweb`'s binary delegates migrations to a
declared runtime tool, whereas SteVe has no runtime migration
mechanism to delegate to, and the `B1_0_5` baseline + `V*` update
chain with `outOfOrder=true` is Flyway bookkeeping, not a
supported manual script sequence.

### 4. The bottle builders cannot run this build

`CONTRIBUTING.md` requires the default install path to be
"non-interactive and reproducible so `brew test-bot` can build a
bottle", and this tap builds bottles on GitHub-hosted
`ubuntu-latest` and `macos-26` runners
(`.github/workflows/build-hosted.yml`) with no database service
containers, on every formula-touching PR **and** in a weekly
all-formulae rebuild cron. A `steve.rb` whose `install` needs a
running MariaDB with a pre-created `stevedb`/`steve` account
would fail those builds deterministically — and a user-machine
`brew install --build-from-source` would fail the same way for
anyone without such a server, which is precisely the
non-reproducible default the contract rules out.

### 5. The runtime loopback path is genuine — verified, not the blocker

Fairness requires recording that the *runtime* side packages
cleanly, and was proven at assessment time. The prod profile
defaults to loopback already (`application-prod.properties`:
`server.host = 127.0.0.1`, `http.port = 8080`), and Spring Boot
command-line arguments override the baked values. Running the
locally built WAR with

```
java -jar target/steve.war --server.address=127.0.0.1 --server.port=18055
```

bound `[::ffff:127.0.0.1]:18055` only (`ss -tlnp`) and served the
sign-in page with HTTP 200 at
`http://127.0.0.1:18055/steve/manager/signin`
(`<title>SteVe - Steckdosenverwaltung`). The same override
mechanism can repoint `spring.datasource.*`, `steve.auth.*` and
the OCPP settings at runtime, so a launcher could require
operator-supplied database/UI credentials via the brew-services
env file (the `pgbackweb`/`redmine` pattern) instead of shipping
upstream's baked `steve`/`changeme` and `admin`/`1234` defaults
(both verified present in the built WAR's
`application-prod.properties`).

The honest caveat is semantic, not technical: charge points are
physical hardware that must *initiate* connections to
`ws://<host>:<port>/steve/websocket/CentralSystemService`. A
loopback-only service therefore needs the operator's
WebSocket-capable TLS reverse proxy (or LAN exposure decision) in
front — the same shape this tap already documents for
`bluesky-pds`, `gamevault` and `photoview`. That is a caveats
paragraph, not a blocker. The verdict rests on §§2–4.

### 6. Non-blockers recorded for a future attempt

- **Java 25**: Homebrew's `openjdk@25` (25.0.5.1 locally) satisfies
  `java.version = 25`; `Formula/peergos.rb:17,27-28,40` already
  precedents a Java-25 runtime wrapper pinned to the keg-only
  JDK, and brew's `maven` 3.10.3 exists for the build.
- **External database**: MySQL/MariaDB-only support is
  precedented (`pgbackweb` on external PostgreSQL, `redmine` on
  external PostgreSQL); a `depends_on`-free caveats contract
  (create `stevedb`, `steve` user, UTC server timezone) would be
  normal here — *if* the artifact could migrate its own schema.
- **License**: GPL-3.0-only is unambiguous in-tree
  (`LICENSE.txt`, `pom.xml` license block, GitHub `gpl-3.0`).
- **Single driver baked by Maven profile**: `-Pprod,mariadb`
  bakes the MariaDB JDBC URL/driver (`@databaseName@` filtering),
  so a formula would have to choose MariaDB (upstream's Compose
  default) and document MySQL servers as unsupported. Recorded
  as a design constraint, not a blocker.

### 7. Compounding warts

- **Network-built dependencies**: the pom resolves from Maven
  Central *and* JitPack, including on-demand-built artifacts
  (`com.github.steve-community.ocpp-jaxb:0.0.20`,
  `com.github.goekay:CompositeJKS:2.0` — the local build logged a
  JitPack checksum-validation warning for the latter). JitPack
  builds at fetch time are exactly what reproducible bottle
  builds should not depend on.
- **Build credentials baked into the artifact**: the built WAR
  embeds `db.password = changeme` / `auth.password = 1234` (§5);
  only the runtime-override launcher design above keeps that
  honest, and it cannot fix §3.
- **Logging outside `var/`**: the prod logback config writes
  `${user.home}/logs/steve.log` (observed live:
  `Log file location: /home/john/logs/steve.log`), not the tap's
  `var/log/<formula>.log` contract — fixable via logging
  properties, but another divergence a formula would own.

### 8. The ephemeral-database formula build — considered and rejected

The obvious workaround — `depends_on "mariadb" => :build`, init a
datadir under `buildpath`, start `mariadbd` on a scratch
socket/port during `install`, create `stevedb`/`steve`, run
Maven, stop the server — was considered and rejected:

1. It is unprecedented in this tap and fragile across the
   `ubuntu-latest` + `macos-26` bottle matrix and the weekly
   rebuild cron (sandboxed build trees, socket/port placement,
   server lifecycle around a failing Maven exit, JitPack/Central
   egress from §7).
2. It still does not produce a deployable bottle: the WAR built
   against the ephemeral database contains no migrations (§3),
   so the pour-time artifact cannot create its schema on the
   operator's real MariaDB. The hack buys a buildable keg that
   strands its users — worse than no formula.
3. Adding a MariaDB service to the shared bottle workflows for
   one formula would be workflow surgery outside any formula PR,
   and would still leave (2) untouched.

## Port registry

No port was allocated, because no formula is proposed. Live
registries were checked at assessment time via the GitHub API:
`main` plus every open PR branch (`bump-libosmos-0.30.0`,
`bump-nib-0.5.2`, `feat/claper-standalone`, `feat/dasharr-standalone`,
`feat/docker-transmission-op-standalone`, `feat/e2e-shadow-publish`,
`feat/error-pages-standalone`, `feat/get-iplayer-standalone`,
`feat/icecast-standalone`, `feat/itop-standalone`,
`feat/keila-standalone`, `feat/redmine-standalone`,
`feat/rybbit-analytics-standalone`, `feat/soularr-standalone`,
`feat/stremio-service-standalone`,
`feat/whisper-asr-webservice-standalone`). The chain above 18042
(taggarr) is: 18043 error-pages, 18044 kanidm (`main`), 18045
prefetcharr (`main`), 18046 whisper-asr-webservice, 18047 soularr,
18049 stremio-service, 18050 itop, 18051 get-iplayer, 18052
redmine, 18053 hickory-dns (`main`), 18054 photoview (`main`). The
first free port at or above 18055 is therefore **18055** (no
claimant and no mention on any live registry) — recorded for a
future formula attempt, but **not reserved** here: upstream's
supported listeners are the single HTTP/HTTPS connector
(`http.port` 8080 / container 8180, HTTPS 8443) carrying UI, SOAP
and WebSocket on one host:port, which maps to one loopback 18055
service cleanly *if* the §2–§4 build coupling is ever removed
upstream (§5).

## Supported installer alternative (ProxmoxVE, not Homebrew)

The correct vehicle for issue 353 is a ProxmoxVE LXC/VM installer
in Heretek-AI/ProxmoxVE, because upstream's own Compose deployment
is exactly the shape that satisfies the build-time database
coupling: the application image is built *inside* the Compose
network with MariaDB linked, so Flyway/jOOQ run against the real
database at image-build time and the schema persists in the
database volume. Concretely, following the Docker pattern already
used in ProxmoxVE (cf. `ct/docker.sh`):

1. Debian LXC/VM with Docker; clone `steve-community/steve` at
   the pinned tag `steve-3.15.0` (tarball sha256 above).
2. Edit `src/main/resources/application-docker.properties`
   (the file the `docker` Maven profile reads) before building:
   `db.ip`/`db.port`/`db.schema`/`db.user`/`db.password` matching
   the Compose `db` service environment (operator-chosen
   password in a `0600` env file, never the `changeme` default),
   a changed `auth.user`/`auth.password` for the web UI,
   `server.host` set to the address charge points will actually
   reach (the LXC's LAN IP, or `0.0.0.0` inside the container
   with the published port as the boundary), and `http.port`
   matching the Compose mapping (8180).
3. `docker compose up -d --build` — upstream
   `docker-compose.yml` runs `mariadb:10.11.16` (named
   `db-data` volume, `TZ: +00:00`, publishes 3306 — the installer
   should *not* publish 3306 to the LAN) and builds the app from
   the `Dockerfile` (`eclipse-temurin:25-jdk`, dockerize waits
   for `mariadb:3306`, then `mvnw package -Pdocker,mariadb`).
4. Register each charge point in the UI
   (`Data Management → Charge Points → Add`, ChargeBox ID), then
   point the hardware at
   `ws://<lxc-host>:8180/steve/websocket/CentralSystemService`
   (OCPP 1.6J/V16) or the SOAP service path for 1.2/1.5 units.
5. Front the published port with the operator's TLS reverse
   proxy (WebSocket-upgrade capable) for anything beyond the LAN,
   per upstream's HTTPS/keystore options; keep MariaDB
   unpublished and back up the `db-data` volume — it holds both
   the schema Flyway created at build time and all transaction
   history.

## Recommendation

Keep issue 353 in Heretek-AI/ProxmoxVE as a Docker-Compose
LXC/VM installer request using upstream's own
`docker-compose.yml`/`Dockerfile` at pinned tag `steve-3.15.0`
(MariaDB 10.11 service, `application-docker.properties` edited
for real credentials and a charger-reachable host, `db-data`
volume persistence), and do not add a SteVe formula, standalone
package, or port reservation to this tap. Building one today
would require either a live production database at bottle-build
time on runners that have none, or an ephemeral-database harness
producing a WAR that cannot create its own schema — in both
cases a bottle this tap could not reproduce weekly, for a product
whose supported deployment unit is the Compose stack upstream
already ships.

The verdict would only change if upstream removed the
build-database coupling: a pinned prebuilt WAR/jar release
asset, **or** runtime migrations (Flyway starter with the
migration SQL packaged in the WAR) plus a DB-independent build
(committed jOOQ generated sources or DDL-based codegen). With
either, a formula becomes straightforward — Java 25 wrapper
(peergos pattern), loopback service on the recorded 18055 via
`--server.address`/`--server.port`, MariaDB documented as an
external prerequisite with credentials supplied through the
brew-services env file (§5) — and this assessment should be
revisited then.
