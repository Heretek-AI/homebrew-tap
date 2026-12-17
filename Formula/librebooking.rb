class Librebooking < Formula
  desc "Open-source resource scheduling and reservation system"
  homepage "https://github.com/LibreBooking/librebooking"
  url "https://github.com/LibreBooking/librebooking/archive/refs/tags/v8.0.0.tar.gz"
  sha256 "eb80064ea5c335cbf1098a3588d62f2317e5cb0e3fdbd345f439211f0d0d8f51"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "composer" => :build
  depends_on "nginx"
  # LibreBooking 8.0.0 requires PHP >= 8.4 and upstream only aims to
  # support the current PHP release and the one before it (8.5 and
  # 8.4 as of 2026-11-16; composer.json pins platform php 8.4.0).
  # Homebrew's default `php` (8.6) is outside that supported range,
  # so pin the keg-only php@8.4 and address its binaries by absolute
  # opt path, exactly as the itop formula does for its PHP 8.2-8.4 cap.
  depends_on "php@8.4"

  # `composer install --no-dev` fetches the packages pinned in the
  # shipped composer.lock (versions and dist hashes) from Packagist
  # at build time; upstream publishes no release assets and no
  # pre-built vendor tree, so there is nothing to download instead.
  allow_network_access! :build

  # Honest assessment, verified against upstream LibreBooking at the
  # pinned release (v8.0.0, source tarball; no release assets exist):
  # LibreBooking is a PHP web application (GPLv3), not a single
  # binary. It is viable in this tap in the same shape as itop
  # (PHP + nginx/php-fpm + external database), with these caveats
  # that the formula and caveats state plainly:
  #
  #   * Database: LibreBooking requires an external MySQL >= 8.0 or
  #     MariaDB >= 10.6 server ("Only MySQL is supported" for the
  #     driver; MariaDB is the documented compatible server). No
  #     database is bundled and no credential is baked in beyond
  #     upstream's own placeholder defaults in the seeded
  #     config.php, which the operator must replace (see caveats) —
  #     the same external-database posture as pgbackweb
  #     (PostgreSQL), photoview (PostgreSQL/MySQL) and itop
  #     (MariaDB/MySQL). Schema setup runs either through the
  #     bundled Web/install wizard (needs `install.password` in
  #     config.php) or manually from the shipped
  #     database_schema/create-{schema,data}.sql plus the ordered
  #     upgrades/*/ scripts — create-schema.sql followed directly
  #     by create-data.sql FAILS, per upstream's installation docs.
  #   * PHP runtime: pinned to the keg-only php@8.4 (see above);
  #     the launcher refuses a PHP outside 8.4/8.5 or missing any of
  #     upstream's required extensions (ctype, curl, fileinfo,
  #     intl, json, ldap, mbstring, mysqli, openssl, pdo,
  #     pdo_mysql, tokenizer, xml; gd/bcmath stay optional upstream).
  #   * Web server: upstream's tested server is Apache >= 2.4 with
  #     mod_rewrite/mod_headers; upstream's README says other
  #     servers "including Nginx, may work when configured with
  #     equivalent routing and access-control rules, but are not
  #     currently supported or tested by the LibreBooking project".
  #     This formula therefore ships the nginx equivalent of the
  #     shipped .htaccess semantics (document root is the project
  #     root, not Web/; non-/Web requests redirect to /Web/;
  #     dotfiles and every non-Web tree are denied; Web/Services/
  #     falls back to its index.php front controller) and says so
  #     in the caveats instead of pretending nginx is upstream-
  #     tested. Serving via brew httpd+mod_php would be the
  #     upstream-tested path, but the tap precedent for PHP apps
  #     (itop) is the supervised nginx + php-fpm launcher, which
  #     keeps one loopback service command with no system httpd
  #     configuration to manage.
  #   * Writable app tree: LibreBooking hardcodes ROOT_DIR-relative
  #     mutable paths (config/config.php is REQUIRED and throws
  #     when missing, tpl_c/ is Smarty's compile dir and must be
  #     web-writable per upstream preflight, uploads/ and
  #     Web/uploads/{images,tos}/ hold uploads, .env at the root
  #     overrides config via LB_* variables). There is no upstream
  #     knob to relocate config/tpl_c/uploads, so the keg copy
  #     stays pristine and the launcher materializes a mutable
  #     copy of the whole app tree under var/librebooking/app on
  #     first start only (see caveats for the upgrade procedure).
  #   * Composer dependencies: the source tarball ships no vendor/
  #     tree, so the build runs the pinned `composer install
  #     --no-dev` with php@8.4 (the composer formula's `php`
  #     dependency is build-only and never a runtime dependency of
  #     the bottle). No npm build is needed: the frontend assets
  #     are shipped pre-built and package.json is lint tooling only.
  #
  # Standalone package: pkg/packages.json registers librebooking as
  # a text keg (bin/librebooking -> libexec/librebooking plus the
  # pristine app tree under libexec/app, no ELF). The standalone
  # relocation in pkg/build-standalone.sh rewrites the three baked
  # Homebrew tool paths to php/php-fpm/nginx from PATH and the var
  # default to <package>/var/librebooking; the host must still
  # provide PHP 8.4/8.5 with upstream's required extensions, nginx
  # and an external MySQL >= 8.0 / MariaDB >= 10.6 server. The
  # ProxmoxVE LXC installer pins LIBREBOOKING_VERSION and provisions
  # those host dependencies; the brew bottle stays fully functional.

  def install
    # Fail loudly if a future upstream tarball changes shape instead
    # of staging an empty or wrong tree into the keg.
    odie "LibreBooking Web entrypoint missing" unless (buildpath/"Web/index.php").exist?
    odie "LibreBooking config template missing" unless (buildpath/"config/config.dist.php").exist?
    odie "LibreBooking install wizard missing" unless (buildpath/"Web/install/index.php").exist?
    odie "LibreBooking database schema missing" unless (buildpath/"database_schema/create-schema.sql").exist?

    php84 = formula_opt_bin("php@8.4")/"php"
    composer = formula_opt_bin("composer")/"composer"
    ENV["COMPOSER_ALLOW_SUPERUSER"] = "1"
    ENV["COMPOSER_NO_INTERACTION"] = "1"
    # Run composer itself under the pinned php@8.4, not the default
    # php the composer formula depends on: composer.json pins
    # platform php 8.4.0 and the extensions upstream requires are
    # checked against this exact interpreter by the launcher.
    system php84, composer, "install", "--no-dev", "--no-interaction",
           "--prefer-dist", "--optimize-autoloader", "--no-progress"
    odie "composer install produced no vendor/autoload.php" unless (buildpath/"vendor/autoload.php").exist?

    # Stage the pristine application tree (runtime entries only;
    # tests/, docs/, .github/ and the CI/phing scaffolding are
    # development-only and ship neither in upstream's Docker image
    # contract nor here). database_schema/ ships pristine so the
    # manual SQL path in the caveats reads the keg copy, never a
    # possibly-edited live tree.
    app_dir = libexec/"app"
    app_dir.mkpath
    %w[
      config database_schema Controls Domain Jobs Pages Presenters
      Web WebServices lang lib plugins scripts src tpl uploads vendor
    ].each do |entry|
      odie "LibreBooking runtime tree missing #{entry}" unless (buildpath/entry).exist?

      app_dir.install entry
    end
    app_dir.install "composer.json", "composer.lock", ".env.example",
                    "package.json", "package-lock.json", "LICENSE.md"

    # Media types for the rendered nginx config, shipped in the keg
    # (phanpy/mermaid-live-editor/itop pattern) so the launcher does
    # not depend on the nginx formula's etc/nginx/mime.types.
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
          application/manifest+json webmanifest;
          application/pdf pdf;
          application/wasm wasm;
          application/x-httpd-php php;
          application/octet-stream bin exe dll deb dmg iso img msi;
          image/gif gif;
          image/jpeg jpeg jpg;
          image/png png;
          image/svg+xml svg;
          image/webp webp;
          image/x-icon ico;
          image/avif avif;
          font/woff woff2;
          font/ttf ttf;
          font/otf otf;
          audio/mpeg mp3;
          audio/ogg ogg;
          video/mp4 mp4;
          video/webm webm;
      }
    MIME

    # Self-locating launcher (phanpy/openregex/itop pattern):
    # libexec is derived from the script's own real path, so the
    # same script works from the keg (bin/ symlink) and from a
    # relocated copy. Only the php/php-fpm/nginx paths and the var
    # default are baked below.
    (libexec/"librebooking").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the librebooking Homebrew formula. Do not edit.
      set -euo pipefail

      LIBREBOOKING_VERSION="__VERSION__"
      LIBREBOOKING_PHP="__PHP__"
      LIBREBOOKING_PHP_FPM="__PHP_FPM__"
      LIBREBOOKING_NGINX="__NGINX__"
      LIBREBOOKING_VAR_DEFAULT="__VAR__"

      librebooking_usage() {
        cat <<'USAGE'
      Usage: librebooking

      Serves LibreBooking (upstream LibreBooking/librebooking, PHP
      resource scheduling) with nginx + php-fpm in the foreground.
      LibreBooking requires PHP 8.4 or 8.5 (this formula pins
      Homebrew php@8.4) and an external MySQL >= 8.0 / MariaDB
      >= 10.6 database that is not bundled; first start materializes
      a mutable copy of the app tree under the var directory below
      and seeds config/config.php from config.dist.php, then the
      installer at http://127.0.0.1:18157/Web/install/ (or the SQL
      under database_schema/) sets up the database. Upstream is
      tested on Apache; the nginx routing here replicates the
      shipped .htaccess rules (see `brew info librebooking`).

      Binds LIBREBOOKING_HOST/LIBREBOOKING_PORT (defaults
      127.0.0.1/18157). The mutable app tree lives at
      $LIBREBOOKING_VAR/app (default var/librebooking/app); rendered
      nginx/php-fpm configs and logs under $LIBREBOOKING_VAR/run.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          librebooking_usage
          exit 0
          ;;
        --version)
          printf 'librebooking %s (upstream LibreBooking/librebooking %s)\n' \
            "$LIBREBOOKING_VERSION" "$LIBREBOOKING_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'librebooking: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from a relocated copy.
      LIBREBOOKING_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      LIBREBOOKING_VAR="${LIBREBOOKING_VAR:-$LIBREBOOKING_VAR_DEFAULT}"
      LIBREBOOKING_PORT="${LIBREBOOKING_PORT:-18157}"
      LIBREBOOKING_HOST="${LIBREBOOKING_HOST:-127.0.0.1}"
      # HOST/PORT are rendered into the generated nginx.conf below and
      # HOST into the seeded .env; reject anything that is not a plain
      # host/port before rendering. A single quote in the var path
      # would break the single-quoted .env values seeded below.
      if [[ ! "$LIBREBOOKING_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$LIBREBOOKING_HOST" =~ ^[A-Za-z0-9._-]+$ ]] \
        || [[ "$LIBREBOOKING_VAR" == *"'"* ]]; then
        printf 'librebooking: error: invalid LIBREBOOKING_HOST/LIBREBOOKING_PORT/LIBREBOOKING_VAR\n' >&2
        exit 1
      fi

      # LibreBooking 8.0.0 requires PHP >= 8.4 and upstream supports
      # the current and previous PHP releases (8.5 and 8.4 as of
      # 2026-11-16); refuse anything else up front instead of dying
      # inside the installer. The listed extensions are upstream's
      # required set (lib/preflight.php); gd/bcmath are optional
      # upstream (image processing / Active Directory) and are not
      # hard requirements here.
      LIBREBOOKING_PHP_VERSION="$("$LIBREBOOKING_PHP" -r 'echo PHP_VERSION;' 2>/dev/null || true)"
      case "$LIBREBOOKING_PHP_VERSION" in
        8.4.*|8.5.*) ;;
        *)
          printf 'librebooking: error: requires PHP 8.4 or 8.5 (upstream LibreBooking %s supported range); found %s (%s).\n' \
            "$LIBREBOOKING_VERSION" "${LIBREBOOKING_PHP_VERSION:-none}" "$LIBREBOOKING_PHP" >&2
          exit 1
          ;;
      esac
      # Capture the module list once instead of piping php -m into
      # grep -q: with `set -o pipefail`, grep -q closing the pipe early
      # intermittently SIGPIPEs php (exit 141), falsely reporting a
      # missing extension.
      LIBREBOOKING_EXTENSIONS="$("$LIBREBOOKING_PHP" -m 2>/dev/null || true)"
      for librebooking_ext in ctype curl fileinfo intl json ldap mbstring mysqli openssl pdo pdo_mysql tokenizer xml; do
        if ! grep -qi "^${librebooking_ext}$" <<<"$LIBREBOOKING_EXTENSIONS"; then
          printf 'librebooking: error: required PHP extension missing: %s (%s).\n' \
            "$librebooking_ext" "$LIBREBOOKING_PHP" >&2
          exit 1
        fi
      done

      # Materialize the mutable app tree on first start only.
      # LibreBooking hardcodes config/config.php, tpl_c/, cache/,
      # uploads/ and Web/uploads/ relative to its ROOT_DIR (the
      # project root), so the pristine keg copy under libexec/app
      # cannot serve directly; after the first copy the var tree is
      # the live installation (config, compiled templates, uploads)
      # and is never overwritten here. Upgrades replace this tree
      # manually (see caveats).
      librebooking_app_src="$LIBREBOOKING_LIBEXEC/app"
      librebooking_app_root="$LIBREBOOKING_VAR/app"
      if [[ ! -f "$librebooking_app_root/Web/index.php" ]]; then
        if [[ -e "$librebooking_app_root" ]]; then
          printf 'librebooking: error: %s exists but has no Web/index.php; refusing to overwrite a partial LibreBooking tree (back it up or remove it first).\n' \
            "$librebooking_app_root" >&2
          exit 1
        fi
        mkdir -p "$LIBREBOOKING_VAR"
        cp -a "$librebooking_app_src" "$librebooking_app_root"
        printf 'librebooking: materialized mutable app tree at %s (first start)\n' \
          "$librebooking_app_root"
      fi
      mkdir -p "$librebooking_app_root/tpl_c" \
        "$librebooking_app_root/cache" \
        "$librebooking_app_root/configs" \
        "$librebooking_app_root/uploads/reservation" \
        "$librebooking_app_root/Web/uploads/images" \
        "$librebooking_app_root/Web/uploads/tos" \
        "$LIBREBOOKING_VAR/log"
      # Canonicalize before rendering configs or seeding .env: nginx
      # resolves a relative -c filename against the -p prefix, and a
      # relative LIBREBOOKING_VAR would otherwise break both the web
      # root and the seeded absolute log path.
      LIBREBOOKING_VAR="$(cd "$LIBREBOOKING_VAR" && pwd -P)"
      librebooking_app_root="$LIBREBOOKING_VAR/app"
      run_dir="$LIBREBOOKING_VAR/run"
      mkdir -p "$run_dir/nginx/logs" "$run_dir/nginx/tmp/client_body" \
        "$run_dir/nginx/tmp/proxy" "$run_dir/nginx/tmp/fastcgi" \
        "$run_dir/nginx/tmp/uwsgi" "$run_dir/nginx/tmp/scgi" \
        "$run_dir/logs" "$run_dir/sessions"
      run_dir="$(cd "$run_dir" && pwd -P)"

      # Seed (never overwrite) the two files the app cannot boot
      # without. config/config.php is upstream-required: copy the
      # shipped dist file verbatim (its database placeholder user/
      # password must be replaced by the operator; see caveats).
      # .env is upstream's LB_* override file at the app root: seed
      # only the logging folder (upstream default is the absolute
      # /var/log/librebooking/log, unusable under a Homebrew prefix)
      # and the public script URL (upstream warns that an empty
      # script.url breaks features); env values override config.php
      # in upstream's Configuration::GetKey. Both files live in the
      # mutable var tree, so upgrades never clobber operator edits.
      if [[ ! -f "$librebooking_app_root/config/config.php" ]]; then
        cp "$librebooking_app_root/config/config.dist.php" \
          "$librebooking_app_root/config/config.php"
        printf 'librebooking: seeded %s from config.dist.php (replace the database placeholders before first use)\n' \
          "$librebooking_app_root/config/config.php"
      fi
      if [[ ! -f "$librebooking_app_root/.env" ]]; then
        {
          printf "LB_LOGGING_FOLDER='%s/log'\n" "$LIBREBOOKING_VAR"
          printf "LB_SCRIPT_URL='http://%s:%s/Web'\n" \
            "$LIBREBOOKING_HOST" "$LIBREBOOKING_PORT"
        } > "$librebooking_app_root/.env"
        printf 'librebooking: seeded %s (logging folder + script.url)\n' \
          "$librebooking_app_root/.env"
      fi

      librebooking_user="$(id -un)"
      librebooking_group="$(id -gn)"

      cp "$LIBREBOOKING_LIBEXEC/nginx-mime.types" "$run_dir/nginx/mime.types"

      # Rendered on every launch from the current env, so host/port
      # overrides take effect on the next (re)start. This is the
      # nginx equivalent of the .htaccess files shipped at the
      # project root and in each non-Web directory: the document
      # root is the project root (upstream: pointing it at Web/
      # directly "is not supported — it breaks navigation links"),
      # dotfiles are denied, every non-Web application tree is
      # denied, only /Web/*.php executes (via php-fpm), /Web/Services/
      # falls back to its index.php front controller like its
      # .htaccess rewrite, and anything outside /Web redirects to
      # /Web/. Path values are quoted so prefixes with spaces stay
      # valid.
      cat > "$run_dir/nginx/nginx.conf" <<EOF
      pid "$run_dir/nginx/nginx.pid";
      error_log "$run_dir/nginx/logs/error.log";
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          access_log "$run_dir/nginx/logs/access.log";
          client_body_temp_path "$run_dir/nginx/tmp/client_body";
          proxy_temp_path "$run_dir/nginx/tmp/proxy";
          fastcgi_temp_path "$run_dir/nginx/tmp/fastcgi";
          uwsgi_temp_path "$run_dir/nginx/tmp/uwsgi";
          scgi_temp_path "$run_dir/nginx/tmp/scgi";
          include "$run_dir/nginx/mime.types";
          default_type application/octet-stream;
          sendfile on;
          client_max_body_size 100m;
          server {
              listen ${LIBREBOOKING_HOST}:${LIBREBOOKING_PORT};
              server_name localhost;
              root "$librebooking_app_root";
              index index.php;
              location = / { return 301 /Web/; }
              location = /Web { return 301 /Web/; }
              location ~ /\.(?!well-known/) { return 404; }
              location ~ ^/(vendor|node_modules|tpl_c|cache|config|database_schema|Controls|Domain|Jobs|Pages|Presenters|WebServices|lang|lib|plugins|scripts|src|tpl|uploads|ci|docs|tests)/ { return 404; }
              location /Web/Services/ {
                  add_header Access-Control-Allow-Origin "*";
                  add_header Access-Control-Allow-Headers "origin, x-requested-with, content-type, x-booked-sessiontoken, x-booked-userid";
                  add_header Access-Control-Allow-Methods "PUT, GET, POST, DELETE, OPTIONS";
                  try_files \$uri /Web/Services/index.php?\$query_string;
              }
              location ~ \.php\$ {
                  if (\$request_uri !~ ^/Web/) { return 404; }
                  try_files \$uri =404;
                  fastcgi_pass unix:$run_dir/php-fpm.sock;
                  fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
                  fastcgi_param QUERY_STRING \$query_string;
                  fastcgi_param REQUEST_METHOD \$request_method;
                  fastcgi_param CONTENT_TYPE \$content_type;
                  fastcgi_param CONTENT_LENGTH \$content_length;
                  fastcgi_param SCRIPT_NAME \$fastcgi_script_name;
                  fastcgi_param REQUEST_URI \$request_uri;
                  fastcgi_param DOCUMENT_URI \$document_uri;
                  fastcgi_param DOCUMENT_ROOT \$document_root;
                  fastcgi_param SERVER_PROTOCOL \$server_protocol;
                  fastcgi_param GATEWAY_INTERFACE CGI/1.1;
                  fastcgi_param SERVER_SOFTWARE nginx;
                  fastcgi_param REMOTE_ADDR \$remote_addr;
                  fastcgi_param REMOTE_PORT \$remote_port;
                  fastcgi_param SERVER_ADDR \$server_addr;
                  fastcgi_param SERVER_PORT \$server_port;
                  fastcgi_param SERVER_NAME \$server_name;
                  fastcgi_read_timeout 600s;
                  fastcgi_send_timeout 600s;
              }
              location /Web/ { try_files \$uri \$uri/ =404; }
              location / { return 301 /Web\$request_uri; }
          }
      }
      EOF

      # One php-fpm pool on a unix socket under the run dir (no extra
      # tap-facing port). limit_extensions keeps php-fpm from
      # executing non-PHP files; session.auto_start must stay off
      # (upstream: "LibreBooking will not work if PHP
      # session.autostart is enabled"); max_input_vars mirrors the
      # shipped root .htaccess php_value.
      cat > "$run_dir/php-fpm.conf" <<EOF
      pid = "$run_dir/php-fpm.pid"
      error_log = "$run_dir/logs/php-fpm.log"
      daemonize = no
      [librebooking]
      user = $librebooking_user
      group = $librebooking_group
      listen = $run_dir/php-fpm.sock
      listen.owner = $librebooking_user
      listen.group = $librebooking_group
      listen.mode = 0660
      pm = dynamic
      pm.max_children = 10
      pm.start_servers = 2
      pm.min_spare_servers = 1
      pm.max_spare_servers = 3
      pm.max_requests = 500
      security.limit_extensions = .php
      catch_workers_output = yes
      clear_env = no
      php_admin_value[error_log] = "$run_dir/logs/php-errors.log"
      php_admin_value[memory_limit] = 512M
      php_admin_value[upload_max_filesize] = 100M
      php_admin_value[post_max_size] = 100M
      php_admin_value[max_input_vars] = 10000
      php_admin_value[session.auto_start] = 0
      php_admin_value[session.save_path] = "$run_dir/sessions"
      EOF

      # Supervise both processes from this one command (openregex/
      # itop pattern): cleanup is installed before the first spawn
      # so a signal landing between spawns cannot orphan the other
      # process holding the port/socket, and the exit status is
      # whichever process died first.
      php_fpm_pid=""
      nginx_pid=""
      # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
      librebooking_cleanup() {
        local pid
        local job_pids
        job_pids="$(jobs -p)"
        # Word-splitting $job_pids is intended: it is a
        # newline-separated list of bare PIDs.
        # shellcheck disable=SC2086
        for pid in "$php_fpm_pid" "$nginx_pid" $job_pids; do
          [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
        done
      }
      trap librebooking_cleanup EXIT
      trap 'exit 143' TERM
      trap 'exit 130' INT

      "$LIBREBOOKING_PHP_FPM" -y "$run_dir/php-fpm.conf" &
      php_fpm_pid=$!
      "$LIBREBOOKING_NGINX" -c "$run_dir/nginx/nginx.conf" -p "$run_dir/nginx" -g 'daemon off;' &
      nginx_pid=$!

      # Portable supervision loop (no `wait -n`: macOS ships bash 3.2
      # for the brew service, where wait -n is unavailable).
      set +e
      while kill -0 "$php_fpm_pid" 2>/dev/null && kill -0 "$nginx_pid" 2>/dev/null; do
        sleep 1
      done
      if kill -0 "$php_fpm_pid" 2>/dev/null; then
        wait "$nginx_pid"
      else
        wait "$php_fpm_pid"
      fi
      rc=$?
      set -e
      kill "$php_fpm_pid" "$nginx_pid" 2>/dev/null || true
      wait "$php_fpm_pid" 2>/dev/null || true
      wait "$nginx_pid" 2>/dev/null || true
      trap - EXIT INT TERM
      exit "$rc"
    EOS
    (libexec/"librebooking").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PHP__"     => (formula_opt_bin("php@8.4")/"php").to_s,
      "__PHP_FPM__" => (formula_opt_prefix("php@8.4")/"sbin/php-fpm").to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"librebooking").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"librebooking", placeholder, escaped
    end

    bin.install_symlink libexec/"librebooking"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "php+nginx",
    )
  end

  # The launcher renders nginx/php-fpm configs and logs under
  # var/librebooking/run on every start and materializes the mutable
  # app tree at var/librebooking/app on first start; create the run
  # directories at install time so first start needs no privileged
  # paths.
  post_install_steps do
    mkdir_p "librebooking/log", base: :var
    mkdir_p "librebooking/run/logs", base: :var
    mkdir_p "librebooking/run/nginx/logs", base: :var
    mkdir_p "librebooking/run/nginx/tmp/client_body", base: :var
    mkdir_p "librebooking/run/nginx/tmp/proxy", base: :var
    mkdir_p "librebooking/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "librebooking/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "librebooking/run/nginx/tmp/scgi", base: :var
    mkdir_p "librebooking/run/sessions", base: :var
  end

  def caveats
    <<~EOS
      LibreBooking (upstream LibreBooking/librebooking #{version}) is
      a PHP resource scheduling and reservation web application
      (resources, schedules, reservations, quotas/credits, reports,
      ICS feeds). This formula installs upstream's pinned source
      tarball with `composer install --no-dev` as a pristine copy
      under #{libexec}/app and serves it with brew nginx + php-fpm
      (pinned php@8.4) on loopback 127.0.0.1:18157; the php-fpm pool
      listens on a unix socket under #{var}/librebooking/run, not on
      a tap port. Front the loopback port with your own TLS reverse
      proxy before exposing LibreBooking beyond this host.

      Honest limitation: upstream tests LibreBooking on Apache
      >= 2.4 (mod_rewrite + mod_headers) and states that other
      servers, including nginx, "may work when configured with
      equivalent routing and access-control rules, but are not
      currently supported or tested". The rendered nginx config
      replicates the shipped .htaccess semantics: the document
      root is the project root (not Web/ — pointing it at Web/
      directly breaks upstream's navigation links), non-/Web
      requests redirect to /Web/, dotfiles and every non-Web tree
      (config/, vendor/, tpl_c/, database_schema/, ...) are denied,
      only /Web/*.php executes via php-fpm, and /Web/Services/
      falls back to its index.php front controller for the REST
      API. If you hit an Apache-specific upstream bug, that is an
      upstream support boundary, not a packaging secret.

      A database is required and is NOT bundled: upstream
      LibreBooking 8.0.0 supports MySQL >= 8.0 or MariaDB >= 10.6
      (only the MySQL driver exists). Provide one first, for
      example with Homebrew MariaDB:

        brew install mariadb
        brew services start mariadb

      or with your distribution's MariaDB/MySQL server. Create an
      empty database and a dedicated user for LibreBooking (adjust
      the password; it is never stored by this formula):

        mariadb -u root -p -e "CREATE DATABASE librebooking CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; CREATE USER 'lb_user'@'127.0.0.1' IDENTIFIED BY '<strong password>'; GRANT ALL PRIVILEGES ON librebooking.* TO 'lb_user'@'127.0.0.1'; FLUSH PRIVILEGES;"

      Start the service; on first start the launcher materializes a
      mutable copy of the app tree at #{var}/librebooking/app
      (LibreBooking hardcodes config/config.php, tpl_c/, cache/,
      uploads/ and Web/uploads/ inside its application root, so
      the keg copy itself must stay pristine), seeds
      config/config.php from the shipped config.dist.php, and
      seeds .env with LB_LOGGING_FOLDER=#{var}/librebooking/log
      and LB_SCRIPT_URL=http://127.0.0.1:18157/Web. Then edit
      #{var}/librebooking/app/config/config.php: set the database
      user/password above, set `install.password` to a strong
      throwaway value, and check `admin.email` (the account that
      registers with that email becomes the application admin).
      Run the installer, apply the schema, then remove the
      install.password value again:

        brew services start librebooking
        # create the database/user above first, then open
        # http://127.0.0.1:18157/Web/install/ and complete the wizard
        # register the admin account with the admin.email address
        curl -sI http://127.0.0.1:18157/Web/

      Manual schema alternative (same order the wizard uses):
      import #{libexec}/app/database_schema/create-schema.sql,
      then every database_schema/upgrades/*/schema.sql and
      data.sql in version order, then create-data.sql. Do NOT
      import create-data.sql directly after create-schema.sql: it
      expects the fully upgraded schema and will fail.

      Behind a TLS reverse proxy, update LB_SCRIPT_URL in
      #{var}/librebooking/app/.env (or `script.url` in config.php)
      to the public https://host/Web URL; upstream warns that an
      empty script.url shows a persistent configuration warning
      and breaks some features. The seeded .env also pins
      LB_LOGGING_FOLDER to #{var}/librebooking/log because
      upstream's default /var/log/librebooking/log does not exist
      under a Homebrew prefix. Scheduled jobs (reminders, cleanup)
      are upstream cron entrypoints under
      #{var}/librebooking/app/Jobs/ (for example deleteolddata.php);
      wire them into your own crontab with the pinned php@8.4
      binary #{HOMEBREW_PREFIX}/opt/php@8.4/bin/php if you enable
      credits, reminders or data-retention cleanup.

      Upgrades are manual: `brew upgrade librebooking` updates only
      the pristine keg copy, never the live tree. Stop the service,
      back up #{var}/librebooking/app, replace its code with
      #{libexec}/app preserving config/, .env, tpl_c/, cache/,
      uploads/ and Web/uploads/, restart, and run the upgrade
      wizard at http://127.0.0.1:18157/Web/install/ (see
      upstream's changelog for the current version).

      Non-secret bind overrides (host/port) and the var location go
      through the per-service environment file that `brew services`
      reads on every (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/librebooking.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        LIBREBOOKING_HOST=127.0.0.1
        LIBREBOOKING_PORT=18157
      Then restart the (non-sudo) user service:
        brew services restart librebooking
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `librebooking` directly with the variables set in your shell
      instead of via the service. Database credentials never go in
      this file; they live only in the operator-edited config.php
      in the var tree (keep that tree's permissions private).

      Service logs are at #{var}/log/librebooking.log; nginx
      access/error logs and php-fpm/php error logs render under
      #{var}/librebooking/run/logs and
      #{var}/librebooking/run/nginx/logs at every start, and
      LibreBooking's own application log goes to
      #{var}/librebooking/log per the seeded .env. The standalone
      package (librebooking-8.0.0-linux-x86_64.tar.zst) ships this
      same launcher and pristine app tree as a text keg (no ELF);
      relocate_librebooking rewrites the baked tool paths to
      php/php-fpm/nginx from PATH and the default var path to
      <package>/var/librebooking. The standalone host must still
      provide PHP 8.4/8.5 with upstream's required extensions
      (ctype, curl, fileinfo, intl, json, ldap, mbstring, mysqli,
      openssl, pdo, pdo_mysql, tokenizer, xml), nginx and an external
      MySQL >= 8.0 / MariaDB >= 10.6 server; the ProxmoxVE LXC
      installer provisions those and pins LIBREBOOKING_VERSION.
    EOS
  end

  service do
    run [opt_bin/"librebooking"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH:              std_service_path_env,
                          LIBREBOOKING_HOST: "127.0.0.1",
                          LIBREBOOKING_PORT: "18157"
    log_path var/"log/librebooking.log"
    error_log_path var/"log/librebooking.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only (no PHP, nginx,
    # port, database, or writable var tree needed).
    assert_predicate bin/"librebooking", :executable?
    shell_output("bash -n #{libexec}/librebooking")
    help = shell_output("#{bin}/librebooking --help")
    assert_match "Usage: librebooking", help
    assert_match "18157", help
    assert_match "MariaDB", help
    version_out = shell_output("#{bin}/librebooking --version")
    assert_match "librebooking #{version} (upstream LibreBooking/librebooking #{version})", version_out

    # Unknown subcommands and non-numeric ports are rejected before
    # any PHP/nginx/materialization work.
    output = shell_output("#{bin}/librebooking bogus 2>&1", 2)
    assert_match "unknown command: bogus", output
    output = shell_output("LIBREBOOKING_PORT=abc #{bin}/librebooking 2>&1", 1)
    assert_match "invalid LIBREBOOKING_HOST/LIBREBOOKING_PORT/LIBREBOOKING_VAR", output

    # 2. Keg layout: the pristine upstream app tree (composer
    # vendor tree included), mime-types copy, and no unreplaced
    # launcher placeholders.
    assert_path_exists libexec/"app/Web/index.php"
    assert_path_exists libexec/"app/Web/install/index.php"
    assert_path_exists libexec/"app/Web/Services/index.php"
    assert_path_exists libexec/"app/config/config.dist.php"
    assert_path_exists libexec/"app/database_schema/create-schema.sql"
    assert_path_exists libexec/"app/database_schema/create-data.sql"
    assert_path_exists libexec/"app/Jobs/deleteolddata.php"
    assert_path_exists libexec/"app/vendor/autoload.php"
    assert_path_exists libexec/"nginx-mime.types"
    refute_match(/__PHP_FPM__|__NGINX__|__VERSION__/, (libexec/"librebooking").read)

    # The pinned php@8.4 must parse the app entrypoints and carry
    # the extensions upstream's preflight requires.
    php_bin = formula_opt_bin("php@8.4")/"php"
    assert_path_exists php_bin
    out = shell_output("#{php_bin} -l #{libexec}/app/Web/index.php")
    assert_match "No syntax errors", out
    mods = shell_output("#{php_bin} -m").downcase
    %w[
      ctype curl fileinfo intl json ldap mbstring mysqli openssl pdo pdo_mysql tokenizer xml
    ].each do |ext|
      assert_includes mods.split("\n").map(&:strip), ext
    end

    # 3. Launcher rendering, first-start materialization, and
    # config/.env seeding, exercised against stub php-fpm/nginx
    # binaries next to a minimal stub app tree so no real port,
    # database, or keg tree is touched (phanpy/openregex/itop stub
    # pattern): the rendered loopback listen, /Web redirect, deny
    # locations, Services front-controller fallback, unix-socket
    # fastcgi_pass, and the copied app tree must appear.
    stub_root = testpath/"stub-libexec"
    (stub_root/"app/Web/Services").mkpath
    (stub_root/"app/Web/install").mkpath
    (stub_root/"app/config").mkpath
    (stub_root/"app/Web/index.php").write "<?php // stub\n"
    (stub_root/"app/Web/Services/index.php").write "<?php // stub\n"
    (stub_root/"app/Web/install/index.php").write "<?php // stub\n"
    (stub_root/"app/config/config.dist.php").write "<?php // stub dist\n"
    cp libexec/"nginx-mime.types", stub_root/"nginx-mime.types"
    stub_php_fpm = testpath/"stub-php-fpm"
    stub_php_fpm.write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-php-fpm args: %s\n' "$*"
      while (($#)); do
        case "$1" in
          -y) cat "$2"; shift 2 ;;
          *) shift ;;
        esac
      done
    STUB
    stub_php_fpm.chmod 0755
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
    stub_launcher = stub_root/"librebooking"
    stub_launcher.write(
      (libexec/"librebooking").read
        .gsub((formula_opt_prefix("php@8.4")/"sbin/php-fpm").to_s, stub_php_fpm.to_s)
        .gsub((formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s),
    )
    stub_launcher.chmod 0755
    stub_var = testpath/"stub-var"
    output = shell_output(
      "LIBREBOOKING_VAR=#{stub_var} LIBREBOOKING_PORT=18157 #{stub_launcher} 2>&1",
    )
    assert_match "materialized mutable app tree", output
    assert_match "seeded .*config/config.php from config.dist.php", output
    assert_match "listen 127.0.0.1:18157;", output
    assert_match "return 301 /Web", output
    assert_match "fastcgi_pass unix:", output
    assert_match "php-fpm.sock;", output
    assert_match "location ~ \\^/\\(vendor", output
    assert_match "location /Web/Services/", output
    assert_match "try_files \\$uri /Web/Services/index.php", output
    assert_match "security.limit_extensions = .php", output
    assert_match "session.auto_start", output
    # First start copied the stub app tree into the var location,
    # seeded config.php from the dist template, seeded .env with
    # the canonical log folder and script URL, and created the
    # directories the app writes into.
    assert_path_exists stub_var/"app/Web/index.php"
    assert_path_exists stub_var/"app/config/config.php"
    assert_match "stub dist", (stub_var/"app/config/config.php").read
    env_file = (stub_var/"app/.env").read
    assert_match(%r{LB_LOGGING_FOLDER='[^']*/log'}, env_file)
    assert_match "LB_SCRIPT_URL='http://127.0.0.1:18157/Web'", env_file
    assert_predicate stub_var/"app/tpl_c", :directory?
    assert_predicate stub_var/"app/Web/uploads/images", :directory?

    # A relative LIBREBOOKING_VAR must be canonicalized before
    # nginx or .env sees it: nginx resolves a relative -c filename
    # against the -p prefix, so ./stub-rel-var would look for
    # <run_dir>./stub-rel-var/run/... .
    rel_output = shell_output(
      "cd #{testpath} && LIBREBOOKING_VAR=./stub-rel-var #{stub_launcher} 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18157;", rel_output

    # A partial pre-existing app tree (no Web/index.php) is refused
    # rather than overwritten.
    (stub_var/"app/Web/index.php").unlink
    output = shell_output(
      "LIBREBOOKING_VAR=#{stub_var} #{stub_launcher} 2>&1", 1
    )
    assert_match "refusing to overwrite a partial LibreBooking tree", output

    # 4. Service wiring and external-database honesty stay
    # documented in caveats: loopback tap port, external
    # MySQL/MariaDB, the Apache-tested/nginx-equivalent limitation,
    # and the service env file override.
    assert_match "127.0.0.1:18157", caveats
    assert_match "MySQL >= 8.0", caveats
    assert_match "MariaDB >= 10.6", caveats
    assert_match "not bundled", caveats.downcase
    assert_match "Apache", caveats
    assert_match "supported or tested", caveats
    assert_match "librebooking.env", caveats
    assert_match "chmod 600", caveats
    assert_match "materializes a mutable copy of the app tree", caveats

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
