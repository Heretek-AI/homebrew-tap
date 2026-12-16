class WebOpendronemap < Formula
  desc "User-friendly drone imagery processing web application"
  homepage "https://webodm.org/"
  url "https://github.com/WebODM/WebODM/archive/refs/tags/v4.1.1.tar.gz"
  sha256 "3bdbe173e3293b5d7677e9d3daad38499bf01394a62d7bf1647781cffdf5f815"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # WebODM (upstream WebODM/WebODM, formerly OpenDroneMap/WebODM; the
  # ProxmoxVE issue names the application "Web OpenDroneMap") is a
  # Django 5.2 web application, not a single native binary. Upstream's
  # canonical distribution is a multi-container compose stack
  # (docker-compose.yml): the webapp image built by the root Dockerfile
  # (Python 3.14, GDAL/PROJ/PDAL/Entwine, Node 20 webpack build,
  # collectstatic, rebuildplugins, translate build, Gunicorn behind
  # nginx), a PostgreSQL 18 database, a Valkey 9.1 Celery broker, a
  # Celery worker, and a separate webodm/nodeodx processing-node image
  # (ODX; WebODM v4 no longer embeds OpenDroneMap/ODM).
  #
  # This formula packages the web application from the pinned v4.1.1
  # source tarball, mirroring the Dockerfile build stages:
  #   * the browser bundle and the core plugin JSX bundles are built
  #     here with the tap's build-node toolchain (node@24, npm install
  #     with fetch hardening, webpack --mode production, and the
  #     WebODM/WebODM v4.0.1 webxr-input-profiles release asset with the
  #     Dockerfile's pinned sha256); plugin node_modules/build trees are
  #     kept in the keg so runtime boot does not need Node or webpack.
  #   * the Python 3.14 runtime is NOT baked into the keg: the first
  #     run (or `web-opendronemap setup`) creates a private virtualenv
  #     under var/webopendronemap/venv, copies the pristine source to
  #     var/webopendronemap/app, installs the pinned requirements.txt
  #     (rasterio/pyproj built from source against system GDAL/PROJ,
  #     matching the Dockerfile's --no-binary step) plus the matching
  #     gdal[numpy] Python bindings, and runs collectstatic. The
  #     runtime and app copy are cached by version/requirements hash and
  #     survive restarts; persistent media lives in var/webopendronemap/
  #     media. This keeps the keg and standalone tarball text-only and
  #     avoids linking the many GIS shared libraries into Homebrew's
  #     prefix; the host must supply gdal-config/GDAL/PROJ headers and
  #     a C++ compiler during that first-run build (brew depends_on gdal
  #     and proj provide them here).
  #
  # External services are required and NOT bundled:
  #   * PostgreSQL 18 (WO_DATABASE_HOST/NAME/USER/PASSWORD; upstream's
  #     compose uses webodm/webodm_db:18).
  #   * Redis/Valkey Celery broker (WO_BROKER, e.g. redis://127.0.0.1:6379/0;
  #     upstream compose uses valkey/valkey:9.1-alpine).
  #   * An ODX processing node (upstream webodm/nodeodx image) for
  #     actual drone-image processing. WO_DEFAULT_NODES defaults to 0
  #     here (upstream compose adds node-odx-1 at port 3000); register
  #     a node in the UI or with `web-opendronemap addnode HOST PORT`.
  #     The web UI, project/task management, database, Celery worker and
  #     scheduler work without a node; processing tasks need one.
  #
  # Honest scope gaps vs the upstream app image: PDAL comes from the
  # brew pdal dependency (point-cloud export/splat conversion), but
  # Entwine (WebODM/entwine webodm branch, built in the Dockerfile) is
  # not packaged -- point-cloud EPT tiling logs a warning and is
  # unavailable; splat-tools, cnxt and ffmpeg are optional upstream
  # runtime binaries not shipped here (ffmpeg is looked up on PATH for
  # video uploads). The upstream nodeodm/external/NodeODM git submodule
  # and locale submodule are empty in the source tarball and are not
  # populated; ODX is an external service, and English is built in.
  # nginx + Gunicorn replace the Dockerfile's single nginx/Gunicorn
  # container entrypoint, with Gunicorn bound to a private Unix socket
  # under var so only the loopback HTTP port is exposed. Upstream's
  # docker-compose PostgreSQL/Valkey/node-odx containers are external
  # operator services, as documented in caveats.
  depends_on "node@24" => :build
  depends_on "exiftool"
  depends_on "gdal"
  depends_on "gettext"
  depends_on :linux
  depends_on "nginx"
  depends_on "pdal"
  depends_on "proj"
  depends_on "python@3.14"

  SERVICE_NAME = "web-opendronemap".freeze

  # Upstream WebODM/WebODM v4.0.1 release asset consumed by the
  # Dockerfile's build stage (not the source tarball tag v4.1.1).
  resource "webxr-input-profiles.zip" do
    url "https://github.com/WebODM/WebODM/releases/download/v4.0.1/webxr-input-profiles.zip"
    sha256 "525d91417ea654431d7acf3292d82de521f160f8cc6cdc4af8cca17696983590"
  end

  # Core plugins whose plugin.py build_jsx_components() returns JSX
  # sources at v4.1.1 (upstream manage.py rebuildplugins builds these
  # with webpack-cli). Kept here so the formula build can prebuild them
  # without running Django during brew install; update when upstream
  # adds or removes JSX core plugins.
  PLUGIN_JSX_COMPONENTS = {
    "contours"  => ["Contours.jsx"],
    "lightning" => ["app.jsx", "CostEstimateItem.jsx", "ShareButton.jsx"],
    "measure"   => ["app.jsx"],
    "objdetect" => ["ObjDetect.jsx"],
  }.freeze

  # Core plugins with public/package.json whose node_modules are served
  # directly at runtime (fullscreen, snapshot) or needed by the JSX
  # build (measure; posm-gcpi is kept for parity with upstream
  # rebuildplugins' npm install pass). hello-world and test carry a
  # disabled marker and are skipped by get_plugins().
  PLUGIN_NPM_DIRS = %w[fullscreen measure posm-gcpi snapshot].freeze

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # npm cache must stay sandbox-local (inbox-zero/phanpy pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # node@24 is keg-only; its lifecycle/build scripts resolve
    # `node`/`npm` from PATH, so put its bin first (openregex pattern).
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname

    # --- Browser bundle (upstream Dockerfile build stage) -------------
    # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
    # tarball fetches and retry with backoff. The upstream tree has no
    # package-lock.json, so npm install is used (upstream also uses
    # `npm install`, not npm ci). webpack-cli is installed alongside
    # the pinned webpack 5.89.0 because upstream's global install uses
    # webpack-cli@5.1.4 for `webpack --mode production` and
    # `webpack-cli` plugin builds.
    system "npm", "install", *std_npm_args(prefix: false),
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"
    system "npm", "install", *std_npm_args(prefix: false),
           "--no-save", "webpack-cli@5.1.4",
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"

    # WebXR controller/hand profiles: unpack the Dockerfile's pinned
    # v4.0.1 release asset over the source tree (the .gitignore in the
    # release tree excludes the directory so it is absent from the tag
    # tarball).
    webxr_dir = buildpath/"app/static/app/js/vendor/webxr-input-profiles"
    rm_r webxr_dir if webxr_dir.exist?
    webxr_dir.mkpath
    resource("webxr-input-profiles.zip").stage webxr_dir

    ENV["NODE_ENV"] = "production"
    ENV["NEXT_TELEMETRY_DISABLED"] = "1"
    node_bin = formula_opt_bin("node@24")/"node"
    system node_bin, buildpath/"node_modules/webpack/bin/webpack.js",
           "--mode", "production"

    # Core plugin front-end assets: mirror app/plugins/functions.py
    # build_plugins() so the runtime copy does not need Node/webpack.
    PLUGIN_NPM_DIRS.each do |plugin|
      plugin_public = buildpath/"coreplugins"/plugin/"public"
      Dir.chdir plugin_public do
        system "npm", "install", *std_npm_args(prefix: false),
               "--maxsockets", "1",
               "--fetch-retries=5",
               "--fetch-retry-mintimeout=20000",
               "--fetch-retry-maxtimeout=120000"
      end
    end

    template = (buildpath/"app/plugins/templates/webpack.config.js.tmpl").read
    PLUGIN_JSX_COMPONENTS.each do |plugin, components|
      entry = components.to_h do |component|
        [File.basename(component, ".*"), "./#{component}"]
      end
      plugin_public = buildpath/"coreplugins"/plugin/"public"
      (plugin_public/"webpack.config.js").write template.sub("${entry_json}") { JSON.generate(entry) }
      Dir.chdir plugin_public do
        system node_bin, buildpath/"node_modules/webpack-cli/bin/cli.js"
      end
    end

    # webpack-bundle-tracker records absolute buildpath paths in every
    # chunk's "path" field; render_bundle() only consumes name/publicPath,
    # so drop the machine-local path fields before staging the keg.
    stats_path = buildpath/"webpack-stats.json"
    stats = JSON.parse(stats_path.read)
    (stats["chunks"] || {}).each_value do |chunks|
      chunks.each { |chunk| chunk.delete("path") if chunk.is_a?(Hash) }
    end
    stats_path.unlink
    stats_path.write JSON.generate(stats)

    # The runtime copy under var/webopendronemap/app is self-owned and
    # writable; the keg source stays pristine.
    src = libexec/"webodm-src"
    src.mkpath
    Dir.children(buildpath).each do |entry|
      next if %w[node_modules package-lock.json .home].include?(entry)

      cp_r buildpath/entry, src/entry
    end

    pkgshare.install ".env" => ".env.example"

    # Self-locating launcher (openregex/rybbit pattern): libexec/var/
    # python/nginx paths are baked below and rewritten by
    # relocate_web_opendronemap in pkg/build-standalone.sh for standalone
    # hosts. Read-only --help/--version create nothing; setup/migrate/
    # start validate configuration and create the runtime under var.
    (libexec/SERVICE_NAME).write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the web-opendronemap Homebrew formula. Do not edit.
      set -euo pipefail

      WEBODM_VERSION="__VERSION__"
      WEBODM_PYTHON_DEFAULT="__PYTHON__"
      WEBODM_NGINX_DEFAULT="__NGINX__"
      WEBODM_VAR_DEFAULT="__VAR__"
      WEBODM_PROJ_DATA_DEFAULT="__PROJ_DATA__"

      webodm_usage() {
        cat <<'USAGE'
      Usage: web-opendronemap [command]

        (no command)  start WebODM (nginx + Gunicorn + Celery worker + beat + grid watcher)
        setup         create/refresh the private Python 3.14 runtime and app copy
        migrate       apply Django database migrations and sync PROJ grids once
        addnode HOST PORT [--label LABEL] [--token TOKEN]
                      register an external ODX processing node (manage.py addnode);
                      run migrate first on a fresh database
        --help        show this help (read-only)
        --version     show the pinned upstream version (read-only)

      Required environment for start/migrate/addnode (never committed):
        WO_DATABASE_HOST, WO_DATABASE_NAME, WO_DATABASE_USER,
        WO_DATABASE_PASSWORD, WO_SECRET_KEY, WO_BROKER
      WO_SECRET_KEY is also required by setup (collectstatic imports Django).
      Optional: WO_DATABASE_PORT (5432), WEBODM_HOST (127.0.0.1),
        WEBODM_PORT (18145), WEBODM_VAR, WEBODM_MEDIA_ROOT,
        WEBODM_PYTHON, WEBODM_NGINX, WEB_CONCURRENCY,
        WO_DEBUG (NO), WO_DEFAULT_NODES (0), WO_HOST, WO_PORT.

      PostgreSQL/Redis (Valkey-compatible) and an ODX processing node
      (NodeODX) are external and not bundled; see formula caveats.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          webodm_usage
          exit 0
          ;;
        --version)
          printf 'web-opendronemap %s (upstream WebODM/WebODM %s)\n' \
            "$WEBODM_VERSION" "$WEBODM_VERSION"
          exit 0
          ;;
        setup|migrate|addnode|"")
          ;;
        *)
          printf 'web-opendronemap: unknown command: %s (see --help)\n' "$1" >&2
          exit 2
          ;;
      esac

      WEBODM_COMMAND="${1:-start}"
      if [[ "$WEBODM_COMMAND" == "addnode" ]]; then
        shift
      fi

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the relocated standalone package.
      WEBODM_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      WEBODM_SRC="${WEBODM_LIBEXEC}/webodm-src"
      WEBODM_VAR="${WEBODM_VAR:-$WEBODM_VAR_DEFAULT}"
      WEBODM_VAR="$(realpath -m -- "$WEBODM_VAR")"
      WEBODM_APP="${WEBODM_VAR}/app"
      WEBODM_VENV="${WEBODM_VAR}/venv"
      WEBODM_MEDIA_ROOT="${WEBODM_MEDIA_ROOT:-${WEBODM_VAR}/media}"
      WEBODM_MEDIA_ROOT="$(realpath -m -- "$WEBODM_MEDIA_ROOT")"
      WEBODM_PYTHON="${WEBODM_PYTHON:-$WEBODM_PYTHON_DEFAULT}"
      WEBODM_NGINX="${WEBODM_NGINX:-$WEBODM_NGINX_DEFAULT}"
      WEBODM_RUN_DIR="${WEBODM_VAR}/run"
      WEBODM_LOG_DIR="${WEBODM_VAR}/log"
      WEBODM_SETUP_LOG="${WEBODM_VAR}/setup.log"
      WEBODM_HOST="${WEBODM_HOST:-127.0.0.1}"
      WEBODM_PORT="${WEBODM_PORT:-18145}"

      # Required secrets/configuration. The brew service receives these
      # from its per-service env file; the PVE installer writes a
      # mode-0600 env file outside the versioned tap keg. Never echo
      # values here -- only the missing variable name.
      webodm_require_config() {
        local var missing=0
        for var in WO_DATABASE_HOST WO_DATABASE_NAME WO_DATABASE_USER \
                   WO_DATABASE_PASSWORD WO_SECRET_KEY WO_BROKER; do
          if [[ -z "${!var:-}" ]]; then
            printf 'web-opendronemap: %s is not set (see formula caveats)\n' "$var" >&2
            missing=1
          fi
        done
        if ((missing)); then
          return 1
        fi
        return 0
      }

      webodm_require_secret_key() {
        if [[ -z "${WO_SECRET_KEY:-}" ]]; then
          printf 'web-opendronemap: WO_SECRET_KEY is not set (see formula caveats)\n' >&2
          return 1
        fi
        return 0
      }

      webodm_acquire_lock() {
        mkdir -p -- "$WEBODM_VAR" || return 1
        exec 9>>"$WEBODM_VAR/.webodm.lock" || return 1
        if ! flock -n 9; then
          printf 'web-opendronemap: another instance is already using %s\n' "$WEBODM_VAR" >&2
          return 1
        fi
        return 0
      }

      webodm_acquire_manage_lock() {
        mkdir -p -- "$WEBODM_VAR" || return 1
        exec 8>>"$WEBODM_VAR/.webodm.manage.lock" || return 1
        if ! flock -x 8; then
          printf 'web-opendronemap: could not lock management state for %s\n' "$WEBODM_VAR" >&2
          return 1
        fi
        return 0
      }

      webodm_validate_bind() {
        case "$WEBODM_HOST" in
          ''|*[!A-Za-z0-9._-]*)
            printf 'web-opendronemap: invalid WEBODM_HOST: %s\n' "$WEBODM_HOST" >&2
            return 1
            ;;
          *) ;;
        esac
        case "$WEBODM_PORT" in
          ''|*[!0-9]*)
            printf 'web-opendronemap: invalid WEBODM_PORT: %s\n' "$WEBODM_PORT" >&2
            return 1
            ;;
          *) ;;
        esac
        local digits="$WEBODM_PORT"
        while [[ "$digits" == 0* && "$digits" != "0" ]]; do
          digits="${digits#0}"
        done
        if ((${#digits} > 5)); then
          printf 'web-opendronemap: WEBODM_PORT out of range (1-65535): %s\n' "$WEBODM_PORT" >&2
          return 1
        fi
        local port_num=$((10#$digits))
        if ((port_num < 1 || port_num > 65535)); then
          printf 'web-opendronemap: WEBODM_PORT out of range (1-65535): %s\n' "$WEBODM_PORT" >&2
          return 1
        fi
        return 0
      }

      webodm_resolve_proj_data() {
        local candidate selected="${PROJ_DATA:-${PROJ_LIB:-}}"
        if [[ -n "$selected" && -d "$selected" ]]; then
          export PROJ_DATA="$selected" PROJ_LIB="$selected"
          return 0
        fi
        for candidate in "$WEBODM_PROJ_DATA_DEFAULT" /usr/share/proj; do
          if [[ -n "$candidate" && -d "$candidate" ]]; then
            export PROJ_DATA="$candidate" PROJ_LIB="$candidate"
            return 0
          fi
        done
        printf 'web-opendronemap: PROJ data directory not found (install proj-data or set PROJ_DATA)\n' >&2
        return 1
      }

      webodm_export_runtime_env() {
        export WO_DEBUG="${WO_DEBUG:-NO}"
        export WO_DEV="${WO_DEV:-NO}"
        export WO_DATABASE_PORT="${WO_DATABASE_PORT:-5432}"
        export WO_BROKER="${WO_BROKER:-}"
        export WO_SECRET_KEY="${WO_SECRET_KEY:-}"
        export WO_DATABASE_HOST="${WO_DATABASE_HOST:-}"
        export WO_DATABASE_NAME="${WO_DATABASE_NAME:-}"
        export WO_DATABASE_USER="${WO_DATABASE_USER:-}"
        export WO_DATABASE_PASSWORD="${WO_DATABASE_PASSWORD:-}"
        export WO_DEFAULT_NODES="${WO_DEFAULT_NODES:-0}"
        export WO_HOST="${WO_HOST:-$WEBODM_HOST}"
        export WO_PORT="${WO_PORT:-$WEBODM_PORT}"
        export WEBODM_MEDIA_ROOT
        export WO_MEDIA_ROOT="$WEBODM_MEDIA_ROOT"
        if [[ -z "${WEB_CONCURRENCY:-}" ]]; then
          WEB_CONCURRENCY="$((2 * $(nproc) + 1))"
        fi
        export WEB_CONCURRENCY
      }

      webodm_runtime_ready() {
        local req_hash="$1"
        [[ -f "$WEBODM_APP/.webodm-version" ]] || return 1
        [[ "$(cat "$WEBODM_APP/.webodm-version" 2>/dev/null || true)" == "$WEBODM_VERSION" ]] || return 1
        [[ -x "$WEBODM_VENV/bin/python" ]] || return 1
        [[ -f "$WEBODM_VENV/.webodm-requirements" ]] || return 1
        [[ "$(cat "$WEBODM_VENV/.webodm-requirements" 2>/dev/null || true)" == "$req_hash" ]] || return 1
        [[ -f "$WEBODM_APP/build/static/.webodm-collected" ]] || return 1
        return 0
      }

      webodm_requirements_hash() {
        if command -v sha256sum >/dev/null 2>&1; then
          sha256sum "$WEBODM_SRC/requirements.txt" | awk '{print $1}'
        else
          "$WEBODM_PYTHON" -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$WEBODM_SRC/requirements.txt"
        fi
      }

      # Upstream WebODM imports webodm/secret_key.py before WO_SECRET_KEY, so
      # an auto-generated file from an older bootstrap would shadow the
      # operator's key (and key rotation). Never retain it: the launcher
      # requires WO_SECRET_KEY before any step imports Django.
      webodm_drop_generated_secret_key() {
        rm -f -- "$WEBODM_APP/webodm/secret_key.py"
      }

      webodm_cleanup_staging() {
        local path
        for path in "$WEBODM_VAR"/.app.new.* "$WEBODM_VAR"/.venv.new.*; do
          [[ -e "$path" || -L "$path" ]] || continue
          rm -rf -- "$path" || return 1
        done
        if [[ -e "$WEBODM_APP" ]]; then
          for path in "$WEBODM_VAR"/.app.old.*; do
            [[ -e "$path" || -L "$path" ]] || continue
            rm -rf -- "$path" || return 1
          done
        fi
        if [[ -e "$WEBODM_VENV" ]]; then
          for path in "$WEBODM_VAR"/.venv.old.*; do
            [[ -e "$path" || -L "$path" ]] || continue
            rm -rf -- "$path" || return 1
          done
        fi
        return 0
      }

      webodm_bootstrap_runtime() {
        local req_hash="$1" staging_app staging_venv \
          old_app="" old_venv="" log_dir python_minor
        webodm_require_secret_key || return 1
        if [[ ! -x "$WEBODM_PYTHON" && -z "$(command -v "$WEBODM_PYTHON" 2>/dev/null || true)" ]]; then
          printf 'web-opendronemap: Python runtime not found: %s\n' "$WEBODM_PYTHON" >&2
          return 1
        fi
        python_minor="$("$WEBODM_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
        if [[ "$python_minor" != "3.14" ]]; then
          printf 'web-opendronemap: requires CPython 3.14 (upstream Dockerfile pin); found %s (%s)\n' \
            "${python_minor:-none}" "$WEBODM_PYTHON" >&2
          return 1
        fi
        if ! command -v gdal-config >/dev/null 2>&1; then
          printf 'web-opendronemap: gdal-config not found on PATH (install gdal/GDAL development tools)\n' >&2
          return 1
        fi
        if ! command -v g++ >/dev/null 2>&1 && ! command -v c++ >/dev/null 2>&1; then
          printf 'web-opendronemap: a C++ compiler (g++/c++) is required to build rasterio/pyproj/gdal bindings\n' >&2
          return 1
        fi
        if ! command -v "$WEBODM_NGINX" >/dev/null 2>&1 && [[ ! -x "$WEBODM_NGINX" ]]; then
          printf 'web-opendronemap: nginx not found: %s\n' "$WEBODM_NGINX" >&2
          return 1
        fi

        mkdir -p "$WEBODM_VAR" "$WEBODM_MEDIA_ROOT" "$WEBODM_RUN_DIR" "$WEBODM_LOG_DIR" || return 1
        chmod 700 "$WEBODM_VAR" 2>/dev/null || true
        log_dir="$(dirname -- "$WEBODM_SETUP_LOG")"
        mkdir -p "$log_dir" || return 1

        # Refresh the writable source copy for this version.
        if [[ ! -f "$WEBODM_APP/.webodm-version" ]] \
          || [[ "$(cat "$WEBODM_APP/.webodm-version" 2>/dev/null || true)" != "$WEBODM_VERSION" ]]; then
          staging_app="$WEBODM_VAR/.app.new.$$"
          rm -rf -- "$staging_app" || return 1
          mkdir -p "$staging_app" || return 1
          cp -a "$WEBODM_SRC/." "$staging_app/" || return 1
          # Keep uploaded project/task media and caches in the stable
          # media root outside the versioned app copy, and keep
          # settings_override/local_settings semantics intact.
          "$WEBODM_PYTHON" - "$staging_app/webodm/settings.py" <<'PY' || return 1
      import sys
      path = sys.argv[1]
      with open(path, encoding="utf-8") as handle:
          text = handle.read()
      old = "MEDIA_ROOT = os.path.join(BASE_DIR, 'app', 'media')"
      new = "MEDIA_ROOT = os.environ.get('WEBODM_MEDIA_ROOT', os.path.join(BASE_DIR, 'app', 'media'))"
      if old not in text:
          sys.exit(f"web-opendronemap: expected MEDIA_ROOT line not found in {path}")
      text = text.replace(old, new, 1)
      with open(path, "w", encoding="utf-8") as handle:
          handle.write(text)
      PY
          printf '%s\n' "$WEBODM_VERSION" >"$staging_app/.webodm-version" || return 1
          if [[ -e "$WEBODM_APP" ]]; then
            old_app="$WEBODM_VAR/.app.old.$$"
            rm -rf -- "$old_app" || return 1
            mv -- "$WEBODM_APP" "$old_app" || return 1
          fi
          mv -- "$staging_app" "$WEBODM_APP" || return 1
          if [[ -n "$old_app" ]]; then
            rm -rf -- "$old_app" || return 1
          fi
        fi

        # Refresh the Python virtualenv when requirements.txt changed or
        # it is incomplete. Staging protects a working runtime on failure.
        if [[ ! -x "$WEBODM_VENV/bin/python" ]] \
          || [[ ! -f "$WEBODM_VENV/.webodm-requirements" ]] \
          || [[ "$(cat "$WEBODM_VENV/.webodm-requirements" 2>/dev/null || true)" != "$req_hash" ]]; then
          staging_venv="$WEBODM_VAR/.venv.new.$$"
          rm -rf -- "$staging_venv" || return 1
          "$WEBODM_PYTHON" -m venv "$staging_venv" || return 1
          "$staging_venv/bin/python" -m pip install --upgrade \
            "pip==26.0.1" "setuptools==80.9.0" "wheel==0.46.3" || return 1
          # Mirror upstream Dockerfile: rasterio and pyproj compile
          # against the system GDAL/PROJ (not bundled wheels), then the
          # matching GDAL Python bindings are built after numpy exists.
          "$staging_venv/bin/python" -m pip install \
            -r "$WEBODM_APP/requirements.txt" \
            --no-binary rasterio,pyproj || return 1
          "$staging_venv/bin/python" -m pip install \
            "gdal[numpy]==$(gdal-config --version).*" \
            --no-build-isolation || return 1
          printf '%s\n' "$req_hash" >"$staging_venv/.webodm-requirements" || return 1
          if [[ -e "$WEBODM_VENV" ]]; then
            old_venv="$WEBODM_VAR/.venv.old.$$"
            rm -rf -- "$old_venv" || return 1
            mv -- "$WEBODM_VENV" "$old_venv" || return 1
          fi
          mv -- "$staging_venv" "$WEBODM_VENV" || return 1
          if [[ -n "$old_venv" ]]; then
            rm -rf -- "$old_venv" || return 1
          fi
        fi

        mkdir -p "$WEBODM_MEDIA_ROOT/tmp" "$WEBODM_MEDIA_ROOT/CACHE" \
          "$WEBODM_MEDIA_ROOT/grids" "$WEBODM_MEDIA_ROOT/plugins" \
          "$WEBODM_MEDIA_ROOT/settings" || return 1
        webodm_drop_generated_secret_key || return 1
        # Run Django's static collection and translation compile once per
        # app copy (the source copy is writable under var). Invalidate the
        # completion marker first so a failed collection is retried.
        rm -f -- "$WEBODM_APP/build/static/.webodm-collected" || return 1
        (
          cd "$WEBODM_APP" || exit 1
          "$WEBODM_VENV/bin/python" manage.py collectstatic --noinput || exit 1
          if command -v msgfmt >/dev/null 2>&1; then
            "$WEBODM_VENV/bin/python" manage.py translate build --safe || true
          fi
          touch "$WEBODM_APP/build/static/.webodm-collected" || exit 1
        ) || return 1
        return 0
      }

      webodm_bootstrap() {
        local req_hash="$1" status=0
        if ! webodm_bootstrap_runtime "$req_hash"; then
          status=1
        fi
        if ! webodm_cleanup_staging; then
          status=1
        fi
        return "$status"
      }

      webodm_ensure_runtime() {
        local req_hash
        webodm_require_secret_key || return 1
        req_hash="$(webodm_requirements_hash)" || return 1
        if webodm_runtime_ready "$req_hash"; then
          webodm_drop_generated_secret_key || return 1
          return 0
        fi
        if [[ "${WEBODM_NO_BOOTSTRAP:-0}" == "1" ]]; then
          printf 'web-opendronemap: runtime not initialized; run: web-opendronemap setup\n' >&2
          return 1
        fi
        webodm_drop_generated_secret_key || return 1
        mkdir -p -- "$WEBODM_VAR" || return 1
        if ! (
          set -uo pipefail
          webodm_export_runtime_env || exit 1
          webodm_resolve_proj_data || exit 1
          webodm_bootstrap "$req_hash" || exit 1
        ) 2>&1 | tee -a "$WEBODM_SETUP_LOG"; then
          printf 'web-opendronemap: runtime setup failed; see %s\n' "$WEBODM_SETUP_LOG" >&2
          return 1
        fi
        return 0
      }

      webodm_manage() {
        (
          cd "$WEBODM_APP"
          "$WEBODM_VENV/bin/python" manage.py "$@"
        )
      }

      webodm_run_migrate() {
        webodm_manage migrate --noinput
        webodm_manage syncgrids
      }

      webodm_start_nginx() {
        local run_dir="$WEBODM_RUN_DIR/nginx"
        mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
          "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
          "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
        cp "$WEBODM_LIBEXEC/mime.types" "$run_dir/mime.types"
        cat >"$run_dir/nginx.conf" <<EOF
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
          client_max_body_size 0;
          server {
              listen ${WEBODM_HOST}:${WEBODM_PORT};
              server_name _;
              root "$WEBODM_APP/build";
              location /static {
                  root "$WEBODM_APP/build";
              }
              location /media/CACHE {
                  alias "$WEBODM_MEDIA_ROOT/CACHE";
              }
              location /media/settings {
                  alias "$WEBODM_MEDIA_ROOT/settings";
              }
              location / {
                  proxy_http_version 1.1;
                  proxy_set_header Host \$http_host;
                  proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
                  proxy_connect_timeout 60s;
                  proxy_read_timeout 300000s;
                  proxy_pass "http://unix:$WEBODM_RUN_DIR/gunicorn.sock:";
              }
          }
      }
      EOF
        exec "$WEBODM_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
      }

      webodm_healthy_once() {
        local probe_url="$1" code
        code="$(curl -s -o /dev/null -D - \
          --proto '=http' --proto-redir '=http' \
          --connect-timeout 2 --max-time 5 "$probe_url" 2>/dev/null \
          | awk 'NR==1 {print $2}' || true)"
        case "$code" in
          2*|3*) return 0 ;;
          *) return 1 ;;
        esac
      }

      webodm_wait_for_health() {
        local probe_host port deadline probe_url code
        case "$WEBODM_HOST" in
          0.0.0.0|127.*|localhost)
            probe_host="127.0.0.1"
            ;;
          *)
            probe_host="$WEBODM_HOST"
            ;;
        esac
        port="$WEBODM_PORT"
        probe_url="http://${probe_host}:${port}/"
        deadline=$((SECONDS + 180))
        while ((SECONDS < deadline)); do
          if webodm_healthy_once "$probe_url"; then
            return 0
          fi
          sleep 2
        done
        return 1
      }

      webodm_start() {
        local gunicorn_pid="" celery_pid="" beat_pid="" nginx_pid="" grids_pid=""
        local child pid
        if ! webodm_require_config; then
          exit 1
        fi
        if ! webodm_validate_bind; then
          exit 1
        fi
        if ! webodm_acquire_lock; then
          exit 1
        fi
        webodm_acquire_manage_lock || exit 1
        webodm_ensure_runtime || exit 1
        webodm_export_runtime_env
        webodm_resolve_proj_data
        mkdir -p "$WEBODM_MEDIA_ROOT"/{tmp,CACHE,grids,plugins,settings} "$WEBODM_RUN_DIR/nginx"
        webodm_run_migrate
        if [[ "${WO_DEFAULT_NODES:-0}" != "0" ]]; then
          webodm_manage addnode node-odx-1 3000 --label node-odx-1 || true
        fi
        if [[ -f "$WEBODM_APP/app/scripts/unlock_all_tasks.py" ]]; then
          (cd "$WEBODM_APP" && "$WEBODM_VENV/bin/python" manage.py shell \
            < app/scripts/unlock_all_tasks.py) || true
        fi
        exec 8>&-

        webodm_cleanup() {
          trap - EXIT INT TERM
          local job_pids
          job_pids="$(jobs -p)"
          for pid in "$gunicorn_pid" "$celery_pid" "$beat_pid" "$grids_pid" "$nginx_pid" $job_pids; do
            [[ -n "$pid" ]] || continue
            kill "$pid" 2>/dev/null || true
          done
          for pid in "$gunicorn_pid" "$celery_pid" "$beat_pid" "$grids_pid" "$nginx_pid" $job_pids; do
            [[ -n "$pid" ]] || continue
            wait "$pid" 2>/dev/null || true
          done
        }
        trap webodm_cleanup EXIT
        trap 'exit 143' TERM
        trap 'exit 130' INT

        rm -f "$WEBODM_RUN_DIR/gunicorn.sock"
        (
          exec 9>&-
          cd "$WEBODM_APP"
          exec "$WEBODM_VENV/bin/python" -m gunicorn webodm.wsgi \
            --bind "unix:$WEBODM_RUN_DIR/gunicorn.sock" \
            --timeout 300000 --max-requests 5000 \
            --workers "$WEB_CONCURRENCY" --preload
        ) &
        gunicorn_pid=$!
        (
          exec 9>&-
          cd "$WEBODM_APP"
          exec "$WEBODM_VENV/bin/python" -m celery -A worker worker \
            --autoscale "$WEB_CONCURRENCY,2" \
            --max-tasks-per-child 1000 --loglevel=warning
        ) &
        celery_pid=$!
        (
          exec 9>&-
          cd "$WEBODM_APP"
          exec "$WEBODM_VENV/bin/python" -m celery -A worker beat \
            --loglevel=warning --pidfile "$WEBODM_RUN_DIR/celerybeat.pid" \
            --schedule "$WEBODM_RUN_DIR/celerybeat-schedule"
        ) &
        beat_pid=$!
        (
          exec 9>&-
          cd "$WEBODM_APP"
          exec "$WEBODM_VENV/bin/python" manage.py syncgrids --watch
        ) &
        grids_pid=$!
        (
          exec 9>&-
          webodm_start_nginx
        ) &
        nginx_pid=$!
        sleep 1
        if ! webodm_wait_for_health; then
          printf 'web-opendronemap: health probe failed on %s:%s\n' "$WEBODM_HOST" "$WEBODM_PORT" >&2
          exit 1
        fi
        while :; do
          for child in "$gunicorn_pid" "$celery_pid" "$beat_pid" "$grids_pid" "$nginx_pid"; do
            if ! kill -0 "$child" 2>/dev/null; then
              printf 'web-opendronemap: child process %s exited\n' "$child" >&2
              exit 1
            fi
          done
          sleep 2
        done
      }

      case "$WEBODM_COMMAND" in
        setup)
          webodm_validate_bind
          webodm_require_secret_key || exit 1
          webodm_acquire_manage_lock || exit 1
          webodm_ensure_runtime || exit 1
          exec 8>&-
          ;;
        migrate)
          if ! webodm_require_config; then
            exit 1
          fi
          webodm_validate_bind
          webodm_acquire_manage_lock || exit 1
          webodm_ensure_runtime || exit 1
          webodm_export_runtime_env
          webodm_resolve_proj_data
          webodm_run_migrate
          exec 8>&-
          ;;
        addnode)
          if ! webodm_require_config; then
            exit 1
          fi
          webodm_validate_bind
          webodm_acquire_manage_lock || exit 1
          webodm_ensure_runtime || exit 1
          webodm_export_runtime_env
          webodm_resolve_proj_data
          webodm_manage addnode "$@"
          exec 8>&-
          ;;
        *)
          webodm_start
          ;;
      esac
    EOS
    (libexec/SERVICE_NAME).chmod 0755
    {
      "__VERSION__"   => version.to_s,
      "__PYTHON__"    => (formula_opt_bin("python@3.14")/"python3.14").to_s,
      "__NGINX__"     => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"       => (var/"webopendronemap").to_s,
      "__PROJ_DATA__" => (formula_opt_prefix("proj")/"share/proj").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/SERVICE_NAME, placeholder, escaped
    end

    # Minimal nginx mime.types shipped in the keg: the launcher serves
    # /static and the two public media locations itself (Django serves
    # protected media and downloads through the Gunicorn proxy).
    (libexec/"mime.types").write <<~MIME
      types {
          text/html html htm shtml;
          text/css css;
          text/javascript js mjs;
          text/plain txt;
          application/json json;
          application/geo+json geojson;
          image/svg+xml svg;
          image/png png;
          image/jpeg jpeg jpg;
          image/webp webp;
          image/gif gif;
          application/wasm wasm;
          font/woff woff;
          font/woff2 woff2;
      }
    MIME

    bin.install_symlink libexec/SERVICE_NAME

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:       "cpu",
      version:       version.to_s,
      arch:          Hardware::CPU.arch.to_s,
      runtime:       "python+node+nginx",
      upstream_repo: "WebODM/WebODM",
      odx_node:      "external",
    )
  end

  post_install_steps do
    mkdir_p "webopendronemap", base: :var
  end

  def caveats
    <<~EOS
      WebODM (#{version}) is a Django/Celery web application, not a
      self-contained image: the launcher supervises nginx, Gunicorn
      (Unix socket under var/webopendronemap/run), a Celery worker, the
      Celery beat scheduler, and the PROJ grid watcher together. It
      binds the tap port 127.0.0.1:18145 by default (WEBODM_HOST /
      WEBODM_PORT; upstream's Docker image listens on port 8000 behind
      nginx). The web server speaks plain HTTP with no TLS listener:
      front it with your own TLS reverse proxy for LAN or public access,
      and never set WO_DEBUG=YES on an untrusted network.

      External services are required and NOT bundled:
        PostgreSQL 18   Upstream compose uses webodm/webodm_db:18.
                        Create a database and user, then set
                        WO_DATABASE_HOST/NAME/USER/PASSWORD (and
                        WO_DATABASE_PORT, default 5432). The launcher
                        fails closed naming any missing variable.
        Redis/Valkey    Celery broker and cache; set WO_BROKER, e.g.
                        redis://127.0.0.1:6379/0 (or a password URL).
        ODX node        Drone-image processing requires an external
                        webodm/nodeodx (NodeODX) processing node. The
                        launcher defaults WO_DEFAULT_NODES=0 instead of
                        upstream compose's node-odx-1:3000 so the web
                        UI and task management start without a node.
                        Start webodm/nodeodx on a reachable host. On a
                        fresh database run `web-opendronemap migrate`
                        once first (setup creates the runtime but does
                        not migrate), then add the node in the UI or with:
                          web-opendronemap addnode NODE_HOST 3000 --label node-odx-1
                        (or set WO_DEFAULT_NODES=1 if node-odx-1:3000 is
                        resolvable from this host).

      Required environment for start/migrate/addnode (never commit):
        WO_DATABASE_HOST, WO_DATABASE_NAME, WO_DATABASE_USER,
        WO_DATABASE_PASSWORD, WO_SECRET_KEY, WO_BROKER
      setup also requires WO_SECRET_KEY because its first-run collectstatic
      imports Django. Generate WO_SECRET_KEY once with `openssl rand -hex 32`
      (or `openssl rand -base64 48`); changing it invalidates sessions.

      For the brew-managed service, supply the variables through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/web-opendronemap.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), e.g.:
        WO_DATABASE_HOST=127.0.0.1
        WO_DATABASE_PORT=5432
        WO_DATABASE_NAME=webodm
        WO_DATABASE_USER=webodm
        WO_DATABASE_PASSWORD=<strong password>
        WO_SECRET_KEY=<openssl rand -hex 32>
        WO_BROKER=redis://127.0.0.1:6379/0
      WARNING (Linux): mode 600 is only the condition for Homebrew to
      accept the file; Homebrew merges its values into the generated
      systemd user unit and installs that unit mode 0644, so local users
      who can traverse your home directory can read these secrets from
      the unit. On a multi-user host, do not use the brew service with
      real secrets: run `web-opendronemap` directly with the variables
      exported from a mode-600 file in your own shell instead. On
      Homebrew < 6.0.15 the env file is ignored: upgrade Homebrew, or
      run the launcher directly.

      First-run runtime (the keg contains source and built browser
      assets only; no Python packages are baked in): setup/start creates
      CPython 3.14 virtualenv at var/webopendronemap/venv, copies the
      source to var/webopendronemap/app, and downloads/installs the
      pinned requirements.txt plus gdal[numpy] matching gdal-config.
      This requires network access, a C++ compiler and GDAL/PROJ
      development headers (the brew gdal/proj dependencies provide them
      here), roughly 1-2 GiB disk and several minutes on first use. Export
      WO_SECRET_KEY first, then run it up front with
      `web-opendronemap setup`; logs are appended to
      var/webopendronemap/setup.log. The runtime persists across
      upgrades (rebuilt when requirements.txt changes; the app copy is
      refreshed per version). Persistent uploaded project/task media
      lives in var/webopendronemap/media (override with
      WEBODM_MEDIA_ROOT) and is never inside the versioned keg.

      Upstream image components not packaged here: Entwine (built from
      WebODM/entwine's webodm branch in the Dockerfile) is absent, so
      point-cloud EPT tiling logs a warning and is unavailable; the
      brew pdal dependency provides point-cloud export/splat conversion,
      but `ffmpeg` must be on PATH (e.g. brew install ffmpeg) for video
      uploads, and splat-tools/cnxt (optional upstream release binaries
      for Gaussian-splat conversion and NXT model builds) are not
      bundled. The ODX processing engine is a separate service (above);
      WebODM v4 uses ODX, not OpenDroneMap/ODM. The nodeodm/external/
      NodeODM and locale git submodules are empty in the source tarball;
      English UI strings are built in.

      First run has no default credentials: open the site and WebODM
      redirects to /welcome/ to create the first administrator account
      (or use `web-opendronemap addnode` only after a superuser exists).
      Service logs go to var/log/web-opendronemap.log and nginx logs to
      var/webopendronemap/run/nginx/logs. Back up PostgreSQL and
      var/webopendronemap/media together.

      Licence: AGPL-3.0-only (upstream LICENSE.md). WebODM is not
      affiliated with OpenDroneMap; see upstream TRADEMARK.md.
    EOS
  end

  service do
    run [opt_bin/SERVICE_NAME]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the launcher cannot find gdal-config, python3.14,
    # nginx, msgfmt, pdal, or the system C++ compiler during first-run
    # runtime setup / start.
    environment_variables PATH:        std_service_path_env,
                          WEBODM_HOST: "127.0.0.1",
                          WEBODM_PORT: "18145"
    log_path var/"log/web-opendronemap.log"
    error_log_path var/"log/web-opendronemap.log"
  end

  test do
    assert_predicate bin/SERVICE_NAME, :executable?
    assert_predicate libexec/"webodm-src/manage.py", :file?
    assert_path_exists libexec/"webodm-src/requirements.txt"
    assert_path_exists libexec/"webodm-src/webpack-stats.json"
    assert_predicate libexec/"webodm-src/app/static/app/bundles", :directory?
    refute_empty Dir[libexec/"webodm-src/app/static/app/bundles/*.js"]
    assert_predicate libexec/"webodm-src/app/static/app/js/vendor/webxr-input-profiles", :directory?
    refute_empty Dir[libexec/"webodm-src/app/static/app/js/vendor/webxr-input-profiles/**/*"]
    %w[contours lightning measure objdetect].each do |plugin|
      assert_path_exists libexec/"webodm-src/coreplugins"/plugin/"public/build"
    end
    %w[fullscreen measure posm-gcpi snapshot].each do |plugin|
      assert_path_exists libexec/"webodm-src/coreplugins"/plugin/"public/node_modules"
    end
    refute_path_exists libexec/"webodm-src/node_modules"
    # The stats file must not leak the build machine's absolute paths.
    refute_match(%r{/home/|#{Regexp.escape(buildpath.to_s)}}, (libexec/"webodm-src/webpack-stats.json").read)

    help = shell_output("#{bin}/#{SERVICE_NAME} --help")
    assert_match "Usage: web-opendronemap", help
    assert_match "ODX processing node", help
    version_out = shell_output("#{bin}/#{SERVICE_NAME} --version")
    assert_match "web-opendronemap #{version} (upstream WebODM/WebODM #{version})", version_out

    assert_match "web-opendronemap.env", caveats
    assert_match "chmod 600", caveats
    assert_match "WO_DATABASE_HOST", caveats
    assert_match "WO_SECRET_KEY", caveats
    assert_match "WO_BROKER", caveats
    assert_match "PostgreSQL 18", caveats
    assert_match "NodeODX", caveats
    assert_match "127.0.0.1:18145", caveats
    assert_match "AGPL-3.0-only", caveats
    assert_match "Entwine", caveats
    assert_match "var/log/web-opendronemap.log", caveats
    assert_match "web-opendronemap migrate", caveats

    # Missing configuration fails closed and creates no state; check the
    # two key required variables (never print values).
    output = shell_output(
      "env -u WO_DATABASE_HOST -u WO_DATABASE_NAME -u WO_DATABASE_USER " \
      "-u WO_DATABASE_PASSWORD -u WO_SECRET_KEY -u WO_BROKER " \
      "WEBODM_VAR=#{testpath}/var #{bin}/#{SERVICE_NAME} 2>&1",
      1,
    )
    assert_match "WO_DATABASE_HOST is not set", output
    assert_match "WO_SECRET_KEY is not set", output
    assert_match "WO_BROKER is not set", output
    refute_path_exists testpath/"var"

    generated = service.to_systemd_unit
    assert_match "WEBODM_HOST=127.0.0.1", generated
    assert_match "WEBODM_PORT=18145", generated

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
