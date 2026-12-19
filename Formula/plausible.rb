class Plausible < Formula
  desc "Lightweight, privacy-friendly web analytics (Plausible Community Edition)"
  homepage "https://github.com/plausible/analytics"
  url "https://github.com/plausible/analytics/archive/refs/tags/v3.2.2.tar.gz"
  sha256 "fe3a7331cdf30997061e1e9d5014a26ad139378e1545f7a9329cc1b845ce8b5d"
  license "AGPL-3.0-or-later"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream publishes no release binaries for v3.2.2 (the release
  # carries no assets; distribution is the ghcr.io/plausible/
  # community-edition Docker image or a source build). This formula
  # mirrors the upstream Dockerfile builder stage from the pinned
  # source tarball: upstream's builder image pins Elixir 1.19.4 on
  # Erlang/OTP 27, so the formula stages the official Elixir 1.19.4
  # OTP-27 zip resource alongside homebrew-core erlang@27 (core's elixir
  # is 1.20+ and incompatible with OTP 27; OTP 29 breaks the pinned x509
  # dependency). MIX_ENV=ce, mix deps.get/compile, npm install for
  # assets/ and tracker/, tracker deploy, mix assets.deploy, phx.digest,
  # the DB-IP country geolocation download, then `mix release plausible`.
  # The release bundles its own ERTS, so the keg needs no linked Erlang/
  # Elixir at runtime.
  # The Sentry source-code packaging step from the Dockerfile is
  # omitted: it only uploads error-context metadata to Sentry, which is
  # not configured for self-hosted use (SENTRY_DSN unset).
  #
  # Two external datastores are required, exactly as upstream's
  # Community Edition compose stack wires them (plausible/community-
  # edition compose.yml at v3.2.2): PostgreSQL 16 for general data
  # (plausible_db) and ClickHouse 24.12 for events (plausible_events_db).
  # Neither is bundled here; Homebrew core has no Linux ClickHouse
  # formula. Required secrets (SECRET_KEY_BASE, the PostgreSQL URL and
  # the ClickHouse URL) live in a private mode-600 env file that the
  # launcher parses at runtime (PLAUSIBLE_ENV_FILE; the brew service
  # unit carries only its path, never the secrets), never committed or
  # seeded. Database creation and migrations are explicit commands
  # (`plausible createdb`, `plausible migrate` mirroring upstream's
  # entrypoint `db createdb`/`db migrate`) and are not run on service
  # start; upstream's dev/test fixture seeds (priv/repo/seeds.exs) are
  # not run in production.
  #
  # The launcher defaults to loopback 127.0.0.1:18131 with BASE_URL
  # http://127.0.0.1:18131 (upstream Docker default binds 0.0.0.0:8000)
  # and persists state under var/plausible via DATA_DIR/TMPDIR. The
  # bundled DB-IP country-lite geolocation database ships in the release
  # priv/geodb; city-level geolocation needs MAXMIND_LICENSE_KEY or
  # IP_GEOLOCATION_DB pointing at an operator .mmdb. CE's built-in
  # automatic TLS (HTTPS_PORT + certbot) is not bundled: front the
  # loopback HTTP port with your own TLS reverse proxy.
  depends_on "brotli" => :build
  depends_on "erlang@27" => :build
  depends_on "node@24" => :build
  depends_on "python3" => :build
  depends_on :linux
  # The bundled ERTS links these directly (beam.smp DT_NEEDED
  # libncursesw/libz; the crypto NIF needs libcrypto.so.4), so they are
  # declared runtime deps instead of relying on erlang's transitive
  # dependency tree (brew linkage --test, same posture as claper).
  depends_on "ncurses"
  depends_on "openssl@4"
  depends_on "zlib-ng-compat"

  # Official Elixir 1.19.4 build for Erlang/OTP 27 (upstream Dockerfile's
  # hexpm/elixir:1.19.4-erlang-27.3.4.6 builder image).
  resource "elixir" do
    url "https://github.com/elixir-lang/elixir/releases/download/v1.19.4/elixir-otp-27.zip"
    sha256 "0ff2a75771d9b81d2b5d563df5c97bd27a58eeeb9b338323c1623b211ab4f2c2"
  end

  def install
    # Stage upstream's Elixir 1.19.4 OTP-27 build and put it plus the
    # direct erlang@27 keg on PATH so mix resolves the matching `erl`.
    elixir_dir = buildpath/"elixir"
    resource("elixir").stage elixir_dir
    ENV.prepend_path "PATH", (elixir_dir/"bin").to_s
    ENV.prepend_path "PATH", formula_opt_bin("erlang@27").to_s
    # Node 24 LTS (build-only: the release bundles no Node runtime);
    # node@24 is keg-only, so prepend its bin for npm/tracker assets.
    ENV.prepend_path "PATH", formula_opt_bin("node@24").to_s

    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files such as ~/.npmrc, and the Hex/Rebar
    # archives plus npm cache must stay sandbox-local.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    ENV["MIX_ENV"] = "ce"
    ENV["NODE_ENV"] = "production"
    ENV["NODE_OPTIONS"] = "--openssl-legacy-provider"
    ENV["APP_VERSION"] = version.to_s
    ENV["CI"] = "true"

    system "mix", "local.hex", "--force"
    system "mix", "local.rebar", "--force"
    system "mix", "deps.get", "--only", "ce"
    system "mix", "deps.compile"

    # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
    # fetches and retry with backoff; mitigation for registry egress
    # flakes (fider/dasharr precedent), not a cure for runner outages.
    cd "assets" do
      system "npm", "install", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
    end
    cd "tracker" do
      system "npm", "install", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
    end

    system "npm", "run", "deploy", "--prefix", "tracker"
    system "mix", "compile"
    system "mix", "assets.deploy"
    system "mix", "phx.digest", "priv/static"
    system "mix", "download_country_database"

    # Fail the build if the DB-IP country lite download did not land: the
    # release's runtime geo configuration defaults to this file and the
    # app refuses to boot without a geolocation database.
    geodb = buildpath/"priv/geodb/dbip-country.mmdb.gz"
    geodb_ok = geodb.exist? && geodb.size.positive?
    unless geodb_ok
      odie "country geolocation database missing at #{geodb} " \
           "after download_country_database"
    end

    system "mix", "release", "--overwrite"

    release = buildpath/"_build/ce/rel/plausible"
    odie "mix release output missing: #{release}" unless (release/"bin/plausible").exist?

    # Stage the release under libexec/release; bin/plausible is the
    # release's own start script (it self-locates the bundled ERTS).
    libexec.mkpath
    cp_r release, libexec/"release"
    staged_geodb = Dir.glob((libexec/"release/lib/plausible-*/priv/geodb/dbip-country.mmdb.gz").to_s)
    odie "released geolocation database missing under #{libexec}/release/lib" if staged_geodb.empty?

    (libexec/"plausible").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the plausible Homebrew formula. Do not edit.
      set -euo pipefail

      PLAUSIBLE_VERSION="__VERSION__"
      PLAUSIBLE_RELEASE_BIN="__RELEASE_BIN__"
      PLAUSIBLE_VAR_DEFAULT="__VAR_DEFAULT__"

      case "${1:-start}" in
        -h|--help)
          cat <<'USAGE'
      Usage: plausible [start|createdb|migrate]

      Runs Plausible Community Edition (upstream plausible/analytics)
      from the Elixir release staged in this keg. PostgreSQL (16) and
      ClickHouse (24.12) are external and not bundled.
      Required variables (see the formula caveats -- for the brew
      service they come from the private mode-600 file named by
      PLAUSIBLE_ENV_FILE):
        DATABASE_URL            postgres://user:pass@host:5432/plausible_db
        CLICKHOUSE_DATABASE_URL http://user:pass@host:8123/plausible_events_db
        SECRET_KEY_BASE         openssl rand -hex 32 (>= 32 bytes)
      Defaults applied here when unset: LISTEN_IP=127.0.0.1,
      HTTP_PORT=18131 (or PORT), BASE_URL=http://127.0.0.1:18131,
      DATA_DIR=<packaged var/plausible>, TMPDIR=<packaged var/plausible/tmp>,
      RELEASE_DISTRIBUTION=none. Run `plausible createdb` (optional when
      the databases already exist) and `plausible migrate` once before
      first start and after upgrades; `plausible` with no arguments is
      `plausible start`.
      USAGE
          exit 0
          ;;
        --version)
          printf 'plausible %s (upstream plausible/analytics %s)\n' \
            "$PLAUSIBLE_VERSION" "$PLAUSIBLE_VERSION"
          exit 0
          ;;
        start|"")
          MODE="start"
          ;;
        createdb|migrate)
          MODE="$1"
          ;;
        *)
          printf 'plausible: unknown command: %s (try --help)\n' "$1" >&2
          exit 2
          ;;
      esac

      # Load credentials/config from a private env file when
      # PLAUSIBLE_ENV_FILE is set. Homebrew merges services/<formula>.env
      # values into the generated systemd unit as Environment= lines
      # (mode 0644, and systemd expands `%` specifiers there), so the
      # service unit passes only this file path and the launcher parses
      # the file itself. Parse KEY=value line-by-line and export
      # verbatim -- never source or eval shell code -- so percent-encoded
      # URLs (%40) and shell metacharacters reach Plausible unchanged.
      if [[ -n "${PLAUSIBLE_ENV_FILE:-}" ]]; then
        if [[ ! -f "$PLAUSIBLE_ENV_FILE" ]]; then
          printf 'plausible: PLAUSIBLE_ENV_FILE is not a regular file: %s\n' "$PLAUSIBLE_ENV_FILE" >&2
          exit 1
        fi
        env_mode="$(stat -c '%a' -- "$PLAUSIBLE_ENV_FILE")" || {
          printf 'plausible: cannot stat PLAUSIBLE_ENV_FILE: %s\n' "$PLAUSIBLE_ENV_FILE" >&2
          exit 1
        }
        if [[ "${env_mode: -2}" != "00" ]]; then
          printf 'plausible: PLAUSIBLE_ENV_FILE must not be group/world accessible (chmod 600 %s)\n' "$PLAUSIBLE_ENV_FILE" >&2
          exit 1
        fi
        while IFS= read -r env_line || [[ -n "$env_line" ]]; do
          env_line="${env_line%$'\r'}"
          [[ -z "$env_line" || "$env_line" == \#* ]] && continue
          if [[ "$env_line" != *=* ]]; then
            printf 'plausible: invalid line in %s (expected KEY=value)\n' "$PLAUSIBLE_ENV_FILE" >&2
            exit 1
          fi
          env_key="${env_line%%=*}"
          env_val="${env_line#*=}"
          if [[ ! "$env_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            printf 'plausible: invalid variable name in %s: %s\n' "$PLAUSIBLE_ENV_FILE" "$env_key" >&2
            exit 1
          fi
          export "$env_key=$env_val"
        done < "$PLAUSIBLE_ENV_FILE"
      fi

      missing=0
      for var in DATABASE_URL CLICKHOUSE_DATABASE_URL SECRET_KEY_BASE; do
        if [[ -z "${!var:-}" ]]; then
          printf 'plausible: %s is not set (see formula caveats)\n' "$var" >&2
          missing=1
        fi
      done
      if (( missing )); then
        exit 1
      fi

      # Upstream (config/runtime.exs) raises unless SECRET_KEY_BASE is at
      # least 32 bytes; fail here with the actionable message first. Count
      # raw bytes with wc -c (same reasoning as the claper launcher: Elixir
      # checks byte_size, not Bash character length).
      secret_len="$(printf '%s' "${SECRET_KEY_BASE:-}" | LC_ALL=C wc -c)"
      secret_len="${secret_len//[[:space:]]/}"
      if [[ -z "$secret_len" || "$secret_len" -lt 32 ]]; then
        printf 'plausible: SECRET_KEY_BASE must be at least 32 bytes long (openssl rand -hex 32)\n' >&2
        exit 1
      fi

      export LISTEN_IP="${LISTEN_IP:-127.0.0.1}"
      if [[ -z "${HTTP_PORT:-}" ]]; then
        HTTP_PORT="${PORT:-18131}"
      fi
      export HTTP_PORT
      if [[ ! "$HTTP_PORT" =~ ^[0-9]+$ ]]; then
        printf 'plausible: invalid HTTP_PORT: %s\n' "$HTTP_PORT" >&2
        exit 1
      fi
      export BASE_URL="${BASE_URL:-http://127.0.0.1:$HTTP_PORT}"
      export DATA_DIR="${DATA_DIR:-$PLAUSIBLE_VAR_DEFAULT}"
      export TMPDIR="${TMPDIR:-$PLAUSIBLE_VAR_DEFAULT/tmp}"
      export APP_VERSION="${APP_VERSION:-$PLAUSIBLE_VERSION}"
      mkdir -p "$DATA_DIR" "$TMPDIR"

      # Upstream rel/env.sh.eex leaves distribution commented out, and an
      # Elixir release otherwise defaults to a short-name distribution
      # listener. Run undistributed: there is no remote shell/control
      # feature here and no distribution cookie to expose.
      if [[ "${RELEASE_DISTRIBUTION:-none}" != "none" ]]; then
        printf 'plausible: refusing RELEASE_DISTRIBUTION=%s; this launcher runs the release undistributed (RELEASE_DISTRIBUTION=none)\n' "$RELEASE_DISTRIBUTION" >&2
        exit 1
      fi
      export RELEASE_DISTRIBUTION="none"

      case "$MODE" in
        start)
          exec "$PLAUSIBLE_RELEASE_BIN" start
          ;;
        createdb)
          exec "$PLAUSIBLE_RELEASE_BIN" eval 'Plausible.Release.createdb'
          ;;
        migrate)
          exec "$PLAUSIBLE_RELEASE_BIN" eval 'Plausible.Release.interweave_migrate'
          ;;
      esac
    EOS
    (libexec/"plausible").chmod 0755
    {
      "__VERSION__"     => version.to_s,
      "__RELEASE_BIN__" => (libexec/"release/bin/plausible").to_s,
      "__VAR_DEFAULT__" => (var/"plausible").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"plausible", placeholder, escaped
    end

    bin.install_symlink libexec/"plausible"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "elixir",
    )
  end

  # Runtime state dirs (DATA_DIR and TMPDIR defaults) live under
  # var/plausible; create them at install time so first start needs no
  # privileged paths.
  post_install_steps do
    mkdir_p "plausible/tmp", base: :var
  end

  def caveats
    <<~EOS
      Plausible Community Edition (#{version}) is an Elixir/Phoenix
      analytics application backed by two external datastores; neither
      is bundled:
        PostgreSQL 16 (upstream community-edition compose uses
          postgres:16-alpine), database plausible_db.
        ClickHouse 24.12 (upstream compose uses
          clickhouse/clickhouse-server:24.12-alpine), database
          plausible_events_db. There is no Linux ClickHouse formula in
          Homebrew core (macOS cask only): install the server with the
          official Docker image or packages, e.g.
          docker run -d --name plausible_events_db -p 127.0.0.1:8123:8123 \\
            clickhouse/clickhouse-server:24.12-alpine
      Create the PostgreSQL role/database and the ClickHouse database
      yourself (or run `plausible createdb` when the configured
      credentials may create databases), then apply the pinned schema
      once before first use and after upgrades:
        export DATABASE_URL='postgres://plausible:CHANGE_ME@127.0.0.1:5432/plausible_db'
        export CLICKHOUSE_DATABASE_URL='http://default:CHANGE_ME@127.0.0.1:8123/plausible_events_db'
        export SECRET_KEY_BASE='<openssl rand -hex 32 output>'
        plausible createdb
        plausible migrate
      `plausible createdb` runs Plausible.Release.createdb and
      `plausible migrate` runs Plausible.Release.interweave_migrate
      (the upstream entrypoint `db createdb` / `db migrate` steps),
      both idempotent. The brew service does not run either command on
      start; a service started before migrate fails its database
      queries (see the service log). The dev/test fixture seeds
      (priv/repo/seeds.exs) are not run in self-hosted production.

      Three environment variables are required before the service can
      start (generate SECRET_KEY_BASE once with openssl rand -hex 32 --
      at least 32 bytes, upstream recommends 64 -- and never reuse or
      commit it):
        DATABASE_URL            postgres://plausible:CHANGE_ME@127.0.0.1:5432/plausible_db
        CLICKHOUSE_DATABASE_URL http://default:CHANGE_ME@127.0.0.1:8123/plausible_events_db
        SECRET_KEY_BASE         <64 hex chars>

      For the brew-managed service, supply them through a private
      mode-600 env file at #{var}/plausible.env. The service unit
      carries only its path (PLAUSIBLE_ENV_FILE=#{var}/plausible.env),
      never the values; the launcher parses the file at runtime without
      sourcing or evaluating shell code, so percent-encoded and
      metacharacter values reach Plausible unchanged. Create it once
      (persists across upgrades):
        env_file="#{var}/plausible.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DATABASE_URL=postgres://plausible:CHANGE_ME@127.0.0.1:5432/plausible_db
        CLICKHOUSE_DATABASE_URL=http://default:CHANGE_ME@127.0.0.1:8123/plausible_events_db
        SECRET_KEY_BASE=<openssl rand -hex 32 output>
      The launcher refuses a PLAUSIBLE_ENV_FILE that is missing or
      group/world accessible (hence 600). Do NOT put these values in
      Homebrew's per-service env file
      ($XDG_CONFIG_HOME/homebrew/services/plausible.env): Homebrew
      merges that file into the generated unit (mode 0644) and systemd
      expands `%` in `Environment=` lines, exposing the credentials and
      corrupting percent-encoded URLs. For direct shell commands, export
      the values in your shell or prefix them with the same file (e.g.
      PLAUSIBLE_ENV_FILE="#{var}/plausible.env" plausible migrate). The
      standalone package has no service env file: always export the
      variables in the shell (single-quoted; never commit them). Then
      restart the (non-sudo) user service:
        brew services restart plausible

      The brew service binds 127.0.0.1:18131 via LISTEN_IP/HTTP_PORT/
      BASE_URL in its environment (upstream Docker default
      0.0.0.0:8000). Set BASE_URL in the private env file to your public
      URL (e.g. https://analytics.example.com) before first use: it is
      baked into generated URLs and cookies at boot, so changing it
      later requires a restart with the new value. The CE image's
      automatic Let's Encrypt TLS path (HTTPS_PORT + certbot) is not
      bundled; front the loopback HTTP port with your own TLS reverse
      proxy for public deployments, and keep BASE_URL on the matching
      public https:// origin.

      Open BASE_URL after startup and create the first account: on
      first launch (no users) Plausible permits registration even
      though DISABLE_REGISTRATION defaults to invite_only in CE. After
      creating your admin, the default keeps further signups
      invite-only; set DISABLE_REGISTRATION=false to allow open signup
      or true to disable it entirely in the private env file. Optional
      MAILER_ADAPTER/SMTP_* (for weekly/monthly email reports),
      GOOGLE_CLIENT_ID/GOOGLE_CLIENT_SECRET (Search Console), and
      MAXMIND_LICENSE_KEY/MAXMIND_EDITION or IP_GEOLOCATION_DB (city
      geolocation) are read from the same file; the release ships a
      DB-IP country-lite geolocation database
      (priv/geodb/dbip-country.mmdb.gz) as its default.

      Data (TMPDIR, tzdata cache, session transfer sockets, site_encrypt
      state if used) defaults under #{var}/plausible via DATA_DIR and
      TMPDIR; override them in the env file if needed. TOTP_VAULT_KEY is
      derived from SECRET_KEY_BASE when unset; never rotate
      SECRET_KEY_BASE casually -- existing sessions, encrypted values
      and TOTP seeds depend on it.

      Manage the service with:
        brew services start heretek-ai/tap/plausible
      The service logs to #{var}/log/plausible.log. The standalone
      package (pkg/packages.json) ships the same release with
      $ORIGIN-relative ERTS paths and bundles the OpenSSL 4
      libcrypto.so.4/libssl.so.4 closure under lib/ for root consumption
      inside LXCs (relocation copies them plus the package-relative
      release/state paths); its host must provide PostgreSQL,
      ClickHouse, and glibc loader libraries (libncurses/libz/libstdc++
      etc.), then run ./bin/plausible createdb, ./bin/plausible migrate,
      and ./bin/plausible with DATABASE_URL, CLICKHOUSE_DATABASE_URL and
      SECRET_KEY_BASE exported. Erlang distribution is disabled
      (RELEASE_DISTRIBUTION=none).
    EOS
  end

  service do
    run [opt_bin/"plausible"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix.
    environment_variables PATH:               std_service_path_env,
                          LISTEN_IP:          "127.0.0.1",
                          HTTP_PORT:          "18131",
                          BASE_URL:           "http://127.0.0.1:18131",
                          PLAUSIBLE_ENV_FILE: (var/"plausible.env").to_s
    log_path var/"log/plausible.log"
    error_log_path var/"log/plausible.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit: the bundled ERTS binaries must
    # resolve every library (host glibc loader path; no Homebrew prefix
    # reference may ship in the release).
    out = shell_output("ldd #{libexec}/release/erts-*/bin/beam.smp 2>&1")
    refute_match(/not found/, out)
    release_lib = Dir.glob((libexec/"release/lib/plausible-*").to_s).first
    refute_nil release_lib
    assert_equal 0, shell_output("grep -rl /home/linuxbrew #{release_lib} 2>/dev/null | wc -l").strip.to_i

    # 2. CLI behaviour: --help/--version answer without a database;
    # without the required secrets the launcher exits 1 naming them.
    assert_predicate bin/"plausible", :executable?
    assert_predicate libexec/"release/bin/plausible", :executable?
    assert_path_exists libexec/"release/bin/plausible"
    refute_empty Dir.glob((libexec/"release/lib/plausible-*/priv/geodb/dbip-country.mmdb.gz").to_s)
    refute_empty Dir.glob((libexec/"release/lib/plausible-*/priv/static/cache_manifest.json").to_s)
    help = shell_output("#{bin}/plausible --help")
    assert_match "Usage: plausible", help
    assert_match "migrate", help
    version_out = shell_output("#{bin}/plausible --version")
    assert_match "plausible #{version} (upstream plausible/analytics #{version})", version_out

    output = shell_output(
      "env -u DATABASE_URL -u CLICKHOUSE_DATABASE_URL -u SECRET_KEY_BASE #{bin}/plausible 2>&1",
      1,
    )
    assert_match "DATABASE_URL is not set", output
    assert_match "CLICKHOUSE_DATABASE_URL is not set", output
    assert_match "SECRET_KEY_BASE is not set", output

    # A too-short secret is rejected up front with the actionable
    # message (upstream raises the same requirement in runtime.exs).
    output = shell_output(
      "env DATABASE_URL=postgres://u:p@127.0.0.1:5432/plausible_db " \
      "CLICKHOUSE_DATABASE_URL=http://default:p@127.0.0.1:8123/plausible_events_db " \
      "SECRET_KEY_BASE=abc #{bin}/plausible 2>&1",
      1,
    )
    assert_match "at least 32 bytes", output

    # 2b. Service credentials are supplied via the private env file
    # named by PLAUSIBLE_ENV_FILE (parsed by the launcher), never via
    # environment_variables or Homebrew's services/plausible.env merge.
    assert_match "plausible.env", caveats
    assert_match "chmod 600", caveats
    assert_match "DATABASE_URL", caveats
    assert_match "SECRET_KEY_BASE", caveats
    assert_match "18131", caveats
    generated = service.to_systemd_unit
    assert_match "PLAUSIBLE_ENV_FILE=#{var}/plausible.env", generated
    refute_match(/DATABASE_URL|SECRET_KEY_BASE/, generated)

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "elixir", manifest["runtime"]
  end
end
