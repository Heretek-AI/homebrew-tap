class Vaultls < Formula
  desc "Self-hosted web app to manage mTLS certificates"
  homepage "https://github.com/7ritn/VaulTLS"
  url "https://github.com/7ritn/VaulTLS/archive/refs/tags/v1.4.1.tar.gz"
  sha256 "f87149e2b538bf6cca5fbbc0a71cb003b794c391d3dba3e03d83f6b8253451f4"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "node@26" => :build
  depends_on "pkgconf" => :build
  depends_on "rust" => :build
  # The Rust openssl crate links libssl/libcrypto dynamically, so
  # openssl@3 is a runtime dependency (also present at build time for
  # openssl-sys via pkg-config/OPENSSL_DIR below).
  depends_on :linux
  depends_on "nginx"
  depends_on "openssl@3"

  # Upstream (7ritn/VaulTLS) ships only a container image
  # (ghcr.io/7ritn/vaultls, built from the root Containerfile) and no
  # binary release assets for v1.4.1. The image is two stages this
  # formula mirrors from the pinned source tarball:
  #   * frontend: node:26 + `npm install`/`npm run build` (Vue/Vite,
  #     `npm run build` = vue-tsc type-check + vite build) producing
  #     dist/, served by nginx with an index.html fallback;
  #   * backend: rust 1.97 + `cargo build --release --locked` in
  #     backend/ (here: the same locked release build via
  #     `cargo install --locked --path backend`, crates prefetched
  #     in the fetch phase), a Rocket HTTP API on the hardcoded internal port
  #     3737 (backend/src/constants.rs API_PORT; the container's
  #     nginx proxies /api/ there), using bundled SQLCipher
  #     (rusqlite "bundled-sqlcipher") for its SQLite database.
  # The container's final stage runs nginx in front of the backend
  # (tini + container/entrypoint.sh), with a second nginx server on
  # 2277 serving only the CRL files under /app/data/crl/. This
  # formula supervises the same two processes from one launcher
  # (openregex pattern): nginx binds loopback on the tap port and
  # proxies /api/ to the backend, and serves the CRL directory under
  # /crl/ on that same tap port instead of a second listener.
  #
  # Two upstream quirks are patched/handled at build time:
  #   * LoginView.vue references the logo by the absolute container
  #     path /app/assets/logo.png (the Containerfile copies
  #     assets/logo.png to /app/assets/, outside the frontend tree,
  #     so Vite resolves it only in that layout). Outside the
  #     container the build cannot resolve it; the formula copies
  #     the logo into frontend/public/ and rewrites the reference
  #     to /logo.png, which Vite ships verbatim in dist/.
  #   * The backend's /api/server/version endpoint reports
  #     VAULTLS_VERSION from Cargo.toml, which upstream left at
  #     1.4.0 in the v1.4.1 tag (a dependency-security respin). The
  #     formula does not rewrite the locked manifest; the launcher
  #     --version and this formula are the 1.4.1 identity.
  #
  # The backend reads every path relative to its working directory
  # (settings.json, database.db3, ./ca, ./crl, ./krl in
  # backend/src/constants.rs) and writes settings.json (which can
  # hold the OIDC/mail secrets set in the web UI) there, so the
  # launcher runs it with cwd var/vaultls and that tree is kept
  # mode 0700. The backend refuses to start without
  # VAULTLS_API_SECRET (lib.rs get_secret().expect()); see caveats.

  def fetch
    # Homebrew sandbox contract (formula_installer.rb, Homebrew
    # 7.0.21, see Formula/dasharr.rb): when `def fetch` exists, the
    # install phase runs with unconditional deny_all_network, so the
    # npm registry fetch must live here in `fetch`: with an empty npm
    # cache, `npm ci` in install cannot download frontend
    # dependencies. Both phases share buildpath, so the logo patch
    # and `npm run build` stay in install.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").atomic_write ""

    # node@26 is keg-only (an alias of node while 26 is current);
    # its lifecycle/build scripts resolve `node`/`npm` from PATH,
    # so put its bin first (mermaid-live-editor pattern).
    ENV.prepend_path "PATH", (formula_opt_bin("node@26")/"node").dirname

    (buildpath/"frontend").cd do
      # npm fetch hardening (tap standard, see CONTRIBUTING.md):
      # serialize tarball fetches and retry with backoff. Flags
      # verified against brew-bundled npm 11.x.
      system "npm", "ci", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
    end
    system "cargo", "fetch", *std_cargo_fetch_args,
           "--manifest-path", (buildpath/"backend/Cargo.toml").to_s
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # npm/cargo caches must stay sandbox-local (phanpy pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").atomic_write ""

    # node@26 is keg-only (an alias of node while 26 is current);
    # its lifecycle/build scripts resolve `node`/`npm` from PATH,
    # so put its bin first (mermaid-live-editor pattern).
    ENV.prepend_path "PATH", (formula_opt_bin("node@26")/"node").dirname

    # --- Frontend (upstream Containerfile frontend-builder stage) --
    # Sanctioned deviation from the container layout (see header
    # comment): ship the logo as a public file and point LoginView
    # at /logo.png so the Vite build resolves outside /app.
    logo_src = buildpath/"assets/logo.png"
    odie "assets/logo.png missing from upstream tarball" unless logo_src.exist?
    cp logo_src, buildpath/"frontend/public/logo.png"
    inreplace buildpath/"frontend/src/views/LoginView.vue",
              "/app/assets/logo.png", "/logo.png"

    frontend_src = buildpath/"frontend"
    # Dependencies arrive via the fetch phase (`npm ci` there,
    # sharing buildpath); only the offline build runs here.
    frontend_src.cd do
      system "npm", "run", "build"
    end
    odie "frontend index.html missing from vite build output" \
      unless (frontend_src/"dist/index.html").exist?
    odie "frontend logo.png missing from vite build output" \
      unless (frontend_src/"dist/logo.png").exist?

    frontend_dir = libexec/"frontend"
    frontend_dir.mkpath
    cp_r frontend_src/"dist/.", frontend_dir

    # --- Backend (upstream Containerfile backend-builder stage) ----
    # openssl-sys needs the brewed OpenSSL headers/library rather
    # than whatever the build host happens to provide; pkgconf (the
    # build dependency above) plus OPENSSL_DIR make the lookup
    # deterministic, and the runtime dependency keeps the poured
    # bottle's libssl/libcrypto resolvable.
    ENV["OPENSSL_DIR"] = formula_opt_prefix("openssl@3").to_s
    # Cargo install into libexec (the upstream binary is named
    # "backend", a generic name the tap does not link into bin/);
    # crates were prefetched in the fetch phase and the install
    # runs offline against the committed backend/Cargo.lock.
    system "cargo", "install", *std_cargo_args(root: libexec, path: "backend")
    backend_bin = libexec/"bin/backend"
    odie "rust backend binary missing from cargo install output" \
      unless backend_bin.exist?
    mv backend_bin, libexec/"vaultls-backend"
    rmdir libexec/"bin"
    (libexec/"vaultls-backend").chmod 0755

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types,
    # phanpy/openregex pattern) and carrying upstream's extra type
    # for the CRL files served under /crl/
    # (container/nginx.conf: application/pkix-crl crl).
    (libexec/"nginx-mime.types").write <<~MIME
      types {
          text/html html htm shtml;
          text/css css;
          text/javascript js mjs;
          application/json json;
          application/ld+json jsonld;
          application/pdf pdf;
          application/pkix-crl crl;
          application/octet-stream bin exe dll deb dmg iso img msi;
          image/gif gif;
          image/jpeg jpeg jpg;
          image/png png;
          image/svg+xml svg;
          image/webp webp;
          image/x-icon ico;
          image/avif avif;
          font/woff woff;
          font/woff2 woff2;
          font/ttf ttf;
          font/otf otf;
          audio/mpeg mp3;
          audio/ogg ogg;
          video/mp4 mp4;
          video/webm webm;
      }
    MIME

    # --- Launcher ---------------------------------------------------
    # One self-locating launcher (openregex/phanpy pattern): libexec
    # is derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from a standalone
    # layout. Only the nginx path and the var default are baked
    # below. The launcher supervises the nginx frontend (loopback
    # tap port, /api/ proxy to the backend's hardcoded internal
    # 3737, /crl/ static CRL directory on the same port) and the
    # Rust backend (cwd var/vaultls, ROCKET_ADDRESS pinned to
    # loopback; the backend port has no upstream knob).
    (libexec/"vaultls").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the vaultls Homebrew formula. Do not edit.
      set -euo pipefail

      VAULTLS_VERSION="__VERSION__"
      VAULTLS_NGINX="__NGINX__"
      VAULTLS_VAR_DEFAULT="__VAR__"

      vaultls_usage() {
        cat <<'USAGE'
      Usage: vaultls [command]

        (no command)  run the nginx frontend and the Rust backend together
        backend       run only the Rust backend API (internal port 3737)
        frontend      run only the nginx frontend (serves the web UI,
                      proxies /api/ to the backend, serves /crl/)

      The backend requires VAULTLS_API_SECRET (a 256-bit base64
      string, e.g. `openssl rand -base64 32`) in the environment or
      at /run/secrets/VAULTLS_API_SECRET; see the formula caveats.
      Ports: frontend VAULTLS_HOST/VAULTLS_PORT (defaults
      127.0.0.1/18063), internal backend 3737 (upstream-hardcoded,
      loopback only via ROCKET_ADDRESS). State (database.db3,
      settings.json, ca/, crl/, krl/) lives under
      $VAULTLS_VAR (default var/vaultls).
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          vaultls_usage
          exit 0
          ;;
        --version)
          printf 'vaultls %s (upstream 7ritn/VaulTLS %s)\n' \
            "$VAULTLS_VERSION" "$VAULTLS_VERSION"
          exit 0
          ;;
        "") MODE="all" ;;
        backend|frontend) MODE="$1" ;;
        *)
          printf 'vaultls: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from a standalone layout.
      VAULTLS_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      VAULTLS_VAR="${VAULTLS_VAR:-$VAULTLS_VAR_DEFAULT}"
      VAULTLS_PORT="${VAULTLS_PORT:-18063}"
      VAULTLS_HOST="${VAULTLS_HOST:-127.0.0.1}"
      # VAULTLS_HOST/VAULTLS_PORT are rendered into the generated
      # nginx.conf below; reject anything that is not a plain
      # host/port before rendering.
      if [[ ! "$VAULTLS_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$VAULTLS_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'vaultls: error: invalid VAULTLS_HOST/VAULTLS_PORT\n' >&2
        exit 1
      fi

      # The backend panics in lib.rs when VAULTLS_API_SECRET is
      # unset; fail up front with the variable name instead. The
      # /run/secrets fallback mirrors upstream get_secret().
      vaultls_require_secret() {
        if [[ -z "${VAULTLS_API_SECRET:-}" ]] \
          && [[ ! -f /run/secrets/VAULTLS_API_SECRET ]]; then
          printf 'vaultls: error: VAULTLS_API_SECRET is not set (see vaultls --help and the formula caveats)\n' >&2
          exit 1
        fi
      }

      # State can hold CA private keys and plaintext OIDC/mail secrets
      # (settings.json), so create or repair the actual state root
      # (default or operator-overridden VAULTLS_VAR) owner-only before
      # either component writes to it. umask 077 keeps a newly created
      # directory private before chmod, including under a 022 caller.
      vaultls_prepare_var() {
        (umask 077; mkdir -p "$VAULTLS_VAR")
        chmod 0700 "$VAULTLS_VAR"
      }

      # Escape a value for use inside a double-quoted nginx config
      # argument: a quote or backslash in VAULTLS_VAR (or in an
      # install prefix) would otherwise terminate or escape the quoted
      # nginx token early and nginx would reject the generated config.
      # Backslashes are escaped first, then quotes. Shell quoting and
      # the install-time placeholder escaping do not cover this.
      vaultls_nginx_escape() {
        local value="$1"
        value="${value//\\/\\\\}"
        value="${value//\"/\\\"}"
        printf '%s' "$value"
      }

      vaultls_prepare_backend() {
        vaultls_require_secret
        vaultls_prepare_var
        # The backend resolves settings.json, database.db3, ca/,
        # crl/ and krl/ relative to its working directory, exactly
        # as in the container (/app/data).
        mkdir -p "$VAULTLS_VAR/ca" "$VAULTLS_VAR/crl" "$VAULTLS_VAR/krl"
        cd "$VAULTLS_VAR"
        # Upstream hardcodes the API port (3737, merged over the
        # Rocket environment in lib.rs) but not the bind address;
        # pin the address to loopback so the API is reachable only
        # through the nginx frontend on the tap port.
        export ROCKET_ADDRESS=127.0.0.1
      }

      vaultls_start_backend() {
        vaultls_prepare_backend
        exec "$VAULTLS_LIBEXEC/vaultls-backend"
      }

      VAULTLS_FRONTEND_CONF=""
      VAULTLS_FRONTEND_RUN_DIR=""

      vaultls_prepare_frontend() {
        vaultls_prepare_var
        local run_dir="$VAULTLS_VAR/run/nginx"
        mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
          "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
          "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi" \
          "$VAULTLS_VAR/crl"
        # Canonicalize run_dir and the CRL directory before rendering
        # nginx.conf: nginx resolves a relative -c filename against
        # the -p prefix, so a relative VAULTLS_VAR would fail to
        # start (phanpy pattern).
        run_dir="$(cd "$run_dir" && pwd -P)"
        local crl_dir
        crl_dir="$(cd "$VAULTLS_VAR/crl" && pwd -P)"
        cp "$VAULTLS_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
        # Rendered on every launch from the current env, so port/host
        # overrides take effect on the next (re)start. Every rendered
        # path is nginx-escaped before it enters the double-quoted
        # argument, so quotes, backslashes, braces and spaces in the
        # install prefix or VAULTLS_VAR stay literal. The backend
        # port (3737) is upstream-hardcoded, so it is a literal here,
        # not an environment knob.
        local escaped_run_dir escaped_crl_dir escaped_libexec
        escaped_run_dir="$(vaultls_nginx_escape "$run_dir")"
        escaped_crl_dir="$(vaultls_nginx_escape "$crl_dir")"
        escaped_libexec="$(vaultls_nginx_escape "$VAULTLS_LIBEXEC")"
        cat > "$run_dir/nginx.conf" <<EOF
      pid "$escaped_run_dir/nginx.pid";
      error_log "$escaped_run_dir/logs/error.log";
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          access_log "$escaped_run_dir/logs/access.log";
          client_body_temp_path "$escaped_run_dir/tmp/client_body";
          proxy_temp_path "$escaped_run_dir/tmp/proxy";
          fastcgi_temp_path "$escaped_run_dir/tmp/fastcgi";
          uwsgi_temp_path "$escaped_run_dir/tmp/uwsgi";
          scgi_temp_path "$escaped_run_dir/tmp/scgi";
          include "$escaped_run_dir/mime.types";
          default_type application/octet-stream;
          sendfile on;
          server {
              listen ${VAULTLS_HOST}:${VAULTLS_PORT};
              server_name localhost;
              root "$escaped_libexec/frontend";
              index index.html;
              location / { try_files \$uri \$uri/ /index.html; }
              location /api/ {
                  proxy_pass http://127.0.0.1:3737;
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
                  proxy_set_header X-Forwarded-Proto \$scheme;
              }
              location /crl/ {
                  alias "$escaped_crl_dir/";
                  try_files \$uri =404;
                  add_header Cache-Control "public, max-age=3600";
              }
          }
      }
      EOF
        VAULTLS_FRONTEND_CONF="$run_dir/nginx.conf"
        VAULTLS_FRONTEND_RUN_DIR="$run_dir"
      }

      vaultls_start_frontend() {
        vaultls_prepare_frontend
        exec "$VAULTLS_NGINX" -c "$VAULTLS_FRONTEND_CONF" \
          -p "$VAULTLS_FRONTEND_RUN_DIR" -g 'daemon off;'
      }

      # Run one supervised component in a wrapper that survives its
      # child so the exit status is written to the FIFO even if the
      # child exits before the parent starts reading. The FIFO keeps
      # the notification queued until read (Bash 3.2 compatible: no
      # `wait -n`, which also drops jobs that finished before it ran).
      vaultls_supervise() {
        local mode="$1"
        local status_fifo="$2"
        local child_pid=""
        local reported=0
        local rc=0

        trap 'rc=$?; if [[ "$reported" -eq 0 ]]; then printf "%s %s\n" "$mode" "$rc" > "$status_fifo" 2>/dev/null || true; fi' EXIT
        trap 'if [[ -n "$child_pid" ]]; then kill "$child_pid" 2>/dev/null || true; wait "$child_pid" 2>/dev/null || true; fi; exit 143' TERM
        trap 'if [[ -n "$child_pid" ]]; then kill "$child_pid" 2>/dev/null || true; wait "$child_pid" 2>/dev/null || true; fi; exit 130' INT

        case "$mode" in
          backend)
            vaultls_prepare_backend
            "$VAULTLS_LIBEXEC/vaultls-backend" &
            ;;
          frontend)
            vaultls_prepare_frontend
            "$VAULTLS_NGINX" -c "$VAULTLS_FRONTEND_CONF" \
              -p "$VAULTLS_FRONTEND_RUN_DIR" -g 'daemon off;' &
            ;;
        esac
        child_pid=$!
        set +e
        wait "$child_pid"
        rc=$?
        set -e
        reported=1
        trap - EXIT INT TERM
        printf '%s %s\n' "$mode" "$rc" > "$status_fifo" 2>/dev/null || true
        exit "$rc"
      }

      case "$MODE" in
        backend) vaultls_start_backend ;;
        frontend) vaultls_start_frontend ;;
        all)
          vaultls_require_secret
          vaultls_prepare_var
          (umask 077; mkdir -p "$VAULTLS_VAR/run/supervisor")
          supervisor_dir="$(cd "$VAULTLS_VAR/run/supervisor" && pwd -P)"
          status_fifo="$supervisor_dir/exits.$$.fifo"
          rm -f "$status_fifo"
          mkfifo "$status_fifo"
          # Install cleanup before the first spawn: a SIGTERM landing
          # between spawns must not orphan an already-started
          # component (it would keep holding its port). The PID
          # variables start empty and `jobs -p` in the cleanup also
          # covers the interval between a spawn and its PID
          # assignment. INT/TERM exit via the EXIT trap so cleanup
          # runs on every path.
          backend_pid=""
          frontend_pid=""
          fifo_open=0
          # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
          vaultls_cleanup() {
            local pid
            local job_pids
            job_pids="$(jobs -p)"
            # Word-splitting $job_pids is intended: it is a
            # newline-separated list of bare PIDs.
            # shellcheck disable=SC2086
            for pid in "$backend_pid" "$frontend_pid" $job_pids; do
              [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
            done
            if [[ "$fifo_open" -eq 1 ]]; then
              exec 3<&-
              fifo_open=0
            fi
            rm -f "$status_fifo"
          }
          trap vaultls_cleanup EXIT
          trap 'exit 143' TERM
          trap 'exit 130' INT
          vaultls_supervise backend "$status_fifo" &
          backend_pid=$!
          vaultls_supervise frontend "$status_fifo" &
          frontend_pid=$!
          # Keep the FIFO read end open through cleanup so a late
          # wrapper report never blocks on opening the writer.
          exec 3< "$status_fifo"
          fifo_open=1
          set +e
          IFS=' ' read -r exited_mode rc <&3
          read_rc=$?
          set -e
          if [[ "$read_rc" -ne 0 || -z "${exited_mode:-}" ]]; then
            rc=1
          fi
          kill "$backend_pid" "$frontend_pid" 2>/dev/null || true
          wait "$backend_pid" 2>/dev/null || true
          wait "$frontend_pid" 2>/dev/null || true
          exec 3<&-
          fifo_open=0
          rm -f "$status_fifo"
          trap - EXIT INT TERM
          exit "$rc"
          ;;
      esac
    EOS
    (libexec/"vaultls").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"vaultls").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"vaultls", placeholder, escaped
    end

    bin.install_symlink libexec/"vaultls"

    (var/"vaultls").mkpath
    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "rust+node+nginx",
      builder: "npm ci + npm run build (frontend, node@26) with the " \
               "LoginView logo reference rewritten to the public " \
               "/logo.png, then cargo install --locked --path " \
               "backend (backend, rust build dep, openssl@3)",
      config:  "launcher supervises nginx (127.0.0.1:18063, /api/ " \
               "proxy to backend 127.0.0.1:3737, /crl/ alias) + " \
               "vaultls-backend with cwd var/vaultls",
    )
  end

  # The backend state (database.db3 holding CA private keys and
  # password hashes, settings.json which the web UI can fill with
  # OIDC/mail secrets, plus ca/, crl/ and krl/) lives under
  # var/vaultls; the launcher also renders its nginx runtime tree
  # under var/vaultls/run/nginx on every frontend start. Create the
  # directories at install time and keep the state tree owner-only.
  post_install_steps do
    mkdir_p "vaultls/ca", base: :var
    mkdir_p "vaultls/crl", base: :var
    mkdir_p "vaultls/krl", base: :var
    mkdir_p "vaultls/run/nginx/logs", base: :var
    mkdir_p "vaultls/run/nginx/tmp/client_body", base: :var
    mkdir_p "vaultls/run/nginx/tmp/proxy", base: :var
    mkdir_p "vaultls/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "vaultls/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "vaultls/run/nginx/tmp/scgi", base: :var
    set_permissions "vaultls", "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      VaulTLS (7ritn/VaulTLS) is a self-hosted web app for issuing
      and managing mTLS (and SSH) certificates. Upstream ships
      only a container image; this formula builds the same two
      stages from the pinned v#{version} source tarball (Vue
      frontend via node@26 `npm run build`, Rust/Rocket backend
      via `cargo install --locked --path backend`) and supervises them
      from one launcher, mirroring container/nginx.conf: nginx
      serves the web UI on loopback port 127.0.0.1:18063 and
      proxies /api/ to the backend, which listens only on the
      internal loopback port 127.0.0.1:3737 (upstream-hardcoded;
      there is no environment knob for the backend port, and
      ROCKET_PORT does not override it). CRL files are served
      under /crl/ on the same tap port (upstream's container
      exposes them on a separate public port 2277 instead). Front
      the loopback port with your own TLS reverse proxy before
      exposing VaulTLS beyond this host; upstream's model is
      "the app should be behind a reverse proxy for TLS
      handling".

      One secret is required before the service can start:
      VAULTLS_API_SECRET, a 256-bit base64 string (Rocket secret
      key). The backend exits immediately without it, and the
      launcher checks for it up front. Provision it at
      /run/secrets/VAULTLS_API_SECRET (upstream get_secret()), for
      example with systemd-tmpfiles or your LXC setup, mode 0600
      and readable by the user running the service. Never put it
      in the brew-services env file and never commit it to this
      formula: Homebrew serializes env-file values into the
      generated systemd unit, which it installs mode 0644, so
      other local users could read the secret. Generate it with:
        openssl rand -base64 32
      Restart the (non-sudo) user service:
        brew services restart vaultls
      For a direct shell launch you can instead export
      VAULTLS_API_SECRET in your own shell. Non-secret settings
      (VAULTLS_INSECURE, VAULTLS_HOST, VAULTLS_PORT, ...) may still
      go in the per-service environment file that `brew services`
      reads on every (re)start (Homebrew 6.0.15+; it persists
      across upgrades). Resolve the config home the way brew does
      (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/vaultls.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew
      < 6.0.15 the env file is ignored: upgrade Homebrew, or run
      `vaultls` directly with VAULTLS_API_SECRET set in your
      shell instead of via the service.

      The brew service sets VAULTLS_HOST=127.0.0.1,
      VAULTLS_PORT=18063 and VAULTLS_INSECURE=true. The last one
      is required for password/OIDC login over plain loopback
      HTTP (without it the auth cookies are Secure-only and the
      browser never sends them); when you put a TLS reverse
      proxy in front, set VAULTLS_INSECURE=false in the env file
      above so the cookies stay Secure. Override VAULTLS_HOST /
      VAULTLS_PORT there too if you need a different bind.

      First run: open http://127.0.0.1:18063/ and complete the
      web setup (upstream creates the initial TLS CA
      automatically on setup; database.db3, settings.json, ca/,
      crl/ and krl/ are created under #{var}/vaultls, mode 0700
      because settings.json can hold the OIDC/mail secrets you
      save in the web UI in plaintext). Verify a running
      instance with:
        curl http://127.0.0.1:18063/api/server/version
      Note: that endpoint reports the backend's compiled-in
      version, which upstream left at v1.4.0 in the v1.4.1 tag;
      `vaultls --version` (and this formula) is #{version}.

      Optional upstream environment (see the upstream README):
      VAULTLS_URL (public base URL, also settable in the web UI),
      VAULTLS_OIDC_* / VAULTLS_MAIL_* for OIDC login and expiry
      mail (all also settable in the web UI, except
      VAULTLS_OIDC_ADDITIONAL_AUDIENCES), VAULTLS_ACME_ENABLED=true
      to act as an ACME CA, and VAULTLS_CRL_DP_URL=<public base
      URL> to embed a CRL distribution point in issued
      certificates (the backend appends /crl/crl-<id>.crl, which
      this formula serves on the tap port). VAULTLS_DB_SECRET
      encrypts the database at rest: upstream warns this is
      one-way ("Data is retained. It is not possible to go
      back"), so only set it deliberately, e.g. in the env file
      before first start.

      Reset a forgotten user password (upstream FAQ): stop the
      service (brew services stop vaultls), then run one-shot,
      with the same VAULTLS_API_SECRET in your shell:
        VAULTLS_ACCOUNT_EMAIL=<user email> \\
        VAULTLS_ACCOUNT_PASSWORD=<new password> \\
        vaultls backend
      The backend updates the password and exits without
      serving; do not run it with these variables set during
      normal operation, and unset them afterwards.

      The launcher renders its nginx config under
      #{var}/vaultls/run/nginx at every frontend start; service
      logs are at #{var}/log/vaultls.log and nginx logs under
      that run tree's logs/ directory. At trace log level the
      upstream backend may log secrets (VAULTLS_LOG_LEVEL=trace
      prints the Rocket secret); keep the default log level.
    EOS
  end

  service do
    run [opt_bin/"vaultls"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix, which
    # the launcher's `env bash` lookup needs.
    environment_variables PATH:             std_service_path_env,
                          VAULTLS_HOST:     "127.0.0.1",
                          VAULTLS_PORT:     "18063",
                          VAULTLS_INSECURE: "true",
                          ROCKET_ADDRESS:   "127.0.0.1"
    log_path var/"log/vaultls.log"
    error_log_path var/"log/vaultls.log"
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula): the Rust
    # backend must not reference missing libraries (libssl/
    # libcrypto come from the openssl@3 runtime dependency).
    if OS.linux?
      out = shell_output("ldd #{libexec}/vaultls-backend 2>&1")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: --help/--version are read-only and must not
    # need the secret, nginx, or a writable var tree.
    assert_predicate bin/"vaultls", :executable?
    assert_predicate libexec/"vaultls-backend", :executable?
    shell_output("bash -n #{libexec}/vaultls")
    help = shell_output("#{bin}/vaultls --help")
    assert_match "Usage: vaultls", help
    assert_match "18063", help
    version_out = shell_output("#{bin}/vaultls --version")
    assert_match "vaultls #{version} (upstream 7ritn/VaulTLS #{version})",
                 version_out

    # Unknown subcommands are rejected before any backend work.
    output = shell_output("#{bin}/vaultls bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Host/port values are rendered into nginx.conf, so anything
    # but a plain host/port is rejected up front.
    output = shell_output("VAULTLS_PORT=abc #{bin}/vaultls frontend 2>&1", 1)
    assert_match "invalid VAULTLS_HOST", output

    # The backend requires VAULTLS_API_SECRET; the launcher must
    # refuse to start without it (and without its
    # /run/secrets/VAULTLS_API_SECRET fallback) instead of spawning
    # the backend into its expect() panic. Point a launcher copy's
    # fallback at a nonexistent testpath file so a host secret cannot
    # mask the rejection branch.
    secret_launcher = testpath/"vaultls-no-secret"
    secret_launcher.write(
      (libexec/"vaultls").read.gsub(
        "/run/secrets/VAULTLS_API_SECRET",
        (testpath/"missing-secrets/VAULTLS_API_SECRET").to_s,
      ),
    )
    secret_launcher.chmod 0755
    secret_out = shell_output(
      "env -u VAULTLS_API_SECRET VAULTLS_VAR=#{testpath}/var " \
      "#{secret_launcher} backend 2>&1", 1
    )
    assert_match "VAULTLS_API_SECRET is not set", secret_out

    # 3. Keg layout: the built frontend (including the logo the
    # container layout supplies at /app/assets/logo.png, here
    # shipped as the public /logo.png) and the mime-types copy
    # carrying upstream's CRL media type.
    assert_path_exists libexec/"frontend/index.html"
    assert_path_exists libexec/"frontend/logo.png"
    refute_empty Dir[libexec/"frontend/assets/*.js"]
    refute_empty Dir[libexec/"frontend/assets/*.css"]
    refute_match "/app/assets/logo.png",
                 Dir[libexec/"frontend/assets/*.js"].map { |f| File.read(f) }.join
    mime = (libexec/"nginx-mime.types").read
    assert_match "application/pkix-crl crl;", mime

    # 4. Launcher rendering, exercised against a stub nginx next
    # to a copy of the launcher so no real port or backend is
    # touched (phanpy stub pattern): the rendered loopback
    # listen, /api/ proxy to the hardcoded backend port, /crl/
    # alias, index.html fallback, and foreground flag must
    # appear.
    stub_root = testpath/"stub-libexec"
    (stub_root/"frontend").mkpath
    (stub_root/"frontend/index.html").write "<html>stub</html>"
    (stub_root/"vaultls-backend").write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-backend ROCKET_ADDRESS=%s\n' "${ROCKET_ADDRESS:-}"
      exit 0
    STUB
    (stub_root/"vaultls-backend").chmod 0755
    cp libexec/"nginx-mime.types", stub_root/"nginx-mime.types"
    stub_nginx = testpath/"stub-nginx"
    stub_nginx.write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-nginx args: %s\n' "$*"
      while (($#)); do
        case "$1" in
          -c) cat "$2"; shift 2 ;;
          *) shift ;;
        esac
      done
    STUB
    stub_nginx.chmod 0755
    stub_launcher = stub_root/"vaultls"
    stub_launcher.write(
      (libexec/"vaultls").read.gsub(
        (formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s
      ),
    )
    stub_launcher.chmod 0755
    output = shell_output(
      "VAULTLS_VAR=#{testpath}/stub-var VAULTLS_PORT=18063 " \
      "#{stub_launcher} frontend 2>&1",
    )
    assert_match "daemon off;", output
    assert_match "listen 127.0.0.1:18063;", output
    assert_match "proxy_pass http://127.0.0.1:3737;", output
    assert_match "try_files $uri $uri/ /index.html;", output
    assert_match "location /crl/", output

    # A relative VAULTLS_VAR must be canonicalized before nginx
    # sees it: nginx resolves a relative -c filename against the
    # -p prefix, so ./stub-rel-var would look for
    # <run_dir>./stub-rel-var/run/nginx/nginx.conf and fail.
    rel_output = shell_output(
      "cd #{testpath} && VAULTLS_VAR=./stub-rel-var " \
      "#{stub_launcher} frontend 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18063;", rel_output

    # Path values rendered into nginx.conf are quoted and escaped: a
    # quote or backslash in VAULTLS_VAR must not close the quoted
    # nginx token early. The real nginx binary (a runtime dependency)
    # must accept the rendered configuration.
    quoted_var = testpath/'stub-var"quo\\te {b} space'
    quoted_output = shell_output(
      "VAULTLS_VAR='#{quoted_var}' #{stub_launcher} frontend 2>&1",
    )
    quoted_run_dir = File.realpath((quoted_var/"run/nginx").to_s)
    escaped_run_dir = quoted_run_dir.gsub("\\") { "\\\\" }.gsub("\"") { "\\\"" }
    assert_match "pid \"#{escaped_run_dir}/nginx.pid\";", quoted_output
    assert_match "listen 127.0.0.1:18063;", quoted_output
    conf_path = (quoted_var/"run/nginx/nginx.conf").to_s
    real_nginx = (formula_opt_bin("nginx")/"nginx").to_s
    nginx_test_output = shell_output(
      "#{real_nginx} -t -c '#{conf_path}' " \
      "-p '#{quoted_run_dir}' -g 'daemon off;' 2>&1",
    )
    assert_match "syntax is ok", nginx_test_output

    # The actual state root must be created/kept owner-only even when
    # VAULTLS_VAR is overridden and the caller's umask is 022 (fresh
    # and pre-existing permissive directories, both initializers),
    # and the backend bind address stays pinned to loopback even if
    # ROCKET_ADDRESS is already set in the environment.
    fresh_var = testpath/"fresh-var"
    shell_output(
      "cd #{testpath} && umask 022 && VAULTLS_VAR=#{fresh_var} " \
      "#{stub_launcher} frontend 2>&1",
    )
    assert_equal 0700, fresh_var.stat.mode & 0777

    backend_var = testpath/"backend-var"
    backend_var.mkpath
    backend_var.chmod 0755
    backend_out = shell_output(
      "cd #{testpath} && umask 022 && VAULTLS_API_SECRET=dummy " \
      "ROCKET_ADDRESS=0.0.0.0 VAULTLS_VAR=#{backend_var} " \
      "#{stub_launcher} backend 2>&1",
    )
    assert_equal 0700, backend_var.stat.mode & 0777
    assert_match "ROCKET_ADDRESS=127.0.0.1", backend_out

    # 5. Service wiring and secret handling stay documented in
    # caveats and must not leak into the generated unit: the secret
    # is provisioned at /run/secrets/VAULTLS_API_SECRET (not the
    # brew-services env file), never baked into environment_variables.
    assert_match "127.0.0.1:18063", caveats
    assert_match "vaultls.env", caveats
    assert_match "chmod 600", caveats
    assert_match "VAULTLS_API_SECRET", caveats
    assert_match "/run/secrets/VAULTLS_API_SECRET", caveats
    refute_match "VAULTLS_API_SECRET=<", caveats
    # Linux-only formula (depends_on :linux): only the systemd
    # unit is ever generated.
    generated = service.to_systemd_unit
    assert_match "VAULTLS_PORT", generated
    assert_match "18063", generated
    assert_match "VAULTLS_INSECURE", generated
    refute_match(/VAULTLS_API_SECRET/, generated)

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "rust+node+nginx", manifest["runtime"]
  end
end
