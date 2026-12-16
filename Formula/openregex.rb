class Openregex < Formula
  desc "Self-hosted platform for testing and debugging regular expressions"
  homepage "https://github.com/SunneV/OpenRegex"
  url "https://github.com/SunneV/OpenRegex/archive/65d5233ce59aec6eb501457a105b413ba1ad4922.tar.gz"
  version "2.3.1.20260823083441-git65d5233"
  sha256 "ddc9dd367622ef38bb1cdc6af76fab0fc4b2f37bc646038f1d6615535e92e6fb"
  license "Apache-2.0"

  livecheck do
    skip "Tracks pinned upstream commit; upstream tags each component separately"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "node@24" => :build
  depends_on "uv" => :build
  depends_on :linux
  depends_on "nginx"
  depends_on "python@3.14"

  # Upstream (SunneV/OpenRegex) is a polyglot microservices monorepo, not a
  # single binary: a React/Vite frontend served by nginx (proxying /api),
  # a FastAPI backend (uvicorn), a Redis job backbone, and thirteen regex
  # worker images (Python, C/C++, Go, Rust, JVM, JVM8, .NET, PHP, Ruby,
  # Perl, POSIX/GNU, Vim, V8) plus PostgreSQL/MySQL-backed workers and an
  # optional AI worker. Upstream publishes only Docker images
  # (sunnev/openregex-*) and per-component git tags; there are no binary
  # release assets and no unified release tag. The component tags
  # (apps/openregex-frontend@2.3.0 and apps/openregex-backend@2.3.1)
  # both resolve to 85f0a80; the pinned commit 65d5233 is one commit
  # ahead and differs only in docker-compose.yml, so the component
  # versions below are the ones in that tree (unchanged).
  #
  # This formula bundles the three pieces that share this tap's Python/
  # Node/nginx stack and supervises them from one launcher, mirroring the
  # upstream production Dockerfiles (deploy/dockerfiles/):
  #   * frontend: `npm install` + `npm run build` with node@24 (the
  #     frontend Dockerfile pin), with the root TERMS/NOTICE/LICENSE docs
  #     copied into public/ first exactly as that Dockerfile does.
  #     VITE_APP_VERSION and ROBOTS_META are set at build time; the
  #     latter replaces the upstream nginx entrypoint sed that would
  #     otherwise rewrite the robots meta placeholder in index.html.
  #   * backend + worker-python: pure-Python services staged from source
  #     (libs/python-shared, apps/openregex-backend/src,
  #     workers/worker-python/src — the same trees the Dockerfiles
  #     `uv pip install -e`, here resolved through PYTHONPATH instead of
  #     editable installs) plus the dependency closure pinned in
  #     PYTHON_DEPS below, taken from the workspace uv.lock at this
  #     commit (colorama, click's win32-only marker dependency, omitted).
  #     `uv pip install --target` puts the wheels in libexec/site-packages;
  #     its only ELF payloads (pydantic-core, regex) link system libraries
  #     only. The launcher refuses any CPython other than 3.14 — the
  #     upstream requires-python floor and Dockerfile pin — because the
  #     extension wheels are cp314 builds.
  #   * frontend serving: upstream's production frontend image is nginx
  #     serving the static dist/ and proxying /api to the backend, so the
  #     brew nginx formula is a runtime dependency and the launcher
  #     renders an equivalent nginx.conf under var/openregex/run at
  #     launch (loopback frontend port proxying to the loopback backend
  #     port; upstream's Docker-DNS resolver/backend hostname do not
  #     apply outside compose).
  #
  # Redis is required and external (the backend's rate limiter, worker
  # discovery and job queues all live there; see caveats). The other
  # twelve regex workers, the PostgreSQL/MySQL-backed workers and the
  # optional AI worker are not bundled: they are separate upstream
  # container images in their own language runtimes, and they join the
  # same deployment by registering on the shared REDIS_URL (see caveats).

  # Component versions at the pinned commit (apps/openregex-backend and
  # apps/openregex-frontend pyproject.toml/package.json,
  # workers/worker-python/pyproject.toml).
  BACKEND_VERSION = "2.3.1".freeze
  FRONTEND_VERSION = "2.3.0".freeze
  WORKER_PYTHON_VERSION = "1.2.0".freeze

  # Backend + worker-python dependency closure, pinned exactly as resolved
  # in the workspace uv.lock at the pinned commit.
  PYTHON_DEPS = %w[
    fastapi==0.141.1
    uvicorn==0.52.4
    redis==8.1.0
    pydantic==2.13.4
    pydantic-core==2.46.4
    regex==2026.7.19
    annotated-doc==0.0.5
    annotated-types==0.8.0
    anyio==4.14.2
    click==8.4.2
    h11==0.16.0
    idna==3.19
    starlette==1.6.0
    typing-extensions==4.16.0
    typing-inspection==0.4.4
  ].freeze

  def python_bin
    formula_opt_bin("python@3.14")/"python3.14"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files such as ~/.npmrc, and npm/uv caches
    # must stay sandbox-local (same pattern as mcaptcha).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # node@24 is keg-only; its lifecycle/build scripts resolve `node`
    # and `npm` from PATH, so put its bin first (bluesky-pds pattern).
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname

    # --- Frontend (upstream frontend Dockerfile builder stage) ----------
    frontend_src = buildpath/"apps/openregex-frontend"
    # The Dockerfile copies the root docs into public/ before building
    # (the UI fetches /TERMS.md at runtime).
    %w[TERMS.md NOTICE LICENSE THIRD-PARTY-LICENSES.md].each do |doc|
      (frontend_src/"public").install buildpath/doc
    end
    ENV["VITE_APP_VERSION"] = FRONTEND_VERSION
    ENV["VITE_APP_RELEASE_DATE"] = "Unreleased"
    ENV["VITE_APP_TERMS"] = ""
    # vite.config.ts substitutes %ROBOTS_META% from this env at build
    # time; upstream's nginx entrypoint does the same substitution in
    # the built index.html at container start (default noindex,nofollow).
    ENV["ROBOTS_META"] = "noindex, nofollow"
    frontend_src.cd do
      # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
      # tarball fetches and retry with backoff. Mitigation for registry
      # egress flakes (fider/dasharr precedent), not a cure for runner
      # DNS/outages. Flags verified against brew-bundled npm 11.x.
      system "npm", "install", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "build"
    end
    frontend_dir = libexec/"frontend"
    frontend_dir.mkpath
    cp_r frontend_src/"dist/.", frontend_dir

    # --- Backend + Python worker dependencies ---------------------------
    # Wheels only, pinned to the uv.lock closure: pydantic-core/regex
    # ship cp314 manylinux wheels, and --only-binary keeps a missing
    # wheel a loud build failure instead of a silent Rust/C build.
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           *PYTHON_DEPS

    # --- Python sources (the trees the Dockerfiles install editable)----
    {
      "apps/openregex-backend/src" => "backend",
      "libs/python-shared/src"     => "libs",
      "workers/worker-python/src"  => "worker-python",
    }.each do |src, dest|
      target = libexec/dest
      target.mkpath
      cp_r buildpath/"#{src}/.", target
    end

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone;
    # note text/markdown, which the stock nginx list lacks and the
    # frontend's /TERMS.md fetch serves.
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
    # One self-locating launcher (bluesky-pds pattern): libexec is derived
    # from the script's own real path, so the same script works from the
    # keg (bin/ symlink) and from the standalone package. Only the tool
    # paths (python/nginx) and the var default are baked below; the
    # standalone relocation rewrites exactly those three lines.
    (libexec/"openregex").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the openregex Homebrew formula. Do not edit.
      set -euo pipefail

      OPENREGEX_VERSION="__VERSION__"
      OPENREGEX_BACKEND_VERSION="__BACKEND_VERSION__"
      OPENREGEX_FRONTEND_VERSION="__FRONTEND_VERSION__"
      OPENREGEX_WORKER_PYTHON_VERSION="__WORKER_PYTHON_VERSION__"
      OPENREGEX_PYTHON="__PYTHON__"
      OPENREGEX_NGINX="__NGINX__"
      OPENREGEX_VAR_DEFAULT="__VAR__"

      openregex_usage() {
        cat <<'USAGE'
      Usage: openregex [command]

        (no command)  run the frontend (nginx), backend, and Python worker together
        backend       run only the FastAPI backend (uvicorn)
        worker        run only the Python regex worker
                      (python3.14_re and python3.14_regex engines)
        frontend      run only the nginx frontend (serves the UI and
                      proxies /api to the backend)

      Redis is required for the backend and worker (REDIS_URL, default
      redis://127.0.0.1:6379); see the formula caveats. Ports: frontend
      OPENREGEX_HOST/OPENREGEX_PORT (defaults 127.0.0.1/18021), internal
      backend OPENREGEX_BACKEND_PORT (default 18022).
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          openregex_usage
          exit 0
          ;;
        --version)
          printf 'openregex %s (backend %s, frontend %s, worker-python %s)\n' \
            "$OPENREGEX_VERSION" "$OPENREGEX_BACKEND_VERSION" \
            "$OPENREGEX_FRONTEND_VERSION" "$OPENREGEX_WORKER_PYTHON_VERSION"
          exit 0
          ;;
        "") MODE="all" ;;
        backend|worker|frontend) MODE="$1" ;;
        *)
          printf 'openregex: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      OPENREGEX_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      OPENREGEX_VAR="${OPENREGEX_VAR:-$OPENREGEX_VAR_DEFAULT}"

      if [[ "$MODE" != "frontend" ]]; then
        # The packaged wheels (pydantic-core, regex) are CPython 3.14
        # builds (upstream's requires-python floor and Dockerfile pin),
        # so refuse other minors up front instead of dying on the
        # extension-module import.
        OPENREGEX_PYTHON_VERSION="$("$OPENREGEX_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
        if [[ "$OPENREGEX_PYTHON_VERSION" != "3.14" ]]; then
          printf 'openregex: error: requires CPython 3.14 (the packaged wheels are built for it); found %s (%s).\n' \
            "${OPENREGEX_PYTHON_VERSION:-none}" "$OPENREGEX_PYTHON" >&2
          exit 1
        fi
        export PYTHONPATH="$OPENREGEX_LIBEXEC/site-packages:$OPENREGEX_LIBEXEC/backend:$OPENREGEX_LIBEXEC/libs:$OPENREGEX_LIBEXEC/worker-python${PYTHONPATH:+:$PYTHONPATH}"
        export APP_VERSION="${APP_VERSION:-$OPENREGEX_BACKEND_VERSION}"
        export APP_RELEASE_DATE="${APP_RELEASE_DATE:-Unreleased}"
        export WORKER_VERSION="${WORKER_VERSION:-$OPENREGEX_WORKER_PYTHON_VERSION}"
        export WORKER_RELEASE_DATE="${WORKER_RELEASE_DATE:-Unreleased}"
        export REDIS_URL="${REDIS_URL:-redis://127.0.0.1:6379}"
      fi

      OPENREGEX_BACKEND_PORT="${OPENREGEX_BACKEND_PORT:-18022}"
      OPENREGEX_PORT="${OPENREGEX_PORT:-18021}"
      OPENREGEX_HOST="${OPENREGEX_HOST:-127.0.0.1}"
      # These values are rendered into the generated nginx.conf below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$OPENREGEX_BACKEND_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$OPENREGEX_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$OPENREGEX_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'openregex: error: invalid OPENREGEX_HOST/OPENREGEX_PORT/OPENREGEX_BACKEND_PORT\n' >&2
        exit 1
      fi

      openregex_start_backend() {
        exec "$OPENREGEX_PYTHON" -m uvicorn backend_runner:app \
          --host 127.0.0.1 --port "$OPENREGEX_BACKEND_PORT"
      }

      openregex_start_worker() {
        cd "$OPENREGEX_LIBEXEC/worker-python"
        exec "$OPENREGEX_PYTHON" worker_runner.py
      }

      openregex_start_frontend() {
        local run_dir="$OPENREGEX_VAR/run/nginx"
        mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
          "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
          "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
        cp "$OPENREGEX_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
        # Rendered on every launch from the current env, so port/host
        # overrides take effect on the next (re)start. Path values are
        # quoted so install prefixes containing spaces stay valid.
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
              listen ${OPENREGEX_HOST}:${OPENREGEX_PORT};
              server_name localhost;
              root "$OPENREGEX_LIBEXEC/frontend";
              index index.html;
              location / { try_files \$uri \$uri/ /index.html; }
              location /api {
                  proxy_pass http://127.0.0.1:${OPENREGEX_BACKEND_PORT};
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
                  proxy_set_header X-Forwarded-Proto \$scheme;
                  proxy_read_timeout 600s;
                  proxy_connect_timeout 600s;
                  proxy_send_timeout 600s;
              }
              error_page 500 502 503 504 /50x.html;
              location = /50x.html { root "$OPENREGEX_LIBEXEC/frontend"; }
          }
      }
      EOF
        exec "$OPENREGEX_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
      }

      case "$MODE" in
        backend) openregex_start_backend ;;
        worker) openregex_start_worker ;;
        frontend) openregex_start_frontend ;;
        all)
          # Install cleanup before the first spawn: a SIGTERM landing
          # between spawns must not orphan an already-started component
          # (it would keep holding its port). The PID variables start
          # empty and `jobs -p` in the cleanup also covers the interval
          # between a spawn and its PID assignment. INT/TERM exit via
          # the EXIT trap so cleanup runs on every path.
          backend_pid=""
          worker_pid=""
          frontend_pid=""
          # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
          openregex_cleanup() {
            local pid
            local job_pids
            job_pids="$(jobs -p)"
            # Word-splitting $job_pids is intended: it is a
            # newline-separated list of bare PIDs.
            # shellcheck disable=SC2086
            for pid in "$backend_pid" "$worker_pid" "$frontend_pid" $job_pids; do
              [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
            done
          }
          trap openregex_cleanup EXIT
          trap 'exit 143' TERM
          trap 'exit 130' INT
          openregex_start_backend &
          backend_pid=$!
          openregex_start_worker &
          worker_pid=$!
          openregex_start_frontend &
          frontend_pid=$!
          set +e
          wait -n "$backend_pid" "$worker_pid" "$frontend_pid"
          rc=$?
          set -e
          kill "$backend_pid" "$worker_pid" "$frontend_pid" 2>/dev/null || true
          wait "$backend_pid" 2>/dev/null || true
          wait "$worker_pid" 2>/dev/null || true
          wait "$frontend_pid" 2>/dev/null || true
          trap - EXIT INT TERM
          exit "$rc"
          ;;
      esac
    EOS
    (libexec/"openregex").chmod 0755
    {
      "__VERSION__"               => version.to_s,
      "__BACKEND_VERSION__"       => BACKEND_VERSION,
      "__FRONTEND_VERSION__"      => FRONTEND_VERSION,
      "__WORKER_PYTHON_VERSION__" => WORKER_PYTHON_VERSION,
      "__PYTHON__"                => python_bin.to_s,
      "__NGINX__"                 => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"                   => (var/"openregex").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"openregex", placeholder, escaped
    end

    bin.install_symlink libexec/"openregex"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:               "cpu",
      version:               version.to_s,
      arch:                  Hardware::CPU.arch.to_s,
      runtime:               "python+node",
      backend_version:       BACKEND_VERSION,
      frontend_version:      FRONTEND_VERSION,
      worker_python_version: WORKER_PYTHON_VERSION,
    )
  end

  # The launcher renders its nginx runtime tree (conf, mime copy, logs,
  # temp paths, pid) under var/openregex/run/nginx on every frontend
  # start; create the directories at install time so first start needs
  # no privileged paths.
  post_install_steps do
    mkdir_p "openregex/run/nginx/logs", base: :var
    mkdir_p "openregex/run/nginx/tmp/client_body", base: :var
    mkdir_p "openregex/run/nginx/tmp/proxy", base: :var
    mkdir_p "openregex/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "openregex/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "openregex/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      OpenRegex is a multi-service regex testing platform. This formula
      supervises three of its components from one launcher: the nginx
      frontend (static UI; proxies /api), the FastAPI backend, and the
      Python regex worker (the python3.14_re and python3.14_regex
      engines). The brew service runs all three together and binds the
      frontend to 127.0.0.1:18021 (tap port registry; upstream's Docker
      frontend default is 5000). The backend listens only on the
      internal loopback port 127.0.0.1:18022 (upstream default 8000) for
      the nginx proxy; override either port (and the frontend host) in
      the service environment (OPENREGEX_PORT /
      OPENREGEX_BACKEND_PORT / OPENREGEX_HOST, see below) and restart.

      Redis is required and external: the backend rate limiter, worker
      discovery and the job/result queues all live in Redis, and the
      Python worker registers itself there over REDIS_URL (default
      redis://127.0.0.1:6379). This formula does not bundle a Redis
      server. Start one first, for example:
        brew install redis
        brew services start redis
      Without a reachable Redis the combined service exits (the worker
      cannot register) and the backend /api/health reports degraded,
      so no engines are offered. Point REDIS_URL at your Redis in the
      non-secret service env file below if it is not at 127.0.0.1:6379.
      WARNING: if that REDIS_URL carries a password, note that Homebrew
      merges the service env file into the generated service unit,
      which it installs mode 0644, so the password becomes readable by
      other local users who can traverse your home directory. Prefer a
      passwordless loopback Redis for the brew service, or run the
      components directly (`openregex backend`, `openregex worker`)
      with REDIS_URL in your own shell instead.

      Not bundled: the other twelve upstream regex workers (C/C++, Go,
      Rust, JVM, JVM8, .NET, PHP, Ruby, Perl, POSIX/GNU, Vim, V8), the
      PostgreSQL- and MySQL-backed workers (they need real database
      servers), and the optional AI worker. Those are separate upstream
      container images (sunnev/openregex-worker-*); run any of them
      against the same REDIS_URL and they self-register, after which
      their engines appear in the UI automatically. The AI assistant
      endpoint is disabled by default (API_AI_ENDPOINT_ENABLE=false,
      upstream's default): enabling it also requires running the
      worker-ai image with LLM_ENDPOINT/LLM_MODEL/LLM_API_KEY pointed
      at an LLM proxy, so never put a real LLM_API_KEY in the service
      env file above (same 0644 unit exposure; upstream recommends an
      LLM proxy such as LiteLLM instead of exposing provider keys to
      the worker).

      For non-secret overrides (ports, host, REDIS_URL) use the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/openregex.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), for example:
        OPENREGEX_PORT=18021
        REDIS_URL=redis://127.0.0.1:6379
      Then restart the (non-sudo) user service:
        brew services restart openregex
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. On Homebrew < 6.0.15 the env file
      is ignored: upgrade Homebrew, or run `openregex` directly with
      the variables set in your shell instead of via the service.

      Backend knobs upstream reads from the environment include
      RATE_LIMIT_REQUESTS/RATE_LIMIT_WINDOW (default 60/60),
      API_REGEX_ENDPOINT_ENABLE (default true) and
      API_AI_ENDPOINT_ENABLE (default false); the regex worker limits
      WORKER_EXECUTION_TIMEOUT_MS (1000), WORKER_MAX_INPUT_SIZE,
      WORKER_MAX_MATCHES, WORKER_MAX_GROUPS and WORKER_MAX_JSON_SIZE
      keep upstream defaults in this formula. The robots meta is baked
      at build time to upstream's default "noindex, nofollow", and the
      terms modal (VITE_APP_TERMS unset upstream) appears until
      accepted in the browser. The launcher renders its nginx config
      under #{var}/openregex/run/nginx at every frontend start; the
      service logs to #{var}/log/openregex.log. Verify while running:
        curl http://127.0.0.1:18021/api/health
        curl http://127.0.0.1:18021/api/engines

      The standalone package (pkg/packages.json) ships the same
      launcher, Python sources, pinned wheels and built frontend. Its
      relocation rewrites the baked python/nginx paths to python3.14
      and nginx from PATH (the host must provide both, plus Redis) and
      defaults its var tree to <package>/var/openregex
      (OPENREGEX_VAR still overrides), so no Homebrew prefix is needed
      at runtime; run bin/openregex (or its backend/worker/frontend
      subcommands) from the extracted package.
    EOS
  end

  service do
    run [opt_bin/"openregex"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix.
    environment_variables PATH:                   std_service_path_env,
                          OPENREGEX_HOST:         "127.0.0.1",
                          OPENREGEX_PORT:         "18021",
                          OPENREGEX_BACKEND_PORT: "18022",
                          REDIS_URL:              "redis://127.0.0.1:6379"
    log_path var/"log/openregex.log"
    error_log_path var/"log/openregex.log"
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula): the vendored wheels'
    # extension modules must not reference missing libraries.
    if OS.linux?
      extensions = Dir[libexec/"site-packages/pydantic_core/*.so",
                       libexec/"site-packages/regex/*.so"]
      assert_equal 2, extensions.length
      out = shell_output("ldd #{extensions.join(" ")} 2>&1")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: --help/--version are read-only and must not need
    # Redis, nginx, or a writable var tree.
    assert_predicate bin/"openregex", :executable?
    shell_output("bash -n #{libexec}/openregex")
    help = shell_output("#{bin}/openregex --help")
    assert_match "Usage: openregex", help
    version_out = shell_output("#{bin}/openregex --version")
    assert_match "openregex #{version} (backend #{BACKEND_VERSION}, " \
                 "frontend #{FRONTEND_VERSION}, worker-python #{WORKER_PYTHON_VERSION})",
                 version_out

    # 3. Keg layout: staged Python sources, vendored wheels, built
    # frontend (including /TERMS.md, which the UI fetches).
    assert_path_exists libexec/"backend/backend_runner.py"
    assert_path_exists libexec/"worker-python/worker_runner.py"
    assert_path_exists libexec/"libs/openregex_libs/lifecycle.py"
    assert_path_exists libexec/"nginx-mime.types"
    assert_path_exists libexec/"frontend/index.html"
    assert_path_exists libexec/"frontend/TERMS.md"
    refute_empty Dir[libexec/"frontend/assets/*.js"]
    refute_empty Dir[libexec/"frontend/assets/*.css"]

    # 4. Python wiring: the backend and worker import against the
    # vendored site-packages and staged sources. Redis clients connect
    # lazily, so this needs no server and no network.
    python = formula_opt_bin("python@3.14")/"python3.14"
    pythonpath = [libexec/"site-packages", libexec/"backend",
                  libexec/"libs", libexec/"worker-python"].join(":")
    probe = shell_output(
      "PYTHONPATH=#{pythonpath} #{python} -c 'import backend_runner; " \
      "from worker_python.engines import WORKER_INFO; " \
      "print(backend_runner.app.title); print(WORKER_INFO.worker_name); " \
      "print(\",\".join(e.engine_id for e in WORKER_INFO.engines))'",
    )
    assert_match "OpenRegex", probe
    assert_match "worker-python", probe
    assert_match "python3.14_re", probe
    assert_match "python3.14_regex", probe

    # 5. Launcher and service wiring: external Redis is documented in
    # caveats and defaulted in both the launcher and the service unit;
    # no LLM secret is baked into the generated unit.
    launcher = (libexec/"openregex").read
    assert_match "redis://127.0.0.1:6379", launcher
    assert_match "OPENREGEX_BACKEND_PORT", launcher
    assert_match "daemon off;", launcher
    assert_match "Redis is required", caveats
    assert_match "18021", caveats
    assert_match "18022", caveats
    assert_match "worker-ai", caveats
    assert_match "0644", caveats
    # Linux-only formula (depends_on :linux): only the systemd unit is
    # ever generated. Keep any macOS-service branch out of this test:
    # the CI classifier (scripts/classify_changed_formulae.py) scans
    # the formula text for macOS-only markers and would otherwise
    # schedule a macOS bottle build that brew test-bot then skips
    # ("Linux is required"), failing the job on the skipped formula.
    generated = service.to_systemd_unit
    assert_match "OPENREGEX_PORT", generated
    assert_match "18021", generated
    assert_match "redis://127.0.0.1:6379", generated
    refute_match(/LLM_API_KEY/, generated)

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal BACKEND_VERSION, manifest["backend_version"]
  end
end
