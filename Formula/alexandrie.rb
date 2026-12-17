class Alexandrie < Formula
  desc "Self-hosted extended-Markdown notes and knowledge base"
  homepage "https://github.com/Smaug6739/Alexandrie"
  url "https://github.com/Smaug6739/Alexandrie/archive/refs/tags/v8.14.4.tar.gz"
  sha256 "a2f77596f9b7dd95aa79b00e9d362748ea839ea52b07248197ba06359cf598fe"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "bun" => :build
  depends_on "go" => :build
  depends_on "node"

  # Upstream (Smaug6739/Alexandrie) is a four-service Docker Compose
  # stack: a Go/Gin API backend (MySQL database, optional S3-compatible
  # object storage for uploads/avatars/ZIP backups), a Nuxt 4 frontend
  # (bun build, Node 26 runtime), MySQL 8, and RustFS. This formula
  # builds the backend and frontend from the pinned v8.14.4 source
  # tarball, mirroring the upstream Dockerfiles:
  #   * backend: `go build` with CGO disabled (statically linked ELF);
  #     the embedded config.toml and golang-migrate SQL migrations are
  #     compiled in, and the backend applies pending migrations on every
  #     startup. Its listen call is patched from all interfaces to
  #     loopback: Gin always binds the BACKEND_PORT on every address and
  #     upstream exposes no host knob.
  #   * frontend: `bun install --frozen-lockfile` + `bun run build`
  #     (Nuxt/Nitro Node server). The upstream repository commits a
  #     development frontend/.env that upstream's Docker build context
  #     excludes via .dockerignore; it is removed before building so no
  #     dev localhost ports are baked into the bundle. A Nitro proxy
  #     routeRule sends /api/** to the internal backend loopback port
  #     so the browser talks to one same-origin tap-facing port.
  #
  # The single launcher supervises the backend (internal fixed loopback
  # 127.0.0.1:18201) and the Nuxt server on HOST/PORT (default
  # 127.0.0.1:18123; upstream's Docker defaults are frontend 8200 and
  # backend 8201). MySQL/MariaDB is external and not bundled: the
  # backend connects from DATABASE_HOST/PORT/NAME/USER/PASSWORD and
  # exits if the database is unreachable (no migration CLI is needed --
  # migrations run at startup). S3-compatible storage is optional
  # upstream and is not bundled: with MINIO_* unset the backend starts
  # with no S3 client, so Markdown notes work while uploads, avatars and
  # ZIP import/export/backup stay disabled. Required secrets
  # (DATABASE_USER, DATABASE_PASSWORD, JWT_SECRET) and public origin
  # (FRONTEND_URL) are supplied via the brew services env file
  # documented in the caveats, never committed here.
  #
  # The packaged Nuxt server runs on Node 26 (the upstream Dockerfile
  # runtime image node:26-alpine); the launcher refuses other majors.
  # No native addons are shipped in the built .output tree and the Go
  # backend is CGO-free, so the formula has no runtime library deps.
  def install
    # Keep bun/npm caches and the Go build cache inside the build tree
    # (nutify/lightrag pattern): the Homebrew sandbox denies reads of
    # credential rc files under the real HOME.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["CI"] = "true"
    ENV.prepend_path "PATH", (formula_opt_bin("bun")/"bun").dirname
    ENV.prepend_path "PATH", (formula_opt_bin("go")/"go").dirname

    # --- Backend (upstream backend/Dockerfile) --------------------------
    # Loopback-only backend: Gin's Run(":" + port) binds every address
    # and upstream has no host variable, so patch the listen address.
    inreplace "backend/main.go",
              'server.Run(":" + port)',
              'server.Run("127.0.0.1:" + port)'
    ENV["CGO_ENABLED"] = "0"
    (buildpath/"backend").cd do
      system "go", "build", *std_go_args(output: buildpath/"alexandrie-backend"), "."
    end

    # --- Frontend (upstream frontend/Dockerfile) ------------------------
    # Drop the committed dev-only .env (upstream .dockerignore excludes
    # frontend/.env* from the image build) so NUXT_PUBLIC_* defaults are
    # not baked as localhost:3000/8201/9000.
    rm "frontend/.env", force: true
    nuxt_config = buildpath/"frontend/nuxt.config.ts"
    nuxt_route_rules = [
      "  routeRules: {",
      "    '/dashboard/**': { ssr: false },",
      "    '/dashboard': { ssr: false },",
      "  },",
    ].join("\n")
    nuxt_route_rules_with_proxy = [
      "  routeRules: {",
      "    '/dashboard/**': { ssr: false },",
      "    '/dashboard': { ssr: false },",
      "    '/api/**': { proxy: 'http://127.0.0.1:18201/api/**' },",
      "  },",
    ].join("\n")
    inreplace nuxt_config, nuxt_route_rules, nuxt_route_rules_with_proxy
    ENV["NODE_ENV"] = "production"
    ENV["NUXT_TELEMETRY_DISABLED"] = "1"
    (buildpath/"frontend").cd do
      system "bun", "install", "--frozen-lockfile"
      system "bun", "run", "build"
    end
    odie "Alexandrie frontend build produced no .output/server/index.mjs" unless
      (buildpath/"frontend/.output/server/index.mjs").file?

    # --- Stage the upstream runtime layout under libexec -----------------
    app = libexec/"alexandrie-app"
    app.mkpath
    app.install buildpath/"alexandrie-backend"
    # The backend parses password-reset/account-created templates from
    # emails/*.html relative to its working directory.
    app.install "backend/emails"
    (app/"frontend").mkpath
    cp_r buildpath/"frontend/.output", app/"frontend"
    (app/"frontend/.output/server/index.mjs").chmod 0644

    # --- Self-locating launcher (nutify/rybbit pattern) ------------------
    # libexec is derived from the launcher's own real path, so the same
    # script works from the Homebrew keg (bin/ symlink) and from the
    # standalone package. Only ALEXANDRIE_NODE and ALEXANDRIE_VAR_DEFAULT
    # are baked absolute paths; standalone relocation rewrites them.
    (libexec/"alexandrie").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the alexandrie Homebrew formula. Do not edit.
      set -euo pipefail

      ALEXANDRIE_VERSION="__VERSION__"
      ALEXANDRIE_NODE="__NODE__"
      ALEXANDRIE_NODE_MAJOR="26"
      ALEXANDRIE_VAR_DEFAULT="__VAR__"
      ALEXANDRIE_BACKEND_PORT="18201"

      alexandrie_usage() {
        cat <<'USAGE'
      Usage: alexandrie [command]

        (no command)  run the Go API backend and Nuxt frontend together
        backend       run only the backend (internal 127.0.0.1:18201)
        frontend      run only the Nuxt server (HOST/PORT; default
                      127.0.0.1:18123, proxying /api/** to the backend)
        --help        show this help
        --version     print the packaged version

      Alexandrie needs an external MySQL/MariaDB database (DATABASE_HOST,
      DATABASE_PORT, DATABASE_NAME, DATABASE_USER, DATABASE_PASSWORD) and
      JWT_SECRET; set them in the brew services env file documented in
      `brew info alexandrie` caveats. The backend applies embedded
      migrations on startup (no separate migrate command). Optional
      S3-compatible storage (MINIO_*) enables uploads/backups and is not
      bundled. The Nuxt server requires Node 26.x (upstream Dockerfile
      pin).
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          alexandrie_usage
          exit 0
          ;;
        --version)
          printf 'alexandrie %s (upstream Smaug6739/Alexandrie %s)\n' \
            "$ALEXANDRIE_VERSION" "$ALEXANDRIE_VERSION"
          exit 0
          ;;
        "") MODE="all" ;;
        backend|frontend) MODE="$1" ;;
        *)
          printf 'alexandrie: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      ALEXANDRIE_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      ALEXANDRIE_APP="$ALEXANDRIE_LIBEXEC/alexandrie-app"
      ALEXANDRIE_VAR="${ALEXANDRIE_VAR:-$ALEXANDRIE_VAR_DEFAULT}"
      ALEXANDRIE_LISTEN_HOST="${HOST:-127.0.0.1}"
      ALEXANDRIE_LISTEN_PORT="${PORT:-18123}"

      case "$ALEXANDRIE_LISTEN_HOST" in
        ''|*[!A-Za-z0-9._:-]*)
          printf 'alexandrie: error: invalid HOST: %s\n' "$ALEXANDRIE_LISTEN_HOST" >&2
          exit 1
          ;;
        *)
          # Valid host characters pass through.
          ;;
      esac
      case "$ALEXANDRIE_LISTEN_PORT" in
        ''|*[!0-9]*)
          printf 'alexandrie: error: invalid PORT: %s\n' "$ALEXANDRIE_LISTEN_PORT" >&2
          exit 1
          ;;
        *)
          # All-digit port passes through; the range check below applies.
          ;;
      esac
      if ((ALEXANDRIE_LISTEN_PORT < 1 || ALEXANDRIE_LISTEN_PORT > 65535)); then
        printf 'alexandrie: error: PORT out of range (1-65535): %s\n' "$ALEXANDRIE_LISTEN_PORT" >&2
        exit 1
      fi
      if [[ "$ALEXANDRIE_LISTEN_PORT" == "$ALEXANDRIE_BACKEND_PORT" ]]; then
        printf 'alexandrie: error: PORT %s is reserved for the internal backend (127.0.0.1:%s)\n' \
          "$ALEXANDRIE_LISTEN_PORT" "$ALEXANDRIE_BACKEND_PORT" >&2
        exit 1
      fi

      alexandrie_require_node() {
        local node_version
        node_version="$("$ALEXANDRIE_NODE" --version 2>/dev/null || true)"
        if [[ "$node_version" != v"$ALEXANDRIE_NODE_MAJOR".* ]]; then
          printf 'alexandrie: error: requires Node %s.x (the upstream Dockerfile pin); found %s (%s).\n' \
            "$ALEXANDRIE_NODE_MAJOR" "${node_version:-none}" "$ALEXANDRIE_NODE" >&2
          exit 1
        fi
      }

      alexandrie_require_env() {
        local missing=0 var
        for var in "$@"; do
          if [[ -z "${!var:-}" ]]; then
            printf 'alexandrie: %s is not set (see caveats: brew info alexandrie)\n' "$var" >&2
            missing=1
          fi
        done
        if ((missing)); then
          exit 1
        fi
      }

      alexandrie_apply_defaults() {
        export BACKEND_PORT="$ALEXANDRIE_BACKEND_PORT"
        export DATABASE_HOST="${DATABASE_HOST:-127.0.0.1}"
        export DATABASE_PORT="${DATABASE_PORT:-3306}"
        export DATABASE_NAME="${DATABASE_NAME:-alexandrie}"
        export GIN_MODE="${GIN_MODE:-release}"
        export NODE_ENV="${NODE_ENV:-production}"
        export HOST="$ALEXANDRIE_LISTEN_HOST"
        export NITRO_HOST="$ALEXANDRIE_LISTEN_HOST"
        export PORT="$ALEXANDRIE_LISTEN_PORT"
        export NITRO_PORT="$ALEXANDRIE_LISTEN_PORT"
        : "${FRONTEND_URL:=http://127.0.0.1:${ALEXANDRIE_LISTEN_PORT}}"
        export FRONTEND_URL
        export NUXT_PUBLIC_BASE_URL="${NUXT_PUBLIC_BASE_URL:-$FRONTEND_URL}"
        # @nuxtjs/i18n reads its own runtimeConfig key for canonical
        # SEO tags; default it to the same origin.
        export NUXT_PUBLIC_I18N_BASE_URL="${NUXT_PUBLIC_I18N_BASE_URL:-$NUXT_PUBLIC_BASE_URL}"
        # The Nuxt server proxies /api/** to the backend same-origin;
        # keep the browser API base relative.
        export NUXT_PUBLIC_BASE_API=""
        export ALLOW_UNSECURE="${ALLOW_UNSECURE:-true}"
      }

      alexandrie_start_backend() {
        cd "$ALEXANDRIE_APP"
        exec ./alexandrie-backend
      }

      alexandrie_start_frontend() {
        alexandrie_require_node
        cd "$ALEXANDRIE_APP"
        exec "$ALEXANDRIE_NODE" ./frontend/.output/server/index.mjs
      }

      case "$MODE" in
        backend)
          alexandrie_apply_defaults
          alexandrie_require_env DATABASE_USER DATABASE_PASSWORD JWT_SECRET
          alexandrie_start_backend
          ;;
        frontend)
          alexandrie_apply_defaults
          alexandrie_start_frontend
          ;;
        all)
          alexandrie_apply_defaults
          alexandrie_require_env DATABASE_USER DATABASE_PASSWORD JWT_SECRET
          mkdir -p "$ALEXANDRIE_VAR"
          backend_pid=""
          frontend_pid=""
          alexandrie_cleanup() {
            trap - EXIT INT TERM
            local pid
            for pid in "$backend_pid" "$frontend_pid"; do
              if [[ -n "$pid" ]]; then
                kill "$pid" 2>/dev/null || true
              fi
            done
            for pid in "$backend_pid" "$frontend_pid"; do
              if [[ -n "$pid" ]]; then
                wait "$pid" 2>/dev/null || true
              fi
            done
          }
          trap alexandrie_cleanup EXIT
          trap 'exit 143' TERM
          trap 'exit 130' INT
          alexandrie_start_backend &
          backend_pid=$!
          alexandrie_start_frontend &
          frontend_pid=$!
          # Poll for the first child exit; wait -n is unavailable on
          # Bash 3.2, and both children inherit the service log.
          while kill -0 "$backend_pid" 2>/dev/null && kill -0 "$frontend_pid" 2>/dev/null; do
            sleep 1
          done
          set +e
          if ! kill -0 "$backend_pid" 2>/dev/null; then
            wait "$backend_pid"
            rc=$?
          else
            wait "$frontend_pid"
            rc=$?
          fi
          set -e
          alexandrie_cleanup
          trap - EXIT INT TERM
          exit "$rc"
          ;;
      esac
    EOS
    (libexec/"alexandrie").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node")/"node").to_s,
      "__VAR__"     => (var/"alexandrie").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"alexandrie", placeholder, escaped
    end

    bin.install_symlink libexec/"alexandrie"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "go+node",
    )
  end

  post_install_steps do
    mkdir_p "alexandrie", base: :var
  end

  def caveats
    <<~EOS
      Alexandrie (#{version}) is a self-hosted extended-Markdown notes
      and knowledge-base platform. Upstream distributes a Docker Compose
      stack (MySQL 8, RustFS S3 storage, Go API backend, Nuxt frontend);
      this formula builds the Go backend and Nuxt frontend from the
      pinned source tarball and supervises both behind one tap-facing
      port. The backend listens only on internal loopback
      127.0.0.1:18201 (its listen call is patched from all interfaces)
      and the Nuxt server listens on HOST/PORT, default
      127.0.0.1:18123 (upstream Docker defaults are frontend 8200 and
      backend 8201), proxying /api/** same-origin to the backend.
      Override HOST/PORT in the service env file to change the frontend
      bind; the internal backend port is fixed. The Nuxt server requires
      Node 26.x (the upstream Dockerfile pin) and refuses other majors.

      MySQL/MariaDB is required and external; no database server is
      bundled. Create a database and user, then set all five database
      variables so the backend can connect at startup:
        DATABASE_HOST      default 127.0.0.1
        DATABASE_PORT      default 3306
        DATABASE_NAME      default alexandrie
        DATABASE_USER      required
        DATABASE_PASSWORD  required
      The backend applies its embedded golang-migrate SQL schema
      migrations on every startup (there is no separate migrate CLI or
      command); create the database itself before first start. Upstream's
      compose pins MySQL 8.0; a compatible MariaDB also works for the
      pinned schema. Back up the database before upgrades because
      migrations are forward-only.

      Required environment variables (the launcher exits before starting
      any child when DATABASE_USER, DATABASE_PASSWORD, or JWT_SECRET is
      empty):
        DATABASE_USER      MySQL/MariaDB user
        DATABASE_PASSWORD  that user's password
        JWT_SECRET         strong random secret (openssl rand -hex 32);
                           changing it signs every user out
      Public URL and cookie settings:
        FRONTEND_URL       public origin users open, e.g.
                           http://127.0.0.1:18123 loopback-only or your
                           https://notes.example.com behind a TLS
                           reverse proxy; used for password-reset links
                           and CORS. Default http://127.0.0.1:18123.
        NUXT_PUBLIC_BASE_URL
                           defaults to FRONTEND_URL and is used for
                           canonical/OG metadata; NUXT_PUBLIC_I18N_BASE_URL
                           defaults to the same value for the i18n SEO
                           links.
        ALLOW_UNSECURE     default true (plain HTTP loopback cookies);
                           set false behind HTTPS so auth cookies carry
                           Secure, matching upstream's production note.
        COOKIE_DOMAIN      leave empty for host-only cookies with the
                           single-port same-origin deployment; set only
                           if split frontend/API hostnames need a shared
                           cookie domain (no scheme, no port).
      Optional application flags include CONFIG_DISABLE_SIGNUP,
      CONFIG_DISABLE_NATIVE_LOGIN, NUXT_PUBLIC_CONFIG_DISABLE_SIGNUP_PAGE,
      NUXT_PUBLIC_CONFIG_DISABLE_LANDING_PAGE, CONFIG_OIDC_PROVIDER_AUTO_REDIRECT
      and OIDC_<n>_* provider variables (n=1..10), SMTP_HOST/SMTP_MAIL/
      SMTP_MAIL_FROM/SMTP_PASSWORD for password-reset mail, and
      ADMIN_ACCOUNTS (comma-separated user IDs). A pristine upstream env
      reference is not required: the variable surface above is the
      supported subset; see the upstream docs in the source repository.

      No default account is seeded. Register the first regular user via
      the frontend signup page (/signup) while the service is reachable
      on loopback, then optionally promote that account to application
      admin: put its user ID (SELECT id, username FROM users;) in
      ADMIN_ACCOUNTS in the service env file and restart so
      LoadAppAdmins grants the role on startup. Use
      CONFIG_DISABLE_SIGNUP=true (and optionally
      NUXT_PUBLIC_CONFIG_DISABLE_SIGNUP_PAGE=true) after creating the
      accounts you need to close public registration.

      Optional S3-compatible object storage is not bundled: upstream's
      compose RustFS service is not installed by this formula. With
      MINIO_ENDPOINT, MINIO_PUBLIC_URL, MINIO_ACCESSKEY, MINIO_SECRETKEY
      and MINIO_BUCKET unset, the backend starts with no S3 client, so
      Markdown notes, workspaces and sharing work while file/avatar
      uploads and ZIP import/export/backup stay disabled. To enable
      them, point MINIO_* at an external S3-compatible endpoint (for
      example RustFS, MinIO, Garage, or AWS), set NUXT_PUBLIC_BASE_CDN
      and NUXT_PUBLIC_CDN_ENDPOINT to the public object URL/base path
      (default endpoint /alexandrie/ matching bucket alexandrie), and
      restart. Use MINIO_SECURE=true|false to match endpoint TLS;
      MINIO_CA_PATH is an optional custom CA file path, and
      MINIO_INSECURE_TLS=true disables verification (not recommended).

      For the brew-managed service, supply the variables through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades). Never
      commit secrets to this formula's `environment_variables`. Resolve
      the config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/alexandrie.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DATABASE_HOST=127.0.0.1
        DATABASE_PORT=3306
        DATABASE_NAME=alexandrie
        DATABASE_USER=alexandrie
        DATABASE_PASSWORD=<strong database password>
        JWT_SECRET=<openssl rand -hex 32 output>
        FRONTEND_URL=http://127.0.0.1:18123
        ALLOW_UNSECURE=true
      WARNING (Linux): that mode 600 is only the condition for
      Homebrew to accept the file; it does not keep the values
      confidential under `brew services`. Homebrew merges the file's
      values into the generated systemd user unit and installs that
      unit mode 0644, so any local user who can traverse your home
      directory can read the database password and JWT secret from
      the unit. On a multi-user host, do not use the brew service
      with real secrets; run `alexandrie` directly with the variables
      set in a mode-600 file sourced by your own shell instead. On
      Homebrew < 6.0.15 the env file is ignored: upgrade Homebrew, or
      run `alexandrie` directly with the variables set in your shell.

      The brew service binds loopback 127.0.0.1:18123 in plain HTTP
      (Nitro has no TLS listener configured). For LAN or public use,
      set HOST/PORT in the env file only when you intend a non-loopback
      bind, set FRONTEND_URL (and NUXT_PUBLIC_BASE_URL) to your public
      https:// origin, set ALLOW_UNSECURE=false, and put your own TLS
      reverse proxy in front of the bind; restart with
      `brew services restart alexandrie`. The same-origin Nitro proxy
      keeps browser API calls on /api/** without a second exposed port.
      Verify a running instance with:
        curl http://127.0.0.1:18123/api/auth/oidc/providers
      (returns HTTP 404 with a JSON status when OIDC is not configured,
      or HTTP 200 when providers are configured; either confirms the
      frontend proxy and backend are up).

      Data lives in the external MySQL/MariaDB database and, only when
      S3 is configured, in that object store; `var/alexandrie` is a
      local marker/working directory. Service logs are at
      #{var}/log/alexandrie.log. The standalone package
      (pkg/packages.json) ships the same launcher and app tree; its
      relocation rewrites the baked node path to node from PATH and the
      var default to <package>/var/alexandrie, and the host must provide
      Node 26.x. The static Go backend needs no bundled shared libraries
      beyond the host loader path. Licence: MIT.
    EOS
  end

  service do
    run [opt_bin/"alexandrie"]
    keep_alive true
    working_dir var
    environment_variables PATH: std_service_path_env,
                          HOST: "127.0.0.1",
                          PORT: "18123"
    log_path var/"log/alexandrie.log"
    error_log_path var/"log/alexandrie.log"
  end

  test do
    assert_predicate bin/"alexandrie", :executable?
    shell_output("bash -n #{libexec}/alexandrie")
    help = shell_output("#{bin}/alexandrie --help")
    assert_match "Usage: alexandrie", help
    assert_match "18201", help
    assert_match "18123", help

    version_out = shell_output("#{bin}/alexandrie --version")
    assert_match "alexandrie #{version} (upstream Smaug6739/Alexandrie #{version})",
                 version_out

    # Keg layout: Go backend, email templates, built Nuxt output.
    assert_path_exists libexec/"alexandrie-app/alexandrie-backend"
    assert_path_exists libexec/"alexandrie-app/emails/account-create.html"
    assert_path_exists libexec/"alexandrie-app/frontend/.output/server/index.mjs"
    refute_empty Dir[libexec/"alexandrie-app/frontend/.output/public/_nuxt/*.js"]
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]

    launcher = (libexec/"alexandrie").read
    assert_match 'ALEXANDRIE_NODE_MAJOR="26"', launcher
    assert_match 'ALEXANDRIE_BACKEND_PORT="18201"', launcher
    assert_match "18123", launcher
    nitro = (libexec/"alexandrie-app/frontend/.output/server/chunks/nitro/nitro.mjs").read
    assert_match "127.0.0.1:18201/api/**", nitro
    refute_match "localhost:3000", nitro

    # Missing required env fails before any child starts.
    output = shell_output(
      "env -u DATABASE_USER -u DATABASE_PASSWORD -u JWT_SECRET #{bin}/alexandrie 2>&1",
      1,
    )
    assert_match "DATABASE_USER", output
    assert_match "DATABASE_PASSWORD", output
    assert_match "JWT_SECRET", output

    # Service wiring carries loopback/port only, never secrets.
    generated = service.to_systemd_unit
    assert_match "18123", generated
    assert_match "127.0.0.1", generated
    refute_match(/JWT_SECRET|DATABASE_PASSWORD/, generated)

    assert_match "DATABASE_PASSWORD", caveats
    assert_match "JWT_SECRET", caveats
    assert_match "MINIO_", caveats
    assert_match "not bundled", caveats
    assert_match "127.0.0.1:18123", caveats
    assert_match "0644", caveats
  end
end
