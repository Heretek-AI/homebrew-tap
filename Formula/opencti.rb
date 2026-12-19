class Opencti < Formula
  desc "Open cyber threat intelligence platform (STIX2 GraphQL API and UI)"
  homepage "https://github.com/OpenCTI-Platform/opencti"
  url "https://github.com/OpenCTI-Platform/opencti/releases/download/7.261215.0/opencti-release-7.261215.0.tar.gz"
  sha256 "4ad4bba8f61fa699e496ebde060b0a14d2f72725801a02330476f95e2cb32aae"
  license "Apache-2.0"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream's GitHub release carries the manual-installation platform
  # tarball `opencti-release-<tag>.tar.gz` (built by the upstream CD
  # pipeline on x86_64 Linux: API esbuild bundle `build/back.mjs`,
  # built web UI under `public/`, `config/`, `static/`, Python runtime
  # scripts and the worker sources), so this formula stages that
  # production runtime instead of rebuilding the Yarn 4 workspace. The
  # release tarball's `build/nodecallspython-*.node` is linked against
  # the CI build image's libpython3.11, so the formula rebuilds that
  # N-API addon against the packaged python@3.13 at install time; no
  # node_modules/dev sources/connectors git clone are staged.
  #
  # Scope: this packages the OpenCTI platform server and its Python
  # worker (`opencti-worker`). The backing services are external and
  # never bundled: Elasticsearch 8.x or OpenSearch, Redis, RabbitMQ and
  # an S3-compatible store (MinIO or pgsty/silo). The platform speaks
  # plain HTTP and its upstream `httpServer.listen(PORT)` has no bind
  # host knob, so APP__PORT binds all interfaces; front it with your
  # own TLS reverse proxy and/or a firewall (see caveats).
  depends_on "patchelf" => :build
  depends_on :linux
  depends_on "node@24"
  depends_on "python@3.13"

  # Worker requirements add opentelemetry-exporter-prometheus on top
  # of opencti-graphql's src/python/requirements.txt (which already
  # pins pycti and the opentelemetry api/sdk ~= 1.35.0). The release
  # tarball only ships opencti-worker/src, not its requirements.txt,
  # so the one extra pin is declared here (verified against
  # opencti-worker/requirements.txt at tag 7.261215.0).
  WORKER_EXTRA_DEPS = %w[
    opentelemetry-exporter-prometheus==0.56b0
  ].freeze

  def python_bin
    formula_opt_bin("python@3.13")/"python3.13"
  end

  def python_config_bin
    formula_opt_bin("python@3.13")/"python3.13-config"
  end

  def install
    odie "OpenCTI release tarballs are x86_64 Linux only" if !OS.linux? || Hardware::CPU.arch != :x86_64

    # Isolate HOME so pip/node-gyp caches stay inside the build sandbox
    # and never touch or read user rc files (inbox-zero/openregex
    # pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["PIP_CACHE_DIR"] = (buildpath/".pip-cache").to_s
    ENV["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"

    # Binding.gyp of node-calls-python shells out to `python3-config`
    # and node-gyp's own scripts resolve `python3` by name; python@3.13
    # is keg-only, so prepend a small wrapper bin dir (plus the brewed
    # node bin dir for node-gyp's child `node` invocations).
    pybin = buildpath/"pybin"
    pybin.mkpath
    (pybin/"python3").write "#!/usr/bin/env bash\nexec \"#{python_bin}\" \"$@\"\n"
    (pybin/"python3").chmod 0755
    (pybin/"python3-config").write "#!/usr/bin/env bash\nexec \"#{python_config_bin}\" \"$@\"\n"
    (pybin/"python3-config").chmod 0755
    ENV.prepend_path "PATH", pybin.to_s
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname.to_s
    ENV["PYTHON"] = python_bin.to_s

    release = buildpath
    app_src = release/"opencti-platform/opencti-graphql"
    odie "unexpected OpenCTI release tarball layout" unless (app_src/"build/back.mjs").file?
    odie "OpenCTI release tarball is missing public/ (built web UI)" unless (app_src/"public/index.html").file?

    # Stage the production tree the upstream platform image copies
    # (Dockerfile: build/, config/, src/python/runtime/, static/, and
    # the frontend dist as public/), plus package.json and the worker
    # sources. Source maps are not loaded by the launcher (no
    # --enable-source-maps) and are dropped to keep the keg smaller.
    app_dir = libexec/"app"
    app_dir.mkpath
    cp_r app_src/"build", app_dir/"build"
    cp_r app_src/"config", app_dir/"config"
    cp_r app_src/"public", app_dir/"public"
    cp_r app_src/"static", app_dir/"static"
    (app_dir/"src/python").mkpath
    cp_r app_src/"src/python/runtime", app_dir/"src/python/runtime"
    cp app_src/"package.json", app_dir/"package.json"
    cp_r release/"worker", libexec/"worker"
    rm Dir[app_dir/"build/**/*.map"] if Dir[app_dir/"build/**/*.map"].any?

    # Prune @datadog/pprof prebuilds to the Linux x86_64 glibc ABI files
    # this release runs on: foreign Mach-O/arm64 and musl payloads
    # (`dd_pprof.musl.node.abi*.node` included) trip Homebrew audit and the
    # standalone ELF scan (gamevault prebuild prune pattern). The loader
    # picks the matching glibc abi*.node at runtime.
    prebuilds = app_dir/"build/prebuilds"
    if prebuilds.directory?
      prebuilds.children.each do |entry|
        keep = entry.basename.to_s == "linux-x64" && entry.directory?
        rm_r entry unless keep
      end
      rm Dir[prebuilds/"**/*.musl*.node"] if Dir[prebuilds/"**/*.musl*.node"].any?
    end

    # Python runtime dependencies (wheels only; --only-binary keeps a
    # missing cp313 manylinux wheel a loud build failure instead of a
    # silent source build). Installed into the keg like openregex/
    # lightrag so the embedded Python and the worker find them via
    # PYTHONPATH/APP__PYTHON_EXECUTION_VENV without touching system
    # site-packages.
    python_packages = libexec/"python-packages"
    system python_bin.to_s, "-m", "pip", "install",
           "--target", python_packages.to_s,
           "--only-binary", ":all:",
           "--no-cache-dir",
           "--no-compile",
           "-r", (app_src/"src/python/requirements.txt").to_s,
           *WORKER_EXTRA_DEPS

    # Rebuild node-calls-python against brew python@3.13 (the release
    # tarball's addon links libpython3.11.so.1.0 from its CI image) and
    # replace the staged addon file the esbuild bundle loads. node-gyp
    # and its node headers come from the release tree and the brewed
    # node keg, so this step stays offline. binding.gyp adds the
    # python3-config --ldflags lib dir as an RPATH, so the addon resolves
    # the brewed libpython3.13.so.1.0 (a declared runtime dependency).
    addon_src = app_src/"node_modules/node-calls-python"
    node_gyp = app_src/"node_modules/node-gyp/bin/node-gyp.js"
    odie "node-calls-python sources missing from release tarball" unless (addon_src/"binding.gyp").file?
    odie "node-gyp missing from release tarball" unless node_gyp.file?
    nodedir = (formula_opt_bin("node@24")/"node").dirname.dirname
    cd addon_src do
      system "node", node_gyp.to_s, "rebuild", "--nodedir=#{nodedir}"
    end
    built_addon = addon_src/"build/Release/nodecallspython.node"
    odie "node-calls-python rebuild produced no addon" unless built_addon.file?
    addon_targets = Dir[app_dir/"build/nodecallspython-*.node"]
    odie "expected one staged nodecallspython addon, found #{addon_targets.length}" if addon_targets.length != 1
    cp built_addon, addon_targets.first

    # Wrapper bin dir used by the launcher (node-calls-python runs
    # python3-config and `which python3` at startup; python-shell runs
    # python3 for child validation scripts). The standalone relocation
    # rewrites both exec lines to python3.13 / python3.13-config.
    pkg_pybin = libexec/"python-bin"
    pkg_pybin.mkpath
    (pkg_pybin/"python3").write <<~SH
      #!/usr/bin/env bash
      exec "#{python_bin}" "$@"
    SH
    (pkg_pybin/"python3").chmod 0755
    (pkg_pybin/"python3-config").write <<~SH
      #!/usr/bin/env bash
      exec "#{python_config_bin}" "$@"
    SH
    (pkg_pybin/"python3-config").chmod 0755

    # Self-locating launcher: the runtime working directory lives under
    # var/opencti (upstream reads ./config, ./public, ./static, ./src
    # and writes ./logs, ./telemetry, ./.support relative to cwd, so
    # symlinks point the app entries at the keg while state stays in
    # var). Only the node path and var default are baked below; the
    # standalone relocation rewrites both lines.
    (libexec/"opencti").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the opencti Homebrew formula. Do not edit.
      set -euo pipefail

      OPENCTI_VERSION="__VERSION__"
      OPENCTI_NODE="__NODE__"
      OPENCTI_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: opencti

      Runs the OpenCTI platform server (upstream OpenCTI-Platform/opencti,
      entrypoint build/back.mjs) from the packaged release tree. The
      platform binds all interfaces on APP__PORT (default 18143; upstream
      default 4000) and speaks plain HTTP: front it with your own TLS
      reverse proxy and/or a firewall (upstream's httpServer.listen(PORT)
      has no bind-host knob).

      Required environment variables (see the formula caveats -- for the
      brew service they come from the opencti.env service env file):
        APP__ADMIN__EMAIL        initial admin login email
        APP__ADMIN__PASSWORD     initial admin password (not ChangeMe/changeme)
        APP__ADMIN__TOKEN        API token for the admin (valid UUIDv4)
        APP__ENCRYPTION_KEY      openssl rand -base64 32 (keep stable)
        RABBITMQ__USERNAME       RabbitMQ user (not guest)
        RABBITMQ__PASSWORD       RabbitMQ password (not guest/changeme)
        MINIO__ACCESS_KEY        S3/MinIO/Silo access key
        MINIO__SECRET_KEY        S3/MinIO/Silo secret key
      Backing services default to localhost and are not bundled:
      Elasticsearch 8.x/OpenSearch on 9200, Redis on 6379, RabbitMQ on
      5672 (management 15672), S3/MinIO/Silo on 9000. Override REDIS__*,
      ELASTICSEARCH__URL, RABBITMQ__*, and MINIO__* for external hosts.
      Defaults applied here when unset: APP__PORT=18143,
      APP__BASE_URL=http://127.0.0.1:18143. Runtime state (logs, audit
      logs, telemetry, .support) and the app symlinks live under
      var/opencti; --help and --version create no state.
      USAGE
          exit 0
          ;;
        --version)
          printf 'opencti %s (upstream OpenCTI-Platform/opencti %s)\n' \
            "$OPENCTI_VERSION" "$OPENCTI_VERSION"
          exit 0
          ;;
      esac

      missing=0
      for var in APP__ADMIN__EMAIL APP__ADMIN__PASSWORD APP__ADMIN__TOKEN \
                 APP__ENCRYPTION_KEY RABBITMQ__USERNAME RABBITMQ__PASSWORD \
                 MINIO__ACCESS_KEY MINIO__SECRET_KEY; do
        if [[ -z "${!var:-}" ]]; then
          printf 'opencti: %s is not set (see formula caveats)\n' "$var" >&2
          missing=1
        fi
      done
      if (( missing )); then
        exit 1
      fi
      case "${APP__ADMIN__PASSWORD}" in
        ChangeMe|changeme|CHANGEME)
          printf 'opencti: APP__ADMIN__PASSWORD must not be the upstream default\n' >&2
          exit 1
          ;;
        *)
          # Non-default password passes through unchanged.
          ;;
      esac
      if [[ ! "$APP__ADMIN__TOKEN" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$ ]]; then
        printf 'opencti: APP__ADMIN__TOKEN must be a valid UUIDv4\n' >&2
        exit 1
      fi

      APP__PORT="${APP__PORT:-18143}"
      case "$APP__PORT" in
        '' | *[!0-9]*)
          printf 'opencti: APP__PORT must be an integer port (got %s)\n' "$APP__PORT" >&2
          exit 1
          ;;
        *)
          # All-digit port passes through; the range check below applies.
          ;;
      esac
      if (( APP__PORT < 1 || APP__PORT > 65535 )); then
        printf 'opencti: APP__PORT out of range (1-65535): %s\n' "$APP__PORT" >&2
        exit 1
      fi
      export APP__PORT
      export APP__BASE_URL="${APP__BASE_URL:-http://127.0.0.1:${APP__PORT}}"

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the relocated standalone package.
      OPENCTI_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      OPENCTI_APP="$OPENCTI_LIBEXEC/app"
      if [[ ! -f "$OPENCTI_APP/build/back.mjs" ]]; then
        printf 'opencti: error: packaged app tree not found at %s (looked for build/back.mjs).\n' "$OPENCTI_APP" >&2
        exit 1
      fi

      # Runtime cwd: the app is read-only in the keg/package, while
      # upstream resolves ./config, ./public, ./static, ./src relative
      # to cwd and writes ./logs, ./telemetry and ./.support there.
      OPENCTI_VAR="${OPENCTI_VAR:-$OPENCTI_VAR_DEFAULT}"
      mkdir -p -- "$OPENCTI_VAR/logs" "$OPENCTI_VAR/telemetry" "$OPENCTI_VAR/.support"
      for entry in build config public static src package.json; do
        dest="$OPENCTI_VAR/$entry"
        if [[ -L "$dest" ]]; then
          ln -sfn "$OPENCTI_APP/$entry" "$dest"
        elif [[ -e "$dest" ]]; then
          printf 'opencti: error: %s exists and is not a launcher-managed symlink; move it aside and retry.\n' "$dest" >&2
          exit 1
        else
          ln -s "$OPENCTI_APP/$entry" "$dest"
        fi
      done

      export PATH="$OPENCTI_LIBEXEC/python-bin:$PATH"
      export PYTHONPATH="$OPENCTI_LIBEXEC/python-packages${PYTHONPATH:+:$PYTHONPATH}"
      export APP__PYTHON_EXECUTION_VENV="${APP__PYTHON_EXECUTION_VENV:-$OPENCTI_LIBEXEC/python-packages}"
      export APP__APP_LOGS__LOGS_DIRECTORY="${APP__APP_LOGS__LOGS_DIRECTORY:-$OPENCTI_VAR/logs}"
      export APP__AUDIT_LOGS__LOGS_DIRECTORY="${APP__AUDIT_LOGS__LOGS_DIRECTORY:-$OPENCTI_VAR/logs}"
      export NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=8192}"

      cd -- "$OPENCTI_VAR"
      exec "$OPENCTI_NODE" build/back.mjs "$@"
    EOS
    (libexec/"opencti").chmod 0755

    # Worker launcher: upstream's Python queue worker (connector
    # ingestion/listen/push). It is not a brew service (the platform is
    # the one service block); run it with OPENCTI_URL and OPENCTI_TOKEN
    # set, e.g. under your own supervisor. Standalone relocation rewrites
    # the python path to python3.13 from PATH.
    (libexec/"opencti-worker").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the opencti Homebrew formula. Do not edit.
      set -euo pipefail

      OPENCTI_WORKER_VERSION="__VERSION__"
      OPENCTI_WORKER_PYTHON="__PYTHON__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: opencti-worker

      Runs the OpenCTI Python worker (upstream opencti-worker/src/worker.py)
      that consumes the platform's RabbitMQ queues for connectors and
      ingestion. Required environment variables (for the brew service they
      are not seeded: run the worker yourself with these set, or add them
      alongside the platform's env file):
        OPENCTI_URL     platform base URL, e.g. http://127.0.0.1:18143
        OPENCTI_TOKEN   platform API token (a valid service account or
                        admin token, never the default ChangeMe)
      Optional: OPENCTI_SSL_VERIFY, OPENCTI_JSON_LOGGING,
      OPENCTI_EXECUTION_POOL_SIZE, OPENCTI_REALTIME_EXECUTION_POOL_SIZE.
      USAGE
          exit 0
          ;;
        --version)
          printf 'opencti-worker %s (upstream OpenCTI-Platform/opencti %s)\n' \
            "$OPENCTI_WORKER_VERSION" "$OPENCTI_WORKER_VERSION"
          exit 0
          ;;
      esac

      missing=0
      for var in OPENCTI_URL OPENCTI_TOKEN; do
        if [[ -z "${!var:-}" ]]; then
          printf 'opencti-worker: %s is not set (see opencti-worker --help)\n' "$var" >&2
          missing=1
        fi
      done
      if (( missing )); then
        exit 1
      fi

      OPENCTI_WORKER_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      if [[ ! -f "$OPENCTI_WORKER_LIBEXEC/worker/worker.py" ]]; then
        printf 'opencti-worker: error: packaged worker not found at %s/worker/worker.py.\n' "$OPENCTI_WORKER_LIBEXEC" >&2
        exit 1
      fi
      export PYTHONPATH="$OPENCTI_WORKER_LIBEXEC/python-packages${PYTHONPATH:+:$PYTHONPATH}"
      exec "$OPENCTI_WORKER_PYTHON" "$OPENCTI_WORKER_LIBEXEC/worker/worker.py" "$@"
    EOS
    (libexec/"opencti-worker").chmod 0755

    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node@24")/"node").to_s,
      "__VAR__"     => (var/"opencti").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"opencti", placeholder, escaped
    end

    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"opencti-worker", placeholder, escaped
    end

    bin.install_symlink libexec/"opencti"
    bin.install_symlink libexec/"opencti-worker"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node+python",
    )
  end

  # Runtime logs/telemetry/.support and the launcher's app symlinks live
  # under var/opencti; the launcher creates them on first start too.
  post_install_steps do
    mkdir_p "opencti/logs", base: :var
    mkdir_p "opencti/telemetry", base: :var
    mkdir_p "opencti/.support", base: :var
  end

  def caveats
    <<~EOS
      OpenCTI (#{version}) is the cyber threat intelligence platform:
      STIX2 knowledge base, GraphQL API and web UI. This formula stages
      the production runtime from the official GitHub release tarball
      opencti-release-#{version}.tar.gz (build/ minus source maps and
      foreign/musl prebuilds, config/, public/, static/,
      src/python/runtime/, worker/), installs the pinned Python
      dependencies from src/python/requirements.txt plus the worker's
      opentelemetry-exporter-prometheus==0.56b0 as CPython 3.13 wheels
      under #{libexec}/python-packages, and rebuilds the upstream
      node-calls-python N-API addon against the brewed python@3.13
      (the release tarball ships it linked to libpython3.11.so.1.0).
      node_modules/dev sources, the connectors repository and the
      upstream Docker compose stack are not staged. Only x86_64 Linux
      is supported (the upstream manual release tarball is x86_64 glibc
      Linux), and the formula pins node@24 as the Node 24.x runtime.

      Backing services are NOT bundled and must be provided separately:
        * Elasticsearch 8.x or OpenSearch (upstream compose uses
          Elasticsearch 8.19.x). Set ELASTICSEARCH__URL (default
          http://localhost:9200); single-node with xpack.security
          disabled is an upstream-supported dev/self-host option. The
          platform auto-detects the client via ELASTICSEARCH__ENGINE_CLIENT
          (auto by default).
        * Redis (default localhost:6379; set REDIS__HOSTNAME/PORT and
          REDIS__USERNAME/REDIS__PASSWORD when auth is enabled).
        * RabbitMQ (default localhost:5672; set RABBITMQ__HOSTNAME/PORT,
          RABBITMQ__USERNAME/PASSWORD; the management port defaults to
          15672). The upstream docs recommend max_message_size=536870912
          and consumer_timeout=86400000 in rabbitmq.conf.
        * An S3-compatible object store (upstream compose uses
          pgsty/silo; MinIO works too): set MINIO__ENDPOINT, MINIO__PORT,
          MINIO__USE_SSL, MINIO__ACCESS_KEY and MINIO__SECRET_KEY (the
          default bucket is opencti-bucket, MINIO__BUCKET_NAME).
      SMTP is optional; set SMTP__ENABLED=false to disable email sending
      when no relay is configured (upstream's default hostname is
      localhost:25). Optional XTM One / XTM Hub integrations are off by
      default without an XTM token/URL override; Enterprise Edition
      features require a Filigran license.

      Required environment variables before the platform can start:
        APP__ADMIN__EMAIL        initial admin login email
        APP__ADMIN__PASSWORD     initial admin password (not ChangeMe/changeme)
        APP__ADMIN__TOKEN        API token for the admin (valid UUIDv4)
        APP__ENCRYPTION_KEY      openssl rand -base64 32 (keep stable)
        RABBITMQ__USERNAME       RabbitMQ user (not guest)
        RABBITMQ__PASSWORD       RabbitMQ password (not guest/changeme)
        MINIO__ACCESS_KEY        S3/MinIO/Silo access key
        MINIO__SECRET_KEY        S3/MinIO/Silo secret key
      Generate the secrets once and never reuse or commit them. The
      admin email/password/token seed the initial administrator on a new
      platform (there is no default account); the token must be a valid
      UUIDv4 (`cat /proc/sys/kernel/random/uuid`), and APP__ENCRYPTION_KEY
      encrypts platform secrets, so rotating it later breaks stored
      encrypted values. Set APP__CREDENTIALS__SECURE_BY_DEFAULT=true to
      make the platform refuse known default credentials at startup.

      For the brew-managed service, supply the variables through the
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
        env_file="$config_home/services/opencti.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), then restart the
      (non-sudo) user service:
        brew services restart opencti
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. WARNING (Linux): that mode 600 is only
      the condition for Homebrew to accept the file; it does not keep
      the values confidential under `brew services`. Homebrew merges
      the file's values into the generated systemd user unit and
      installs that unit mode 0644, so any local user who can traverse
      your home directory can read the credentials from the unit. On a
      multi-user host, do not use the brew service with real secrets;
      run `opencti` directly with the variables exported from a mode-600
      shell-sourced file instead. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or export the variables in your shell.

      Port/bind: the brew service sets APP__PORT=18143 and
      APP__BASE_URL=http://127.0.0.1:18143 (upstream default
      0.0.0.0:4000; APP__BASE_URL takes the public scheme/host/port and
      should include APP__BASE_PATH when set). Upstream's
      httpServer.listen(PORT) has no host/bind-address knob, so the
      platform listens on ALL interfaces on APP__PORT, not only
      loopback. It speaks plain HTTP (TLS termination is not bundled;
      upstream supports APP__HTTPS_CERT__KEY/CRT for direct TLS, or put
      your own TLS reverse proxy in front). Do not expose the plain-HTTP
      port raw to the internet: bind it behind a TLS reverse proxy
      and/or a host firewall on a trusted network, and set
      APP__BASE_URL to the public origin. The health endpoint is
      GET /health?health_access_key=<APP__HEALTH_ACCESS_KEY> (change the
      default ChangeMe; it returns 401 until a non-default key is set)
      and reflects the monitored Elasticsearch/S3/RabbitMQ/Redis
      dependency state. Set APP__LIVENESS_PORT for the unauthenticated
      /health/liveness probe.

      Runtime state: the launcher runs from #{var}/opencti with
      symlinks to the keg app entries (build, config, public, static,
      src, package.json) and keeps log/audit-log/telemetry/.support
      directories there (override APP__APP_LOGS__LOGS_DIRECTORY/
      APP__AUDIT_LOGS__LOGS_DIRECTORY or OPENCTI_VAR if needed). The
      keg itself stays read-only. Back up your external service data
      together with APP__ENCRYPTION_KEY/APP__ADMIN__TOKEN; the generated
      configuration is environment-driven, so keep the env file safe.

      Worker: `opencti-worker` (bin/opencti-worker) runs the upstream
      Python worker over the bundled Python packages. It is NOT a brew
      service (the platform is the single service block): run it under
      your own supervisor with OPENCTI_URL and OPENCTI_TOKEN set (the
      platform works without it, but connectors/queue ingestion do not
      run until a worker is connected). Separate upstream connector
      images are not bundled; connect connectors to the platform API and
      shared RabbitMQ/Redis/S3 services yourself.

      Licence: the OpenCTI Community Edition is Apache-2.0; Enterprise
      Edition features are under the separate OpenCTI Enterprise Edition
      License and require a license from Filigran. Review upstream terms
      before business or Enterprise use.

      The standalone package (pkg/packages.json) ships the same keg for
      root consumption inside LXCs with a $ORIGIN/../lib RPATH on the
      node-calls-python addon; its relocation rewrites the launcher's
      baked node path to `node` from PATH, the python wrappers and
      worker to `python3.13`/`python3.13-config` from PATH (the host must
      provide CPython 3.13, python3.13-config and libpython3.13.so.1.0,
      e.g. Debian 13's python3.13/python3.13-dev/libpython3.13 packages)
      and defaults its var tree to
      <package>/var/opencti (OPENCTI_VAR overrides). Run bin/opencti and
      bin/opencti-worker from the extracted package with the same
      environment configuration above.
    EOS
  end

  service do
    run [opt_bin/"opencti"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix, so the
    # launcher's `node`/python lookups could miss brewed tools.
    environment_variables PATH:          std_service_path_env,
                          APP__PORT:     "18143",
                          APP__BASE_URL: "http://127.0.0.1:18143",
                          NODE_OPTIONS:  "--max-old-space-size=8192"
    log_path var/"log/opencti.log"
    error_log_path var/"log/opencti.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only, create no state
    #    and need no secrets or backing services.
    assert_predicate bin/"opencti", :executable?
    assert_predicate bin/"opencti-worker", :executable?
    shell_output("bash -n #{libexec}/opencti")
    shell_output("bash -n #{libexec}/opencti-worker")
    help = shell_output("#{bin}/opencti --help")
    assert_match "Usage: opencti", help
    assert_match "APP__ADMIN__PASSWORD", help
    assert_match "18143", help
    version_out = shell_output("#{bin}/opencti --version")
    assert_match "opencti #{version} (upstream OpenCTI-Platform/opencti #{version})", version_out
    worker_help = shell_output("#{bin}/opencti-worker --help")
    assert_match "Usage: opencti-worker", worker_help
    assert_match "OPENCTI_TOKEN", worker_help
    worker_version = shell_output("#{bin}/opencti-worker --version")
    assert_match "opencti-worker #{version} (upstream OpenCTI-Platform/opencti #{version})", worker_version

    # 2. Missing required secrets fail closed naming the first variable
    #    before any state/server start.
    output = shell_output("env -i PATH=/usr/bin:/bin #{bin}/opencti 2>&1", 1)
    assert_match "APP__ADMIN__EMAIL is not set", output
    output = shell_output("env -i PATH=/usr/bin:/bin #{bin}/opencti-worker 2>&1", 1)
    assert_match "OPENCTI_URL is not set", output

    # 3. Default admin password and non-UUIDv4 token are refused after
    #    the presence check.
    bad_pw = shell_output(
      "env -i PATH=/usr/bin:/bin APP__ADMIN__EMAIL=admin@example.test " \
      "APP__ADMIN__PASSWORD=ChangeMe " \
      "APP__ADMIN__TOKEN=11111111-1111-4111-8111-111111111111 " \
      "APP__ENCRYPTION_KEY=key RABBITMQ__USERNAME=u RABBITMQ__PASSWORD=p " \
      "MINIO__ACCESS_KEY=a MINIO__SECRET_KEY=s #{bin}/opencti 2>&1",
      1,
    )
    assert_match "APP__ADMIN__PASSWORD must not be the upstream default", bad_pw
    bad_token = shell_output(
      "env -i PATH=/usr/bin:/bin APP__ADMIN__EMAIL=admin@example.test " \
      "APP__ADMIN__PASSWORD='Str0ng-Example-Password!' " \
      "APP__ADMIN__TOKEN=not-a-uuid " \
      "APP__ENCRYPTION_KEY=key RABBITMQ__USERNAME=u RABBITMQ__PASSWORD=p " \
      "MINIO__ACCESS_KEY=a MINIO__SECRET_KEY=s #{bin}/opencti 2>&1",
      1,
    )
    assert_match "APP__ADMIN__TOKEN must be a valid UUIDv4", bad_token

    # 4. Keg layout: production tree, bundled worker, python-bin
    #    wrappers, source maps stripped, prebuilds pruned to linux-x64
    #    glibc, pinned Python packages importable.
    app = libexec/"app"
    assert_path_exists app/"build/back.mjs"
    assert_path_exists app/"config/default.json"
    assert_path_exists app/"public/index.html"
    assert_path_exists app/"static/maps/world.pmtiles"
    assert_path_exists app/"src/python/runtime/check_indicator.py"
    assert_path_exists app/"package.json"
    assert_path_exists libexec/"worker/worker.py"
    assert_path_exists libexec/"python-bin/python3"
    assert_path_exists libexec/"python-bin/python3-config"
    assert_empty Dir[app/"build/**/*.map"]
    assert_empty Dir[app/"build/prebuilds/**/*.musl*.node"]
    assert_empty Dir[app/"build/prebuilds/darwin-*"]
    assert_empty Dir[app/"build/prebuilds/linux-arm64"]
    refute_empty Dir[app/"build/prebuilds/linux-x64/dd_pprof.node.abi*.node"]
    refute_empty Dir[libexec/"python-packages/pycti"]

    python = formula_opt_bin("python@3.13")/"python3.13"
    probe = shell_output(
      "PYTHONPATH=#{libexec}/python-packages #{python} -c " \
      "'import pycti, yara, eql, parsuricata; " \
      "from sigma.collection import SigmaCollection; " \
      "print(pycti.__version__)'",
    )
    assert_match version.to_s, probe

    # 5. Dynamic linker audit: the rebuilt node-calls-python addon and
    #    re2 addon must resolve all shared libraries (libpython3.13 via
    #    the brewed python@3.13 RPATH) with no unresolved libraries.
    if OS.linux?
      addon = Dir[app/"build/nodecallspython-*.node"].first
      refute_nil addon, "nodecallspython addon missing from build/"
      ldd_addon = shell_output("ldd #{addon} 2>&1")
      refute_match(/not found/, ldd_addon)
      assert_match(/libpython3\.13/, ldd_addon)
      re2 = Dir[app/"build/re2-*.node"].first
      refute_nil re2, "re2 addon missing from build/"
      ldd_re2 = shell_output("ldd #{re2} 2>&1")
      refute_match(/not found/, ldd_re2)
    end

    # 6. Caveats document external services, secrets/env file, port/TLS,
    #    worker and licence boundaries.
    assert_match "opencti.env", caveats
    assert_match "chmod 600", caveats
    assert_match "0644", caveats
    assert_match "APP__ENCRYPTION_KEY", caveats
    assert_match "APP__ADMIN__TOKEN", caveats
    assert_match "18143", caveats
    assert_match "NOT bundled", caveats
    assert_match "Elasticsearch", caveats
    assert_match "Redis", caveats
    assert_match "RabbitMQ", caveats
    assert_match "MinIO", caveats
    assert_match "TLS reverse proxy", caveats
    assert_match "opencti-worker", caveats
    assert_match "OpenCTI Enterprise Edition License", caveats
    assert_match "standalone package", caveats

    # 7. Generated unit carries only the loopback default URL/port,
    #    PATH and node options; no credentials are baked into it.
    generated = service.to_systemd_unit
    assert_match "18143", generated
    assert_match "127.0.0.1", generated
    refute_match(/APP__ADMIN__PASSWORD/, generated)
    refute_match(/APP__ADMIN__TOKEN/, generated)
    refute_match(/APP__ENCRYPTION_KEY/, generated)
    refute_match(/RABBITMQ__PASSWORD/, generated)
    refute_match(/MINIO__SECRET_KEY/, generated)

    # 8. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
