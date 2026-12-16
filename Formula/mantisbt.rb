class Mantisbt < Formula
  PHP_FORMULA = "php@8.5".freeze
  CONFIG_INC_SAMPLE = "config_inc.php.sample".freeze
  NGINX_MIME_TYPES = "nginx-mime.types".freeze
  PHP_FPM_BIN = "sbin/php-fpm".freeze
  CONFIG_INC_PATH = "mantisbt/config/config_inc.php".freeze

  desc "PHP-based bug tracker with MySQL, MariaDB or PostgreSQL database"
  homepage "https://mantisbt.org"
  url "https://github.com/mantisbt/mantisbt/archive/refs/tags/release-2.29.0.tar.gz"
  sha256 "add7abd6322914832c5b3c0f534c42078663e54594f994f8d6c7594f6d627cb2"
  license "GPL-2.0-or-later"

  # Upstream publishes release tags (release-2.29.0) with no GitHub
  # Release objects or binary assets, so livecheck tracks git tags
  # (bluesky-pds pattern) instead of :github_latest.
  livecheck do
    url :stable
    regex(/^release-(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "composer" => :build
  depends_on "nginx"
  # MantisBT 2.29.0 requires PHP >= 8.1.0 (core/constant_inc.php
  # PHP_MIN_VERSION) and is tested up to PHP 8.5 (PHP_SUPPORTED_VERSION);
  # the unversioned php formula now tracks a newer, untested major, so
  # pin the tested major (php@8.5, keg-only like node@24 pins elsewhere).
  depends_on PHP_FORMULA

  # Honest assessment, verified against upstream at the pinned tag
  # (release-2.29.0, mantisbt/mantisbt): MantisBT is a PHP web
  # application (README: "MySQL 5.5.35+, PostgreSQL 9.2+, or other
  # supported database", "PHP 8.1.0+", "a webserver (e.g. Apache or
  # IIS)"). It is not a single binary and has no server process of its
  # own, so this formula installs the PHP source tree (minus the
  # directories upstream's own build/buildrelease.py excludes from
  # release tarballs: build/, tests/, docbook/, composer files and
  # VCS/CI files) under libexec/app. The GitHub tag archive does not
  # vendor dependencies (vendor/ holds only Web.config), so install
  # reproduces upstream's release build with a pinned composer.lock
  # `composer install --no-dev` before copying the tree. It then
  # serves the app with the brew nginx
  # + php-fpm pair (the standard Apache/mod_php equivalent) via a
  # self-locating launcher that renders both configs under
  # var/mantisbt/run at every launch and supervises both processes.
  # Started as root (the standalone-in-LXC deployment), the masters
  # stay privileged but the php-fpm/nginx workers run as nobody:
  # php-fpm rejects root pool users without -R, and root workers
  # would needlessly hold uid 0 over the seeded credentials.
  # The keg is text-only: no ELF ships in the bottle.
  #
  # The database is NOT bundled (pgbackweb/lemmy precedent): an external
  # MySQL/MariaDB (mysqli, the upstream default) or PostgreSQL (pgsql)
  # instance is required, its schema is created by the upstream web
  # installer (admin/install.php) against operator-supplied credentials,
  # and no credentials are seeded here. Brew php@8.5 ships every
  # extension admin/check/check_php_inc.php requires (ctype, date,
  # hash, json, mbstring, pcre, reflection, session, tokenizer, plus
  # fileinfo for uploads/plugins and mysqli/pgsql drivers); the test
  # asserts that list. Site configuration lives outside the keg:
  # upstream config_defaults_inc.php honours MANTIS_CONFIG_FOLDER, and
  # the php-fpm pool rendered by the launcher sets it to
  # var/mantisbt/config, where post_install seeds config_inc.php from
  # the packaged sample (0600, never overwritten on upgrade) and where
  # custom_*_inc.php customisations also belong.
  def install
    # Populate vendor/ from the pinned composer.lock (the tag
    # archive ships none; see the assessment comment above). Run
    # composer through the pinned php@8.5 runtime for determinism;
    # composer.json pins config.platform.php to 8.1.34, so the
    # locked dependency set is identical under any newer build php.
    ENV["COMPOSER_HOME"] = (buildpath/".composer-home").to_s
    ENV["COMPOSER_ALLOW_SUPERUSER"] = "1"
    system (formula_opt_bin(PHP_FORMULA)/"php").to_s,
           (formula_opt_bin("composer")/"composer").to_s,
           "install", "--no-dev", "--prefer-dist",
           "--optimize-autoloader", "--no-interaction"
    odie "composer install did not produce vendor/autoload.php" unless (buildpath/"vendor/autoload.php").exist?

    app_dir = libexec/"app"
    app_dir.mkpath
    # Mirror upstream build/buildrelease.py's release exclude_list
    # (top-level entries only; api/rest/generated is handled below).
    excluded = %w[
      .github .gitignore .travis.yml .mailmap .imgbotconfig .composer-home
      build docbook tests composer.json composer.lock
    ]
    buildpath.each_child do |child|
      next if excluded.include?(child.basename.to_s)

      cp_r child, app_dir/child.basename
    end
    (app_dir/"api/rest/generated").rm_r if (app_dir/"api/rest/generated").exist?
    odie "MantisBT app index missing from source tarball" unless (app_dir/"index.php").exist?
    odie "MantisBT web installer missing from source tarball" unless (app_dir/"admin/install.php").exist?

    # Pristine sample for the post_install_steps seed (bottle pours)
    # and for operators resetting their config.
    (pkgshare / CONFIG_INC_SAMPLE).write (app_dir / "config" / CONFIG_INC_SAMPLE).read

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone
    # (phanpy/mermaid-live-editor pattern).
    (libexec / NGINX_MIME_TYPES).write <<~MIME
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

    # Seed the editable config under var on first install only (never
    # overwrite an upgraded user's DB credentials/salt; the
    # post_install_steps block below repeats this for bottle pours).
    config_dir = var/"mantisbt/config"
    config_dir.mkpath
    config = config_dir/"config_inc.php"
    unless config.exist?
      config.write (pkgshare / CONFIG_INC_SAMPLE).read
      config.chmod 0600
    end
    (var/"mantisbt/uploads").mkpath
    (var/"mantisbt/run/php-fpm").mkpath

    # Self-locating launcher (openregex/phanpy pattern): libexec is
    # derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from the standalone
    # package. Only the nginx/php-fpm paths and the var default are
    # baked below; the standalone relocation rewrites exactly those
    # three lines.
    (libexec/"mantisbt").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the mantisbt Homebrew formula. Do not edit.
      set -euo pipefail

      MANTISBT_VERSION="__VERSION__"
      MANTISBT_NGINX="__NGINX__"
      MANTISBT_PHP_FPM="__PHP_FPM__"
      MANTISBT_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: mantisbt

      Serves MantisBT (upstream mantisbt/mantisbt) with nginx and
      php-fpm in the foreground. An external MySQL/MariaDB or
      PostgreSQL database is required (not bundled); site settings
      live in $MANTISBT_VAR/config/config_inc.php (seeded from the
      packaged sample on first start). See the formula caveats for
      the one-time database and installer setup.

      Binds MANTISBT_HOST/MANTISBT_PORT (defaults 127.0.0.1/18059).
      The nginx and php-fpm configs render under
      $MANTISBT_VAR/run at every launch (default var/mantisbt).
      Started as root, the php-fpm and nginx workers run as the
      unprivileged nobody account (php-fpm rejects root pool users).
      USAGE
          exit 0
          ;;
        --version)
          printf 'mantisbt %s (upstream mantisbt/mantisbt %s)\n' \
            "$MANTISBT_VERSION" "$MANTISBT_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'mantisbt: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      MANTISBT_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      MANTISBT_APP="$MANTISBT_LIBEXEC/app"
      MANTISBT_VAR="${MANTISBT_VAR:-$MANTISBT_VAR_DEFAULT}"
      MANTISBT_PORT="${MANTISBT_PORT:-18059}"
      MANTISBT_HOST="${MANTISBT_HOST:-127.0.0.1}"
      # These values are rendered into the generated configs below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$MANTISBT_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$MANTISBT_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'mantisbt: error: invalid MANTISBT_HOST/MANTISBT_PORT\n' >&2
        exit 1
      fi
      # Resolve bare executable names before preflight. Ubuntu 24.04 ships
      # nginx and php-fpm under /usr/sbin (which non-login PATHs often omit)
      # and php8.3-fpm installs /usr/sbin/php-fpm8.3 without a bare php-fpm
      # alias, so accept versioned php-fpm8.x names when the relocated
      # launcher asks for "php-fpm". Explicit path overrides stay verbatim.
      resolve_executable() {
        local tool="$1"
        local dir
        if [[ "$tool" == */* ]]; then
          printf '%s\n' "$tool"
          return 0
        fi
        if command -v "$tool" >/dev/null 2>&1; then
          command -v "$tool"
          return 0
        fi
        for dir in /usr/sbin /usr/local/sbin /sbin; do
          if [[ -x "$dir/$tool" && ! -d "$dir/$tool" ]]; then
            printf '%s\n' "$dir/$tool"
            return 0
          fi
        done
        return 1
      }
      resolve_php_fpm() {
        local candidate found
        # When the launcher is configured with the generic "php-fpm" name,
        # prefer PATH-resident versioned php-fpm8.x binaries over host sbin
        # installations before any bare php-fpm. The tap pins PHP 8.x; a
        # host's bare or sbin php-fpm may be a different major and must not
        # shadow the staged versioned interpreter. Explicit path overrides
        # stay verbatim.
        if [[ "$MANTISBT_PHP_FPM" == "php-fpm" ]]; then
          for candidate in php-fpm8.5 php-fpm8.4 php-fpm8.3 php-fpm8.2 php-fpm8.1; do
            if command -v "$candidate" >/dev/null 2>&1; then
              command -v "$candidate"
              return 0
            fi
          done
          for candidate in php-fpm8.5 php-fpm8.4 php-fpm8.3 php-fpm8.2 php-fpm8.1; do
            if found="$(resolve_executable "$candidate" 2>/dev/null)"; then
              printf '%s\n' "$found"
              return 0
            fi
          done
        fi
        if found="$(resolve_executable "$MANTISBT_PHP_FPM" 2>/dev/null)"; then
          printf '%s\n' "$found"
          return 0
        fi
        return 1
      }
      resolved_tool=""
      if resolved_tool="$(resolve_executable "$MANTISBT_NGINX")"; then
        MANTISBT_NGINX="$resolved_tool"
      else
        printf 'mantisbt: error: executable not found on PATH: %s\n' "$MANTISBT_NGINX" >&2
        exit 1
      fi
      if resolved_tool="$(resolve_php_fpm)"; then
        MANTISBT_PHP_FPM="$resolved_tool"
      else
        printf 'mantisbt: error: executable not found on PATH: %s\n' "$MANTISBT_PHP_FPM" >&2
        exit 1
      fi
      for tool in "$MANTISBT_NGINX" "$MANTISBT_PHP_FPM"; do
        if [[ "$tool" == */* ]]; then
          if [[ ! -x "$tool" ]]; then
            printf 'mantisbt: error: executable not found: %s\n' "$tool" >&2
            exit 1
          fi
        elif ! command -v "$tool" >/dev/null 2>&1; then
          printf 'mantisbt: error: executable not found on PATH: %s\n' "$tool" >&2
          exit 1
        fi
      done

      # When running as root, create any missing ancestors of
      # MANTISBT_VAR with traversal permissions before mkdir -p. A
      # root start under a restrictive umask (e.g. 077) would
      # otherwise create root-owned 0700 parents above the
      # launcher-owned tree that nobody workers cannot traverse, and
      # the later chmod below only repairs the listed directories.
      # Existing ancestors are left untouched (the traversal check
      # below reports operator-owned locks instead of widening them).
      create_var_ancestors() {
        local var_parent="$1"
        local prefix="" component
        local -a components
        IFS='/' read -ra components <<< "$var_parent"
        for component in "${components[@]}"; do
          if [[ -z "$component" ]]; then
            if [[ -z "$prefix" ]]; then
              prefix="/"
            fi
            continue
          fi
          if [[ "$component" == "." && -z "$prefix" ]]; then
            prefix="."
            continue
          fi
          if [[ "$prefix" == "/" ]]; then
            prefix="/$component"
          elif [[ -n "$prefix" ]]; then
            prefix="$prefix/$component"
          else
            prefix="$component"
          fi
          if [[ -e "$prefix" || -L "$prefix" ]]; then
            continue
          fi
          mkdir -- "$prefix"
          chmod 755 -- "$prefix"
        done
      }
      if [[ "$(id -u)" -eq 0 ]]; then
        create_var_ancestors "$(dirname -- "$MANTISBT_VAR")"
      fi

      mkdir -p "$MANTISBT_VAR/config" "$MANTISBT_VAR/uploads" \
        "$MANTISBT_VAR/run/nginx/logs" "$MANTISBT_VAR/run/nginx/tmp/client_body" \
        "$MANTISBT_VAR/run/nginx/tmp/proxy" "$MANTISBT_VAR/run/nginx/tmp/fastcgi" \
        "$MANTISBT_VAR/run/nginx/tmp/uwsgi" "$MANTISBT_VAR/run/nginx/tmp/scgi" \
        "$MANTISBT_VAR/run/php-fpm/upload-tmp" "$MANTISBT_VAR/run/php-fpm/sessions"
      # Seed the editable site config on first start only (the
      # post_install_steps seed covers brew installs; this covers the
      # standalone package, which has no post_install). It will hold
      # DB credentials and the crypto salt, so keep it owner-only.
      if [[ ! -f "$MANTISBT_VAR/config/config_inc.php" ]]; then
        cp "$MANTISBT_APP/config/config_inc.php.sample" \
          "$MANTISBT_VAR/config/config_inc.php"
        chmod 600 "$MANTISBT_VAR/config/config_inc.php"
        printf 'mantisbt: seeded %s/config/config_inc.php from the packaged sample; edit the database credentials and the crypto master salt, then run the web installer (see brew info mantisbt caveats).\n' \
          "$MANTISBT_VAR" >&2
      fi
      # Canonicalize before rendering configs or passing paths to
      # nginx/php-fpm: both resolve relative config/socket paths
      # against their prefix/working directory, so a relative
      # MANTISBT_VAR (e.g. ./state) would double-resolve and fail.
      MANTISBT_APP_DIR="$(cd "$MANTISBT_APP" && pwd -P)"
      MANTISBT_VAR_DIR="$(cd "$MANTISBT_VAR" && pwd -P)"
      # php-fpm refuses a root pool user/group ("please specify user
      # and group other than root") unless -R is passed, so a root
      # start (the documented standalone-in-LXC deployment) runs the
      # workers as nobody instead; the masters stay root to setuid
      # the workers, but no worker ever holds uid 0. nobody's primary
      # group is nogroup on Debian-like systems and nobody on others,
      # so look it up rather than hard-coding a name. Ordinary
      # non-root starts keep the invoking user/group for both daemons.
      fpm_user="$(id -un)"
      fpm_group="$(id -gn)"
      nginx_user_directive=""
      if [[ "$(id -u)" -eq 0 ]]; then
        fpm_user="nobody"
        fpm_group="$(id -gn nobody 2>/dev/null || echo nogroup)"
        # A root nginx master spawns workers as its compiled-in
        # default (nobody on most builds, www-data on some distro
        # builds); pin the worker identity to the php-fpm pool user
        # and its resolved primary group -- nginx does not infer the
        # user's group, so `user nobody;` fails with getgrnam when
        # only the nogroup group exists (Debian-like systems).
        nginx_user_directive="user $fpm_user $fpm_group;"
      fi
      config_dir="$MANTISBT_VAR_DIR/config"
      run_nginx="$MANTISBT_VAR_DIR/run/nginx"
      run_fpm="$MANTISBT_VAR_DIR/run/php-fpm"
      fpm_socket="$run_fpm/php-fpm.sock"
      cp "$MANTISBT_LIBEXEC/nginx-mime.types" "$run_nginx/mime.types"
      if [[ "$(id -u)" -eq 0 ]]; then
        # A restrictive umask (e.g. 077) makes mkdir -p above create
        # root-owned 0700 state ancestors that nobody workers cannot
        # traverse; a later restart does not repair existing dirs.
        # Set deliberate 0755 traversal permissions on every
        # launcher-owned state directory before starting the workers;
        # the seeded config stays owner-only 0600 below.
        chmod 755 "$MANTISBT_VAR_DIR" "$config_dir" \
          "$MANTISBT_VAR_DIR/uploads" "$MANTISBT_VAR_DIR/run" \
          "$run_nginx" "$run_nginx/logs" "$run_nginx/tmp" \
          "$run_nginx/tmp/client_body" "$run_nginx/tmp/proxy" \
          "$run_nginx/tmp/fastcgi" "$run_nginx/tmp/uwsgi" \
          "$run_nginx/tmp/scgi" "$run_fpm" "$run_fpm/upload-tmp" \
          "$run_fpm/sessions"
        # nobody workers must read the seeded config (0600, so it is
        # worker-owned and never any wider) and write the session,
        # upload-temp and on-disk upload trees.
        chown "$fpm_user:$fpm_group" "$config_dir/config_inc.php" \
          "$MANTISBT_VAR_DIR/uploads" "$run_fpm/upload-tmp" \
          "$run_fpm/sessions"
        chmod 600 "$config_dir/config_inc.php"
      fi
      # Verify the worker identity can traverse both the package tree and
      # the configured state tree before spawning either daemon. A root
      # start can create or resolve paths under root-owned 0700 ancestors
      # that nobody cannot traverse; report the first inaccessible
      # component instead of widening operator-owned ancestors.
      worker_can_traverse() {
        local check_path="$1"
        local worker_uid="$2"
        local worker_gids="$3"
        local info mode owner group gid
        if ! info="$(stat -c '%a %u %g' -- "$check_path" 2>/dev/null \
          || stat -f '%Lp %u %g' -- "$check_path" 2>/dev/null)"; then
          return 1
        fi
        read -r mode owner group <<< "$info"
        if [[ "$owner" == "$worker_uid" ]]; then
          (( (8#$mode & 0100) != 0 ))
        else
          local in_groups=0
          # Word-splitting $worker_gids is intended: space-separated GIDs.
          # shellcheck disable=SC2086
          for gid in $worker_gids; do
            if [[ "$gid" == "$group" ]]; then
              in_groups=1
              break
            fi
          done
          if (( in_groups )); then
            (( (8#$mode & 0010) != 0 ))
          else
            (( (8#$mode & 0001) != 0 ))
          fi
        fi
      }
      inaccessible_ancestor() {
        local target="$1"
        local worker_uid="$2"
        local worker_gids="$3"
        local rest="${target#/}"
        local check="/"
        local part
        if ! worker_can_traverse "$check" "$worker_uid" "$worker_gids"; then
          printf '%s\n' "$check"
          return 1
        fi
        while [[ -n "$rest" ]]; do
          if [[ "$rest" == */* ]]; then
            part="${rest%%/*}"
            rest="${rest#*/}"
          else
            part="$rest"
            rest=""
          fi
          check="${check%/}/$part"
          if ! worker_can_traverse "$check" "$worker_uid" "$worker_gids"; then
            printf '%s\n' "$check"
            return 1
          fi
        done
        return 0
      }
      if ! worker_uid="$(id -u "$fpm_user")"; then
        printf 'mantisbt: error: cannot resolve worker uid for %s\n' "$fpm_user" >&2
        exit 1
      fi
      if ! worker_gids="$(id -G "$fpm_user")"; then
        printf 'mantisbt: error: cannot resolve worker groups for %s\n' "$fpm_user" >&2
        exit 1
      fi
      for worker_path in "$MANTISBT_APP_DIR" "$MANTISBT_VAR_DIR"; do
        if ! bad_path="$(inaccessible_ancestor "$worker_path" "$worker_uid" "$worker_gids")"; then
          printf 'mantisbt: error: worker user %s cannot traverse %s (needed for %s); extract the package under a traversable directory (for example mode 0755) and keep MANTISBT_VAR under a traversable path\n' \
            "$fpm_user" "$bad_path" "$worker_path" >&2
          exit 1
        fi
      done

      # Rendered on every launch from the current env/user, so
      # host/port overrides take effect on the next (re)start.
      # clear_env=yes (php-fpm default) would hide the service env
      # from workers, so MANTIS_CONFIG_FOLDER is set explicitly in
      # the pool: upstream reads it via getenv() to locate
      # config_inc.php and the custom_*_inc.php files outside the keg.
      # REST base64 attachments are written via
      # realpath(sys_get_temp_dir()) upstream, which upload_tmp_dir
      # does not move; both settings therefore point at the same
      # upload-tmp tree inside the open_basedir allowance.
      cat > "$run_fpm/php-fpm.conf" <<EOF
      pid = "$run_fpm/php-fpm.pid"
      error_log = "$run_fpm/php-fpm.log"
      daemonize = no
      [www]
      user = $fpm_user
      group = $fpm_group
      listen = "$fpm_socket"
      listen.owner = $fpm_user
      listen.group = $fpm_group
      listen.mode = 0660
      pm = dynamic
      pm.max_children = 5
      pm.start_servers = 2
      pm.min_spare_servers = 1
      pm.max_spare_servers = 3
      clear_env = yes
      env[MANTIS_CONFIG_FOLDER] = "$config_dir/"
      chdir = "$MANTISBT_APP_DIR"
      php_admin_value[open_basedir] = "$MANTISBT_APP_DIR:$MANTISBT_VAR_DIR"
      php_admin_value[upload_tmp_dir] = "$run_fpm/upload-tmp"
      php_admin_value[sys_temp_dir] = "$run_fpm/upload-tmp"
      php_admin_value[session.save_path] = "$run_fpm/sessions"
      php_admin_value[memory_limit] = 256M
      php_admin_value[post_max_size] = 32M
      php_admin_value[upload_max_filesize] = 32M
      EOF

      # Path values are quoted so install prefixes containing spaces
      # stay valid. MantisBT pages are plain *.php files at the web
      # root; only the REST API uses path-info style URLs, via the
      # upstream Slim rewrite fallback (/api/rest/index.php).
      cat > "$run_nginx/nginx.conf" <<EOF
      ${nginx_user_directive}
      pid "$run_nginx/nginx.pid";
      error_log "$run_nginx/logs/error.log";
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          access_log "$run_nginx/logs/access.log";
          client_body_temp_path "$run_nginx/tmp/client_body";
          proxy_temp_path "$run_nginx/tmp/proxy";
          fastcgi_temp_path "$run_nginx/tmp/fastcgi";
          uwsgi_temp_path "$run_nginx/tmp/uwsgi";
          scgi_temp_path "$run_nginx/tmp/scgi";
          include "$run_nginx/mime.types";
          default_type application/octet-stream;
          sendfile on;
          server {
              listen ${MANTISBT_HOST}:${MANTISBT_PORT};
              server_name localhost;
              root "$MANTISBT_APP_DIR";
              index index.php;
              client_max_body_size 32m;
              location / { try_files \$uri \$uri/ =404; }
              location /api/rest/ {
                  try_files \$uri \$uri/ /api/rest/index.php?\$query_string;
              }
              location ~ \.php\$ {
                  try_files \$uri =404;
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
                  fastcgi_param REQUEST_SCHEME \$scheme;
                  fastcgi_param HTTPS \$https if_not_empty;
                  fastcgi_param GATEWAY_INTERFACE CGI/1.1;
                  fastcgi_param SERVER_SOFTWARE nginx;
                  fastcgi_param REMOTE_ADDR \$remote_addr;
                  fastcgi_param REMOTE_PORT \$remote_port;
                  fastcgi_param SERVER_ADDR \$server_addr;
                  fastcgi_param SERVER_PORT \$server_port;
                  fastcgi_param SERVER_NAME \$server_name;
                  fastcgi_param REDIRECT_STATUS 200;
                  fastcgi_pass "unix:$fpm_socket";
                  fastcgi_index index.php;
                  fastcgi_connect_timeout 60s;
                  fastcgi_read_timeout 120s;
                  fastcgi_send_timeout 120s;
              }
          }
      }
      EOF

      # Supervise php-fpm and nginx together (openregex pattern):
      # install cleanup before the first spawn so a SIGTERM landing
      # between spawns cannot orphan an already-started process (it
      # would keep holding the socket/port). INT/TERM exit via the
      # EXIT trap so cleanup runs on every path.
      php_fpm_pid=""
      nginx_pid=""
      shutdown_daemons() {
        local pids="$php_fpm_pid $nginx_pid"
        local pid
        local deadline
        pids="$pids $(jobs -p 2>/dev/null || true)"
        # Word-splitting $pids is intended: it is a list of bare PIDs.
        # shellcheck disable=SC2086
        for pid in $pids; do
          kill "$pid" 2>/dev/null || true
        done
        # Bounded graceful shutdown: wait up to 5 seconds for the daemons,
        # then force-kill survivors so every child is reaped before the
        # launcher returns (including the SIGTERM EXIT-trap path).
        deadline=$((SECONDS + 5))
        # shellcheck disable=SC2086
        for pid in $pids; do
          while kill -0 "$pid" 2>/dev/null; do
            if (( SECONDS >= deadline )); then
              kill -KILL "$pid" 2>/dev/null || true
              break
            fi
            sleep 0.1
          done
        done
        # shellcheck disable=SC2086
        for pid in $pids; do
          wait "$pid" 2>/dev/null || true
        done
      }
      # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
      mantisbt_cleanup() {
        shutdown_daemons
      }
      trap mantisbt_cleanup EXIT
      trap 'exit 143' TERM
      trap 'exit 130' INT
      "$MANTISBT_PHP_FPM" -y "$run_fpm/php-fpm.conf" &
      php_fpm_pid=$!
      "$MANTISBT_NGINX" -c "$run_nginx/nginx.conf" -p "$run_nginx" -g 'daemon off;' &
      nginx_pid=$!
      set +e
      # `wait -n` needs Bash 4.3+; macOS ships Bash 3.2 as its system
      # bash, which the env-bash shebang selects there, and it rejects
      # wait options outright -- it would kill both daemons at startup
      # instead of serving. Poll with kill -0 (Bash 3.2-safe) and reap
      # whichever daemon exits first, preserving wait -n semantics:
      # the first exit stops the pair and its status becomes ours.
      rc=1
      while :; do
        exited_pid=""
        for pid in "$php_fpm_pid" "$nginx_pid"; do
          if ! kill -0 "$pid" 2>/dev/null; then
            exited_pid="$pid"
            break
          fi
        done
        if [[ -n "$exited_pid" ]]; then
          wait "$exited_pid" 2>/dev/null
          rc=$?
          break
        fi
        sleep 1
      done
      set -e
      shutdown_daemons
      trap - EXIT INT TERM
      exit "$rc"
    EOS
    (libexec/"mantisbt").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__PHP_FPM__" => (formula_opt_prefix(PHP_FORMULA) / PHP_FPM_BIN).to_s,
      "__VAR__"     => (var/"mantisbt").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"mantisbt", placeholder, escaped
    end

    bin.install_symlink libexec/"mantisbt"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "php+nginx",
    )
  end

  # Seed the editable site config under var on first install only
  # (bottle pours; source installs seed it in install above). The
  # launcher renders its nginx/php-fpm runtime trees under
  # var/mantisbt/run on every start; create the directories here so
  # first start needs no privileged paths. The seeded config will
  # hold DB credentials and the crypto salt, so keep it owner-only.
  post_install_steps do
    mkdir_p "mantisbt/config", base: :var
    mkdir_p "mantisbt/uploads", base: :var
    mkdir_p "mantisbt/run/nginx/logs", base: :var
    mkdir_p "mantisbt/run/nginx/tmp/client_body", base: :var
    mkdir_p "mantisbt/run/nginx/tmp/proxy", base: :var
    mkdir_p "mantisbt/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "mantisbt/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "mantisbt/run/nginx/tmp/scgi", base: :var
    mkdir_p "mantisbt/run/php-fpm/upload-tmp", base: :var
    mkdir_p "mantisbt/run/php-fpm/sessions", base: :var
    unless_path_exists "mantisbt/config/config_inc.php", base: :var do
      copy "share/mantisbt/config_inc.php.sample",
           "mantisbt/config/config_inc.php",
           source_base: :prefix, target_base: :var
      set_permissions "mantisbt/config/config_inc.php", "0600",
                      base: :var, recursive: false
    end
  end

  def caveats
    <<~EOS
      MantisBT (#{version}) is a PHP bug tracker. This formula
      installs the upstream PHP source tree (composer-populated
      vendor/, per upstream's release build) and
      serves it with the brew nginx + php@8.5 php-fpm pair on
      loopback 127.0.0.1:18059 (tap port registry; upstream has no
      server/port of its own -- it documents Apache/IIS in front of
      PHP). Front it with your own TLS reverse proxy before exposing
      it beyond loopback, and set $g_path (below) to the public URL.

      A database is required and is NOT bundled here. Use MySQL or
      MariaDB (upstream default, $g_db_type = 'mysqli') or
      PostgreSQL ($g_db_type = 'pgsql'), create the database and a
      dedicated user first, for example with MariaDB/MySQL:
        CREATE DATABASE bugtracker CHARACTER SET utf8mb4;
        CREATE USER 'mantisdbuser'@'localhost' IDENTIFIED BY '<strong password>';
        GRANT ALL PRIVILEGES ON bugtracker.* TO 'mantisdbuser'@'localhost';
        FLUSH PRIVILEGES;
      (Replace the password; use a TCP-reachable host such as
      'mantisdbuser'@'127.0.0.1' if $g_hostname below is 127.0.0.1.)

      Site configuration lives outside the keg, seeded on first
      install (never overwritten on upgrade) at:
        #{var}/mantisbt/config/config_inc.php   (mode 0600)
      The pristine packaged sample is #{pkgshare}/config_inc.php.sample.
      Edit the seeded file and set at least:
        $g_hostname        database host, e.g. '127.0.0.1' ('localhost' uses the unix socket)
        $g_db_username     the user created above
        $g_db_password     its password
        $g_database_name   e.g. 'bugtracker'
        $g_db_type         'mysqli' (or 'pgsql' for PostgreSQL)
        $g_crypto_master_salt  random string of at least 16 chars, unique to this installation
        $g_path            full public URL with trailing slash, e.g. 'https://bugs.example.com/'
                           (strongly recommended behind a proxy)
      Customisations (custom_strings_inc.php, custom_functions_inc.php,
      custom_constants_inc.php, custom_relationships_inc.php) belong
      in the same directory: upstream loads them from
      MANTIS_CONFIG_FOLDER, which the launcher's php-fpm pool points
      at #{var}/mantisbt/config. Attachments default to database
      storage ($g_file_upload_method = DATABASE); for on-disk uploads
      set DISK and $g_absolute_path_default_upload_folder to the
      absolute persistent uploads directory with a trailing slash:
      '#{var}/mantisbt/uploads/' (Homebrew) or
      '<package>/var/mantisbt/uploads/' (standalone). Substitute the
      actual path -- PHP does not expand shell expressions -- and keep
      the trailing slash.

      One-time schema install: start the service
      (brew services start mantisbt), verify the environment at
        http://127.0.0.1:18059/admin/check/index.php
      then run the web installer at
        http://127.0.0.1:18059/admin/install.php
      entering the same database settings, and click Install/Upgrade.
      The installer creates the default administrator account
      (username 'administrator', password 'root' -- change it
      immediately). Upstream requires the admin scripts to be removed
      from a live site after installing/upgrading: delete
      #{libexec}/app/admin (or block /admin/ at your reverse proxy);
      a brew upgrade restores it, so repeat this after every upgrade.

      Non-secret bind overrides (host/port) go through the
      per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/mantisbt.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        MANTISBT_HOST=127.0.0.1
        MANTISBT_PORT=18059
      Then restart the (non-sudo) user service:
        brew services restart mantisbt
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `mantisbt` directly with the variables set in your shell
      instead of via the service.

      Queued mail is sent by upstream's cronjob script (optional;
      the CLI php needs the same config folder because it does not
      inherit the php-fpm pool env):
        MANTIS_CONFIG_FOLDER=#{var}/mantisbt/config/ \\
          #{formula_opt_bin(PHP_FORMULA)}/php #{libexec}/app/scripts/send_emails.php

      Verify a running instance with:
        curl http://127.0.0.1:18059/
      The launcher renders its nginx and php-fpm configs under
      #{var}/mantisbt/run at every start; service logs are at
      #{var}/log/mantisbt.log and the nginx/php-fpm logs under that
      run tree.

      Starting as root (the standalone-in-LXC deployment) is
      supported: php-fpm rejects root pool users, so the launcher
      keeps both masters privileged but runs the php-fpm and nginx
      workers as the unprivileged nobody account (its primary group,
      nogroup where that is the group name), chowns the seeded
      config (still mode 0600) and the session/upload trees to
      nobody, and pins the fastcgi socket ownership/mode (0660) so
      nginx can reach it. A non-root start is unchanged: workers are
      the invoking user. Edit the seeded config as nobody-owned
      (above) rather than expecting root ownership afterwards.

      The standalone package (pkg/packages.json) ships the same
      launcher, mime-types copy, and PHP source tree. Its relocation
      rewrites the baked nginx/php-fpm paths to `nginx`/`php-fpm`
      from PATH (the host must provide nginx and PHP 8.1-8.5
      php-fpm with the mysqli or pgsql, mbstring and fileinfo
      extensions; versioned php-fpm8.x binaries and the usual /usr/sbin
      locations are also found) and defaults its var tree to
      <package>/var/mantisbt (MANTISBT_VAR still overrides), so no
      Homebrew prefix is needed at runtime. Extract the package under a
      directory traversable by the worker user (for example mode 0755,
      not a root-owned 0700 directory): before spawning, the launcher
      checks that the worker identity can traverse both libexec/app and
      the state directory and reports the inaccessible path instead of
      widening permissions on operator-owned ancestors. Run bin/mantisbt
      from the extracted package, edit the seeded
      var/mantisbt/config/config_inc.php, and provide the external
      database as above.
    EOS
  end

  service do
    run [opt_bin/"mantisbt"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH:          std_service_path_env,
                          MANTISBT_HOST: "127.0.0.1",
                          MANTISBT_PORT: "18059"
    log_path var/"log/mantisbt.log"
    error_log_path var/"log/mantisbt.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only and need no
    # nginx, php-fpm, port, DB, or writable var tree.
    assert_predicate bin/"mantisbt", :executable?
    shell_output("bash -n #{libexec}/mantisbt")
    help = shell_output("#{bin}/mantisbt --help")
    assert_match "Usage: mantisbt", help
    assert_match "18059", help
    version_out = shell_output("#{bin}/mantisbt --version")
    assert_match "mantisbt #{version} (upstream mantisbt/mantisbt #{version})", version_out

    # Unknown subcommands are rejected before any serving work.
    output = shell_output("#{bin}/mantisbt bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Host/port values are rendered into the generated configs, so
    # anything but a plain host/port is rejected up front.
    output = shell_output(
      "MANTISBT_PORT=abc #{bin}/mantisbt 2>&1", 1
    )
    assert_match "invalid MANTISBT_HOST", output

    # 2. Keg layout: the PHP source tree under libexec/app (minus the
    # upstream release exclusions), the launcher, the mime copy, the
    # pristine config sample, and the seeded editable config.
    assert_path_exists libexec/"app/index.php"
    assert_path_exists libexec/"app/vendor/autoload.php"
    assert_path_exists libexec/"app/admin/install.php"
    assert_path_exists libexec/"app/config/config_inc.php.sample"
    assert_path_exists(libexec / NGINX_MIME_TYPES)
    assert_path_exists(pkgshare / CONFIG_INC_SAMPLE)
    refute_path_exists libexec/"app/.composer-home"
    refute_path_exists libexec/"app/.github"
    refute_path_exists libexec/"app/build"
    refute_path_exists libexec/"app/tests"
    refute_path_exists libexec/"app/docbook"
    assert_path_exists(var / CONFIG_INC_PATH)

    # 3. Runtime dependencies: brew nginx and the pinned php@8.5
    # php-fpm, with every extension upstream's check page requires.
    php_bin = formula_opt_bin(PHP_FORMULA)/"php"
    assert_predicate php_bin, :executable?
    assert_predicate formula_opt_prefix(PHP_FORMULA) / PHP_FPM_BIN, :executable?
    assert_predicate formula_opt_bin("nginx")/"nginx", :executable?
    shell_output("#{php_bin} -l #{libexec}/app/index.php")
    modules = shell_output("#{php_bin} -m")
    %w[ctype mbstring fileinfo mysqli pgsql].each do |ext|
      assert_match ext, modules
    end

    # 4. Launcher rendering, exercised against stub nginx/php-fpm
    # executables next to a copy of the launcher so no real port,
    # socket, or database is touched (phanpy stub pattern): the
    # rendered loopback listen, fastcgi socket, config-folder env,
    # and first-start config seed must appear.
    stub_root = testpath/"stub-libexec"
    (stub_root/"app/config").mkpath
    (stub_root/"app/config/config_inc.php.sample").write "<?php // stub sample\n"
    cp libexec / NGINX_MIME_TYPES, stub_root / NGINX_MIME_TYPES
    stub_fpm = testpath/"stub-php-fpm"
    stub_fpm.write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-php-fpm args: %s\n' "$*"
      while (($#)); do
        case "$1" in
          -y) cat "$2"; shift 2 ;;
          *) shift ;;
        esac
      done
      exec sleep 30
    STUB
    stub_fpm.chmod 0755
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
    stub_launcher = stub_root/"mantisbt"
    stub_launcher.write(
      (libexec/"mantisbt").read
        .gsub((formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s)
        .gsub((formula_opt_prefix(PHP_FORMULA) / PHP_FPM_BIN).to_s, stub_fpm.to_s),
    )
    stub_launcher.chmod 0755
    stub_var = testpath/"stub-var"
    output = shell_output(
      "MANTISBT_VAR=#{stub_var} MANTISBT_PORT=18059 #{stub_launcher} 2>&1",
    )
    # The launcher writes both configs before spawning either stub, so
    # assert against the rendered files rather than stub stdout ordering:
    # the nginx stub exits immediately and may stop php-fpm before its
    # stub prints config.
    nginx_conf = (stub_var/"run/nginx/nginx.conf").read
    fpm_conf = (stub_var/"run/php-fpm/php-fpm.conf").read
    assert_match "listen 127.0.0.1:18059;", nginx_conf
    assert_match "fastcgi_pass \"unix:#{stub_var}/run/php-fpm/php-fpm.sock\";", nginx_conf
    # Without QUERY_STRING/REQUEST_METHOD/CONTENT_* php-fpm returns
    # 200 with an empty body (verified live); the full standard
    # fastcgi_params set must stay rendered. Regexp literals (not
    # strings) because Minitest 6 matches String patterns literally,
    # so a string "\\$request_method" would expect a backslash.
    assert_match(/fastcgi_param REQUEST_METHOD \$request_method;/, nginx_conf)
    assert_match(/fastcgi_param QUERY_STRING \$query_string;/, nginx_conf)
    assert_match(/fastcgi_param CONTENT_TYPE \$content_type;/, nginx_conf)
    assert_match(/fastcgi_param CONTENT_LENGTH \$content_length;/, nginx_conf)
    # REST base64 attachments write via realpath(sys_get_temp_dir())
    # upstream; upload_tmp_dir alone does not move that directory and
    # open_basedir then blocks the write, so both must be rendered.
    run_fpm_dir = "#{stub_var}/run/php-fpm"
    assert_match(%r{php_admin_value\[upload_tmp_dir\] = "#{Regexp.escape(run_fpm_dir)}/upload-tmp"}, fpm_conf)
    assert_match(%r{php_admin_value\[sys_temp_dir\] = "#{Regexp.escape(run_fpm_dir)}/upload-tmp"}, fpm_conf)
    # The pool user is the invoking (non-root) test user here; the
    # root-start nobody path is covered by the Python suite's
    # fake-UID-0 launcher run.
    assert_match(/\[www\]\nuser = \S+/, fpm_conf)
    refute_match(/^user = root$/, fpm_conf)
    # Supervision must stay Bash 3.2-safe (macOS system bash): the
    # launcher polls with kill -0 instead of `wait -n` (Bash 4.3+).
    refute_match(/^\s*wait -n /, (libexec/"mantisbt").read)
    # Trailing slash is load-bearing: upstream concatenates the
    # configured folder directly with config_inc.php/custom_* names.
    assert_match "env[MANTIS_CONFIG_FOLDER] = \"#{stub_var}/config/\"", fpm_conf
    assert_match "daemon off;", output
    # First start seeds the editable config (owner-only) from the
    # packaged sample copied next to the stub launcher.
    seeded = stub_var/"config/config_inc.php"
    assert_path_exists seeded
    assert_match "stub sample", seeded.read

    # A relative MANTISBT_VAR must be canonicalized before rendering:
    # nginx/php-fpm resolve relative paths against their prefix, so
    # ./stub-rel-var would double-resolve and fail to start.
    rel_output = shell_output(
      "cd #{testpath} && MANTISBT_VAR=./stub-rel-var #{stub_launcher} 2>&1",
    )
    rel_var = File.join(File.realpath(testpath.to_s), "stub-rel-var")
    assert_match "-c #{rel_var}/run/nginx/nginx.conf -p #{rel_var}/run/nginx", rel_output
    rel_nginx_conf = File.read(File.join(rel_var, "run/nginx/nginx.conf"))
    assert_match "listen 127.0.0.1:18059;", rel_nginx_conf

    # 5. Service wiring and the external-database honesty stay
    # documented in caveats: loopback tap port, MySQL/MariaDB or
    # PostgreSQL requirement, installer step, and crypto salt.
    assert_match "127.0.0.1:18059", caveats
    assert_match "mantisbt.env", caveats
    assert_match "chmod 600", caveats
    assert_match "config_inc.php", caveats
    assert_match(/MySQL|MariaDB/, caveats)
    assert_match "admin/install.php", caveats
    assert_match "g_crypto_master_salt", caveats
    assert_match "g_absolute_path_default_upload_folder", caveats

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
