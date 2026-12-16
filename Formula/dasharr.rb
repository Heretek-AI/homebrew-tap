class Dasharr < Formula
  desc "Dashboard of your indexers' usage"
  homepage "https://github.com/Arcadia-Solutions/Dasharr"
  url "https://github.com/Arcadia-Solutions/Dasharr/archive/refs/tags/0.5.1.tar.gz"
  sha256 "349ad873fceceab16ccbc05901d4077b8c44707e964b536f9813dfb4622b1c82"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "node" => :build
  depends_on "rust" => :build
  depends_on "nginx"
  # sqlx uses tls-native-tls, so openssl-sys builds against the brewed
  # OpenSSL 3 headers/libraries and the backend links libssl.so.3 /
  # libcrypto.so.3 at runtime.
  depends_on "openssl@3"

  # Homebrew 7.0.21 sandbox contract (formula_installer.rb): when
  # `def fetch` exists, the install phase runs with unconditional
  # `deny_all_network` (the "fetch has already downloaded everything,
  # so install stays offline" model; `allow_network_access!` cannot
  # reopen it there). Only the fetch phase keeps network access. The
  # npm registry fetch therefore lives here in `fetch`, not in
  # `install`: with an empty npm cache, `npm ci` in install cannot
  # download frontend dependencies. `npx vite build` stays in install
  # (both phases share buildpath), as does the offline
  # (`std_cargo_args` --offline) cargo install.

  def fetch
    (buildpath/"backend").cd do
      system "cargo", "fetch", *std_cargo_fetch_args
    end
    # utoipa-swagger-ui 9.0.2's build script downloads this zip during
    # `cargo install` unless SWAGGER_UI_DOWNLOAD_URL points at a local
    # file (its default `url` feature supports file://). Homebrew's
    # install phase is offline whenever `def fetch` exists, so fetch the
    # pinned v5.17.14 zipball here and hand install the file instead of
    # letting the build script reach github.com (bottle run 49802843224
    # / shadow publish 49802843583: curl (7) connection refused under
    # Landlock). It is fetched with curl rather than a resource because
    # utoipa-swagger-ui requires the zipball form (a tarball cannot be
    # embedded by its build script) and Homebrew's formula URL audit
    # rejects GitHub zipball URLs; the SHA-256 stays pinned here.
    swagger_ui_archive = buildpath/"swagger-ui.zip"
    system "curl", "--fail", "--location", "--silent", "--show-error",
           "--output", swagger_ui_archive,
           "https://github.com/swagger-api/swagger-ui/archive/refs/tags/v5.17.14.zip"
    swagger_ui_sha = Digest::SHA256.file(swagger_ui_archive).hexdigest
    if swagger_ui_sha != "481244d0812097b11fbaeef79f71d942b171617f9c9f9514e63acbe13e71ccdc"
      odie "Swagger UI archive checksum mismatch: #{swagger_ui_sha}"
    end
    # Serialize npm tarball fetches and retry with backoff (tap
    # standard, see CONTRIBUTING.md): bottle run 49695650278 failed
    # all three attempts fetching registry.npmjs.org tarballs (Linux
    # EACCES, macOS ENOTFOUND) with the default 15 parallel sockets,
    # while cargo/crates.io succeeded in the same jobs (fider,
    # Formula/fider.rb, carries the same --maxsockets 1 mitigation
    # for this flakiness). This is mitigation, not a guaranteed cure
    # for runner DNS/egress outages; std_npm_args stays for its
    # --ignore-scripts default. All four flags are defined by the npm
    # bundled with the brew node formula (verified against brew npm
    # 11.x `npm config ls`).
    (buildpath/"frontend").cd do
      system "npm", "ci", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
    end
  end

  # Upstream (Arcadia-Solutions/Dasharr, the successor the original
  # FrenchGithubUser/Dasharr README moved to) is a Rust backend plus a
  # Vue frontend, not a single binary: upstream publishes no binary
  # release assets for 0.5.1 (only the ghcr.io Docker image), so this
  # formula builds both pieces from the pinned source tarball,
  # mirroring the upstream Dockerfile stage by stage:
  #   * frontend: `npm ci`, then `npx vite build` (the Dockerfile runs
  #     vite directly, not `npm run build`), producing dist/. No
  #     frontend .env is shipped, so the API client falls back to
  #     window.location.origin and reaches the backend through nginx.
  #   * backend: `cargo install --locked --path backend` with
  #     SQLX_OFFLINE=true (the committed .sqlx/query-*.json cache),
  #     as the Dockerfile builder stage builds it. sqlx migrations
  #     are embedded (sqlx::migrate!) and run against the external
  #     PostgreSQL instance at startup; no database is bundled.
  # The backend itself serves only the JSON API under /api (behind an
  # `api-key` header check) and the embedded Swagger UI; it binds
  # 127.0.0.1:$WEB_SERVER_PORT (hardcoded host, no knob) and never
  # serves the frontend. The upstream Docker runtime therefore pairs
  # it with nginx serving dist/ and proxying /api/ to the backend, and
  # this formula's launcher supervises the same pair (the openregex
  # pattern): nginx is a runtime dependency, its config is rendered
  # under var/dasharr/run/nginx at launch, and the frontend binds the
  # tap port 18030 while the backend stays on internal loopback 18031
  # (upstream Docker: nginx on 80 proxying to the backend on 8080).
  # Required DATABASE_URL / API_KEY values are documented in caveats
  # and supplied via the per-service `brew services` env file, never
  # committed here. Outside Docker, upstream loads ./.env from the
  # working directory unless ENV=Docker, so the launcher defaults
  # ENV=Docker and configuration comes from the real environment.

  def install
    # openssl-sys must build against brewed OpenSSL 3, not any newer
    # system OpenSSL the locked crate does not yet support.
    openssl_prefix = formula_opt_prefix("openssl@3")
    ENV["OPENSSL_DIR"] = openssl_prefix.to_s
    ENV["OPENSSL_LIB_DIR"] = (openssl_prefix/"lib").to_s
    ENV["OPENSSL_INCLUDE_DIR"] = (openssl_prefix/"include").to_s
    ENV.prepend_path "PKG_CONFIG_PATH", openssl_prefix/"lib/pkgconfig"

    # --- Frontend (upstream Dockerfile builder_frontend) ----------------
    # Dependencies arrive via the fetch phase (`npm ci` there, sharing
    # buildpath and the sandboxed Homebrew npm cache, which stays
    # writable in install); only the dependency-free build runs here.
    frontend_src = buildpath/"frontend"
    frontend_src.cd do
      system "npx", "vite", "build"
    end
    frontend_dir = libexec/"frontend"
    frontend_dir.mkpath
    cp_r frontend_src/"dist/.", frontend_dir

    # --- Backend (upstream Dockerfile builder_backend) ------------------
    # Install into a buildpath staging root and ship only the binary,
    # as libexec/dasharr-backend: the upstream binary name `dasharr`
    # would otherwise collide with the launcher symlink in bin/.
    ENV["SQLX_OFFLINE"] = "true"
    swagger_ui_archive = buildpath/"swagger-ui.zip"
    ENV["SWAGGER_UI_DOWNLOAD_URL"] = "file://#{swagger_ui_archive}"
    cargo_root = buildpath/"cargo-root"
    system "cargo", "install", *std_cargo_args(root: cargo_root, path: "backend")
    libexec.install cargo_root/"bin/dasharr" => "dasharr-backend"

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone.
    (libexec/"nginx-mime.types").write <<~MIME
      types {
          text/html html htm shtml;
          text/css css;
          text/javascript js mjs;
          text/markdown md;
          text/plain txt;
          text/xml xml;
          application/json json;
          application/ld+json jsonld;
          application/pdf pdf;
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

    # --- Launcher ---------------------------------------------------------
    # One self-locating launcher (openregex pattern): libexec is derived
    # from the script's own real path, so the same script works from the
    # keg (bin/ symlink) and from the standalone package. Only the tool
    # path (nginx) and the var default are baked below; the standalone
    # relocation rewrites exactly those two lines.
    (libexec/"dasharr").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the dasharr Homebrew formula. Do not edit.
      set -euo pipefail

      DASHARR_VERSION="__VERSION__"
      DASHARR_NGINX="__NGINX__"
      DASHARR_VAR_DEFAULT="__VAR__"

      dasharr_usage() {
        cat <<'USAGE'
      Usage: dasharr [command]

        (no command)  run the frontend (nginx) and the Rust backend together
        backend       run only the Rust API backend (loopback
                      DASHARR_BACKEND_PORT, default 18031)
        frontend      run only the nginx frontend (serves the web UI on
                      DASHARR_HOST/DASHARR_PORT, defaults
                      127.0.0.1/18030, and proxies /api/ to the backend)

      PostgreSQL is required for the backend (DATABASE_URL and API_KEY
      must be set; see the formula caveats from `brew info dasharr`).
      Embedded migrations run at backend startup. Without DATABASE_URL
      the backend exits naming the missing variable.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          dasharr_usage
          exit 0
          ;;
        --version)
          printf 'dasharr %s (upstream Arcadia-Solutions/Dasharr %s)\n' \
            "$DASHARR_VERSION" "$DASHARR_VERSION"
          exit 0
          ;;
        "") MODE="all" ;;
        backend|frontend) MODE="$1" ;;
        *)
          printf 'dasharr: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      DASHARR_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      DASHARR_VAR="${DASHARR_VAR:-$DASHARR_VAR_DEFAULT}"
      DASHARR_HOST="${DASHARR_HOST:-127.0.0.1}"
      DASHARR_PORT="${DASHARR_PORT:-18030}"
      DASHARR_BACKEND_PORT="${DASHARR_BACKEND_PORT:-18031}"
      # These values are rendered into the generated nginx.conf below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$DASHARR_BACKEND_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$DASHARR_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$DASHARR_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'dasharr: error: invalid DASHARR_HOST/DASHARR_PORT/DASHARR_BACKEND_PORT\n' >&2
        exit 1
      fi

      if [[ "$MODE" != "frontend" ]]; then
        # Upstream loads ./.env from the working directory unless
        # ENV=Docker (backend/src/main.rs) and panics if it is missing.
        # Default to Docker mode so configuration comes from the real
        # environment (brew service env file or shell exports), never
        # from a stray .env file in the working directory.
        export ENV="${ENV:-Docker}"
        export WEB_SERVER_PORT="$DASHARR_BACKEND_PORT"
      fi

      dasharr_start_backend() {
        exec "$DASHARR_LIBEXEC/dasharr-backend"
      }

      dasharr_start_frontend() {
        # The all-mode watcher runs components with `set +e` so a
        # nonzero wait is still reported; restore errexit inside the
        # component so setup failures (e.g. DASHARR_VAR is a regular
        # file, mkdir/cd fail) stop before rendering paths or execing
        # nginx with an empty run_dir.
        set -e
        local run_dir="$DASHARR_VAR/run/nginx"
        mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
          "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
          "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
        # Canonicalize: with a relative DASHARR_VAR (e.g. state/), nginx
        # resolves a relative -c filename against the -p prefix, so a
        # relative run_dir would double (state/run/nginx/state/run/...).
        # Absolute paths keep the generated include/log/temp paths valid.
        run_dir="$(cd -- "$run_dir" && pwd -P)"
        cp "$DASHARR_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
        # Rendered on every launch from the current env, so port/host
        # overrides take effect on the next (re)start. Path values are
        # quoted so install prefixes containing spaces stay valid.
        # The server block mirrors upstream docker/nginx.conf.
        cat > "$run_dir/nginx.conf" <<EOF
      pid "$run_dir/nginx.pid";
      error_log "$run_dir/logs/error.log";
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          access_log "$run_dir/logs/access.log";
          client_body_temp_path "$run_dir/tmp/client_body";
          proxy_temp_path "$run_dir/tmp/proxy";
          fastcgi_temp_path "$run_dir/tmp/fastcgi";
          uwsgi_temp_path "$run_dir/tmp/uwsgi";
          scgi_temp_path "$run_dir/tmp/scgi";
          include "$run_dir/mime.types";
          default_type application/octet-stream;
          sendfile on;
          server {
              listen ${DASHARR_HOST}:${DASHARR_PORT};
              server_name localhost;
              root "$DASHARR_LIBEXEC/frontend";
              index index.html;
              location / { try_files \$uri /index.html; }
              location /api/ {
                  proxy_pass http://127.0.0.1:${DASHARR_BACKEND_PORT};
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
                  proxy_set_header X-Forwarded-Proto \$scheme;
              }
              # Serve CSS/JS with the correct MIME type (upstream config)
              location ~ \.css\$ { add_header Content-Type text/css; }
              location ~ \.js\$ { add_header Content-Type application/javascript; }
              location ~* \.(?:ico|css|js|gif|jpe?g|png|woff2?|eot|ttf|svg)\$ {
                  expires 6M;
                  access_log off;
                  add_header Cache-Control "public";
              }
          }
      }
      EOF
        exec "$DASHARR_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
      }

      case "$MODE" in
        backend) dasharr_start_backend ;;
        frontend) dasharr_start_frontend ;;
        all)
          # Install cleanup before the first spawn: a SIGTERM landing
          # between spawns must not orphan an already-started component
          # (it would keep holding its port). The PID variables start
          # empty and `jobs -p` in the cleanup also covers the interval
          # between a spawn and its PID assignment. INT/TERM exit via
          # the EXIT trap so cleanup runs on every path.
          backend_pid=""
          frontend_pid=""
          # Completion notification (Bash 3.2-compatible `wait -n`
          # replacement): each component runs as the child of a watcher
          # subshell that reports "name status" on a FIFO the moment ITS
          # component exits. The first line read is the first component
          # to finish, so its status is preserved even when the other
          # component also exits before the main shell wakes — the old
          # kill -0 poll loop always preferred the backend when both
          # were already dead. Each watcher forwards cleanup to its own
          # component via an EXIT trap and waits for it to exit, so
          # killing a watcher never orphans a component (it keeps
          # holding its port) and the launcher does not return while a
          # component is still shutting down.
          # Private owner-only directory for the completion FIFO
          # (mktemp -d is 0700 regardless of umask; a shared-/tmp name
          # under umask 0002 would be group-writable and could be
          # precreated or spoofed by another local user).
          done_dir="$(mktemp -d "${TMPDIR:-/tmp}/dasharr-done.XXXXXX")" || exit 1
          done_fifo="$done_dir/fifo"
          mkfifo "$done_fifo" || exit 1
          # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
          dasharr_cleanup() {
            local pid
            local job_pids
            local pids=""
            job_pids="$(jobs -p)"
            # Word-splitting $job_pids is intended: it is a
            # newline-separated list of bare PIDs.
            # shellcheck disable=SC2086
            for pid in "$backend_pid" "$frontend_pid" $job_pids; do
              [[ -n "$pid" ]] || continue
              case " $pids " in
                *" $pid "*) continue ;;
              esac
              pids="${pids:+$pids }$pid"
              kill "$pid" 2>/dev/null || true
            done
            # Wait for every signalled watcher; each watcher's EXIT trap
            # kills and reaps its component, so cleanup cannot complete
            # while a component is still stopping.
            for pid in $pids; do
              wait "$pid" 2>/dev/null || true
            done
            if [[ -n "${done_dir:-}" ]]; then
              rm -f -- "$done_dir/fifo" 2>/dev/null || true
              rmdir -- "$done_dir" 2>/dev/null || true
            fi
          }
          trap dasharr_cleanup EXIT
          trap 'exit 143' TERM
          trap 'exit 130' INT
          # Watcher cleanup runs both on normal watcher exit and if
          # TERM lands in the spawn-to-assignment gap: it stops the
          # recorded component and any child job the watcher itself
          # started (`jobs -p` catches the backgrounded component
          # before `dasharr_comp=$!` records its PID), then reaps them.
          # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
          dasharr_watcher_cleanup() {
            local pid
            local job_pids
            local pids=""
            job_pids="$(jobs -p)"
            # Word-splitting $job_pids is intended: it is a
            # newline-separated list of bare PIDs.
            # shellcheck disable=SC2086
            for pid in "${dasharr_comp:-}" $job_pids; do
              [[ -n "$pid" ]] || continue
              case " $pids " in
                *" $pid "*) continue ;;
              esac
              pids="${pids:+$pids }$pid"
              kill "$pid" 2>/dev/null || true
            done
            for pid in $pids; do
              wait "$pid" 2>/dev/null || true
            done
          }
          # set +e before spawning: a watcher must still report when its
          # component fails (a nonzero `wait` under `set -e` would kill
          # the watcher before its report line runs, hanging the read).
          set +e
          ( trap dasharr_watcher_cleanup EXIT
            dasharr_start_backend & dasharr_comp=$!
            wait "$dasharr_comp"
            rc=$?
            dasharr_comp=""
            echo "backend $rc" > "$done_fifo" ) &
          backend_pid=$!
          ( trap dasharr_watcher_cleanup EXIT
            dasharr_start_frontend & dasharr_comp=$!
            wait "$dasharr_comp"
            rc=$?
            dasharr_comp=""
            echo "frontend $rc" > "$done_fifo" ) &
          frontend_pid=$!
          # The first completion line names the first component to exit;
          # reaping order no longer biases toward either side.
          first_kind=""
          first_rc=""
          read -r first_kind first_rc < "$done_fifo"
          case "$first_rc" in
            ''|*[!0-9]*) first_rc=1 ;;
          esac
          # The loser may be blocked reporting (no reader left) or still
          # running: killing the watchers cascades to the components
          # through their EXIT traps, and waiting for the watchers waits
          # for those components to finish stopping.
          kill "$backend_pid" "$frontend_pid" 2>/dev/null || true
          wait "$backend_pid" 2>/dev/null || true
          wait "$frontend_pid" 2>/dev/null || true
          set -e
          rm -f -- "$done_fifo"
          rmdir -- "$done_dir" 2>/dev/null || true
          trap - EXIT INT TERM
          exit "$first_rc"
          ;;
      esac
    EOS
    (libexec/"dasharr").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"dasharr").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"dasharr", placeholder, escaped
    end

    bin.install_symlink libexec/"dasharr"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "rust+nginx",
    )
  end

  # The launcher renders its nginx runtime tree (conf, mime copy, logs,
  # temp paths, pid) under var/dasharr/run/nginx on every frontend
  # start; create the directories at install time so first start needs
  # no privileged paths.
  post_install_steps do
    mkdir_p "dasharr/run/nginx/logs", base: :var
    mkdir_p "dasharr/run/nginx/tmp/client_body", base: :var
    mkdir_p "dasharr/run/nginx/tmp/proxy", base: :var
    mkdir_p "dasharr/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "dasharr/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "dasharr/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      Dasharr is a dashboard of your torrent indexers' usage: upload,
      download, seeding and bonus-point stats over time for each
      configured private tracker, refreshed every 6 hours for enabled
      indexers. This formula packages the current upstream
      (Arcadia-Solutions/Dasharr; the original FrenchGithubUser/Dasharr
      README says it moved there): a Rust API backend plus the Vue web
      UI. Upstream ships no release binaries (only a Docker image), so
      both are built from the pinned source tarball, mirroring the
      upstream Dockerfile. The backend alone serves only the JSON API
      and embedded Swagger UI, so the `dasharr` launcher supervises it
      together with nginx serving the built frontend and proxying
      /api/ to the backend, as upstream's Docker runtime does.

      PostgreSQL is required and external (nothing is bundled here):
      create a database and user first. The embedded sqlx migrations
      run automatically at backend startup. Two environment variables
      are required before the backend can start; without them it exits
      naming the first missing one:
        DATABASE_URL   postgresql://user:pass@host:5432/dasharr
        API_KEY        strong secret sent as the `api-key` header and
                       used to log in to the web UI; treat it as the
                       Dasharr password, not an indexer's API key
      Indexer credentials are entered in the web UI after first start
      and stored in PostgreSQL; no indexer data is seeded.

      For the brew-managed service, supply both variables through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades). Never
      commit them to this formula's `environment_variables`. Resolve
      the config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/dasharr.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DATABASE_URL=postgresql://dasharr:password@127.0.0.1:5432/dasharr
        API_KEY=<strong random secret>
      Then restart the (non-sudo) user service:
        brew services restart dasharr
      WARNING (Linux): that mode 600 is only the condition for
      Homebrew to accept the file; it does not keep the values
      confidential under `brew services`. Homebrew merges the file's
      values into the generated systemd user unit and installs that
      unit mode 0644, so any local user who can traverse your home
      directory can read the database password and API_KEY from the
      unit. On a multi-user host, do not use the brew service with
      real secrets; run `dasharr` directly with the variables set in
      a mode-600 file sourced by your own shell instead. On
      Homebrew < 6.0.15 the env file is ignored: upgrade Homebrew, or
      run `dasharr` directly with the variables set in your shell.

      The launcher defaults ENV=Docker: outside Docker upstream loads
      ./.env from the working directory and panics when that file is
      missing, so Docker mode makes configuration come from the real
      environment instead. The brew service binds the web UI to
      127.0.0.1:18030; the backend API listens only on the
      internal loopback port 127.0.0.1:18031 (upstream Docker:
      nginx on port 80 proxying to the backend on 8080; the
      backend's 127.0.0.1 bind host is hardcoded upstream).
      Override DASHARR_HOST / DASHARR_PORT /
      DASHARR_BACKEND_PORT in the same service env file and restart
      to change them. The Swagger UI is embedded in the backend,
      reachable on its internal port
      (internal port http://127.0.0.1:18031/swagger-ui/); nginx
      proxies only /api/.
      For public use, front 127.0.0.1:18030 with your own TLS reverse
      proxy; TLS termination is not bundled. Service logs are at
      #{var}/log/dasharr.log; nginx logs and its rendered config live
      under #{var}/dasharr/run/nginx. Manual run:
        export DATABASE_URL='postgresql://dasharr:password@127.0.0.1:5432/dasharr'
        export API_KEY='<strong random secret>'
        dasharr            # frontend + backend together
        dasharr backend    # API only, on 127.0.0.1:18031
        dasharr frontend   # web UI only, on 127.0.0.1:18030

      The standalone package ships the same launcher, backend and
      built frontend; its relocation rewrites the baked nginx path to
      `nginx` from PATH and defaults its var tree to
      <package>/var/dasharr (DASHARR_VAR still overrides), so the host
      must provide nginx, a reachable PostgreSQL, and system OpenSSL 3
      libraries (libssl.so.3 / libcrypto.so.3) for the backend.
    EOS
  end

  service do
    run [opt_bin/"dasharr"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH:                 std_service_path_env,
                          DASHARR_HOST:         "127.0.0.1",
                          DASHARR_PORT:         "18030",
                          DASHARR_BACKEND_PORT: "18031"
    log_path var/"log/dasharr.log"
    error_log_path var/"log/dasharr.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    if OS.linux?
      out = shell_output("ldd #{libexec}/dasharr-backend 2>&1")
      refute_match(/not found/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{libexec}/dasharr-backend")
      refute_match(/not found/, out)
    end

    # 2. Launcher behaviour: --help/--version need no database and
    # create no state.
    assert_predicate bin/"dasharr", :executable?
    shell_output("bash -n #{libexec}/dasharr")
    help = shell_output("#{bin}/dasharr --help")
    assert_match "Usage: dasharr", help
    assert_match "backend", help

    version_out = shell_output("#{bin}/dasharr --version")
    assert_match "dasharr #{version} (upstream Arcadia-Solutions/Dasharr #{version})",
                 version_out

    # 2b. Backend mode without the required environment: the launcher
    # defaults ENV=Docker (skipping upstream's ./.env load, which would
    # panic about the missing file from this cwd), so the backend
    # panics in env init (exit 101) naming DATABASE_URL, from any cwd.
    output = shell_output(
      "cd #{testpath} && env -u DATABASE_URL -u API_KEY -u ENV " \
      "#{bin}/dasharr backend 2>&1",
      101,
    )
    assert_match "DATABASE_URL", output
    refute_match(/loading env from \.env/, output)

    # 2c. The keg carries the Rust backend and the built frontend the
    # launcher supervises through nginx.
    assert_predicate libexec/"dasharr-backend", :executable?
    assert_path_exists libexec/"frontend/index.html"
    refute_empty Dir[libexec/"frontend/assets/*.js"]
    refute_empty Dir[libexec/"frontend/assets/*.css"]
    assert_path_exists libexec/"nginx-mime.types"

    # 2d. Service credentials are supplied via the `brew services` env
    # file documented in caveats, never via environment_variables, and
    # the tap/internal ports are documented alongside them.
    assert_match "dasharr.env", caveats
    assert_match "chmod 600", caveats
    assert_match "generated systemd", caveats
    assert_match "DATABASE_URL", caveats
    assert_match "API_KEY", caveats
    assert_match "127.0.0.1:18030", caveats
    assert_match "18031", caveats

    # 2e. Default two-process mode: with DATABASE_URL/API_KEY unset
    # the backend exits 101 naming DATABASE_URL; the launcher must
    # propagate that exit promptly (not hang, not orphan nginx on the
    # frontend port). This exercises the `all` supervision path that
    # the backend/frontend modes above bypass, and guards the
    # Bash 3.2-compatible completion notification replacing `wait -n`
    # (a Bash 4.3+ builtin the macOS system Bash 3.2 selected by the
    # shebang rejects): each component reports through the FIFO and
    # the first completion wins, so a frontend-first failure is not
    # masked when the backend also exits within the same interval
    # (the old kill -0 poll always preferred the backend then).
    # shellcheck regularity of the launcher itself is covered by
    # pkg/build-standalone.sh CI; the FIFO-first-wins ordering is
    # pinned by the marker assertion below.
    assert_match "done_fifo=", (libexec/"dasharr").read
    assert_match 'read -r first_kind first_rc < "$done_fifo"',
                 (libexec/"dasharr").read
    require "socket"
    default_log = testpath/"dasharr-default.log"
    default_pid = spawn(
      {
        "DATABASE_URL"         => nil,
        "API_KEY"              => nil,
        "ENV"                  => nil,
        "DASHARR_VAR"          => (testpath/"var").to_s,
        "DASHARR_PORT"         => "18930",
        "DASHARR_BACKEND_PORT" => "18931",
      },
      (bin/"dasharr").to_s,
      chdir: testpath.to_s,
      out:   default_log.to_s,
      err:   default_log.to_s,
    )
    default_status = nil
    begin
      60.times do
        finished = Process.waitpid2(default_pid, Process::WNOHANG)
        if finished
          default_status = finished[1]
          break
        end
        sleep 1
      end
      assert default_status,
             "default dasharr mode did not exit within 60s; log:\n#{default_log.read}"
      assert_equal 101, default_status.exitstatus
      assert_match "DATABASE_URL", default_log.read
      refute_match(/loading env from \.env/, default_log.read)
      # The launcher reaps the frontend before exiting, so its port
      # must be free again (no orphaned nginx).
      assert_raises(Errno::ECONNREFUSED) { TCPSocket.new("127.0.0.1", 18930).close }
    ensure
      begin
        Process.kill("TERM", default_pid)
        Process.wait(default_pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
