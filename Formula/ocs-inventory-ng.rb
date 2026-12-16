class OcsInventoryNg < Formula
  desc "Open source IT asset and software inventory server"
  homepage "https://www.ocsinventory-ng.org/"
  url "https://github.com/OCSInventory-NG/OCSInventory-Server-Backend-Rework/releases/download/3.1.0/ocsinventory-backend-3.1.0.tar.gz"
  sha256 "2839e9f61a3ba481479a0d9475d651c01a778b106e655e0f2c788c8d7b5a7d6b"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "cyrus-sasl"
  depends_on "fping"
  depends_on :linux
  depends_on "nginx"
  depends_on "nmap"
  depends_on "openldap"
  depends_on "python@3.13"

  resource "frontend" do
    url "https://github.com/OCSInventory-NG/OCSInventory-Server-Frontend-Rework/releases/download/3.1.0/ocsinventory-frontend-3.1.0.tar.gz"
    sha256 "03d8fc069574bf87df38526340da6e3831e27e0e1027b2aab19b5dba83ba301c"
  end

  # OCS Inventory NG 3.x is split upstream into two release repositories:
  # the GPL-3.0 Python/Django REST backend (release asset
  # ocsinventory-backend-3.1.0.tar.gz, the primary url above) and the
  # prebuilt Vue web console (resource "frontend": release asset
  # ocsinventory-frontend-3.1.0.tar.gz). Upstream's canonical deployment
  # (OCSInventory-NG/OCSInventory-Server-Packages docker/3.1.0) runs the
  # backend in a Python 3.12 venv under uWSGI behind nginx, plus a separate
  # nginx container serving the static frontend and a PostgreSQL 15
  # database. This formula reproduces that stack from the two pinned
  # release assets instead of repacking the images:
  #   * backend: requirements.txt + requirements_psql.txt as pip-installed
  #     into libexec/site-packages for python@3.13 (Debian 13's default
  #     CPython, which the standalone LXC host provides as python3.13),
  #     plus python-nmap==0.7.1 (the Dockerfile's extra pin, used by
  #     IpDiscover) and gunicorn (upstream uses uwsgi; gunicorn is the
  #     pure-Python WSGI server staged here). The Django source tree is
  #     staged verbatim under libexec/backend except for state-boundary
  #     patches: upstream hardcodes logs/, media/ and extensions/ under
  #     BASE_DIR (inside the immutable app tree), so settings.py redirects
  #     them to OCS_INVENTORY_NG_DATA_DIR and extension/sync.py scans
  #     settings.EXTENSIONS_DIR (the launcher points DATA_DIR at the
  #     service's writable var directory, exports it on PYTHONPATH for
  #     installed extensions, and keeps the keg read-only while preserving
  #     uploads/extensions/logs across upgrades).
  #   * frontend: the release tarball already contains the Vite production
  #     build (index.html, assets/, config/, extensions/), staged under
  #     libexec/frontend; no Node toolchain is needed at build or runtime.
  #   * serving: one self-locating launcher supervises gunicorn (bound to a
  #     private unix socket under var/ocs-inventory-ng/run) and nginx on
  #     the single tap-facing loopback port 18120. nginx serves the static
  #     console (/ocsreports/ and the built assets), a generated
  #     /config/config.json with BACKEND_API_ROUTE "/" (same-origin API),
  #     and proxies every other path to the gunicorn unix socket. The
  #     upstream nginx media/static locations are preserved with patched
  #     media path under var/ocs-inventory-ng/media.
  #
  # PostgreSQL is external and not bundled: DB_ENGINE (default
  # django.db.backends.postgresql), DB_NAME, DB_USER, DB_PASSWORD, DB_HOST
  # and DB_PORT are operator-supplied through the mode-0600 env file
  # documented in caveats (never via this formula's service block). The
  # backend also requires SECRET_KEY (Django signing key) and
  # FIELD_ENCRYPTION_KEY (a Fernet key encrypting saved LDAP/OIDC secrets);
  # losing FIELD_ENCRYPTION_KEY makes stored SSO secrets unreadable. Run
  # `ocs-inventory-ng migrate` once before first start; upstream's initial
  # data migration creates a default superuser `admin` with password
  # `admin` in group super-admin -- change it immediately (caveats show the
  # command). The automation scheduler (upstream's uwsgi cron2 and the apt
  # package's minutely systemd timer running `manage.py automation`) is not
  # started by the service launcher; run `ocs-inventory-ng automation` from
  # your own minute scheduler so IpDiscover scans, compliance/eol refresh
  # and package deployment tasks run.
  #
  # Linux-only formula: the launcher and standalone contract are Linux
  # (always-loopback nginx + unix socket + Debian LXC consumption); upstream
  # publishes Docker images and Debian/RPM packages for Linux, not macOS.

  def python_bin
    formula_opt_bin("python@3.13")/"python3.13"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files and pip caches must stay sandbox-local.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["PIP_NO_CACHE_DIR"] = "1"
    ENV["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"

    backend_dir = libexec/"backend"
    backend_dir.mkpath
    cp_r Pathname.pwd.children, backend_dir

    frontend_dir = libexec/"frontend"
    frontend_dir.mkpath
    resource("frontend").stage do
      cp_r Pathname.pwd.children, frontend_dir
    end
    odie "OCS Inventory frontend build missing index.html" unless (frontend_dir/"index.html").file?
    odie "OCS Inventory frontend build missing assets/" unless (frontend_dir/"assets").directory?

    # python-ldap (pulled by django-auth-ldap) compiles against the brewed
    # OpenLDAP and Cyrus SASL headers/libs; the resulting _ldap extension
    # also links libldap.so.2/liblber.so.2 at runtime, so both formulae are
    # declared runtime dependencies and their lib dirs are embedded in the
    # extension RPATH (standalone relocation drops that Homebrew RPATH entry,
    # so the standalone host supplies the distro libldap2/sasl libraries).
    openldap_lib = formula_opt_lib("openldap")
    sasl_lib = formula_opt_lib("cyrus-sasl")
    ENV["CPPFLAGS"] = "-I#{formula_opt_include("openldap")} -I#{formula_opt_include("cyrus-sasl")}"
    ENV["LDFLAGS"] = "-L#{openldap_lib} -L#{sasl_lib} " \
                     "-Wl,-rpath,#{openldap_lib} -Wl,-rpath,#{sasl_lib}"
    ENV["LD_LIBRARY_PATH"] = "#{openldap_lib}:#{sasl_lib}"

    # Upstream requirements.txt/requirements_psql.txt are unpinned bounds
    # (the 3.1.0 Dockerfile installs them the same way); python-nmap is
    # the Dockerfile's explicit extra pin and gunicorn replaces uwsgi.
    site_packages = libexec/"site-packages"
    system python_bin, "-m", "pip", "install",
           "--target", site_packages.to_s,
           "-r", (backend_dir/"requirements.txt").to_s,
           "-r", (backend_dir/"requirements_psql.txt").to_s,
           "python-nmap==0.7.1", "gunicorn==27.0.1"

    # State-boundary patch (see header comment): upstream settings.py
    # writes logs, uploaded media and installed extensions inside BASE_DIR.
    # The keg is immutable under brew and replaced on standalone upgrades,
    # so route all three through OCS_INVENTORY_NG_DATA_DIR, which the
    # launcher sets to its writable var directory.
    settings = backend_dir/"ocsinventory_backend/settings.py"
    inreplace settings,
              "BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))",
              "BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))\n" \
              "# Homebrew patch: keep logs/media/extensions in the writable runtime dir\n" \
              "DATA_DIR = os.getenv(\"OCS_INVENTORY_NG_DATA_DIR\", BASE_DIR)"
    inreplace settings, 'f"{BASE_DIR}/logs/', 'f"{DATA_DIR}/logs/'
    inreplace settings,
              'MEDIA_ROOT = os.path.join(BASE_DIR, "media")',
              'MEDIA_ROOT = os.path.join(DATA_DIR, "media")'
    inreplace settings,
              'EXTENSIONS_DIR = Path(BASE_DIR) / "extensions"',
              'EXTENSIONS_DIR = Path(DATA_DIR) / "extensions"'

    # Upstream extension/sync.py still scans BASE_DIR/extensions directly,
    # so `manage.py extensions install` could never register a manifest
    # placed under the relocated EXTENSIONS_DIR. Point the synchronizer at
    # settings.EXTENSIONS_DIR so registration works without writing into
    # the immutable keg.
    sync = backend_dir/"extension/sync.py"
    inreplace sync,
              "root = Path(settings.BASE_DIR) / \"extensions\"",
              "root = Path(settings.EXTENSIONS_DIR)"

    # Media types for the rendered nginx config (shipped in the keg so the
    # launcher works identically under Homebrew and standalone; rybbit
    # pattern).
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

    # Sample env file (pristine reference in pkgshare). The editable copy
    # lives under etc and is seeded on first install by post_install_steps.
    env_sample = <<~ENV
      # OCS Inventory NG #{version} server environment (mode 0600).
      # The launcher exports these KEY=value lines to the Django backend;
      # values are not shell-sourced. Generate the secrets once and never
      # rotate SECRET_KEY or FIELD_ENCRYPTION_KEY casually:
      #   SECRET_KEY: python3 -c 'import secrets; print(secrets.token_urlsafe(50))'
      #   FIELD_ENCRYPTION_KEY (Fernet, base64):
      #     python3 -c 'import base64, os; print(base64.urlsafe_b64encode(os.urandom(32)).decode())'
      # FIELD_ENCRYPTION_KEY encrypts saved LDAP/OIDC secrets; losing it
      # makes those stored secrets unreadable. Back it up with the database.
      DEBUG=False
      TOKEN_TTL=10
      TOKEN_AUTO_REFRESH=True
      # Public origin used by SSO redirects/logout (no trailing slash).
      FRONTEND_REDIRECT=http://127.0.0.1:18120
      # External PostgreSQL database (not bundled). Use a dedicated role
      # and database, e.g. createdb/db: ocsdb / ocsuser.
      DB_ENGINE=django.db.backends.postgresql
      DB_NAME=ocsdb
      DB_USER=ocsuser
      DB_PASSWORD=
      DB_HOST=127.0.0.1
      DB_PORT=5432
      SECRET_KEY=
      FIELD_ENCRYPTION_KEY=
      # nginx listen bind: loopback by default (the tap registry port).
      # Front any non-loopback bind with your own TLS reverse proxy.
      OCS_INVENTORY_NG_HOST=127.0.0.1
      OCS_INVENTORY_NG_PORT=18120
    ENV
    (pkgshare/"ocs-inventory-ng.env.sample").write env_sample
    (etc/"ocs-inventory-ng").mkpath
    (var/"ocs-inventory-ng").mkpath

    # Launcher: self-locating so the same script works from the Homebrew
    # keg (bin symlink) and a relocated standalone package. Only the tool
    # paths and var/env defaults are baked below; standalone relocation
    # rewrites exactly those four assignments.
    (libexec/"ocs-inventory-ng").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the ocs-inventory-ng Homebrew formula. Do not edit.
      set -euo pipefail

      OCS_INVENTORY_NG_VERSION="__VERSION__"
      OCS_INVENTORY_NG_BACKEND_VERSION="__BACKEND_VERSION__"
      OCS_INVENTORY_NG_FRONTEND_VERSION="__FRONTEND_VERSION__"
      OCS_INVENTORY_NG_PYTHON="__PYTHON__"
      OCS_INVENTORY_NG_NGINX="__NGINX__"
      OCS_INVENTORY_NG_VAR_DEFAULT="__VAR__"
      OCS_INVENTORY_NG_ENV_DEFAULT="__ENV__"

      ocs_inventory_ng_usage() {
        cat <<'USAGE'
      Usage: ocs-inventory-ng [command]

        (no command)  run the Django API backend (gunicorn on a private unix
                      socket) and the nginx frontend together on
                      OCS_INVENTORY_NG_HOST:OCS_INVENTORY_NG_PORT
                      (default 127.0.0.1:18120)
        backend       run only the gunicorn backend (private unix socket)
        frontend      run only the nginx frontend
        migrate       apply Django migrations (run once before first start
                      and after upgrades; creates the default admin/admin
                      superuser on a fresh database -- change it immediately)
        automation    run one pass of the scheduled automation tasks
                      (upstream runs this every minute from a timer)
        manage ...    run manage.py with the given arguments in the backend
                      environment (e.g. `manage changepassword admin`,
                      `manage encryption_key`, `manage collectstatic`)

      PostgreSQL is external and not bundled. Supply DB_* plus SECRET_KEY
      and FIELD_ENCRYPTION_KEY through the mode-0600 env file named by
      OCS_INVENTORY_NG_ENV_FILE (the formula caveats document its default
      location). The console is served at
      http://127.0.0.1:18120/ocsreports/ and the health endpoint is
      GET /api-check/.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          ocs_inventory_ng_usage
          exit 0
          ;;
        --version)
          printf 'ocs-inventory-ng %s (upstream OCS Inventory backend %s, frontend %s)\n' \
            "$OCS_INVENTORY_NG_VERSION" "$OCS_INVENTORY_NG_BACKEND_VERSION" \
            "$OCS_INVENTORY_NG_FRONTEND_VERSION"
          exit 0
          ;;
        "") MODE="all" ;;
        all|backend|frontend|migrate|automation) MODE="$1" ;;
        manage)
          shift
          MODE="manage"
          ;;
        *)
          printf 'ocs-inventory-ng: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating: resolve this script's real directory (bin/ is a
      # symlink into libexec/) so keg and standalone layouts both work.
      OCS_INVENTORY_NG_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      OCS_INVENTORY_NG_BACKEND="$OCS_INVENTORY_NG_LIBEXEC/backend"
      OCS_INVENTORY_NG_FRONTEND_DIR="$OCS_INVENTORY_NG_LIBEXEC/frontend"
      OCS_INVENTORY_NG_SITE_PACKAGES="$OCS_INVENTORY_NG_LIBEXEC/site-packages"

      # Parse the KEY=value env file without sourcing it: values may contain
      # shell metacharacters (base64 Fernet keys, database passwords) and
      # must never be evaluated. Later lines override earlier ones; matching
      # single or double quotes around a value are stripped.
      ocs_inventory_ng_load_env() {
        local line key value
        [[ -f "$OCS_INVENTORY_NG_ENV_FILE" ]] || return 0
        while IFS= read -r line || [[ -n "$line" ]]; do
          line="${line%$'\r'}"
          line="${line#"${line%%[![:space:]]*}"}"
          case "$line" in
            '' | '#'*) continue ;;
            *) ;;
          esac
          key="${line%%=*}"
          [[ "$key" =~ ^[[:space:]]*$ ]] && continue
          [[ "$line" == *=* ]] || continue
          key="${key#"${key%%[![:space:]]*}"}"
          key="${key%"${key##*[![:space:]]}"}"
          [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
          value="${line#*=}"
          case "$value" in
            \'*\') value="${value:1:${#value}-2}" ;;
            \"*\") value="${value:1:${#value}-2}" ;;
            *) ;;
          esac
          export "$key=$value"
        done <"$OCS_INVENTORY_NG_ENV_FILE"
      }

      OCS_INVENTORY_NG_VAR="${OCS_INVENTORY_NG_VAR:-$OCS_INVENTORY_NG_VAR_DEFAULT}"
      OCS_INVENTORY_NG_ENV_FILE="${OCS_INVENTORY_NG_ENV_FILE:-$OCS_INVENTORY_NG_ENV_DEFAULT}"
      ocs_inventory_ng_load_env
      OCS_INVENTORY_NG_VAR="${OCS_INVENTORY_NG_VAR:-$OCS_INVENTORY_NG_VAR_DEFAULT}"

      ocs_inventory_ng_require_env() {
        local missing=0 var
        for var in "$@"; do
          if [[ -z "${!var:-}" ]]; then
            printf 'ocs-inventory-ng: %s is not set (see formula caveats / %s)\n' \
              "$var" "$OCS_INVENTORY_NG_ENV_FILE" >&2
            missing=1
          fi
        done
        if (( missing )); then
          exit 1
        fi
      }

      ocs_inventory_ng_apply_defaults() {
        export DEBUG="${DEBUG:-False}"
        export TOKEN_TTL="${TOKEN_TTL:-10}"
        export TOKEN_AUTO_REFRESH="${TOKEN_AUTO_REFRESH:-True}"
        export DB_ENGINE="${DB_ENGINE:-django.db.backends.postgresql}"
        export FRONTEND_REDIRECT="${FRONTEND_REDIRECT:-http://127.0.0.1:18120}"
      }

      ocs_inventory_ng_require_backend_env() {
        ocs_inventory_ng_apply_defaults
        ocs_inventory_ng_require_env \
          DB_NAME DB_USER DB_PASSWORD DB_HOST DB_PORT \
          SECRET_KEY FIELD_ENCRYPTION_KEY
      }

      ocs_inventory_ng_require_python() {
        local version
        if ! command -v "$OCS_INVENTORY_NG_PYTHON" >/dev/null 2>&1 \
          && [[ ! -x "$OCS_INVENTORY_NG_PYTHON" ]]; then
          printf 'ocs-inventory-ng: Python 3.13 runtime not found (%s)\n' \
            "$OCS_INVENTORY_NG_PYTHON" >&2
          exit 1
        fi
        version="$("$OCS_INVENTORY_NG_PYTHON" -c \
          'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
        if [[ "$version" != "3.13" ]]; then
          printf 'ocs-inventory-ng: requires CPython 3.13 (found %s at %s); the packaged extension modules are cp313 builds.\n' \
            "${version:-none}" "$OCS_INVENTORY_NG_PYTHON" >&2
          exit 1
        fi
      }

      ocs_inventory_ng_require_nginx() {
        if ! command -v "$OCS_INVENTORY_NG_NGINX" >/dev/null 2>&1 \
          && [[ ! -x "$OCS_INVENTORY_NG_NGINX" ]]; then
          printf 'ocs-inventory-ng: nginx runtime not found (%s)\n' \
            "$OCS_INVENTORY_NG_NGINX" >&2
          exit 1
        fi
      }

      ocs_inventory_ng_prepare_state() {
        mkdir -p "$OCS_INVENTORY_NG_VAR/logs" \
          "$OCS_INVENTORY_NG_VAR/media" \
          "$OCS_INVENTORY_NG_VAR/extensions" \
          "$OCS_INVENTORY_NG_VAR/run"
        export OCS_INVENTORY_NG_DATA_DIR="$OCS_INVENTORY_NG_VAR"
      }

      ocs_inventory_ng_export_python() {
        export OCS_INVENTORY_NG_DATA_DIR="$OCS_INVENTORY_NG_VAR"
        # DATA_DIR is the parent of extensions/ so installed extensions
        # (extensions.<name> in INSTALLED_APPS) are importable from the
        # writable state dir without writing into the keg.
        export PYTHONPATH="$OCS_INVENTORY_NG_SITE_PACKAGES:$OCS_INVENTORY_NG_BACKEND:$OCS_INVENTORY_NG_DATA_DIR${PYTHONPATH:+:$PYTHONPATH}"
      }

      ocs_inventory_ng_validate_bind() {
        local host="${OCS_INVENTORY_NG_HOST:-127.0.0.1}"
        local port="${OCS_INVENTORY_NG_PORT:-18120}"
        case "$host" in
          '' | *[!A-Za-z0-9.:-]*)
            printf 'ocs-inventory-ng: invalid OCS_INVENTORY_NG_HOST: %s\n' "$host" >&2
            exit 1
            ;;
          *) ;;
        esac
        case "$port" in
          '' | *[!0-9]*)
            printf 'ocs-inventory-ng: invalid OCS_INVENTORY_NG_PORT: %s\n' "$port" >&2
            exit 1
            ;;
          *) ;;
        esac
        if (( port < 1 || port > 65535 )); then
          printf 'ocs-inventory-ng: OCS_INVENTORY_NG_PORT out of range (1-65535): %s\n' "$port" >&2
          exit 1
        fi
      }

      ocs_inventory_ng_render_nginx() {
        local host="${OCS_INVENTORY_NG_HOST:-127.0.0.1}"
        local port="${OCS_INVENTORY_NG_PORT:-18120}"
        local listen_host="$host"
        case "$host" in
          *:*)
            case "$host" in
              \[*\]) ;;
              *) listen_host="[$host]" ;;
            esac
            ;;
          *) ;;
        esac
        local run_dir="$OCS_INVENTORY_NG_VAR/run/nginx"
        local socket_path="$OCS_INVENTORY_NG_VAR/run/gunicorn.sock"
        mkdir -p "$run_dir/logs" \
          "$run_dir/tmp/client_body" "$run_dir/tmp/proxy" \
          "$run_dir/tmp/fastcgi" "$run_dir/tmp/uwsgi" \
          "$run_dir/tmp/scgi" \
          "$OCS_INVENTORY_NG_VAR/log/nginx"
        cp "$OCS_INVENTORY_NG_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
        cat >"$run_dir/nginx.conf" <<EOF
      pid "$run_dir/nginx.pid";
      error_log "$OCS_INVENTORY_NG_VAR/log/nginx/error.log";
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          include "$run_dir/mime.types";
          default_type application/octet-stream;
          sendfile on;
          access_log "$OCS_INVENTORY_NG_VAR/log/nginx/access.log";
          client_body_temp_path "$run_dir/tmp/client_body";
          proxy_temp_path "$run_dir/tmp/proxy";
          fastcgi_temp_path "$run_dir/tmp/fastcgi";
          uwsgi_temp_path "$run_dir/tmp/uwsgi";
          scgi_temp_path "$run_dir/tmp/scgi";
          client_max_body_size 10m;
          server {
              listen ${listen_host}:${port};
              server_name _;
              root "$OCS_INVENTORY_NG_FRONTEND_DIR";
              index index.html;
              location = /config/config.json {
                  default_type application/json;
                  return 200 '{"BACKEND_API_ROUTE":"/"}';
              }
              location = /favicon.ico {
                  try_files /favicon.ico =404;
              }
              location /assets/ {
                  try_files \$uri =404;
              }
              location /config/ {
                  try_files \$uri =404;
              }
              location /extensions/enabled/ {
                  proxy_pass http://unix:${socket_path};
                  proxy_http_version 1.1;
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$remote_addr;
                  proxy_set_header X-Forwarded-Proto \$scheme;
                  proxy_read_timeout 600s;
                  proxy_connect_timeout 600s;
                  proxy_send_timeout 600s;
              }
              location /extensions/ {
                  try_files \$uri =404;
              }
              location /static/ {
                  alias "$OCS_INVENTORY_NG_BACKEND/static/";
              }
              location /media/ {
                  alias "$OCS_INVENTORY_NG_VAR/media/";
              }
              location = / {
                  try_files /index.html =404;
              }
              location = /ocsreports {
                  try_files /index.html =404;
              }
              location /ocsreports/ {
                  try_files \$uri \$uri/ /index.html;
              }
              location / {
                  proxy_pass http://unix:${socket_path};
                  proxy_http_version 1.1;
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$remote_addr;
                  proxy_set_header X-Forwarded-Proto \$scheme;
                  proxy_read_timeout 600s;
                  proxy_connect_timeout 600s;
                  proxy_send_timeout 600s;
              }
          }
      }
      EOF
      }

      ocs_inventory_ng_start_backend() {
        ocs_inventory_ng_require_python
        ocs_inventory_ng_export_python
        mkdir -p "$OCS_INVENTORY_NG_VAR/run"
        local socket_path="$OCS_INVENTORY_NG_VAR/run/gunicorn.sock"
        rm -f -- "$socket_path"
        cd "$OCS_INVENTORY_NG_BACKEND"
        exec "$OCS_INVENTORY_NG_PYTHON" -m gunicorn ocsinventory_backend.wsgi:application \
          --bind "unix:$socket_path" \
          --chdir "$OCS_INVENTORY_NG_BACKEND" \
          --workers "${OCS_INVENTORY_NG_WORKERS:-2}" \
          --timeout 120 \
          --log-level "${OCS_INVENTORY_NG_LOG_LEVEL:-info}"
      }

      ocs_inventory_ng_start_frontend() {
        ocs_inventory_ng_require_nginx
        ocs_inventory_ng_validate_bind
        ocs_inventory_ng_render_nginx
        local run_dir="$OCS_INVENTORY_NG_VAR/run/nginx"
        exec "$OCS_INVENTORY_NG_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
      }

      ocs_inventory_ng_run_manage() {
        ocs_inventory_ng_require_env \
          DB_NAME DB_USER DB_PASSWORD DB_HOST DB_PORT \
          SECRET_KEY FIELD_ENCRYPTION_KEY
        ocs_inventory_ng_require_python
        ocs_inventory_ng_export_python
        cd "$OCS_INVENTORY_NG_BACKEND"
        exec "$OCS_INVENTORY_NG_PYTHON" manage.py "$@"
      }

      ocs_inventory_ng_run_manage_passthrough() {
        ocs_inventory_ng_require_python
        ocs_inventory_ng_export_python
        cd "$OCS_INVENTORY_NG_BACKEND"
        exec "$OCS_INVENTORY_NG_PYTHON" manage.py "$@"
      }

      case "$MODE" in
        migrate)
          ocs_inventory_ng_require_backend_env
          ocs_inventory_ng_prepare_state
          ocs_inventory_ng_run_manage migrate --noinput
          ;;
        automation)
          ocs_inventory_ng_require_backend_env
          ocs_inventory_ng_prepare_state
          ocs_inventory_ng_run_manage automation
          ;;
        manage)
          ocs_inventory_ng_require_backend_env
          ocs_inventory_ng_prepare_state
          ocs_inventory_ng_run_manage_passthrough "$@"
          ;;
        backend)
          ocs_inventory_ng_require_backend_env
          ocs_inventory_ng_prepare_state
          ocs_inventory_ng_start_backend
          ;;
        frontend)
          ocs_inventory_ng_prepare_state
          ocs_inventory_ng_start_frontend
          ;;
        all)
          ocs_inventory_ng_require_backend_env
          ocs_inventory_ng_prepare_state
          if ! command -v "$OCS_INVENTORY_NG_NGINX" >/dev/null 2>&1 \
            && [[ ! -x "$OCS_INVENTORY_NG_NGINX" ]]; then
            printf 'ocs-inventory-ng: nginx runtime not found (%s)\n' \
              "$OCS_INVENTORY_NG_NGINX" >&2
            exit 1
          fi
          ocs_inventory_ng_validate_bind
          gunicorn_pid=""
          nginx_pid=""
          ocs_inventory_ng_cleanup() {
            trap - EXIT INT TERM
            local pid
            for pid in "$gunicorn_pid" "$nginx_pid"; do
              if [[ -n "$pid" ]]; then
                kill "$pid" 2>/dev/null || true
              fi
            done
            for pid in "$gunicorn_pid" "$nginx_pid"; do
              if [[ -n "$pid" ]]; then
                wait "$pid" 2>/dev/null || true
              fi
            done
          }
          trap ocs_inventory_ng_cleanup EXIT
          trap 'exit 143' TERM
          trap 'exit 130' INT
          socket_path="$OCS_INVENTORY_NG_VAR/run/gunicorn.sock"
          # Remove any stale socket left by an interrupted run in the parent
          # before spawning the backend, so the startup poll cannot accept it
          # before the replacement gunicorn binds.
          rm -f -- "$socket_path"
          ocs_inventory_ng_start_backend &
          gunicorn_pid=$!
          socket_wait=0
          while (( socket_wait < 150 )); do
            if [[ -S "$socket_path" ]]; then
              break
            fi
            if ! kill -0 "$gunicorn_pid" 2>/dev/null; then
              printf 'ocs-inventory-ng: backend exited before creating %s\n' "$socket_path" >&2
              exit 1
            fi
            sleep 0.2
            socket_wait=$(( socket_wait + 1 ))
          done
          if [[ ! -S "$socket_path" ]]; then
            printf 'ocs-inventory-ng: backend did not create %s within 30s\n' "$socket_path" >&2
            exit 1
          fi
          ocs_inventory_ng_start_frontend &
          nginx_pid=$!
          while kill -0 "$gunicorn_pid" 2>/dev/null && kill -0 "$nginx_pid" 2>/dev/null; do
            sleep 1
          done
          exit 1
          ;;
        *) ;;
      esac
    EOS
    (libexec/"ocs-inventory-ng").chmod 0755
    {
      "__VERSION__"          => version.to_s,
      "__BACKEND_VERSION__"  => version.to_s,
      "__FRONTEND_VERSION__" => version.to_s,
      "__PYTHON__"           => python_bin.to_s,
      "__NGINX__"            => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"              => (var/"ocs-inventory-ng").to_s,
      "__ENV__"              => (etc/"ocs-inventory-ng/ocs-inventory-ng.env").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"ocs-inventory-ng", placeholder, escaped
    end

    bin.install_symlink libexec/"ocs-inventory-ng"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python3.13",
    )
  end

  # Seed the editable mode-0600 env file on first install only. Upgrades
  # must never overwrite operator DB credentials, SECRET_KEY or
  # FIELD_ENCRYPTION_KEY; the pkgshare sample is the pristine reference.
  post_install_steps do
    mkdir_p "ocs-inventory-ng", base: :var
    unless_path_exists "ocs-inventory-ng/ocs-inventory-ng.env", base: :etc do
      mkdir_p "ocs-inventory-ng", base: :etc
      copy "share/ocs-inventory-ng/ocs-inventory-ng.env.sample",
           "ocs-inventory-ng/ocs-inventory-ng.env",
           source_base: :prefix, target_base: :etc
      set_permissions "ocs-inventory-ng/ocs-inventory-ng.env", "0600",
                      base: :etc, recursive: false
    end
  end

  def caveats
    <<~EOS
      OCS Inventory NG #{version} is the upstream 3.x server: a Django REST
      API backend (replacing the 2.x Perl communication server) and the
      prebuilt Vue management console, both staged from the 3.1.0 GitHub
      release assets. One launcher runs gunicorn on a private unix socket
      and nginx on the tap-facing loopback port 127.0.0.1:18120; nginx
      serves the console at http://127.0.0.1:18120/ocsreports/ (upstream's
      compose separates frontend :8080 from the backend proxy :80/:443) and
      proxies API paths to gunicorn. The console fetches /config/config.json
      generated with BACKEND_API_ROUTE "/" so the API is same-origin.
      Override OCS_INVENTORY_NG_HOST/OCS_INVENTORY_NG_PORT in the env file
      to change the bind. The 3.1.0 Python dependencies are installed from
      upstream's unpinned requirements.txt/requirements_psql.txt for
      python@3.13 (Debian 13's default CPython); python-nmap==0.7.1 is the
      Dockerfile's extra pin and gunicorn replaces upstream's uwsgi.

      PostgreSQL is external and not bundled (upstream's compose pins
      postgres:15.15): create a database and role, e.g. ocsdb / ocsuser,
      then fill the DB_* values in the editable env file. Five variables
      are required before migrate or the service can start (missing ones
      are reported by name):
        DB_NAME, DB_USER, DB_PASSWORD, DB_HOST, DB_PORT
        SECRET_KEY             Django signing key; generate once with:
          python3 -c 'import secrets; print(secrets.token_urlsafe(50))'
        FIELD_ENCRYPTION_KEY  Fernet key encrypting saved LDAP/OIDC secrets;
                               generate once with:
          python3 -c 'import base64, os; print(base64.urlsafe_b64encode(os.urandom(32)).decode())'
      Optional: DB_ENGINE (django.db.backends.postgresql), DEBUG (False),
      FRONTEND_REDIRECT (http://127.0.0.1:18120; set to your public origin,
      no trailing slash, for SSO redirects), TOKEN_TTL, TOKEN_AUTO_REFRESH,
      OCS_INVENTORY_NG_HOST/PORT. Do NOT rotate FIELD_ENCRYPTION_KEY without
      rotating stored secrets first (`ocs-inventory-ng manage encryption_key`)
      and back it up with the database: losing it makes saved LDAP/OIDC
      secrets unreadable.

      The editable env file lives at:
        #{etc}/ocs-inventory-ng/ocs-inventory-ng.env
      (mode 0600, seeded once from #{pkgshare}/ocs-inventory-ng.env.sample;
      upgrades never overwrite it). For the brew-managed service, set
      OCS_INVENTORY_NG_ENV_FILE or edit that file directly and restart;
      Homebrew's service runs as your user, so keep the file private. Never
      source it in a shell: values such as base64 keys are not shell-safe.
      The launcher parses KEY=value lines without evaluation.

      Run the Django migrations once before first start and again after
      every upgrade that ships new migrations:
        ocs-inventory-ng migrate
      Migrations are idempotent. Upstream's initial user migration creates
      a privileged default account with username `admin` and password
      `admin` in the super-admin group: change it immediately after migrate
      with:
        ocs-inventory-ng manage changepassword admin
      `ocs-inventory-ng manage ...` passes arguments to manage.py in the
      packaged backend/Python environment (useful for encryption_key or
      collectstatic). The console at /ocsreports/ then signs in as admin.

      The service binds 127.0.0.1:18120 in plain HTTP by default (no TLS
      listener is configured; upstream's compose terminates what you add in
      front). For LAN or public use change OCS_INVENTORY_NG_HOST/PORT and
      FRONTEND_REDIRECT in the env file, then put your own TLS reverse
      proxy on the public hostname in front of the bind; do not expose the
      plain-HTTP port raw to the internet. Inventory agents post XML to the
      same origin (`/asset/collection/` and the legacy endpoint); set
      FRONTEND_REDIRECT to the public HTTPS origin and front it with TLS.

      Scheduled automation jobs (IpDiscover network scans, compliance/EOL
      refresh, deployment tasks) do not run inside the web process: upstream
      runs `manage.py automation` every minute from uwsgi cron2 and a
      systemd timer, matching task schedules to the minute. Schedule
      `ocs-inventory-ng automation` from your own hourly/minute scheduler
      (for example a systemd user timer OnCalendar=minutely) or those jobs
      never run. IpDiscover needs nmap or fping on PATH (declared runtime
      dependencies of this formula; the Dockerfile installs both and the
      launcher's Python environment includes python-nmap).

      Persistent state lives under #{var}/ocs-inventory-ng: logs/,
      uploaded media/ and operator extensions/ (upstream hardcodes these
      inside the app directory, so this formula patches settings.py and
      extension/sync.py to honor OCS_INVENTORY_NG_DATA_DIR pointing there,
      and the launcher exports that directory on PYTHONPATH so installed
      extensions import; nginx writes its own logs under log/nginx). Back
      up the env file, PostgreSQL, and this var directory together. Logs
      for the service are at #{var}/log/ocs-inventory-ng.log.

      The standalone package (pkg/packages.json) ships the same keg with the
      launcher relocated: OCS_INVENTORY_NG_PYTHON/Nginx become python3.13
      and nginx from PATH (the host must provide CPython 3.13, nginx, the
      distro libldap2/liblber + libsasl2 libraries for python-ldap, and
      nmap/fping for IpDiscover) and var/env defaults become package-relative
      under <package>/var/ocs-inventory-ng. No brew post_install runs on a
      standalone host: copy <package>/share/ocs-inventory-ng/ocs-inventory-ng.env.sample
      to <package>/var/ocs-inventory-ng/ocs-inventory-ng.env, chmod 600 it,
      edit the DB_* values and generated SECRET_KEY/FIELD_ENCRYPTION_KEY,
      run ./bin/ocs-inventory-ng migrate, then ./bin/ocs-inventory-ng. The
      Django console fetches its config from the same origin, so front the
      loopback port with a TLS reverse proxy for non-loopback exposure.

      Licence: GPL-3.0-only (upstream 3.x backend and frontend; the legacy
      2.x server line remains GPL-2.0). Review upstream terms before use.
    EOS
  end

  service do
    run [opt_bin/"ocs-inventory-ng"]
    keep_alive true
    working_dir var
    # Without the prefix on PATH, brew's generated systemd unit cannot find
    # nmap/fping for IpDiscover automation runs.
    environment_variables PATH:                  std_service_path_env,
                          OCS_INVENTORY_NG_HOST: "127.0.0.1",
                          OCS_INVENTORY_NG_PORT: "18120"
    log_path var/"log/ocs-inventory-ng.log"
    error_log_path var/"log/ocs-inventory-ng.log"
  end

  test do
    assert_predicate bin/"ocs-inventory-ng", :executable?
    shell_output("bash -n #{libexec}/ocs-inventory-ng")

    help = shell_output("#{bin}/ocs-inventory-ng --help")
    assert_match "Usage: ocs-inventory-ng", help
    assert_match "migrate", help
    assert_match "automation", help

    version_out = shell_output("#{bin}/ocs-inventory-ng --version")
    assert_match "ocs-inventory-ng #{version}", version_out
    assert_match "backend #{version}", version_out

    # Staged backend + prebuilt frontend + pip target + nginx mime map.
    assert_path_exists libexec/"backend/manage.py"
    assert_path_exists libexec/"backend/ocsinventory_backend/settings.py"
    assert_path_exists libexec/"backend/requirements.txt"
    assert_path_exists libexec/"frontend/index.html"
    assert_path_exists libexec/"frontend/config/config.json"
    refute_empty Dir[libexec/"frontend/assets/*.js"]
    assert_path_exists libexec/"site-packages/django/__init__.py"
    assert_path_exists libexec/"site-packages/gunicorn/__init__.py"
    assert_path_exists libexec/"site-packages/ldap/__init__.py"
    assert_path_exists libexec/"site-packages/nmap/__init__.py"
    assert_path_exists libexec/"nginx-mime.types"
    assert_path_exists pkgshare/"ocs-inventory-ng.env.sample"
    assert_path_exists etc/"ocs-inventory-ng/ocs-inventory-ng.env"

    # State-boundary patch landed on the staged settings.py.
    settings = (libexec/"backend/ocsinventory_backend/settings.py").read
    assert_includes settings, "OCS_INVENTORY_NG_DATA_DIR"
    assert_includes settings, 'os.path.join(DATA_DIR, "media")'
    assert_includes settings, "Path(DATA_DIR) / \"extensions\""

    # Extension registration reads the relocated EXTENSIONS_DIR.
    sync = (libexec/"backend/extension/sync.py").read
    assert_includes sync, "root = Path(settings.EXTENSIONS_DIR)"
    refute_includes sync, "root = Path(settings.BASE_DIR) / \"extensions\""

    # The env file is seeded mode 0600 and the sample carries no secrets.
    assert_equal "600", format("%o", (etc/"ocs-inventory-ng/ocs-inventory-ng.env").stat.mode & 0777)
    sample = (pkgshare/"ocs-inventory-ng.env.sample").read
    assert_match(/^DB_PASSWORD=$/, sample)
    assert_match(/^SECRET_KEY=$/, sample)
    assert_match(/^FIELD_ENCRYPTION_KEY=$/, sample)
    assert_match(/^OCS_INVENTORY_NG_PORT=18120$/, sample)
    assert_match(%r{^FRONTEND_REDIRECT=http://127\.0\.0\.1:18120$}, sample)

    # Importable dependency stack (python-ldap links the brewed OpenLDAP
    # and Cyrus SASL kegs declared as runtime dependencies).
    python = formula_opt_bin("python@3.13")/"python3.13"
    shell_output("PYTHONPATH=#{libexec}/site-packages #{python} -c " \
                 "'import django, rest_framework, gunicorn, ldap, psycopg2, nmap'")
    if OS.linux?
      ldap_so = Dir[libexec/"site-packages/_ldap*.so"].first
      refute_nil ldap_so, "_ldap extension missing from site-packages"
      ldd_out = shell_output("ldd #{ldap_so} 2>&1")
      refute_match(/not found/, ldd_out)
      assert_match(%r{libldap\.so\.2 => \S*openldap/lib/libldap\.so\.2}, ldd_out)
    end

    # Launcher exports the writable state dir on PYTHONPATH so Django can
    # import installed extensions from DATA_DIR/extensions.
    launcher = (libexec/"ocs-inventory-ng").read
    assert_includes launcher,
                    "PYTHONPATH=\"$OCS_INVENTORY_NG_SITE_PACKAGES:" \
                    "$OCS_INVENTORY_NG_BACKEND:$OCS_INVENTORY_NG_DATA_DIR"

    # Launcher fails closed without the required secrets/env. Use a
    # test-local copy of the pristine sample and a test-local state dir so
    # the check is independent of any operator-configured env file.
    test_env = testpath/"ocs-inventory-ng.env"
    cp pkgshare/"ocs-inventory-ng.env.sample", test_env
    output = shell_output(
      "env OCS_INVENTORY_NG_ENV_FILE=#{test_env} " \
      "OCS_INVENTORY_NG_VAR=#{testpath}/var #{bin}/ocs-inventory-ng migrate 2>&1",
      1,
    )
    assert_match "DB_PASSWORD is not set", output
    assert_match "SECRET_KEY is not set", output
    assert_match "FIELD_ENCRYPTION_KEY is not set", output

    # Caveats retain the external-PostgreSQL, default-admin-change,
    # automation-scheduler, loopback/TLS and standalone requirements.
    assert_match "PostgreSQL is external and not bundled", caveats
    assert_match "username `admin`", caveats
    assert_match "changepassword admin", caveats
    assert_match "ocs-inventory-ng automation", caveats
    assert_match "127.0.0.1:18120", caveats
    assert_match "FIELD_ENCRYPTION_KEY", caveats
    assert_match "standalone package", caveats

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
