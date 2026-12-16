class Notifuse < Formula
  desc "Self-hosted newsletter, email marketing and transactional email platform"
  homepage "https://www.notifuse.com"
  url "https://github.com/Notifuse/notifuse/archive/refs/tags/v45.1.tar.gz"
  sha256 "61e5f7b68856a1fb15f2c04233b76b3691180dff4c688f70dab3a6e5117020fe"
  license all_of: ["BUSL-1.1", "AGPL-3.0-or-later"]

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "go" => :build
  depends_on "node@22" => :build

  # Upstream publishes no binary release assets (the v45.1 GitHub
  # release carries none; distribution is the notifuse/notifuse
  # Docker image and its compose.yaml, which bundles its own
  # PostgreSQL 18), so the server is built from the pinned source
  # tarball, mirroring the upstream Dockerfile stage by stage:
  #   * console-frontend-builder (node:22): `npm ci` in console/,
  #     then `npm run build` (tsc + vite) with a 4 GB Node heap
  #     (upstream pins NODE_OPTIONS=--max-old-space-size=4096 for
  #     hosts under 16 GB; bottle builders need the headroom too).
  #   * notification-center-builder (node:22): `npm ci` in
  #     notification_center/, then `npm run build`.
  #   * web-analytics-sdk-builder (node:22): `npm ci` in
  #     web_analytics_sdk/, then `npm run build` (rollup). Its
  #     prebuild reads the release version from config/config.go,
  #     which the Dockerfile copies into that stage explicitly;
  #     the source tarball already carries it.
  #   * backend-builder (golang:1.26): `go build ./cmd/api` with
  #     CGO_ENABLED=0 (pure Go; the lib/pq PostgreSQL driver needs
  #     no libpq, so nothing PostgreSQL is linked or bundled).
  # The Go binary is not standalone: it resolves console/dist
  # (literally, relative to its working directory),
  # notification_center/dist and
  # web_analytics_sdk/dist/notifuse-analytics.min.js (searching
  # upward from the working directory, then falling back to the
  # relative path), and the GeoLite2 database at
  # data/GeoLite2-City.mmdb relative to the working directory
  # (pkg/geoip DefaultPaths; the /app/... entries only match
  # inside the Docker image). The keg mirrors the Docker /app
  # layout under libexec/notifuse-app and bin/notifuse is a
  # self-locating launcher that cds there before exec'ing the
  # server, so the server and its config loading work from any
  # directory (and from the standalone package, whose launcher
  # resolves the same way). Do not run libexec/notifuse-app/server
  # directly from another directory: the console assets would 404.
  #
  # Schema migrations are compiled into the Go binary
  # (internal/migrations) and run at startup against the system
  # database named by DB_NAME; the server creates that database
  # and one database per workspace, so DB_USER needs CREATEDB
  # (and ownership-level rights on them). There is no separate
  # migrate command to run by hand.
  #
  # Licensing, honestly: v45.1 is dual-licensed by component.
  # Everything except web_analytics_sdk/ is under the Business
  # Source License 1.1 (BUSL-1.1, not an open-source license;
  # each version converts to AGPL-3.0-or-later four years after
  # publication), and web_analytics_sdk/ (the browser bundle
  # served at /na.js, deliberately kept out of the Go binary so
  # the licence boundary stays at that directory) is under
  # AGPL-3.0-or-later. The bottle ships both components, hence
  # `all_of` above. The BSL Additional Use Grant permits
  # production use, including making the work available to third
  # parties, except eight Licensed Features that need a paid
  # licence key (see caveats); everything else, including
  # unlimited emails, contacts, users and API keys, needs no key.
  # Node is pinned to node@22 (build-only, keg-only) to match the
  # upstream Dockerfile's node:22 stages and console/'s
  # engines >=22.19.0 floor; its bin directory is prepended to
  # PATH below because npm lifecycle scripts resolve node/npm
  # from PATH (openregex/phanpy pattern).
  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and
    # the npm cache must stay sandbox-local (openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # node@22 is keg-only; its lifecycle/build scripts resolve
    # `node`/`npm` from PATH, so put its bin first.
    ENV.prepend_path "PATH", (formula_opt_bin("node@22")/"node").dirname

    # npm fetch hardening (tap standard, see CONTRIBUTING.md):
    # serialize tarball fetches and retry with backoff at every
    # `npm ci` below (flags inlined at each call site, per the
    # fider precedent the repo-consistency checker greps for).
    # Mitigation for registry-egress flakes, not a cure for
    # runner DNS/outages. Flags verified against the
    # brew-bundled npm.

    # --- Console frontend (Dockerfile console-frontend-builder) ---
    cd "console" do
      system "npm", "ci", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      ENV["NODE_OPTIONS"] = "--max-old-space-size=4096"
      system "npm", "run", "build"
    end
    odie "console build output missing" unless (buildpath/"console/dist/index.html").exist?

    # --- Notification center (notification-center-builder) ---
    cd "notification_center" do
      system "npm", "ci", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "build"
    end
    odie "notification center build output missing" unless (buildpath/"notification_center/dist/index.html").exist?

    # --- Web analytics SDK (web-analytics-sdk-builder) ---
    cd "web_analytics_sdk" do
      system "npm", "ci", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "build"
    end
    sdk_bundle = buildpath/"web_analytics_sdk/dist/notifuse-analytics.min.js"
    odie "web analytics SDK bundle missing" unless sdk_bundle.exist?

    # --- Server + runtime tree (backend-builder + runtime stage) ---
    # The Docker /app layout: the server binary at the root, the
    # three frontend trees at their relative paths, the shipped
    # GeoLite2 database under data/ (the relative DefaultPaths
    # entry the binary finds from its working directory), and
    # both licence texts.
    app_dir = libexec/"notifuse-app"
    app_dir.mkpath
    ENV["CGO_ENABLED"] = "0"
    system "go", "build", *std_go_args(output: app_dir/"server"), "./cmd/api"
    (app_dir/"console").mkpath
    cp_r buildpath/"console/dist", app_dir/"console/dist"
    (app_dir/"notification_center").mkpath
    cp_r buildpath/"notification_center/dist", app_dir/"notification_center/dist"
    (app_dir/"web_analytics_sdk/dist").mkpath
    cp buildpath/"web_analytics_sdk/dist/notifuse-analytics.min.js",
       app_dir/"web_analytics_sdk/dist/notifuse-analytics.min.js"
    cp buildpath/"web_analytics_sdk/LICENSE", app_dir/"web_analytics_sdk/LICENSE"
    cp buildpath/"web_analytics_sdk/NOTICE", app_dir/"web_analytics_sdk/NOTICE"
    (app_dir/"data").mkpath
    cp buildpath/"data/GeoLite2-City.mmdb", app_dir/"data/GeoLite2-City.mmdb"
    cp buildpath/"LICENSE", app_dir/"LICENSE"

    # Self-locating launcher: resolve this script's real directory
    # (through the bin/ symlink) and run the server from the
    # packaged app tree next to it, wherever the package lives.
    # The launcher bakes in no prefix path, so the standalone
    # package needs no relocation for it.
    (libexec/"notifuse").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the notifuse Homebrew formula. Do not edit.
      set -euo pipefail

      NOTIFUSE_VERSION="__VERSION__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: notifuse

        (no arguments)  run the Notifuse server

      Notifuse is configured by environment variables (SECRET_KEY
      and the DB_* database settings are required before it can
      start; see the formula caveats, `brew info notifuse`). The
      server resolves console/dist, notification_center/dist,
      web_analytics_sdk/dist/notifuse-analytics.min.js and
      data/GeoLite2-City.mmdb relative to its working directory,
      so this launcher cds into the packaged app tree
      (libexec/notifuse-app, mirroring the upstream Docker /app
      layout) before exec'ing the server.
      USAGE
          exit 0
          ;;
        --version)
          printf 'notifuse %s (upstream Notifuse/notifuse %s)\n' \
            "$NOTIFUSE_VERSION" "$NOTIFUSE_VERSION"
          exit 0
          ;;
      esac

      NOTIFUSE_APP="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/notifuse-app" && pwd -P)"
      cd "$NOTIFUSE_APP"
      exec ./server "$@"
    EOS
    (libexec/"notifuse").chmod 0755
    inreplace libexec/"notifuse", "__VERSION__", version.to_s

    bin.install_symlink libexec/"notifuse"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "go",
    )
  end

  def caveats
    <<~EOS
      Notifuse (#{version}) is a self-hosted newsletter, email
      marketing and transactional email platform: a Go server
      (cmd/api) with a React console, a notification-center
      widget and a web-analytics browser SDK, backed by
      PostgreSQL. Upstream distributes only a Docker image (no
      release binaries; compose.yaml bundles its own PostgreSQL
      18), so this formula builds the same stages from the pinned
      source tarball and mirrors the image's /app layout under
      #{libexec}/notifuse-app. The `notifuse` launcher cds into
      that tree before starting the server (the binary resolves
      console/dist, notification_center/dist,
      web_analytics_sdk/dist/notifuse-analytics.min.js and
      data/GeoLite2-City.mmdb relative to its working
      directory), so always run it as `notifuse`, never the
      libexec server binary directly from another directory.

      Licence (v40.0 and later, including #{version}): the main
      work is under the Business Source License 1.1 (BUSL-1.1;
      it becomes AGPL-3.0-or-later four years after each version
      is published), and web_analytics_sdk/ is under
      AGPL-3.0-or-later. Production use is granted, including
      making Notifuse available to third parties, except eight
      Licensed Features that require a paid licence key
      (NOTIFUSE_LICENSE_KEY, optionally set in the service env
      file, or pasted in Settings > Licence): (1) more than
      three workspaces on one deployment, (2) granular member /
      API-key permission sets, (3) provisioning an Amazon SES
      tenant, (4) OpenID Connect single sign-on, (5)
      multilingual template variants, (6) recording an audit log
      of administrative actions, (7) automatic data retention
      policies, (8) custom branding. Everything else -
      unlimited emails, contacts, users, automations, providers
      and API-key sends - needs no key, key verification is
      fully offline, and an expired/absent key refuses only new
      Licensed-Feature actions without disabling existing data.
      Versions up to v39.x remain AGPL-3.0-or-later permanently.

      PostgreSQL 17 or newer is required and external (the
      pure-Go driver needs no libpq, and no database is bundled;
      the Docker image installs postgresql-client only for
      operator backup commands, which the server itself never
      executes). Create a database role first: the server
      creates the system database named by DB_NAME (default
      notifuse_system) and one database per workspace at
      startup, so DB_USER needs CREATEDB. Schema migrations are
      embedded in the binary and run automatically on start -
      there is no migrate command to run by hand.

      SECRET_KEY is required before the server can start (the
      process exits naming it when unset); it encrypts stored
      provider credentials and signs sessions/API keys, must
      give at least 32 bytes of key material, and must be backed
      up with the database:
        openssl rand -base64 32

      For the brew-managed service, supply SECRET_KEY and the
      DB_* settings through the per-service environment file
      that `brew services` reads on every (re)start (Homebrew
      6.0.15+; it persists across upgrades). Never commit them
      to this formula's `environment_variables`. Resolve the
      config home the way brew does (XDG vars win over
      ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/notifuse.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        SECRET_KEY=<openssl rand -base64 32 output>
        DB_HOST=127.0.0.1
        DB_PORT=5432
        DB_USER=<role with CREATEDB>
        DB_PASSWORD=<that role's password>
        DB_NAME=notifuse_system
        DB_SSLMODE=disable
      DB_SSLMODE matters: the binary defaults to `require`
      (TLS), which a plain local PostgreSQL refuses, so set
      `disable` for a loopback/non-TLS database or give it a
      TLS server. WARNING: that mode 600 is only the condition
      for Homebrew to accept the file; it does not keep the
      values confidential under `brew services`. On Linux,
      Homebrew merges the file's values into the generated
      systemd user unit and installs that unit mode 0644; on
      macOS, it merges them into the generated launchd plist.
      In either case any local user who can traverse your home
      directory can read SECRET_KEY and the database password
      from the unit or plist. On a multi-user host (including a
      shared Mac), do not use the brew service with real secrets.
      If the service was started, stop it first and remove any
      generated launchd plist or systemd user unit that remains:
        brew services stop heretek-ai/tap/notifuse
        rm -f ~/Library/LaunchAgents/{homebrew.mxcl,sh.brew}.notifuse.plist
        rm -f ~/.config/systemd/user/{homebrew.,sh.brew.}notifuse.service
      Then run `notifuse` directly from your own shell with the
      variables in a mode-600 file (single-quoted values, so shell
      operators such as `&` in a password are not interpreted),
      exported to the process and bound to loopback on the tap
      port:
        set -a; . "$env_file"; set +a
        SERVER_HOST=127.0.0.1 SERVER_PORT=18061 notifuse
      On Homebrew < 6.0.15 the env file is ignored: upgrade
      Homebrew, or use the same exported-shell direct run above
      instead of via the service. Optional: NOTIFUSE_LICENSE_KEY
      (see the licence note above), GEOIP_DB_PATH (see below).

      The brew service binds 127.0.0.1:18061 (SERVER_HOST /
      SERVER_PORT in the service environment; upstream defaults
      to all interfaces on 8080). Override SERVER_HOST /
      SERVER_PORT in the same env file to change it, and front
      public use with your own TLS reverse proxy - the server
      speaks plain HTTP. Finish the setup wizard at
      http://127.0.0.1:18061/setup on first start (root account,
      API endpoint, sender/SMTP and email-provider settings -
      SES, Mailgun, Postmark, SendGrid and others - are all
      configured there, not in this formula). Verify a running
      instance with: curl http://127.0.0.1:18061/healthz

      The optional inbound SMTP bridge is OFF by default and
      this formula does not enable it: do not set
      SMTP_BRIDGE_ENABLED in the env file unless you intend it
      (even `false` locks the setup-wizard toggle, per upstream
      env.example). When enabled (env or wizard) it listens on
      SMTP_BRIDGE_PORT (default 587, its own listener, not the
      reserved 18061 HTTP port) - firewall it or front it with a
      TLS terminator as upstream documents.

      Web analytics geo comes from the GeoLite2-City database
      shipped in the keg at #{libexec}/notifuse-app/data/GeoLite2-City.mmdb
      (MaxMind GeoLite2 data; a missing/unreadable copy only
      disables geo enrichment). To use a fresher or commercial
      copy persistently, set GEOIP_DB_PATH in the service env
      file to a writable location - dropping a file into the
      keg data directory does not survive upgrades. Service
      logs are at #{var}/log/notifuse.log.
    EOS
  end

  service do
    run [opt_bin/"notifuse"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix, which
    # the launcher's `env bash` lookup needs.
    environment_variables PATH:        std_service_path_env,
                          SERVER_HOST: "127.0.0.1",
                          SERVER_PORT: "18061"
    log_path var/"log/notifuse.log"
    error_log_path var/"log/notifuse.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit. The server is built
    # CGO_ENABLED=0, hence statically linked: `ldd` reports
    # "not a dynamic executable" and exits 1, so tolerate that
    # exit and assert the static verdict explicitly (a dynamic
    # binary would instead list libraries with none "not found").
    if OS.linux?
      out = shell_output("ldd #{libexec}/notifuse-app/server 2>&1 || true")
      refute_match(/not found/, out)
      assert_match(/not a dynamic executable/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{libexec}/notifuse-app/server")
      refute_match(/not found/, out)
    end

    # 2. Launcher behavior: --help/--version need no SECRET_KEY or
    # database and create no state.
    assert_predicate bin/"notifuse", :executable?
    help = shell_output("#{bin}/notifuse --help")
    assert_match "Usage: notifuse", help
    assert_match "SECRET_KEY", help

    version_out = shell_output("#{bin}/notifuse --version")
    assert_match "notifuse #{version} (upstream Notifuse/notifuse #{version})", version_out

    # 2b. Without SECRET_KEY (or the deprecated PASETO_PRIVATE_KEY
    # fallback) the Go server exits 1 naming the variable,
    # whichever directory the launcher is invoked from.
    output = shell_output(
      "cd #{testpath} && env -u SECRET_KEY -u PASETO_PRIVATE_KEY " \
      "#{bin}/notifuse 2>&1",
      1,
    )
    assert_match "SECRET_KEY", output
    assert_match "must be set", output

    # 2c. The keg carries the upstream Docker /app runtime tree
    # the binary resolves relative to its working directory.
    assert_predicate libexec/"notifuse-app/server", :executable?
    assert_path_exists libexec/"notifuse-app/console/dist/index.html"
    assert_path_exists libexec/"notifuse-app/notification_center/dist/index.html"
    sdk = libexec/"notifuse-app/web_analytics_sdk/dist/notifuse-analytics.min.js"
    assert_path_exists sdk
    refute_empty sdk.read
    assert_path_exists libexec/"notifuse-app/web_analytics_sdk/LICENSE"
    assert_path_exists libexec/"notifuse-app/data/GeoLite2-City.mmdb"
    assert_path_exists libexec/"notifuse-app/LICENSE"

    # 2d. Service credentials are supplied via the `brew services`
    # env file documented in caveats, never via
    # environment_variables; the PostgreSQL/licence/port contract
    # must stay documented (migrations run automatically, so
    # there is intentionally no migrate step).
    assert_match "notifuse.env", caveats
    assert_match "chmod 600", caveats
    assert_match(/generated\s+systemd/, caveats)
    assert_match "generated launchd plist", caveats
    assert_match "shared Mac", caveats
    assert_match "brew services stop heretek-ai/tap/notifuse", caveats
    assert_match "set -a; . \"$env_file\"; set +a", caveats
    assert_match "SERVER_HOST=127.0.0.1 SERVER_PORT=18061 notifuse", caveats
    assert_match "DB_SSLMODE=disable", caveats
    assert_match "PostgreSQL 17 or newer", caveats
    assert_match "Business Source License 1.1", caveats
    assert_match "127.0.0.1:18061", caveats
    assert_match "healthz", caveats

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
