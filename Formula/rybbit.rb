class Rybbit < Formula
  desc "Open-source, privacy-friendly alternative to Google Analytics"
  homepage "https://rybbit.com"
  url "https://github.com/rybbit-io/rybbit/archive/refs/tags/v2.10.0.tar.gz"
  sha256 "8170924ffb4059363cfa9853a1df269418d41044b34e152fbbcc8cc58501557a"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "pnpm" => :build
  depends_on :linux
  depends_on "nginx"
  depends_on "node@24"

  # Upstream (rybbit-io/rybbit) is a pnpm monorepo of two Node services,
  # not a single binary: a Fastify backend (server/, API + tracking
  # ingestion, listens on hardcoded 0.0.0.0:3001 upstream) and a
  # Next.js standalone client (client/, dashboard UI on 3002), normally
  # fronted by Caddy routing /api/* and /.well-known/* to the backend
  # and everything else to the client. Upstream publishes no release
  # binaries (the v2.10.0 release carries none; distribution is the
  # docker-compose stack plus ghcr.io/rybbit-io/rybbit-{backend,client}
  # images), so this formula builds both services from the pinned
  # source tarball mirroring the upstream Dockerfiles stage by stage
  # (pinned pnpm 10.33.0 via the packageManager field, `build:server`
  # tsc + analytics-script bundle, `pnpm deploy --legacy --prod` for
  # the backend tree, `build:client` Next standalone output staged
  # with .next/static and public/). The backend listen is patched at
  # build time from 0.0.0.0:3001 to the internal loopback port 18037
  # (upstream exposes no host/port env knob), and one launcher
  # supervises backend + client + an embedded nginx frontend on the
  # tap-facing port 18035 (openregex pattern), reproducing the
  # upstream Caddy same-origin routing. The client is built with a
  # placeholder NEXT_PUBLIC_BACKEND_URL that the launcher rewrites to
  # the runtime BASE_URL on first start (cal-com pattern).
  #
  # Three datastores are required and external, exactly as upstream's
  # compose stack wires them: ClickHouse (events store; the backend
  # creates its tables and provisions the least-privilege rybbit_query
  # user at startup and exits before listening without it), PostgreSQL
  # 17 (accounts/sites; drizzle migrations are not run by the server
  # itself -- the upstream Docker entrypoint runs drizzle-kit migrate
  # first, mirrored here by the documented `rybbit migrate` step), and
  # Redis (sessions/rate limits). There is no Linux ClickHouse
  # formula in Homebrew core (macOS cask only), so ClickHouse cannot
  # be a depends_on; like fider/cal-com's external PostgreSQL, all
  # three are documented in caveats with the upstream-pinned settings
  # and never bundled. Puppeteer's Chromium download is skipped at
  # build time (PUPPETEER_SKIP_DOWNLOAD=true, as in the upstream
  # image); only the optional PDF export needs a system Chromium via
  # PUPPETEER_EXECUTABLE_PATH. Required secrets are supplied via the
  # per-service `brew services` env file documented in caveats, never
  # committed here.

  def install
    # pnpm's lifecycle scripts resolve `node` from PATH, and node@24
    # is keg-only (not linked into the prefix), so prepend its bin to
    # the build PATH (bluesky-pds pattern). The pinned lockfile
    # installs the build tools for Node 24 explicitly.
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname
    ENV["PUPPETEER_SKIP_DOWNLOAD"] = "true"
    ENV["CI"] = "true"

    # Internal backend port: upstream hardcodes 0.0.0.0:3001 in
    # server/src/index.ts with no env knob. Patch the listen (and its
    # log line) to the internal loopback port the embedded nginx
    # proxies to; 18037 is not a tap-facing port (see
    # scripts/port_registry.json).
    backend_src = buildpath/"server/src/index.ts"
    backend_port = 18037
    inreplace backend_src,
              'await server.listen({ port: 3001, host: "0.0.0.0" });',
              "await server.listen({ port: #{backend_port}, host: \"127.0.0.1\" });"
    inreplace backend_src,
              "http://0.0.0.0:3001",
              "http://127.0.0.1:#{backend_port}"

    # --- Backend (upstream server/Dockerfile builder) ---
    system "pnpm", "--filter", "rybbit-backend...", "install",
           "--frozen-lockfile"
    system "pnpm", "run", "build:server"
    # Materialize the portable production tree inside the builddir
    # (the Dockerfile deploys to /prod/server; here the tree is then
    # staged into the keg). drizzle-kit is a production dependency
    # because the migrate step runs it, so it lands in this tree.
    system "pnpm", "--filter", "rybbit-backend", "deploy",
           "--legacy", "--prod", (buildpath/"prod-server").to_s

    # --- Client (upstream client/Dockerfile builder) ---
    system "pnpm", "--filter", "client...", "install", "--frozen-lockfile"
    ENV["NEXT_PUBLIC_BACKEND_URL"] = "http://NEXT_PUBLIC_BACKEND_URL_PLACEHOLDER"
    ENV["NEXT_TELEMETRY_DISABLED"] = "1"
    ENV["NODE_ENV"] = "production"
    ENV["NODE_OPTIONS"] = "--max-old-space-size=6144"
    system "pnpm", "run", "build:client"

    # Stage the runtime tree under libexec/rybbit-app, mirroring the
    # upstream /app layouts: the deployed backend tree (dist/,
    # drizzle/, public/ analytics scripts, GeoLite2 mmdb files,
    # node_modules) and the Next standalone client (server.js,
    # .next/static, public/, traced node_modules). Unlike cal-com,
    # the client trees are staged with cp_r preserving symlinks:
    # pnpm's .pnpm layout resolves transitive deps (e.g.
    # @swc/helpers) from the realpath of the symlinked next package,
    # so dereferencing breaks startup, and every link in the pinned
    # tree stays inside the standalone root (verified below at
    # build time; cal-com's yarn/Turbopack tree escapes instead).
    app_dir = libexec/"rybbit-app"
    app_dir.mkpath
    cp_r buildpath/"prod-server", app_dir/"backend"

    server_js = Dir[buildpath/"client/.next/standalone/**/client/server.js"]
                .min_by(&:length)
    odie "Next standalone server.js not found under client/.next/standalone" if server_js.nil?
    # server.js sits at <standalone>/client/server.js, so the
    # standalone root (with node_modules beside client/) is its
    # parent directory: dirname is client/, parent is the root.
    standalone_root = Pathname(server_js).dirname.parent
    cp_r standalone_root/"client", app_dir/"client"
    cp_r standalone_root/"node_modules", app_dir/"node_modules"
    cp_r buildpath/"client/.next/static",
         app_dir/"client/.next/static"
    cp_r buildpath/"client/public", app_dir/"client/public"
    rm_r(app_dir/"client/.next/cache") if (app_dir/"client/.next/cache").exist?

    # Fail the build if a staged symlink cannot be resolved inside
    # the app tree (it would dangle in the installed keg once the
    # builddir is removed).
    [app_dir/"client", app_dir/"node_modules"].each do |tree|
      Dir.glob(tree/"**/*", File::FNM_DOTMATCH).each do |path|
        next unless File.symlink?(path)

        real = begin
          Pathname(path).realpath
        rescue SystemCallError
          nil
        end
        if real.nil? || !real.to_s.start_with?("#{app_dir}/")
          odie "staging symlink escapes app tree: #{path}"
        end
      end
    end

    # Some transitive packages (bare-fs/bare-os/bare-url in the
    # backend tree) ship prebuilds for every platform in one tarball;
    # keep only the host's linux-<arch> set so no foreign-architecture
    # ELF lands in the keg (brew audit rejects them). The glob needs
    # FNM_DOTMATCH to descend into node_modules/.pnpm.
    native_prebuild = if Hardware::CPU.intel?
      "linux-x64"
    else
      "linux-arm64"
    end
    Dir.glob(app_dir/"**/prebuilds", File::FNM_DOTMATCH).each do |prebuilds|
      Dir[prebuilds+"/*"].each do |entry|
        rm_r entry if File.basename(entry) != native_prebuild
      end
    end

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone
    # (openregex pattern).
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

    # One self-locating launcher (openregex pattern): libexec is
    # derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from the standalone
    # package. Only the tool paths (node/nginx) and the var default
    # are baked below; the standalone relocation rewrites exactly
    # those three lines.
    (libexec/"rybbit").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the rybbit Homebrew formula. Do not edit.
      set -euo pipefail

      RYBBIT_VERSION="__VERSION__"
      RYBBIT_NODE="__NODE__"
      RYBBIT_NGINX="__NGINX__"
      RYBBIT_VAR_DEFAULT="__VAR__"
      RYBBIT_NODE_MAJOR="24"
      BUILT_BACKEND_URL="http://NEXT_PUBLIC_BACKEND_URL_PLACEHOLDER"

      rybbit_usage() {
        cat <<'USAGE'
      Usage: rybbit [command]

        (no command)  run the backend, client, and nginx frontend together
        backend       run only the Fastify backend (internal 127.0.0.1:18037)
        client        run only the Next.js client (internal, RYBBIT_CLIENT_PORT)
        frontend      run only the nginx frontend (RYBBIT_HOST/RYBBIT_PORT,
                      default 127.0.0.1:18035; proxies /api/* and
                      /.well-known/* to the backend, the rest to the client)
        migrate       apply pending PostgreSQL migrations (run once
                      before first start and after upgrades)

      Rybbit needs three external datastores (ClickHouse, PostgreSQL 17,
      Redis) and the environment variables listed in the formula
      caveats (brew info rybbit); the backend exits before listening
      naming the first missing one. The packaged native addons are
      built for Node 24 (the upstream Dockerfile pin), so the
      launcher refuses any other Node major.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          rybbit_usage
          exit 0
          ;;
        --version)
          printf 'rybbit %s (upstream rybbit-io/rybbit %s)\n' \
            "$RYBBIT_VERSION" "$RYBBIT_VERSION"
          exit 0
          ;;
        "") MODE="all" ;;
        backend|client|frontend|migrate) MODE="$1" ;;
        *)
          printf 'rybbit: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from a relocated package: resolve this
      # script's real directory and serve the app next to it.
      RYBBIT_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      RYBBIT_APP="$RYBBIT_LIBEXEC/rybbit-app"
      RYBBIT_VAR="${RYBBIT_VAR:-$RYBBIT_VAR_DEFAULT}"

      # Internal backend port patched into the backend at build time
      # (upstream hardcodes the listen); the client port is honored
      # by Next standalone via PORT; HOST/PORT are the nginx frontend.
      RYBBIT_BACKEND_PORT="18037"
      RYBBIT_CLIENT_PORT="${RYBBIT_CLIENT_PORT:-18038}"
      RYBBIT_HOST="${RYBBIT_HOST:-127.0.0.1}"
      RYBBIT_PORT="${RYBBIT_PORT:-18035}"
      # Grace (seconds) the EXIT-trap cleanup waits before forwarding
      # SIGTERM to children it has not signalled itself: under systemd's
      # default KillMode=control-group the service manager TERMs the
      # children directly, and a forwarded second SIGTERM would force
      # the backend to exit before its drain completes (see the
      # all-mode cleanup below). 0 disables the wait (e.g. with a
      # KillMode=mixed drop-in, which signals only the launcher).
      RYBBIT_SHUTDOWN_GRACE_SECONDS="${RYBBIT_SHUTDOWN_GRACE_SECONDS:-15}"
      # These values are rendered into the generated nginx.conf below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$RYBBIT_CLIENT_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$RYBBIT_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$RYBBIT_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'rybbit: error: invalid RYBBIT_HOST/RYBBIT_PORT/RYBBIT_CLIENT_PORT\n' >&2
        exit 1
      fi

      rybbit_apply_defaults() {
        export BASE_URL="${BASE_URL:-http://127.0.0.1:18035}"
        export CLICKHOUSE_DB="${CLICKHOUSE_DB:-analytics}"
        export POSTGRES_HOST="${POSTGRES_HOST:-127.0.0.1}"
        export POSTGRES_PORT="${POSTGRES_PORT:-5432}"
        export POSTGRES_DB="${POSTGRES_DB:-analytics}"
        export REDIS_HOST="${REDIS_HOST:-127.0.0.1}"
        export REDIS_PORT="${REDIS_PORT:-6379}"
        export NODE_ENV="${NODE_ENV:-production}"
      }

      rybbit_require_env() {
        local missing=0
        local var
        for var in "$@"; do
          if [[ -z "${!var:-}" ]]; then
            printf 'rybbit: %s is not set (see formula caveats)\n' "$var" >&2
            missing=1
          fi
        done
        if (( missing )); then
          exit 1
        fi
      }

      rybbit_require_node() {
        local node_version
        node_version="$("$RYBBIT_NODE" --version 2>/dev/null || true)"
        if [[ "$node_version" != v"$RYBBIT_NODE_MAJOR".* ]]; then
          printf 'rybbit: error: requires Node %s (the upstream Dockerfile pin; keep in sync with the node@24 formula dependency); found %s (%s).\n' \
            "$RYBBIT_NODE_MAJOR" "${node_version:-none}" "$RYBBIT_NODE" >&2
          exit 1
        fi
      }

      # The static chunks were built with a placeholder backend URL;
      # rewrite it to the runtime BASE_URL in the staged client tree
      # (cal-com pattern). One-shot by design (the placeholder is
      # gone after the first start), so set BASE_URL correctly
      # before the first start.
      rybbit_rewrite_backend_url() {
        if [[ "$BASE_URL" != "$BUILT_BACKEND_URL" ]]; then
          local sed_replacement="${BASE_URL//&/\\&}"
          while IFS= read -r -d '' file; do
            sed -i -e "s|$BUILT_BACKEND_URL|$sed_replacement|g" "$file"
          done < <(grep -rlZ -F -- "$BUILT_BACKEND_URL" \
                   "$RYBBIT_APP/client/.next" \
                   "$RYBBIT_APP/client/public" 2>/dev/null || true)
        fi
      }

      rybbit_start_backend() {
        rybbit_require_node
        cd "$RYBBIT_APP/backend"
        exec "$RYBBIT_NODE" dist/index.js
      }

      rybbit_start_client() {
        rybbit_require_node
        rybbit_rewrite_backend_url
        export PORT="$RYBBIT_CLIENT_PORT"
        export HOSTNAME="127.0.0.1"
        export NEXT_PUBLIC_BACKEND_URL="$BASE_URL"
        cd "$RYBBIT_APP"
        exec "$RYBBIT_NODE" client/server.js
      }

      rybbit_start_frontend() {
        local run_dir="$RYBBIT_VAR/run/nginx"
        mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
          "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
          "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
        cp "$RYBBIT_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
        # Rendered on every launch from the current env, so port/host
        # overrides take effect on the next (re)start. Path values are
        # quoted so install prefixes containing spaces stay valid.
        # Routing mirrors the upstream Caddyfile: API and OAuth
        # discovery paths go to the backend, everything else to the
        # client; the 50m body limit matches upstream's event-import
        # allowance.
        cat > "$run_dir/nginx.conf" <<EOF
      pid "$run_dir/nginx.pid";
      error_log "$run_dir/logs/error.log";
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          map \$http_upgrade \$connection_upgrade {
              default upgrade;
              '' close;
          }
          # Trusted-proxy boundary for the visitor address: only a
          # loopback peer (the documented same-host TLS proxy in
          # front of this frontend) may supply forwarded addresses.
          # With real_ip_recursive, nginx walks X-Forwarded-For from
          # the right, skipping trusted loopback hops, so
          # \$remote_addr becomes the validated visitor IP -- never
          # a client-supplied leftmost entry. A direct client's
          # \$remote_addr is its own address and its spoofed
          # forwarding headers are dropped below, where both
          # outgoing headers are rebuilt from \$remote_addr alone.
          # CF-Connecting-IP is never a real-IP source here and is
          # stripped in every location below: the backend resolver
          # trusts it when its value is outside the proxy-edge ASN
          # list, so a forged client-supplied value must not be
          # forwarded to set the visitor IP. An edge proxy that
          # terminates in front of this loopback frontend must
          # convey the visitor address via X-Forwarded-For (from
          # the trusted loopback hop) instead.
          set_real_ip_from 127.0.0.1;
          set_real_ip_from ::1;
          real_ip_header X-Forwarded-For;
          real_ip_recursive on;
          access_log "$run_dir/logs/access.log";
          client_body_temp_path "$run_dir/tmp/client_body";
          proxy_temp_path "$run_dir/tmp/proxy";
          fastcgi_temp_path "$run_dir/tmp/fastcgi";
          uwsgi_temp_path "$run_dir/tmp/uwsgi";
          scgi_temp_path "$run_dir/tmp/scgi";
          client_max_body_size 50m;
          include "$run_dir/mime.types";
          default_type application/octet-stream;
          sendfile on;
          server {
              listen ${RYBBIT_HOST}:${RYBBIT_PORT};
              server_name localhost;
              location /api/ {
                  proxy_pass http://127.0.0.1:${RYBBIT_BACKEND_PORT};
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$remote_addr;
                  proxy_set_header X-Forwarded-Proto \$scheme;
                  proxy_set_header CF-Connecting-IP "";
                  proxy_read_timeout 600s;
                  proxy_connect_timeout 600s;
                  proxy_send_timeout 600s;
              }
              location /.well-known/ {
                  proxy_pass http://127.0.0.1:${RYBBIT_BACKEND_PORT};
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$remote_addr;
                  proxy_set_header X-Forwarded-Proto \$scheme;
                  proxy_set_header CF-Connecting-IP "";
                  proxy_read_timeout 600s;
                  proxy_connect_timeout 600s;
                  proxy_send_timeout 600s;
              }
              location / {
                  proxy_pass http://127.0.0.1:${RYBBIT_CLIENT_PORT};
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$remote_addr;
                  proxy_set_header X-Forwarded-Proto \$scheme;
                  proxy_set_header CF-Connecting-IP "";
                  proxy_http_version 1.1;
                  proxy_set_header Upgrade \$http_upgrade;
                  proxy_set_header Connection \$connection_upgrade;
                  proxy_read_timeout 600s;
                  proxy_connect_timeout 600s;
                  proxy_send_timeout 600s;
              }
          }
      }
      EOF
        exec "$RYBBIT_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
      }

      case "$MODE" in
        backend)
          rybbit_apply_defaults
          rybbit_require_env BETTER_AUTH_SECRET CLICKHOUSE_HOST \
            CLICKHOUSE_PASSWORD POSTGRES_USER POSTGRES_PASSWORD \
            REDIS_PASSWORD
          rybbit_start_backend
          ;;
        client)
          rybbit_apply_defaults
          rybbit_start_client
          ;;
        frontend)
          rybbit_start_frontend
          ;;
        migrate)
          rybbit_apply_defaults
          rybbit_require_env POSTGRES_USER POSTGRES_PASSWORD
          cd "$RYBBIT_APP/backend"
          exec "$RYBBIT_NODE" ./node_modules/drizzle-kit/bin.cjs \
            migrate --config=drizzle.config.ts
          ;;
        all)
          rybbit_apply_defaults
          rybbit_require_env BETTER_AUTH_SECRET CLICKHOUSE_HOST \
            CLICKHOUSE_PASSWORD POSTGRES_USER POSTGRES_PASSWORD \
            REDIS_PASSWORD
          rybbit_rewrite_backend_url
          if [[ ! "$RYBBIT_SHUTDOWN_GRACE_SECONDS" =~ ^[0-9]+$ ]]; then
            printf 'rybbit: error: invalid RYBBIT_SHUTDOWN_GRACE_SECONDS\n' >&2
            exit 1
          fi
          # Install cleanup before the first spawn: a SIGTERM landing
          # between spawns must not orphan an already-started component
          # (it would keep holding its port). The PID variables start
          # empty and `jobs -p` in the cleanup also covers the interval
          # between a spawn and its PID assignment. INT/TERM exit via
          # the EXIT trap so cleanup runs on every path.
          #
          # seen_pids is deliberately NOT local to any one function:
          # the child-exit path below and the EXIT trap must share one
          # record of which children were already sent SIGTERM. If the
          # launcher receives SIGTERM while the child-exit waits are
          # draining the survivors, a fresh local seen_pids would
          # signal them a second time and the backend would force-exit
          # instead of draining its queues.
          backend_pid=""
          client_pid=""
          frontend_pid=""
          seen_pids=" "
          # Set while rybbit_signal_children is delivering SIGTERM
          # and updating seen_pids (see rybbit_on_signal): a TERM or
          # INT landing inside that loop is deferred until the loop
          # has both recorded and signalled every child, so the
          # EXIT-trap cleanup can never observe a child as already
          # signalled before its kill was actually sent (and then
          # wait forever on a child that is still running).
          rybbit_in_signal_children=""
          rybbit_deferred_signal=""
          # TERM/INT handler for the launcher. Outside the
          # child-signalling critical section it exits as before
          # (143/130, via the EXIT trap). Inside it, the signal is
          # recorded and deferred instead: exiting there would let
          # cleanup skip a child that is recorded in seen_pids but
          # not yet sent SIGTERM, and cleanup would then wait for
          # that child without ever signalling it (direct launch)
          # or only after its grace wait (service stop).
          # shellcheck disable=SC2329 # invoked via traps
          rybbit_on_signal() {
            if [[ -n "$rybbit_in_signal_children" ]]; then
              rybbit_deferred_signal="$1"
              return 0
            fi
            if [[ "$1" == "TERM" ]]; then
              exit 143
            fi
            exit 130
          }
          # Signal each child once through the shared seen_pids record:
          # the PID variables duplicate the `jobs -p` entries, and a
          # second SIGTERM would make the backend force-exit
          # immediately instead of draining its queues (upstream
          # shutdown handling). `jobs -p` is retained so signalling
          # still covers a child terminated between its spawn and its
          # PID assignment. Word-splitting $job_pids is intended: it
          # is a newline-separated list of bare PIDs.
          # shellcheck disable=SC2329 # invoked via traps and the child-exit path
          rybbit_signal_children() {
            # First statement: from here until the loop finishes, a
            # TERM/INT trap only records rybbit_deferred_signal
            # (see rybbit_on_signal) instead of exiting into
            # cleanup mid-loop. The flag is cleared and the
            # deferred signal acted on after the loop, when every
            # surviving child is both in seen_pids and has been
            # sent SIGTERM, so cleanup correctly only waits.
            rybbit_in_signal_children=1
            local pid
            local job_pids
            job_pids="$(jobs -p)"
            # shellcheck disable=SC2086
            for pid in "$backend_pid" "$client_pid" "$frontend_pid" $job_pids; do
              [[ -n "$pid" ]] || continue
              case "$seen_pids" in
                *" $pid "*) continue ;;
              esac
              seen_pids="$seen_pids$pid "
              kill "$pid" 2>/dev/null || true
            done
            rybbit_in_signal_children=""
            if [[ -n "$rybbit_deferred_signal" ]]; then
              local deferred_signal="$rybbit_deferred_signal"
              rybbit_deferred_signal=""
              if [[ "$deferred_signal" == "TERM" ]]; then
                exit 143
              fi
              exit 130
            fi
            return 0
          }
          # True while $1 is a live (non-zombie) process. This formula
          # is Linux-only, so /proc is available; a zombie child has
          # already exited and is only awaiting wait(2).
          rybbit_child_running() {
            local pid="$1"
            local content
            local rest
            [[ -r "/proc/$pid/stat" ]] || return 1
            content="$(<"/proc/$pid/stat")" || return 1
            rest="${content##*) }"
            [[ "${rest%% *}" != "Z" ]]
          }
          # Wait (bounded) for children to finish without signalling
          # them. Only children absent from seen_pids can still be
          # running un-signalled by this launcher: under systemd's
          # default KillMode=control-group a service stop TERMs the
          # children directly, so the backend is already draining when
          # this launcher's TERM trap fires, and forwarding TERM right
          # away would be its second signal. The default grace
          # exceeds upstream's 10s shutdown force-exit timeout
          # (v2.10.0 server/src/index.ts), after which the backend
          # exits by itself either way; the client and the nginx
          # frontend exit promptly on TERM. Children already recorded
          # in seen_pids were signalled by the child-exit path and
          # skip the grace entirely: the cleanup then only waits.
          # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
          rybbit_wait_for_direct_signal() {
            local pid
            local job_pids
            local pending=0
            local waited=0
            local limit=$(( RYBBIT_SHUTDOWN_GRACE_SECONDS * 10 ))
            while (( waited < limit )); do
              pending=0
              job_pids="$(jobs -p)"
              # shellcheck disable=SC2086
              for pid in "$backend_pid" "$client_pid" "$frontend_pid" $job_pids; do
                [[ -n "$pid" ]] || continue
                case "$seen_pids" in
                  *" $pid "*) continue ;;
                esac
                if rybbit_child_running "$pid"; then
                  pending=1
                  break
                fi
              done
              if (( pending == 0 )); then
                return 0
              fi
              sleep 0.1 || true
              waited=$(( waited + 1 ))
            done
            return 0
          }
          # Wait for every child (PID variables plus `jobs -p`, for
          # the spawn/PID-assignment window) without signalling any
          # of them. The launcher must stay alive until its children
          # finish: under KillMode=mixed systemd SIGKILLs whatever
          # remains in the cgroup once the main process exits, which
          # would cut a drain short.
          # shellcheck disable=SC2329 # invoked via traps and the child-exit path
          rybbit_wait_children() {
            local pid
            local job_pids
            job_pids="$(jobs -p)"
            # shellcheck disable=SC2086
            for pid in "$backend_pid" "$client_pid" "$frontend_pid" $job_pids; do
              [[ -n "$pid" ]] || continue
              wait "$pid" 2>/dev/null || true
            done
            return 0
          }
          # EXIT-trap cleanup, the single shutdown path shared with
          # the child-exit branch below: give directly-signalled
          # children their grace, signal the rest exactly once via
          # the shared seen_pids record, then wait for all of them.
          # Traps are dropped first so a second TERM/INT cannot
          # re-enter cleanup while it waits (its default action then
          # force-quits the launcher, leaving the already-signalled
          # children to drain under init/systemd).
          # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
          rybbit_cleanup() {
            trap - EXIT INT TERM
            rybbit_wait_for_direct_signal
            rybbit_signal_children
            rybbit_wait_children
            return 0
          }
          trap rybbit_cleanup EXIT
          trap 'rybbit_on_signal TERM' TERM
          trap 'rybbit_on_signal INT' INT
          rybbit_start_backend &
          backend_pid=$!
          rybbit_start_client &
          client_pid=$!
          rybbit_start_frontend &
          frontend_pid=$!
          set +e
          wait -n "$backend_pid" "$client_pid" "$frontend_pid"
          rc=$?
          set -e
          # Child-exit shutdown through the same shared record: if
          # SIGTERM lands during these waits, the TERM trap exits via
          # the EXIT cleanup above, which finds every survivor
          # already in seen_pids and only waits for it to drain.
          rybbit_signal_children
          rybbit_wait_children
          trap - EXIT INT TERM
          exit "$rc"
          ;;
      esac
    EOS
    (libexec/"rybbit").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node@24")/"node").to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"rybbit").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"rybbit", placeholder, escaped
    end

    bin.install_symlink libexec/"rybbit"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node",
    )
  end

  # The launcher renders its nginx runtime tree (conf, mime copy, logs,
  # temp paths, pid) under var/rybbit/run/nginx on every frontend
  # start; create the directories at install time so first start needs
  # no privileged paths.
  post_install_steps do
    mkdir_p "rybbit/run/nginx/logs", base: :var
    mkdir_p "rybbit/run/nginx/tmp/client_body", base: :var
    mkdir_p "rybbit/run/nginx/tmp/proxy", base: :var
    mkdir_p "rybbit/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "rybbit/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "rybbit/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      Rybbit (#{version}) is a privacy-friendly analytics platform:
      a Fastify backend (tracking ingestion + API) and a Next.js
      dashboard client, fronted here by an embedded nginx on the
      tap-facing loopback port 127.0.0.1:18035. The nginx routes
      /api/* and /.well-known/* to the internal backend (127.0.0.1:18037)
      and everything else to the internal client (127.0.0.1:18038),
      mirroring upstream's Caddyfile. Override the
      frontend bind with RYBBIT_HOST/RYBBIT_PORT and the internal
      client port with RYBBIT_CLIENT_PORT in the service env file;
      the internal backend port is patched at build time and not
      configurable. Upstream ships only Docker images (no release
      binaries), so both services are built from the pinned source
      tarball; node is the keg node@24 runtime (the launcher refuses
      other majors) and nginx is a runtime dependency.

      Three external datastores are required; none is bundled and
      the backend exits before listening without ClickHouse:
        ClickHouse 26.3.x over HTTP (upstream pins
          clickhouse/clickhouse-server:26.3.62.3), database
          analytics. There is no Linux ClickHouse formula in
          Homebrew core (macOS cask only): install the server with
          the official Docker image or packages, e.g.
          docker run -d --name clickhouse -p 127.0.0.1:8123:8123 \\
            -e CLICKHOUSE_DB=analytics -e CLICKHOUSE_PASSWORD=<strong> \\
            -e CLICKHOUSE_DEFAULT_ACCESS_MANAGEMENT=1 \\
            clickhouse/clickhouse-server:26.3.62.3
          Access management must be enabled for the connecting user
          so the backend can provision its least-privilege
          rybbit_query user at startup; a UTC server timezone is
          recommended (the backend warns otherwise but still runs).
        PostgreSQL 17 (upstream pins postgres:17.4): create the
          database and user first, e.g. with the Homebrew
          postgresql@17 service (brew services start postgresql@17,
          then psql to create role/db) or an external instance.
        Redis 8 (upstream pins redis:8.6.4-alpine) with YOUR
          password and durable settings, e.g. foreground:
          redis-server --requirepass <strong> --appendonly yes \\
            --appendfsync everysec --maxmemory-policy noeviction
          (run it under your supervisor of choice; the brew redis
          service defaults differ, so do not assume them).

      Six environment variables are required before the backend can
      start (the launcher exits 1 naming each missing one; hosts,
      ports and database names default to 127.0.0.1/5432/6379 and
      the analytics databases when unset):
        BETTER_AUTH_SECRET   strong random secret (openssl rand -hex 32)
        BASE_URL             URL users (and tracked sites) open, e.g.
                             http://127.0.0.1:18035 loopback-only, or
                             your public https:// URL behind a TLS
                             reverse proxy; no trailing slash
        CLICKHOUSE_HOST      e.g. http://127.0.0.1:8123
        CLICKHOUSE_PASSWORD  ClickHouse default-user password
        POSTGRES_USER and POSTGRES_PASSWORD
                             PostgreSQL role owning the analytics db
        REDIS_PASSWORD       Redis requirepass value
      Optional: CLICKHOUSE_DB (analytics), CLICKHOUSE_QUERY_PASSWORD
      (defaults to CLICKHOUSE_PASSWORD), POSTGRES_HOST/PORT/DB,
      REDIS_HOST/PORT, DISABLE_SIGNUP, MAPBOX_TOKEN, NODE_ENV.

      For the brew-managed service, supply the variables through the
      per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+; it persists across
      upgrades). Never commit them to this formula's
      `environment_variables`. Resolve the config home the way brew
      does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/rybbit.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        BETTER_AUTH_SECRET=<openssl rand -hex 32 output>
        BASE_URL=http://127.0.0.1:18035
        CLICKHOUSE_HOST=http://127.0.0.1:8123
        CLICKHOUSE_PASSWORD=<strong password>
        POSTGRES_USER=frog
        POSTGRES_PASSWORD=<strong password>
        REDIS_PASSWORD=<redis requirepass>
      WARNING (Linux): that mode 600 is only the condition for
      Homebrew to accept the file; it does not keep the values
      confidential under `brew services`. Homebrew merges the file's
      values into the generated systemd user unit and installs that
      unit mode 0644, so any local user who can traverse your home
      directory can read the database passwords and auth secret from
      the unit. On a multi-user host, do not use the brew service
      with real secrets; run `rybbit` directly with the variables
      set in a mode-600 file sourced by your own shell instead. On
      Homebrew < 6.0.15 the env file is ignored: upgrade Homebrew,
      or run `rybbit` directly with the variables set in your shell.
      Never rotate BETTER_AUTH_SECRET casually: every existing
      session token is signed with it, so a new secret logs all
      users out.

      Apply the database migrations once before first use, and again
      after upgrades that ship new migrations (the server itself
      never migrates; upstream's Docker entrypoint runs the same
      drizzle-kit step). Your shell does not inherit the service env
      file, so set the variables there first, single-quoted so shell
      operators such as `&` in the password are not interpreted; do
      not source the service env file, its unquoted values are not
      safe to source:
        export POSTGRES_HOST='127.0.0.1'
        export POSTGRES_PORT='5432'
        export POSTGRES_DB='analytics'
        export POSTGRES_USER='frog'
        export POSTGRES_PASSWORD='<strong password>'
        rybbit migrate
      (rybbit migrate needs only the POSTGRES_* variables; the full
      set above is required to start the server.)

      The client bundle was built with a placeholder backend URL
      that the launcher rewrites to BASE_URL on first start
      (one-shot, like upstream's own container start). Set BASE_URL
      correctly before the first start; changing the public origin
      afterwards requires reinstalling the formula. For public use,
      front 127.0.0.1:18035 with your own TLS reverse proxy (the
      whole origin forwards to the embedded nginx; TLS termination
      is not bundled) and set BASE_URL to the public https:// URL.
      Keep that proxy on the same host as a loopback peer: the
      embedded nginx honours forwarded visitor addresses only from
      loopback proxies and rebuilds the outgoing X-Real-IP and
      X-Forwarded-For headers from the validated client address,
      so client-supplied forwarding headers are stripped on a
      direct bind and CF-Connecting-IP is stripped in every
      location (a forged value must never reach the backend's
      visitor-IP resolver; an edge proxy must convey the visitor
      address via the trusted loopback hop's X-Forwarded-For),
      while a remote (non-loopback) proxy's forwarded
      address is ignored and all its visitors would share the
      proxy's own address.
      Stopping the brew service: systemd's default KillMode for the
      generated unit is control-group, so a stop signals the launcher
      and its children together. The launcher therefore waits up to
      RYBBIT_SHUTDOWN_GRACE_SECONDS (default 15s, exceeding upstream's
      10s shutdown force-exit timeout) for children it has not
      signalled itself to finish draining on that signal before
      forwarding SIGTERM, so the backend is not force-exited by a
      second signal mid-drain; children it signalled itself are
      awaited without being re-signalled. The service sets a 90s
      stop timeout to cover the grace plus the drain. Homebrew's
      service DSL cannot set KillMode itself; to signal only the
      launcher (forwarding then happens immediately, so set the
      grace to 0), install a systemd drop-in once:
        mkdir -p ~/.config/systemd/user/homebrew.rybbit.service.d
        cat > ~/.config/systemd/user/homebrew.rybbit.service.d/override.conf <<'EOF'
        [Service]
        KillMode=mixed
        Environment=RYBBIT_SHUTDOWN_GRACE_SECONDS=0
        EOF
        systemctl --user daemon-reload
      With KillMode=mixed the launcher stays alive until its children
      finish draining; systemd then SIGKILLs anything left in the
      cgroup at the stop timeout.
      Verify a running instance with:
        curl http://127.0.0.1:18035/api/health
      Service logs are at #{var}/log/rybbit.log. PDF export is the
      only feature needing Chromium: the formula skips Puppeteer's
      download, so point PUPPETEER_EXECUTABLE_PATH at a system
      Chromium to enable it; core analytics is unaffected.
    EOS
  end

  service do
    run [opt_bin/"rybbit"]
    keep_alive true
    # TimeoutStopSec must cover the launcher's shutdown grace (15s
    # default) plus the backend drain (bounded by upstream's 10s
    # force-exit) before systemd SIGKILLs the cgroup. Homebrew's
    # service DSL has no KillMode knob; see caveats for the optional
    # KillMode=mixed drop-in.
    stop_timeout 90
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH:        std_service_path_env,
                          RYBBIT_HOST: "127.0.0.1",
                          RYBBIT_PORT: "18035"
    log_path var/"log/rybbit.log"
    error_log_path var/"log/rybbit.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit (Linux-only formula): the
    # packaged native addons (backend zstd/rollup, client sharp)
    # must not reference missing libraries.
    if OS.linux?
      # The addons live under node_modules/.pnpm (a dot-directory),
      # which a plain ** glob skips, hence FNM_DOTMATCH.
      extensions = Dir.glob(libexec/"rybbit-app/**/*.node", File::FNM_DOTMATCH)
      refute_empty extensions
      out = shell_output("ldd #{extensions.join(" ")} 2>&1")
      refute_match(/not found/, out)
    end

    # 2. Launcher behaviour: --help/--version need no datastores and
    # create no state; the script itself must parse.
    assert_predicate bin/"rybbit", :executable?
    shell_output("bash -n #{libexec}/rybbit")
    help = shell_output("#{bin}/rybbit --help")
    assert_match "Usage: rybbit", help
    assert_match "migrate", help

    version_out = shell_output("#{bin}/rybbit --version")
    assert_match "rybbit #{version} (upstream rybbit-io/rybbit #{version})", version_out

    # 2b. Without the required environment the launcher exits 1
    # naming the missing variables, before touching any datastore.
    output = shell_output(
      "env -u BETTER_AUTH_SECRET -u CLICKHOUSE_HOST " \
      "-u CLICKHOUSE_PASSWORD -u POSTGRES_USER " \
      "-u POSTGRES_PASSWORD -u REDIS_PASSWORD #{bin}/rybbit 2>&1",
      1,
    )
    assert_match "BETTER_AUTH_SECRET", output
    assert_match "CLICKHOUSE_HOST", output

    migrate_output = shell_output(
      "env -u POSTGRES_USER -u POSTGRES_PASSWORD #{bin}/rybbit migrate 2>&1",
      1,
    )
    assert_match "POSTGRES_USER", migrate_output

    # 2c. The keg carries both upstream runtime trees: the deployed
    # backend (dist, migrations, analytics scripts, GeoLite2 data)
    # and the Next standalone client (server.js, static, public).
    assert_path_exists libexec/"rybbit-app/backend/dist/index.js"
    assert_path_exists libexec/"rybbit-app/backend/package.json"
    refute_empty Dir[libexec/"rybbit-app/backend/drizzle/*.sql"]
    assert_path_exists libexec/"rybbit-app/backend/public/script.js"
    assert_path_exists libexec/"rybbit-app/backend/GeoLite2-City.mmdb"
    assert_path_exists libexec/"rybbit-app/backend/GeoLite2-ASN.mmdb"
    assert_path_exists libexec/"rybbit-app/client/server.js"
    refute_empty Dir[libexec/"rybbit-app/client/.next/static/**/*.js"]
    assert_predicate libexec/"rybbit-app/client/public", :directory?
    assert_path_exists libexec/"nginx-mime.types"

    launcher = (libexec/"rybbit").read
    assert_match 'RYBBIT_NODE_MAJOR="24"', launcher
    assert_match "NEXT_PUBLIC_BACKEND_URL_PLACEHOLDER", launcher
    # Visitor-IP handling: forwarded addresses are honoured only
    # from the trusted loopback proxy, and both outgoing headers
    # are rebuilt from the validated \$remote_addr (never the
    # client-supplied \$proxy_add_x_forwarded_for chain).
    assert_match "set_real_ip_from 127.0.0.1", launcher
    assert_match "real_ip_recursive on", launcher
    assert_match 'X-Forwarded-For \\$remote_addr', launcher
    refute_match "proxy_add_x_forwarded_for", launcher
    # A forged CF-Connecting-IP must not reach the backend's
    # visitor-IP resolver: stripped in every location block.
    assert_match 'proxy_set_header CF-Connecting-IP ""', launcher
    refute_match "real_ip_header CF-Connecting-IP", launcher
    # Shutdown coordination: one shared seen_pids record serves the
    # child-exit path and the EXIT trap, and the cleanup waits out a
    # grace for children systemd already signalled directly.
    assert_match 'RYBBIT_SHUTDOWN_GRACE_SECONDS="${RYBBIT_SHUTDOWN_GRACE_SECONDS:-15}"', launcher
    assert_match "rybbit_signal_children", launcher
    assert_match "rybbit_wait_for_direct_signal", launcher
    # TERM/INT landing inside the signalling loop is deferred
    # until every child is recorded and signalled (see
    # rybbit_on_signal), not exited into cleanup mid-loop.
    assert_match "rybbit_on_signal TERM", launcher
    assert_match "rybbit_deferred_signal", launcher

    # 2d. Service credentials are supplied via the `brew services` env
    # file documented in caveats, never via environment_variables,
    # and migrations plus the three external datastores are explicit
    # documented steps.
    assert_match "rybbit.env", caveats
    assert_match "chmod 600", caveats
    assert_match "generated systemd", caveats
    assert_match "ClickHouse", caveats
    assert_match "rybbit migrate", caveats
    assert_match "127.0.0.1:18035", caveats
    assert_match "KillMode=mixed", caveats
    assert_match "RYBBIT_SHUTDOWN_GRACE_SECONDS", caveats

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
