class Farmos < Formula
  desc "Web-based farm management, planning, and record keeping application"
  homepage "https://farmos.org"
  url "https://github.com/farmOS/farmOS/releases/download/3.5.13/farmOS-3.5.13.tar.gz"
  sha256 "5a549db3212af88a8ecf71bf607d309f74278a87a5264d19347ce67d8dc05ef9"
  license "GPL-2.0-or-later"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned farmOS-3.5.13.tar.gz
  # release asset (sha256 5a549db3...5ef9, 29,161,015 bytes): the
  # upstream project publishes a prebuilt packaged release containing
  # the complete farmOS/Drupal codebase (web/ with Drupal core 10.6.23,
  # the farm profile and contrib modules/themes, plus the Composer
  # vendor/ tree and Drush 12.5.3). Upstream's recommended deployment is
  # the farmos/farmos:3.x Docker image (Drupal 10.6 on PHP 8.3 Apache,
  # mirrored here by building the same release codebase without
  # repacking the image); the packaged release is upstream's documented
  # non-Docker deployment. This formula installs the release verbatim
  # under libexec/farmos-app and never runs Composer at build time.
  #
  # Runtime: PHP 8.3 (the upstream Dockerfile base is
  # drupal:10.6-php8.3-apache-bookworm; php@8.3 is keg-only so the
  # launcher names its absolute php/php-fpm binaries). Homebrew's php
  # ships pdo_pgsql, pdo_mysql, pdo_sqlite, gd, exif, bcmath, xml, curl,
  # mbstring, zip and intl, which cover Drupal's requirements. The GEOS
  # PHP extension the upstream Docker image compiles from php-geos is
  # not part of Homebrew's php (farmOS installs and runs without it, but
  # geometry calculations are less accurate; see caveats). nginx plus
  # php-fpm serve web/ (the PHP built-in server is explicitly documented
  # by upstream web/.ht.router.php as insecure for Drupal, so it is not
  # used). The keg is text-only: bin/farmos is a shell launcher, no ELF
  # is bundled, and the standalone pipeline builds it --script-only.
  #
  # Database: PostgreSQL, MariaDB/MySQL or SQLite is external and not
  # bundled (upstream's compose uses PostgreSQL 16; PostgreSQL >= 12
  # with pg_trgm is recommended). The launcher copies the release into
  # var/farmos/app on first start (and when the packaged version
  # changes) while keeping web/sites in var/farmos/sites via a relative
  # symlink, so sites/default/settings.php, uploaded files and private
  # files survive updates. The release bundles no installer
  # credentials: the operator creates the database/user, writes
  # settings.php and runs the documented one-time
  # `farmos drush site:install farm` (or uses the web installer). The
  # service binds loopback 127.0.0.1:18130 (upstream's Docker image
  # listens on Apache port 80) through nginx, which proxies PHP to a
  # php-fpm Unix socket under var/farmos/run (no extra TCP port).
  #
  # License: GPL-2.0-or-later (farmOS is GPL-2.0; Drupal core and the
  # bundled Composer dependencies carry their own compatible licenses;
  # see the upstream COPYRIGHT.txt/LICENSE.txt in the release).
  depends_on "nginx"
  depends_on "php@8.3"

  # Media types for the rendered nginx config. Shipped in the keg (not
  # the nginx formula's etc/nginx/mime.types) so the launcher behaves
  # identically under Homebrew and standalone extraction (rybbit /
  # mermaid-live-editor pattern).
  NGINX_MIME_TYPES = <<~MIME.freeze
    types {
        text/html html htm shtml;
        text/css css;
        text/xml xml;
        text/plain txt md;
        text/javascript js mjs;
        application/json json map;
        application/ld+json jsonld;
        application/manifest+json webmanifest;
        application/pdf pdf;
        application/wasm wasm;
        application/octet-stream bin exe dll deb dmg iso img msi;
        image/gif gif;
        image/jpeg jpeg jpg;
        image/png png;
        image/svg+xml svg svgz;
        image/webp webp;
        image/avif avif;
        image/x-icon ico;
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

  def install
    # Release archive extracts with the farmOS/ root directory stripped
    # by Homebrew, but accept either layout so a re-pack does not break
    # the build. Only the runtime codebase entries are staged: the
    # release tarball also carries a stray .git/ directory (46 entries),
    # which is never installed.
    source_root = if (buildpath/"farmos/web").directory?
      buildpath/"farmos"
    elsif (buildpath/"farmOS/web").directory?
      buildpath/"farmOS"
    else
      buildpath
    end
    odie "farmOS release archive missing web/index.php" unless (source_root/"web/index.php").file?
    odie "farmOS release archive missing vendor/autoload.php" unless (source_root/"vendor/autoload.php").file?

    app_dir = libexec/"farmos-app"
    app_dir.mkpath
    %w[web vendor composer.json composer.lock].each do |entry|
      next unless (source_root/entry).exist?

      cp_r source_root/entry, app_dir/entry
    end

    # Fail fast if staging produced a dangling or escaping symlink: the
    # release ships only regular files (four non-runtime PNG symlinks in
    # drush docs), and every link must resolve inside the staged app.
    Dir.glob(app_dir/"**/*", File::FNM_DOTMATCH).each do |path|
      next unless File.symlink?(path)

      target = File.readlink(path)
      resolved = File.expand_path(target, File.dirname(path))
      inside = resolved.start_with?("#{app_dir}/") && File.exist?(resolved)
      odie "staged farmOS symlink escapes the keg: #{path} -> #{target}" unless inside
    end

    (libexec/"nginx-mime.types").write NGINX_MIME_TYPES

    (libexec/"farmos").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the farmos Homebrew formula. Do not edit.
      set -euo pipefail

      FARMOS_VERSION="__VERSION__"
      FARMOS_PHP="__PHP__"
      FARMOS_PHP_FPM="__PHP_FPM__"
      FARMOS_NGINX="__NGINX__"
      FARMOS_VAR_DEFAULT="__VAR__"

      farmos_usage() {
        cat <<'USAGE'
      Usage: farmos [command]

        (no command) / serve   serve farmOS (nginx + php-fpm) in the foreground
        drush [args...]        run Drush against the prepared farmOS app
        --version              print the packaged farmOS version
        --help                 show this help

      farmOS (upstream farmOS/farmOS) is a Drupal-based web application
      for farm management, planning and record keeping. The keg carries
      the prebuilt upstream release codebase; on first start the launcher
      copies it into the writable state tree (FARMOS_VAR/app) and keeps
      the Drupal sites directory at FARMOS_VAR/sites, so settings.php,
      uploaded files and private files survive package updates. nginx
      serves web/ and proxies PHP to php-fpm over a Unix socket under
      FARMOS_VAR/run (the PHP built-in web server is not used).

      PostgreSQL/MariaDB/SQLite is external and not bundled. Create the
      database and user, write sites/default/settings.php (mode 0600) and
      run the one-time installer with `farmos drush site:install farm`
      (or use the web installer). Set the database/environment variables
      in FARMOS_ENV_FILE (mode 0600) if your settings.php reads them via
      getenv().

      Environment:
        FARMOS_VAR        state/app tree (default <prefix>/var/farmos)
        FARMOS_HOST       nginx listen address (default 127.0.0.1)
        FARMOS_PORT       nginx listen port (default 18130; upstream
                          Docker image listens on Apache port 80)
        FARMOS_ENV_FILE   optional mode-0600 KEY=value env file parsed
                          without shell evaluation
      USAGE
      }

      farmos_load_env_file() {
        [[ -n "${FARMOS_ENV_FILE:-}" ]] || return 0
        if [[ ! -f "$FARMOS_ENV_FILE" ]]; then
          printf 'farmos: FARMOS_ENV_FILE not found: %s\n' "$FARMOS_ENV_FILE" >&2
          return 1
        fi
        local env_mode
        if [[ "$(uname -s)" == "Darwin" ]]; then
          env_mode="$(stat -f '%Lp' -- "$FARMOS_ENV_FILE")" || return 1
        else
          env_mode="$(stat -c '%a' -- "$FARMOS_ENV_FILE")" || return 1
        fi
        if [[ "${env_mode: -2}" != "00" ]]; then
          printf 'farmos: FARMOS_ENV_FILE must not be group/world accessible (chmod 600 %s)\n' "$FARMOS_ENV_FILE" >&2
          return 1
        fi
        local env_line env_key env_val
        while IFS= read -r env_line || [[ -n "$env_line" ]]; do
          env_line="${env_line%$'\r'}"
          [[ -z "$env_line" || "$env_line" == \#* ]] && continue
          if [[ "$env_line" != *=* ]]; then
            printf 'farmos: invalid line in %s (expected KEY=value)\n' "$FARMOS_ENV_FILE" >&2
            return 1
          fi
          env_key="${env_line%%=*}"
          env_val="${env_line#*=}"
          if [[ ! "$env_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            printf 'farmos: invalid variable name in %s: %s\n' "$FARMOS_ENV_FILE" "$env_key" >&2
            return 1
          fi
          export "$env_key=$env_val"
        done < "$FARMOS_ENV_FILE"
      }

      # Loopback, wildcard, localhost, or a dotted-quad IPv4 address with
      # each octet in range. Names, paths, whitespace and IPv6 literals
      # are refused before rendering the nginx listen directive.
      farmos_host_valid() {
        local host="$1" o1 o2 o3 o4 octet
        case "$host" in
        0.0.0.0 | localhost)
          return 0
          ;;
        *)
          ;;
        esac
        if [[ "$host" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
          o1="${BASH_REMATCH[1]}"
          o2="${BASH_REMATCH[2]}"
          o3="${BASH_REMATCH[3]}"
          o4="${BASH_REMATCH[4]}"
          for octet in "$o1" "$o2" "$o3" "$o4"; do
            if ((10#$octet > 255)); then
              return 1
            fi
          done
          return 0
        fi
        return 1
      }

      farmos_prepare_app() {
        local src="$FARMOS_APP_SRC"
        local app="$FARMOS_VAR/app"
        local sites="$FARMOS_VAR/sites"
        if [[ ! -d "$src/web" || ! -f "$src/vendor/autoload.php" ]]; then
          printf 'farmos: packaged app tree missing at %s\n' "$src" >&2
          return 1
        fi
        mkdir -p "$FARMOS_VAR" "$sites"
        # Seed web/sites once from the packaged release. An existing
        # settings.php or default.settings.php is never overwritten.
        if [[ ! -f "$sites/default/default.settings.php" && ! -f "$sites/default/settings.php" ]]; then
          cp -a "$src/web/sites/." "$sites/"
        fi
        mkdir -p "$sites/default/files" "$sites/default/private/files"
        chmod 700 "$sites/default/private/files" 2>/dev/null || true
        local want="$FARMOS_VERSION"
        local stamp="$app/.farmos-version"
        if [[ ! -d "$app" || ! -f "$stamp" || "$(cat "$stamp" 2>/dev/null || true)" != "$want" ]]; then
          local staging="$FARMOS_VAR/.app.new.$$"
          local old="$FARMOS_VAR/.app.old.$$"
          rm -rf -- "$staging" "$old"
          mkdir -p "$staging"
          cp -a "$src/." "$staging/"
          rm -rf -- "$staging/web/sites"
          # Relative symlink: app/web/sites -> ../../sites, i.e.
          # $FARMOS_VAR/sites, which stays outside the replaced app copy.
          ln -s ../../sites "$staging/web/sites"
          printf '%s\n' "$want" > "$staging/.farmos-version"
          if [[ -d "$app" ]]; then
            mv -- "$app" "$old"
          fi
          mv -- "$staging" "$app"
          rm -rf -- "$old"
        fi
      }

      farmos_nginx_escape() {
        local value="$1"
        value="${value//\\/\\\\}"
        value="${value//\"/\\\"}"
        printf '%s' "$value"
      }

      farmos_render_configs() {
        local run_dir="$1" host="$2" port="$3" sock="$4" app_root="$5"
        local esc_run esc_app
        esc_run="$(farmos_nginx_escape "$run_dir")"
        esc_app="$(farmos_nginx_escape "$app_root")"
        cp "$FARMOS_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
        cat > "$run_dir/php-fpm.conf" <<EOF
      [global]
      pid = ${run_dir}/php-fpm.pid
      error_log = ${run_dir}/logs/php-fpm-error.log
      daemonize = no
      log_level = notice

      [farmos]
      listen = ${sock}
      listen.mode = 0660
      pm = dynamic
      pm.max_children = 5
      pm.start_servers = 1
      pm.min_spare_servers = 1
      pm.max_spare_servers = 3
      catch_workers_output = yes
      decorate_workers_output = no
      clear_env = no
      php_admin_value[memory_limit] = 256M
      php_admin_value[max_execution_time] = 240
      php_admin_value[max_input_time] = 240
      php_admin_value[max_input_vars] = 5000
      php_admin_value[post_max_size] = 100M
      php_admin_value[upload_max_filesize] = 100M
      php_admin_value[expose_php] = Off
      php_admin_value[realpath_cache_size] = 4096K
      php_admin_value[realpath_cache_ttl] = 3600
      php_admin_flag[log_errors] = on
      EOF
        local nginx_user=""
        if [[ "$(id -u)" == "0" ]]; then
          nginx_user="user root root;"
        fi
        cat > "$run_dir/nginx.conf" <<EOF
      pid "${esc_run}/nginx.pid";
      error_log "${esc_run}/logs/error.log";
      ${nginx_user}
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          access_log "${esc_run}/logs/access.log";
          client_body_temp_path "${esc_run}/tmp/client_body";
          proxy_temp_path "${esc_run}/tmp/proxy";
          fastcgi_temp_path "${esc_run}/tmp/fastcgi";
          uwsgi_temp_path "${esc_run}/tmp/uwsgi";
          scgi_temp_path "${esc_run}/tmp/scgi";
          include "${esc_run}/mime.types";
          default_type application/octet-stream;
          sendfile on;
          keepalive_timeout 65;
          server_tokens off;
          client_max_body_size 100m;
          fastcgi_read_timeout 240s;
          server {
              listen ${host}:${port};
              server_name _;
              root "${esc_app}";
              index index.php;
              location = /favicon.ico { access_log off; log_not_found off; }
              location = /robots.txt { allow all; log_not_found off; access_log off; }
              location ~ ^/sites/.*/private/ { return 403; }
              location ~ ^/sites/[^/]+/files/.*\.php$ { deny all; }
              location ~ ^/(?:core|modules|profiles|themes)/.*\.(?:txt|md|php|inc|install|module|profile|po|sh|sql|twig|yml|bak|orig|swp)$ { deny all; }
              location ~* /\.(?!well-known) { deny all; }
              location ~ ^/sites/.*/files/styles/ { try_files \$uri @rewrite; }
              location ~ ^(/[a-z\-]+)?/system/files/ { try_files \$uri /index.php?\$query_string; }
              location @rewrite { rewrite ^ /index.php; }
              location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|svgz|webp|avif|woff|woff2|ttf|otf|eot)$ {
                  try_files \$uri @rewrite;
                  expires max;
                  log_not_found off;
              }
              location ~ \.php$ {
                  try_files \$uri =404;
                  fastcgi_split_path_info ^(.+?\.php)(/.*)$;
                  fastcgi_param QUERY_STRING \$query_string;
                  fastcgi_param REQUEST_METHOD \$request_method;
                  fastcgi_param CONTENT_TYPE \$content_type;
                  fastcgi_param CONTENT_LENGTH \$content_length;
                  fastcgi_param SCRIPT_NAME \$fastcgi_script_name;
                  fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
                  fastcgi_param REQUEST_URI \$request_uri;
                  fastcgi_param DOCUMENT_URI \$document_uri;
                  fastcgi_param DOCUMENT_ROOT \$document_root;
                  fastcgi_param SERVER_PROTOCOL \$server_protocol;
                  fastcgi_param REQUEST_SCHEME \$scheme;
                  fastcgi_param HTTPS \$https if_not_empty;
                  fastcgi_param GATEWAY_INTERFACE CGI/1.1;
                  fastcgi_param SERVER_SOFTWARE nginx/\$nginx_version;
                  fastcgi_param REMOTE_ADDR \$remote_addr;
                  fastcgi_param REMOTE_PORT \$remote_port;
                  fastcgi_param SERVER_ADDR \$server_addr;
                  fastcgi_param SERVER_PORT \$server_port;
                  fastcgi_param SERVER_NAME \$server_name;
                  fastcgi_param HTTP_PROXY "";
                  fastcgi_pass unix:${sock};
                  fastcgi_buffers 16 16k;
                  fastcgi_buffer_size 32k;
              }
              location / {
                  try_files \$uri /index.php?\$query_string;
              }
          }
      }
      EOF
      }

      farmos_start_server() {
        local host="$1" port="$2"
        farmos_prepare_app
        local run_dir="$FARMOS_VAR/run"
        mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
          "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
          "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
        # Canonicalize before rendering: nginx resolves a relative -c path
        # against -p, so a relative FARMOS_VAR would double-resolve.
        run_dir="$(cd "$run_dir" && pwd -P)"
        local sock="$run_dir/php-fpm.sock"
        farmos_render_configs "$run_dir" "$host" "$port" "$sock" "$FARMOS_VAR/app/web"
        rm -f "$sock"
        local -a fpm_args
        fpm_args=(-F -y "$run_dir/php-fpm.conf")
        if [[ "$(id -u)" == "0" ]]; then
          fpm_args=(-F -y "$run_dir/php-fpm.conf" -R)
        fi
        "$FARMOS_PHP_FPM" "${fpm_args[@]}" &
        local fpm_pid=$!
        "$FARMOS_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;' &
        local nginx_pid=$!
        local stopping=0
        trap 'stopping=1; kill -TERM "$fpm_pid" "$nginx_pid" 2>/dev/null || true' TERM INT
        while kill -0 "$fpm_pid" 2>/dev/null && kill -0 "$nginx_pid" 2>/dev/null; do
          sleep 1
        done
        if ((stopping == 0)); then
          kill -TERM "$fpm_pid" "$nginx_pid" 2>/dev/null || true
        fi
        local rc=0
        wait "$fpm_pid" 2>/dev/null || rc=1
        wait "$nginx_pid" 2>/dev/null || rc=1
        if ((stopping == 1)); then
          exit 0
        fi
        exit "$rc"
      }

      FARMOS_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      FARMOS_APP_SRC="$FARMOS_LIBEXEC/farmos-app"

      case "${1:-}" in
      -h | --help | help)
        farmos_usage
        exit 0
        ;;
      --version | version)
        printf 'farmos %s (upstream farmOS/farmOS %s)\n' "$FARMOS_VERSION" "$FARMOS_VERSION"
        exit 0
        ;;
      drush)
        shift
        farmos_load_env_file
        FARMOS_VAR="${FARMOS_VAR:-$FARMOS_VAR_DEFAULT}"
        mkdir -p "$FARMOS_VAR"
        FARMOS_VAR="$(cd "$FARMOS_VAR" && pwd -P)"
        farmos_prepare_app
        cd "$FARMOS_VAR/app"
        exec "$FARMOS_PHP" -d memory_limit=256M vendor/bin/drush "$@"
        ;;
      "" | serve | start)
        ;;
      *)
        printf 'farmos: unknown command: %s (try --help)\n' "$1" >&2
        exit 2
        ;;
      esac

      farmos_load_env_file
      FARMOS_VAR="${FARMOS_VAR:-$FARMOS_VAR_DEFAULT}"
      FARMOS_HOST="${FARMOS_HOST:-127.0.0.1}"
      FARMOS_PORT="${FARMOS_PORT:-18130}"
      if [[ ! "$FARMOS_PORT" =~ ^[0-9]+$ ]] || ((10#$FARMOS_PORT < 1 || 10#$FARMOS_PORT > 65535)); then
        printf 'farmos: invalid FARMOS_PORT: %s (expected 1-65535)\n' "$FARMOS_PORT" >&2
        exit 1
      fi
      FARMOS_PORT=$((10#$FARMOS_PORT))
      if ! farmos_host_valid "$FARMOS_HOST"; then
        printf 'farmos: invalid FARMOS_HOST: %s (expected an IPv4 address such as 127.0.0.1, 0.0.0.0, or localhost)\n' "$FARMOS_HOST" >&2
        exit 1
      fi
      if [[ ! -x "$FARMOS_PHP_FPM" && "$(command -v "$FARMOS_PHP_FPM" 2>/dev/null || true)" == "" ]]; then
        printf 'farmos: php-fpm not found: %s\n' "$FARMOS_PHP_FPM" >&2
        exit 1
      fi
      if [[ ! -x "$FARMOS_NGINX" && "$(command -v "$FARMOS_NGINX" 2>/dev/null || true)" == "" ]]; then
        printf 'farmos: nginx not found: %s\n' "$FARMOS_NGINX" >&2
        exit 1
      fi
      mkdir -p "$FARMOS_VAR"
      FARMOS_VAR="$(cd "$FARMOS_VAR" && pwd -P)"
      farmos_start_server "$FARMOS_HOST" "$FARMOS_PORT"
    EOS
    (libexec/"farmos").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PHP__"     => (formula_opt_bin("php@8.3")/"php").to_s,
      "__PHP_FPM__" => (formula_opt_prefix("php@8.3")/"sbin/php-fpm").to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"farmos").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"farmos", placeholder, escaped
    end

    bin.install_symlink libexec/"farmos"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "php",
    )
  end

  # The launcher renders the php-fpm/nginx runtime tree under
  # var/farmos/run and seeds var/farmos/sites on first use; create the
  # writable directories at install time so no privileged path is
  # needed on first start.
  post_install_steps do
    mkdir_p "farmos/run/logs", base: :var
    mkdir_p "farmos/sites/default/files", base: :var
    mkdir_p "farmos/sites/default/private/files", base: :var
  end

  def caveats
    <<~EOS
      farmOS (#{version}) is a Drupal 10.6 farm record keeping web
      application. The keg carries upstream's prebuilt packaged release
      (web/ + vendor/ under #{opt_libexec}/farmos-app); the launcher
      copies it into #{var}/farmos/app on first start and refreshes the
      code copy when the packaged version changes, while keeping the
      Drupal sites directory at #{var}/farmos/sites (web/sites in the app
      copy is a relative symlink to it) so settings.php, uploaded files
      and private files survive upgrades. Custom modules/themes added
      inside the app copy are not preserved across package updates; keep
      custom code in sites/default/modules or sites/default/themes (or
      rebuild with Composer).

      nginx + php-fpm serve the site; the launcher uses the keg's
      php@8.3 runtime and the nginx formula. The PHP built-in web server
      is not used because upstream's web/.ht.router.php explicitly
      documents it as insecure for Drupal. PHP's GEOS extension (built
      from php-geos in the upstream Docker image) is not part of
      Homebrew's php: farmOS installs and runs without it, but geometry
      calculations are less accurate (install/enable php-geos or use the
      upstream Docker image when exact geometry matters). bcmath, exif,
      gd, intl, mbstring, pdo_pgsql/mysql/sqlite, simplexml and zip are
      included in the php@8.3 dependency.

      A database is required and external: PostgreSQL >= 12 (recommended;
      upstream's compose uses PostgreSQL 16 and farmOS wants pg_trgm
      enabled, which farmOS enables automatically on PG 13+), MariaDB /
      MySQL, or SQLite. No database is bundled and no credentials are
      seeded. Create the database and user yourself, then write
      #{var}/farmos/sites/default/settings.php (mode 0600; copy
      default.settings.php, set $databases['default']['default'] with
      driver pgsql/mysql/sqlite3, and generate a unique
      $settings['hash_salt']) and run the one-time installer:
        farmos drush site:install farm -y \\
          --account-name=admin --account-pass='<strong password>' \\
          --site-name='farmOS'
      Or start the service and complete /core/install.php in a browser
      (the sites directory is writable). Private file uploads default to
      #{var}/farmos/sites/default/private/files (created by the launcher,
      denied by the rendered nginx config); without
      $settings['file_private_path'] Drupal reports the private wrapper
      missing. Schedule Drupal cron yourself (for example weekly):
        4 0 * * 0 #{opt_bin}/farmos drush cron
      The service does not run cron automatically.

      The brew service binds 127.0.0.1:18130 via nginx (FARMOS_HOST /
      FARMOS_PORT; upstream's Docker image listens on Apache port 80).
      Plain HTTP only: never expose the listener raw to the internet.
      For LAN or public use keep the loopback bind and front it with
      your own TLS reverse proxy, and put the public hostname in
      $settings['trusted_host_patterns'] if you restrict hosts. The
      rendered configs, logs and php-fpm socket live under
      #{var}/farmos/run; the service log is #{var}/log/farmos.log.

      Optional environment/config overrides (FARMOS_VAR, FARMOS_HOST,
      FARMOS_PORT, and any variables your settings.php reads with
      getenv(), for example a database password) go in the private
      mode-0600 file #{var}/farmos.env and are parsed by the launcher
      without shell evaluation. The service unit carries only its path
      (FARMOS_ENV_FILE=#{var}/farmos.env), never the values, so secrets
      are not merged into the generated systemd unit. Create it first:
        mkdir -p "$(dirname -- "#{var}/farmos.env")"
        touch "#{var}/farmos.env" && chmod 600 "#{var}/farmos.env"
      Add one KEY=value line per variable with no quotes or shell
      expansion. The file is parsed at every launch; restart with
      `brew services restart farmos` after editing it.

      The standalone package (farmos-#{version}-linux-x86_64.tar.zst)
      ships the same keg (text only, no ELF) for root consumption inside
      LXCs. Its relocation rewrites the baked php/php-fpm/nginx paths to
      `php`, `php-fpm` and `nginx` on PATH (the host must provide PHP
      8.1+, preferably 8.3, with Drupal's extensions, php-fpm and
      nginx), and defaults the state tree to <package>/var/farmos unless
      FARMOS_VAR is set. Apply database migrations after upgrades with
      `farmos drush updatedb -y` and clear caches with `farmos drush cr`.

      License: farmOS is GPL-2.0-or-later; Drupal core and the bundled
      Composer dependencies keep their own licenses (see the release's
      LICENSE.txt/COPYRIGHT.txt and vendor package metadata).
    EOS
  end

  service do
    run [opt_bin/"farmos"]
    keep_alive true
    working_dir var
    environment_variables PATH:            std_service_path_env,
                          FARMOS_HOST:     "127.0.0.1",
                          FARMOS_PORT:     "18130",
                          FARMOS_ENV_FILE: (var/"farmos.env").to_s
    log_path var/"log/farmos.log"
    error_log_path var/"log/farmos.log"
  end

  test do
    assert_predicate bin/"farmos", :executable?
    assert_path_exists libexec/"farmos-app/web/index.php"
    assert_path_exists libexec/"farmos-app/vendor/autoload.php"
    assert_path_exists libexec/"farmos-app/web/profiles/farm/farm.info.yml"

    version_out = shell_output("#{bin}/farmos --version")
    assert_match "farmos #{version}", version_out
    assert_match "farmOS/farmOS #{version}", version_out

    help_out = shell_output("#{bin}/farmos --help")
    assert_match "Usage: farmos", help_out
    assert_match "drush", help_out
    assert_match "FARMOS_PORT", help_out
  end
end
