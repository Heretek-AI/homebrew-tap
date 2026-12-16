class Itop < Formula
  desc "Web-based IT service management (ITSM) and CMDB platform"
  homepage "https://github.com/Combodo/iTop"
  url "https://github.com/Combodo/iTop/releases/download/3.3.0-1/iTop-3.3.0-1-21956.zip"
  version "3.3.0-1"
  sha256 "c63fe2eded926ea23c5a899d1ef0876527806ffc2eea0ed963b2526e10256661"
  license "AGPL-3.0-only"

  PHP_FORMULA = "php@8.4".freeze
  WEB_INDEX = "web/index.php".freeze
  WEB_SETUP_INDEX = "web/setup/index.php".freeze
  TREE_MARKER = "web/.itop-tree-complete".freeze
  MIME_TYPES_FILE = "nginx-mime.types".freeze
  STAGING_GLOB = ".web-staging-*".freeze
  MATERIALIZED_MSG = "materialized mutable web tree".freeze

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "graphviz"
  depends_on "nginx"
  # iTop 3.3 supports PHP 8.2-8.4 only (upstream compatibility list);
  # Homebrew's default `php` (8.6) is outside that range, so pin the
  # keg-only php@8.4 and address its binaries by absolute opt path.
  depends_on PHP_FORMULA

  # Honest assessment, verified against upstream Combodo/iTop at the
  # pinned release (3.3.0-1, release asset iTop-3.3.0-1-21956.zip):
  # iTop is a PHP ITSM/CMDB web application (AGPLv3), not a single
  # binary. Upstream's GitHub release warning is explicit that the
  # installable package is the attached zip, not the auto-generated
  # source archive, so this formula installs that pinned zip verbatim:
  # a `web/` tree of 12,474 text files (no ELF) staged pristine under
  # libexec/web.
  #
  # It cannot be a self-contained server like pgbackweb/photoview:
  #   * Database: iTop requires an external MySQL 5.7+ or MariaDB
  #     10.6-11.8 server (upstream prefers MariaDB and recommends
  #     against MySQL 8 for performance). No database is bundled and
  #     no credential is baked in; the setup wizard collects the
  #     connection details on first run (see caveats) — the same
  #     external-database posture as pgbackweb (PostgreSQL) and
  #     photoview (PostgreSQL/MySQL).
  #   * PHP runtime: pinned to the keg-only php@8.4 (see above) for
  #     its built-in mysqli/simplexml/soap/zip/mbstring/gd/curl
  #     extensions, which upstream's setup checks require.
  #   * Graphviz: upstream requires the `dot` binary for lifecycle
  #     and impact-analysis graphs; the graphviz formula is a runtime
  #     dependency and its path is entered in the setup wizard.
  #   * Writable app tree: iTop hardcodes its mutable paths inside
  #     the application root (`utils::GetDataPath()` returns
  #     APPROOT.'data/', `GetLogPath()` returns APPROOT.'log/', the
  #     generated config is APPROOT.'conf/production/config-itop.php',
  #     and the compiler writes env-*/ plus installed extensions in
  #     tree). There is no upstream knob to relocate them, so the keg
  #     copy stays pristine and the launcher materializes a mutable
  #     copy of web/ under var/itop/web on first start only (see
  #     caveats for the manual upgrade procedure this implies).
  #
  # Serving follows upstream's documented nginx path (the itophub
  # "iTop and NGINX" page: convert the shipped .htaccess deny rules
  # and split PATH_INFO so /pages/exec.php/... portal URLs work): the
  # launcher renders an nginx config (loopback bind, .htaccess-mirroring
  # deny locations, fastcgi_split_path_info) and a php-fpm pool config
  # (unix socket under var/itop/run; no extra tap port) at every launch
  # and supervises both processes from the one service command.
  #
  # No pkg/packages.json entry by design (yac-reader-library
  # precedent): a standalone tarball would still need host php@8.4,
  # nginx, graphviz and an external MariaDB/MySQL, and relocating the
  # baked opt paths is deferred; the brew bottle is fully functional.

  def install
    # Fail loudly if a future upstream zip changes shape instead of
    # staging an empty or wrong tree into the keg.
    odie "iTop web tree missing index.php" unless (buildpath/WEB_INDEX).exist?
    odie "iTop web tree missing approot.inc.php" unless (buildpath/"web/approot.inc.php").exist?
    odie "iTop setup wizard missing" unless (buildpath/WEB_SETUP_INDEX).exist?

    libexec.install "web"

    # Media types for the rendered nginx config, shipped in the keg
    # (phanpy/mermaid-live-editor pattern) so the launcher does not
    # depend on the nginx formula's etc/nginx/mime.types.
    (libexec/MIME_TYPES_FILE).write <<~MIME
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

    # Self-locating launcher (phanpy/openregex pattern): libexec is
    # derived from the script's own real path, so the same script works
    # from the keg (bin/ symlink) and from a relocated copy. Only the
    # php/php-fpm/nginx paths and the var default are baked below.
    (libexec/"itop").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the itop Homebrew formula. Do not edit.
      set -euo pipefail

      ITOP_VERSION="__VERSION__"
      ITOP_PHP="__PHP__"
      ITOP_PHP_FPM="__PHP_FPM__"
      ITOP_NGINX="__NGINX__"
      ITOP_VAR_DEFAULT="__VAR__"

      itop_usage() {
        cat <<'USAGE'
      Usage: itop

      Serves iTop (upstream Combodo/iTop, PHP ITSM/CMDB) with nginx +
      php-fpm in the foreground. iTop requires PHP 8.2-8.4 (this
      formula pins Homebrew php@8.4), Graphviz, and an external
      MariaDB 10.6-11.8 / MySQL 5.7+ database that is not bundled;
      first start materializes a mutable copy of the web tree under
      the var directory below, then the setup wizard at
      http://127.0.0.1:18050/setup/ collects the database details.

      Binds ITOP_HOST/ITOP_PORT (defaults 127.0.0.1/18050). The
      mutable web tree lives at $ITOP_VAR/web (default var/itop/web);
      rendered nginx/php-fpm configs and logs under $ITOP_VAR/run.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          itop_usage
          exit 0
          ;;
        --version)
          printf 'itop %s (upstream Combodo/iTop %s)\n' \
            "$ITOP_VERSION" "$ITOP_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'itop: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from a relocated copy.
      ITOP_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      ITOP_VAR="${ITOP_VAR:-$ITOP_VAR_DEFAULT}"
      ITOP_PORT="${ITOP_PORT:-18050}"
      ITOP_HOST="${ITOP_HOST:-127.0.0.1}"
      # These values are rendered into the generated nginx.conf below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$ITOP_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$ITOP_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'itop: error: invalid ITOP_HOST/ITOP_PORT\n' >&2
        exit 1
      fi

      # iTop 3.3 supports PHP 8.2-8.4 and requires these extensions
      # (upstream setup checks); refuse anything else up front instead
      # of dying inside the setup wizard.
      ITOP_PHP_VERSION="$("$ITOP_PHP" -r 'echo PHP_VERSION;' 2>/dev/null || true)"
      case "$ITOP_PHP_VERSION" in
        8.2.*|8.3.*|8.4.*) ;;
        *)
          printf 'itop: error: requires PHP 8.2-8.4 (upstream iTop %s supported range); found %s (%s).\n' \
            "$ITOP_VERSION" "${ITOP_PHP_VERSION:-none}" "$ITOP_PHP" >&2
          exit 1
          ;;
      esac
      # Capture the module list once and match whole lines in the shell:
      # piping `php -m` into `grep -q` under `set -o pipefail` is
      # unreliable because grep exits on its first match while php is
      # still streaming the list, so the SIGPIPE'd php makes the whole
      # pipeline report failure — which flagged the present mysqli
      # extension as missing on the macOS bottle runner (the brew test
      # module assertion proves the same binary lists it).
      if ! itop_php_mods="$("$ITOP_PHP" -m 2>/dev/null | tr '[:upper:]' '[:lower:]')"; then
        printf 'itop: error: cannot list PHP extensions (%s).\n' \
          "$ITOP_PHP" >&2
        exit 1
      fi
      for itop_ext in mysqli simplexml soap zip mbstring gd curl; do
        case $'\n'"$itop_php_mods"$'\n' in
          *$'\n'"$itop_ext"$'\n'*) ;;
          *)
            printf 'itop: error: required PHP extension missing: %s (%s).\n' \
              "$itop_ext" "$ITOP_PHP" >&2
            exit 1
            ;;
        esac
      done

      # Materialize the mutable web tree on first start only. iTop
      # hardcodes conf/production/, data/, log/, env-*/ and
      # extensions/ relative to its application root, so the pristine
      # keg copy under libexec/web cannot serve directly; after the
      # first copy the var tree is the live installation (config,
      # compiled datamodel, attachments, logs) and is never overwritten
      # here. Upgrades replace this tree manually (see caveats).
      # completion is recorded only after the copy succeeds: an
      # interrupted copy must never look initialized, or the next
      # start would serve a truncated tree. Copy to a staging sibling
      # (same filesystem, so publish is an atomic rename) and stamp
      # the completion marker inside the staging tree after the copy
      # returns; the rename then publishes tree and marker together,
      # closing the interruption window between rename and marker
      # write (a marker-less live tree would refuse recovery). The
      # live tree is never overwritten once initialized. Upgrades
      # replace this tree manually (see caveats).
      itop_web_src="$ITOP_LIBEXEC/web"
      itop_web_root="$ITOP_VAR/web"
      itop_web_marker="$itop_web_root/.itop-tree-complete"
      # Staging cleanup is registered before the staging directory is
      # created: a signal landing mid-copy (before the supervisor's
      # traps exist) must not leave a PID-specific .web-staging-* copy
      # behind for a later successful start to retain. The reference is
      # cleared once the staging tree is published, making the cleanup
      # a no-op afterwards.
      itop_web_staging=""
      itop_lock_path="$ITOP_VAR/.web-init.lock"
      itop_reap_path="$ITOP_VAR/.web-init.reap"
      itop_lock_held=0
      # Initialization lock: two launchers sharing a fresh ITOP_VAR must
      # not race the readiness check, stale-staging sweep, or publish
      # (an unlocked sweep could delete the other launcher's active
      # staging directory between its copy and marker write). The lock
      # is a symlink whose target is the owner PID: ln -s creation is
      # atomic, and a dead owner (kill -0 fails) marks an orphaned lock
      # that a waiter may reap. Reaping goes through a second symlink
      # so one waiter re-reads the PID under it and never unlinks a
      # live launcher's freshly acquired lock. Symlinks rather than
      # flock keep the launcher portable to macOS, which ships no
      # flock utility.
      itop_lock_release() {
        if (( itop_lock_held )); then
          if [[ "$(readlink "$itop_lock_path" 2>/dev/null || true)" == "$$" ]]; then
            rm -f "$itop_lock_path"
          fi
          itop_lock_held=0
        fi
      }
      itop_lock_acquire() {
        local holder reaper
        while ! ln -s "$$" "$itop_lock_path" 2>/dev/null; do
          holder="$(readlink "$itop_lock_path" 2>/dev/null || true)"
          # Vanished between ln and readlink: retry immediately.
          if [[ -z "$holder" ]]; then
            continue
          fi
          if kill -0 "$holder" 2>/dev/null; then
            sleep 0.1
            continue
          fi
          if ln -s "$$" "$itop_reap_path" 2>/dev/null; then
            holder="$(readlink "$itop_lock_path" 2>/dev/null || true)"
            if [[ -n "$holder" ]] && ! kill -0 "$holder" 2>/dev/null; then
              rm -f "$itop_lock_path"
            fi
            rm -f "$itop_reap_path"
          else
            reaper="$(readlink "$itop_reap_path" 2>/dev/null || true)"
            if [[ -n "$reaper" ]] && ! kill -0 "$reaper" 2>/dev/null; then
              rm -f "$itop_reap_path"
            else
              sleep 0.1
            fi
          fi
        done
        itop_lock_held=1
      }
      # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
      itop_staging_cleanup() {
        if [[ -n "$itop_web_staging" ]]; then
          rm -rf "$itop_web_staging"
        fi
        itop_lock_release
      }
      trap itop_staging_cleanup EXIT
      trap 'exit 143' TERM
      trap 'exit 130' INT
      mkdir -p "$ITOP_VAR"
      itop_lock_acquire
      # Recheck the marker under the lock: a concurrent launcher may
      # have completed initialization while this one waited.
      if [[ ! -f "$itop_web_marker" ]]; then
        if [[ -e "$itop_web_root" ]]; then
          printf 'itop: error: %s exists but has no completion marker; refusing to overwrite a partial iTop tree (back it up or remove it first).\n' \
            "$itop_web_root" >&2
          exit 1
        fi
        # The init lock is held, so no staging sibling can belong to a
        # live launcher: any left is an orphan from an interrupted or
        # killed launch (its PID would never clean up after itself).
        for itop_stale in "$ITOP_VAR"/.web-staging-*; do
          [[ -e "$itop_stale" ]] && rm -rf "$itop_stale"
        done
        itop_web_staging="$ITOP_VAR/.web-staging-$$"
        rm -rf "$itop_web_staging"
        cp -a "$itop_web_src" "$itop_web_staging" \
          && : > "$itop_web_staging/.itop-tree-complete" \
          && mv "$itop_web_staging" "$itop_web_root"
        itop_cp_rc=$?
        if (( itop_cp_rc != 0 )); then
          rm -rf "$itop_web_staging"
          itop_web_staging=""
          printf 'itop: error: failed to materialize mutable web tree (cp/mv exited %s).\n' \
            "$itop_cp_rc" >&2
          exit "$itop_cp_rc"
        fi
        itop_web_staging=""
        printf 'itop: materialized mutable web tree at %s (first start)\n' \
          "$itop_web_root"
      fi
      itop_lock_release
      mkdir -p "$itop_web_root/conf/production" "$itop_web_root/data" \
        "$itop_web_root/log" "$itop_web_root/extensions"
      # The setup wizard writes conf/production/config-itop.php holding
      # the database password: that directory must not stay group- or
      # world-accessible under a normal umask (022 gives 755), or every
      # local user could reach a chmod-400 file inside it via the
      # searchable path. Owner-only on the directory preserves wizard
      # and php-fpm access (same user) while closing the traversal.
      # The same applies to data/: iTop's manual backup writes a
      # .tar.gz under data/backups/manual/ that includes a temporary
      # copy of config-itop.php (and hence the database password), and
      # that archive is created with the process umask, so a
      # group/world-searchable data/ would expose it even after the
      # chmod 400 on conf/production is applied.
      chmod 700 "$itop_web_root/conf/production" "$itop_web_root/data"
      # Canonicalize before rendering configs: nginx resolves a
      # relative -c filename against the -p prefix, and a relative
      # ITOP_VAR would otherwise break both the web root and run dir.
      itop_web_root="$(cd "$itop_web_root" && pwd -P)"
      run_dir="$ITOP_VAR/run"
      mkdir -p "$run_dir/nginx/logs" "$run_dir/nginx/tmp/client_body" \
        "$run_dir/nginx/tmp/proxy" "$run_dir/nginx/tmp/fastcgi" \
        "$run_dir/nginx/tmp/uwsgi" "$run_dir/nginx/tmp/scgi" \
        "$run_dir/logs"
      # The php-fpm socket lives directly under run/: a searchable
      # run/ plus a group-readable socket would let another member of
      # the service group connect to php-fpm straight past nginx (and
      # its deny rules), submitting SCRIPT_FILENAME for an
      # attacker-readable .php file executed as the service user.
      # Owner-only on both closes that path; nginx and php-fpm run as
      # the same UID, so neither loses access.
      chmod 700 "$run_dir"
      run_dir="$(cd "$run_dir" && pwd -P)"

      itop_user="$(id -un)"
      itop_group="$(id -gn)"

      cp "$ITOP_LIBEXEC/nginx-mime.types" "$run_dir/nginx/mime.types"

      # Rendered on every launch from the current env, so host/port
      # overrides take effect on the next (re)start. Deny locations
      # mirror the .htaccess files shipped in the iTop zip (conf/,
      # data/, log/ fully denied; datamodels/, extensions/, lib/ and
      # node_modules/ static-only because their PHP/XML must not be
      # web-accessible; compiler-generated env-*/ denied except for
      # existing static theme assets the running UI links); the deny
      # and PHP-handler matches are case-insensitive because the
      # default macOS filesystem is, so /CONF/.../config-itop.PHP
      # cannot slip past them into the static handler. The PATH_INFO
      # split follows upstream's NGINX guidance for the enhanced
      # portal's /pages/exec.php/... URLs. Path values are
      # quoted so install prefixes containing spaces stay valid; the
      # fastcgi_pass socket address is quoted as a whole for the same
      # reason (an ITOP_VAR with a space would otherwise split it into
      # two nginx arguments).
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
              listen ${ITOP_HOST}:${ITOP_PORT};
              server_name localhost;
              root "$itop_web_root";
              index index.php;
              location ~* ^/(conf|data|log)/ { return 404; }
              # Compiled env-*/ trees contain generated PHP (datamodel,
              # dictionaries) that must never be served, but the running
              # UI links compiled static theme assets under
              # env-production/ (branding/themes/fullmoon/main.css):
              # serve existing static files, deny everything else
              # (notably PHP) below env-*/.
              location ~* ^/env-[^/]+/.+\.(css|scss|js|map|png|bmp|gif|jpe?g|svg|tiff|woff2?|ttf|eot|ico|avif|html)$ { try_files \$uri =404; }
              location ~* ^/env-[^/]+/ { return 404; }
              location ~* ^/setup/unattended-install/ { return 404; }
              location ~* ^/setup/permissions-test-folder/ { return 404; }
              location ~ ^/(datamodels|extensions)/.*\.(css|scss|js|map|png|bmp|gif|jpe?g|svg|tiff|woff2?|ttf|eot|html)$ { try_files \$uri =404; }
              location ~ ^/(lib|node_modules)/.*\.(css|scss|js|map|png|bmp|gif|jpe?g|svg|tiff|woff2?|ttf|eot)$ { try_files \$uri =404; }
              location ~* ^/(datamodels|extensions|lib|node_modules)/ { return 404; }
              location ~* ^(.+\.php)(/|$) {
                  fastcgi_split_path_info ^(.+\.php)(/.*)$;
                  fastcgi_pass "unix:$run_dir/php-fpm.sock";
                  fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
                  fastcgi_param PATH_INFO \$fastcgi_path_info;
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
              location / { try_files \$uri \$uri/ =404; }
          }
      }
      EOF

      # One php-fpm pool on a unix socket under the run dir (no extra
      # tap-facing port). limit_extensions keeps php-fpm from executing
      # the non-PHP files the deny locations above also hide.
      cat > "$run_dir/php-fpm.conf" <<EOF
      pid = "$run_dir/php-fpm.pid"
      error_log = "$run_dir/logs/php-fpm.log"
      daemonize = no
      [itop]
      user = $itop_user
      group = $itop_group
      listen = $run_dir/php-fpm.sock
      listen.owner = $itop_user
      listen.group = $itop_group
      listen.mode = 0600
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
      EOF

      # Supervise both processes from this one command (openregex
      # pattern): cleanup is installed before the first spawn so a
      # signal landing between spawns cannot orphan the other process
      # holding the port/socket, and the exit status is whichever
      # process died first. `wait -n` is NOT used: macOS ships bash
      # 3.2, which has no `wait -n` ("wait: -n: invalid option",
      # exit 2), so poll with a zombie-aware liveness check instead.
      php_fpm_pid=""
      nginx_pid=""
      # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
      itop_cleanup() {
        local pid
        local job_pids
        itop_staging_cleanup
        job_pids="$(jobs -p)"
        # Word-splitting $job_pids is intended: it is a
        # newline-separated list of bare PIDs.
        # shellcheck disable=SC2086
        for pid in "$php_fpm_pid" "$nginx_pid" $job_pids; do
          [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
        done
      }
      # True when a supervised child is gone or is a zombie awaiting
      # reap: `kill -0` alone still succeeds on zombies, so a plain
      # kill-probe loop would sleep forever on an exited child.
      # `ps -p pid -o stat=` prints empty when reaped and a state
      # containing Z for zombies on both BSD (macOS) and procps ps.
      itop_dead() {
        local st
        st="$(ps -p "$1" -o stat= 2>/dev/null || true)"
        [[ -z "$st" || "$st" == *Z* ]]
      }
      trap itop_cleanup EXIT
      trap 'exit 143' TERM
      trap 'exit 130' INT

      "$ITOP_PHP_FPM" -y "$run_dir/php-fpm.conf" &
      php_fpm_pid=$!
      "$ITOP_NGINX" -c "$run_dir/nginx/nginx.conf" -p "$run_dir/nginx" -g 'daemon off;' &
      nginx_pid=$!

      set +e
      rc=1
      while :; do
        if itop_dead "$php_fpm_pid"; then
          wait "$php_fpm_pid" 2>/dev/null
          rc=$?
          break
        fi
        if itop_dead "$nginx_pid"; then
          wait "$nginx_pid" 2>/dev/null
          rc=$?
          break
        fi
        sleep 1
      done
      set -e
      kill "$php_fpm_pid" "$nginx_pid" 2>/dev/null || true
      wait "$php_fpm_pid" 2>/dev/null || true
      wait "$nginx_pid" 2>/dev/null || true
      trap - EXIT INT TERM
      exit "$rc"
    EOS
    (libexec/"itop").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PHP__"     => (formula_opt_bin(PHP_FORMULA)/"php").to_s,
      "__PHP_FPM__" => (formula_opt_prefix(PHP_FORMULA)/"sbin/php-fpm").to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"itop").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"itop", placeholder, escaped
    end

    bin.install_symlink libexec/"itop"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "php+nginx",
    )
  end

  # The launcher renders nginx/php-fpm configs and logs under
  # var/itop/run on every start and materializes the mutable web tree
  # at var/itop/web on first start; create the run directories at
  # install time so first start needs no privileged paths.
  post_install_steps do
    mkdir_p "itop/run/logs", base: :var
    mkdir_p "itop/run/nginx/logs", base: :var
    mkdir_p "itop/run/nginx/tmp/client_body", base: :var
    mkdir_p "itop/run/nginx/tmp/proxy", base: :var
    mkdir_p "itop/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "itop/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "itop/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      iTop (Combodo/iTop #{version}) is a PHP IT service management
      and CMDB web application (helpdesk, incidents/changes, service
      and contract management, impact analysis). This formula
      installs upstream's pinned release zip (its installable
      package, not the GitHub source archive) as a pristine copy
      under #{libexec}/web and serves it with the brew nginx +
      php-fpm (pinned #{PHP_FORMULA}) on loopback 127.0.0.1:18050; the
      php-fpm pool listens on a unix socket under
      #{var}/itop/run, not on a tap port. Front the loopback port
      with your own TLS reverse proxy before exposing iTop beyond
      this host, and follow upstream's "Secure your iTop" hardening
      guidance for the proxied installation.

      A database is required and is NOT bundled: upstream iTop 3.3
      supports MySQL 5.7+ and MariaDB 10.6-11.8, prefers MariaDB,
      and recommends against MySQL 8 (removed query cache). Provide
      one first, for example with versioned Homebrew MariaDB 11.8
      (Homebrew's unversioned `mariadb` is now 13.x, outside the
      supported range; `mariadb@11.8` is keg-only, so start it by
      full name and reach its client by full path):

        brew install mariadb@11.8
        brew services start mariadb@11.8

      or with your distribution's MariaDB/MySQL server. Create an
      empty database and a dedicated user for iTop (choose the
      password; it is never stored by this formula yet). A fresh
      Homebrew mariadb@11.8 install initializes root@localhost with
      unix_socket authentication and an invalid password, plus an
      all-privilege socket-authenticated account for the installing
      OS user, so log in as that user with no -u/-p (plain `mariadb`
      defaults to the OS login name; `root` would need sudo). On an
      existing server whose root has a password, use `-u root -p`
      instead. The password must not travel in a command-line argument
      (visible to other local users via the process list, and mangled
      by shell expansion): feed the statements on stdin with a quoted
      heredoc so characters like `$` survive verbatim, and keep them
      out of the client history file for the session (mariadb writes
      history unless MYSQL_HISTFILE points at /dev/null):

        export MYSQL_HISTFILE=/dev/null
        $(brew --prefix mariadb@11.8)/bin/mariadb <<'EOSQL'
        CREATE DATABASE itop CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
        CREATE USER 'itop'@'127.0.0.1' IDENTIFIED BY '<strong password>';
        GRANT ALL PRIVILEGES ON itop.* TO 'itop'@'127.0.0.1';
        FLUSH PRIVILEGES;
      EOSQL

      iTop's own backup feature shells out to mysqldump from the
      database server/client installation; if it is not on the
      service PATH, set the mysql_bindir parameter in the iTop
      configuration file below to its directory.

      Start the service; on first start the launcher materializes a
      mutable copy of the web tree at #{var}/itop/web (iTop hardcodes
      conf/production/, data/, log/, env-*/ and extensions/ inside
      its application root, so the keg copy itself must stay
      pristine), then complete the bundled setup wizard:

        brew services start itop
        # open http://127.0.0.1:18050/ (redirects to the setup wizard)
        curl -sI http://127.0.0.1:18050/

      In the wizard, enter 127.0.0.1 as the database server (not
      localhost, which makes PHP's mysqli connect over the Unix socket
      and miss the 'itop'@'127.0.0.1' account created above), port,
      database, user and password created above, the administrator
      account, and the Graphviz binary path
      #{HOMEBREW_PREFIX}/opt/graphviz/bin/dot (graphviz is a runtime
      dependency; lifecycle/impact graphs need it). The wizard
      writes #{var}/itop/web/conf/production/config-itop.php
      containing the database password: iTop expects that file
      read-only in steady state, so after setup run
        chmod 400 #{var}/itop/web/conf/production/config-itop.php
      (owner-read only: php-fpm runs as the same user, so
      application access is preserved while other local users
      cannot read the password) and make it writable again only
      for a setup/upgrade run.

      Upgrades are manual: `brew upgrade itop` updates only the
      pristine keg copy, never the live tree. The pinned upgrade
      wizard rejects an existing configuration it cannot write, so
      stop the service, back up #{var}/itop/web, replace its code
      with #{libexec}/web preserving conf/, data/, log/, extensions/,
      env-*/ (and .itop-tree-complete, the launcher's completion
      marker: without it the launcher refuses the replaced tree and
      the upgrade wizard never becomes reachable), restore write
      access to the existing configuration
        chmod u+w #{var}/itop/web/conf/production/config-itop.php
      restart, and run the upgrade wizard at
      http://127.0.0.1:18050/setup/ (see upstream's install/upgrade
      documentation for the current version); restrict the
      configuration again with `chmod 400` afterward.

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
        env_file="$config_home/services/itop.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        ITOP_HOST=127.0.0.1
        ITOP_PORT=18050
      Then restart the (non-sudo) user service:
        brew services restart itop
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `itop` directly with the variables set in your shell instead
      of via the service. Database credentials never go in this
      file; the wizard stores them in the chmod 400 config above.

      Service logs are at #{var}/log/itop.log; nginx access/error
      logs and php-fpm/php error logs render under
      #{var}/itop/run/logs and #{var}/itop/run/nginx/logs at every
      start. There is no standalone tarball for itop yet (see the
      formula comment): the host would still need #{PHP_FORMULA}, nginx,
      graphviz and an external MariaDB/MySQL.
    EOS
  end

  service do
    run [opt_bin/"itop"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH:      std_service_path_env,
                          ITOP_HOST: "127.0.0.1",
                          ITOP_PORT: "18050"
    log_path var/"log/itop.log"
    error_log_path var/"log/itop.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only (no PHP, nginx,
    # port, database, or writable var tree needed).
    assert_predicate bin/"itop", :executable?
    shell_output("bash -n #{libexec}/itop")
    help = shell_output("#{bin}/itop --help")
    assert_match "Usage: itop", help
    assert_match "18050", help
    assert_match "MariaDB", help
    version_out = shell_output("#{bin}/itop --version")
    assert_match "itop #{version} (upstream Combodo/iTop #{version})", version_out

    # Unknown subcommands and non-numeric ports are rejected before
    # any PHP/nginx/materialization work.
    output = shell_output("#{bin}/itop bogus 2>&1", 2)
    assert_match "unknown command: bogus", output
    output = shell_output("ITOP_PORT=abc #{bin}/itop 2>&1", 1)
    assert_match "invalid ITOP_HOST/ITOP_PORT", output

    # 2. Keg layout: the pristine upstream web tree (release zip),
    # mime-types copy, and no unreplaced launcher placeholders.
    assert_path_exists libexec/WEB_INDEX
    assert_path_exists libexec/"web/approot.inc.php"
    assert_path_exists libexec/WEB_SETUP_INDEX
    assert_path_exists libexec/"web/pages/UI.php"
    assert_path_exists libexec/MIME_TYPES_FILE
    refute_empty Dir[libexec/"web/datamodels/**/*.xml"]
    refute_match(/__PHP_FPM__|__NGINX__|__VERSION__/, (libexec/"itop").read)
    # The launcher must stay bash-3.2 compatible (macOS /bin/bash has
    # no `wait -n`): the macOS bottle failed with "wait: -n: invalid
    # option", exit 2, at the stub exercise below. This guard fails on
    # any platform if a `wait -n` invocation (not mere prose) ever
    # returns to the launcher.
    refute_match(/wait -n ["$]/, (libexec/"itop").read)

    # The pinned php@8.4 must parse the app entrypoints and carry the
    # extensions upstream's setup requires.
    php_bin = formula_opt_bin(PHP_FORMULA)/"php"
    assert_path_exists php_bin
    out = shell_output("#{php_bin} -l #{libexec}/#{WEB_INDEX}")
    assert_match "No syntax errors", out
    mods = shell_output("#{php_bin} -m").downcase
    %w[
      mysqli simplexml soap zip mbstring gd curl
    ].each do |ext|
      assert_includes mods.split("\n").map(&:strip), ext
    end

    # 3. Launcher rendering and first-start materialization, exercised
    # against stub php-fpm/nginx binaries next to a minimal stub web
    # tree so no real port, database, or keg tree is touched
    # (phanpy/openregex stub pattern): the rendered loopback listen,
    # unix-socket fastcgi_pass, .htaccess-mirroring deny for conf/,
    # PATH_INFO split, and the copied web tree must appear.
    stub_root = testpath/"stub-libexec"
    (stub_root/"web/setup").mkpath
    (stub_root/"web/pages").mkpath
    (stub_root/WEB_INDEX).write "<?php // stub\n"
    (stub_root/WEB_SETUP_INDEX).write "<?php // stub\n"
    cp libexec/MIME_TYPES_FILE, stub_root/MIME_TYPES_FILE
    # Rendezvous directory for the stubs below: keyed on the launcher
    # PID ($PPID, shared by both stubs of one run), so no per-run
    # reset is needed across the repeated launcher exercises.
    stub_sync = testpath/"stub-sync"
    stub_sync.mkpath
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
      # Signal printing is done and wait for the sibling stub before
      # exiting: without this the supervisor can observe this stub's
      # exit and kill nginx before nginx prints, dropping its output.
      # The wait is capped (200 x 0.05s): if the sibling never arrives
      # (crashed before signaling), this stub still exits so the
      # supervisor observes the failure instead of hanging the test.
      if [[ -n "${STUB_SYNC_DIR:-}" ]]; then
        itop_stub_barrier="$STUB_SYNC_DIR/barrier-$PPID"
        echo done >> "$itop_stub_barrier"
        for ((i = 0; i < 200; i++)); do
          (( $(wc -l < "$itop_stub_barrier") >= 2 )) && break
          sleep 0.05
        done
      fi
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
      # Same rendezvous as the php-fpm stub: both stubs finish
      # printing before either exits (capped wait as above, so a
      # crashed sibling cannot hang the test).
      if [[ -n "${STUB_SYNC_DIR:-}" ]]; then
        itop_stub_barrier="$STUB_SYNC_DIR/barrier-$PPID"
        echo done >> "$itop_stub_barrier"
        for ((i = 0; i < 200; i++)); do
          (( $(wc -l < "$itop_stub_barrier") >= 2 )) && break
          sleep 0.05
        done
      fi
    STUB
    stub_nginx.chmod 0755
    stub_launcher = stub_root/"itop"
    stub_launcher.write(
      (libexec/"itop").read
        .gsub((formula_opt_prefix(PHP_FORMULA)/"sbin/php-fpm").to_s, stub_php_fpm.to_s)
        .gsub((formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s),
    )
    stub_launcher.chmod 0755
    stub_var = testpath/"stub-var"
    # Every stub-launcher exercise below carries the rendezvous dir so
    # both stubs finish printing before either exits (see above).
    sync_env = "STUB_SYNC_DIR=#{stub_sync}"
    # Run the first exercise under a permissive umask so the
    # owner-only assertions below prove the launcher hardens the
    # modes itself (mkdir alone would leave 755/644 at umask 022).
    output = shell_output(
      "umask 022 && ITOP_VAR=#{stub_var} #{sync_env} ITOP_PORT=18050 #{stub_launcher} 2>&1",
    )
    assert_match MATERIALIZED_MSG, output
    assert_match "listen 127.0.0.1:18050;", output
    assert_match 'fastcgi_pass "unix:', output
    assert_match 'php-fpm.sock";', output
    # Protected paths and the PHP handler match case-insensitively:
    # on a case-insensitive macOS filesystem /CONF/.../config-itop.PHP
    # must hit the deny/PHP rules, not the static handler.
    assert_match "location ~* ^/(conf|data|log)/", output
    assert_match 'location ~* ^(.+\.php)(/|$)', output
    # Compiled static theme assets below env-*/ (e.g. the
    # env-production fullmoon main.css the UI links) are served when
    # present, while compiled PHP stays denied: the static allowlist
    # precedes the env deny and its extension class excludes php.
    assert_match "location ~* ^/env-[^/]+/.+\\.", output
    allowlist_at = output.index("location ~* ^/env-[^/]+/.+")
    deny_at = output.index("location ~* ^/env-[^/]+/ { return 404; }")
    assert allowlist_at && deny_at && allowlist_at < deny_at,
      "env static allowlist must precede the env deny"
    env_allowlist = output.lines.grep(%r{location ~\* \^/env-}).first.to_s
    assert_includes env_allowlist, "css"
    refute_includes env_allowlist, "php"
    assert_match "location ~* ^/(datamodels|extensions|lib|node_modules)/", output
    assert_match "fastcgi_split_path_info", output
    assert_match "security.limit_extensions = .php", output
    # First start copied the stub web tree into the var location
    # (with its completion marker) and created the directories the
    # setup wizard writes into.
    assert_path_exists stub_var/TREE_MARKER
    assert_path_exists stub_var/WEB_INDEX
    assert_path_exists stub_var/WEB_SETUP_INDEX
    assert_predicate stub_var/"web/conf/production", :directory?
    assert_predicate stub_var/"web/data", :directory?
    # The DB-password config directory is owner-only even under a
    # permissive umask, so a chmod-400 config inside it stays private.
    assert_equal 0700, (stub_var/"web/conf/production").stat.mode & 0777
    # data/ is owner-only as well: iTop's manual backup writes archives
    # under data/backups/manual/ containing a copy of config-itop.php
    # (the database password), created with the process umask.
    assert_equal 0700, (stub_var/"web/data").stat.mode & 0777
    # The php-fpm socket and its run dir are owner-only even under a
    # permissive umask: another member of the service group must not
    # reach php-fpm past nginx. The stub run exercises the real
    # launcher code path (mkdir + chmod), so assert the on-disk modes
    # rather than the rendered listen.mode line alone.
    assert_equal 0700, (stub_var/"run").stat.mode & 0777
    assert_match "listen.mode = 0600", output

    # A relative ITOP_VAR must be canonicalized before nginx sees it:
    # nginx resolves a relative -c filename against the -p prefix, so
    # ./stub-rel-var would look for <run_dir>./stub-rel-var/run/... .
    rel_output = shell_output(
      "cd #{testpath} && ITOP_VAR=./stub-rel-var #{sync_env} #{stub_launcher} 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18050;", rel_output

    # A var path containing a space must keep the fastcgi_pass socket
    # address a single quoted nginx argument, not split it in two.
    spaced_var = testpath/"stub spaced var"
    spaced_output = shell_output(
      %Q(ITOP_VAR="#{spaced_var}" #{sync_env} #{stub_launcher} 2>&1),
    )
    assert_match(
      %r{fastcgi_pass "unix:.*/stub spaced var/run/php-fpm\.sock";},
      spaced_output,
    )
    assert_path_exists spaced_var/TREE_MARKER

    # A partial pre-existing web tree (no completion marker) is
    # refused rather than overwritten, and a failed copy never leaves
    # a marker behind: removing the marker makes the next start retry
    # the staged copy instead of serving the truncated tree.
    (stub_var/TREE_MARKER).unlink
    output = shell_output(
      "ITOP_VAR=#{stub_var} #{sync_env} #{stub_launcher} 2>&1", 1
    )
    assert_match "refusing to overwrite a partial iTop tree", output
    # Retry succeeds once the partial tree is removed: the staged copy
    # publishes a fresh tree with its completion marker.
    rm_r stub_var/"web"
    retry_output = shell_output(
      "ITOP_VAR=#{stub_var} #{sync_env} #{stub_launcher} 2>&1",
    )
    assert_match MATERIALIZED_MSG, retry_output
    assert_path_exists stub_var/TREE_MARKER
    assert_path_exists stub_var/WEB_INDEX

    # An interruption after the marker write but before publication
    # leaves a marked staging sibling and no live tree: the next start
    # replaces the stale staging and still publishes a marked tree
    # (the marker travels with the atomic rename, so a marker-less
    # live tree can never be published).
    interrupted_var = testpath/"stub-interrupted-var"
    (interrupted_var/".web-staging-99999").mkpath
    (interrupted_var/".web-staging-99999/.itop-tree-complete").write ""
    interrupted_output = shell_output(
      "ITOP_VAR=#{interrupted_var} #{sync_env} ITOP_PORT=18050 #{stub_launcher} 2>&1",
    )
    assert_match MATERIALIZED_MSG, interrupted_output
    assert_path_exists interrupted_var/TREE_MARKER
    assert_path_exists interrupted_var/WEB_INDEX
    # Recovery also sweeps the stale staging sibling left by the
    # simulated crash, so no old .web-staging-* copy is retained.
    assert_empty Dir[interrupted_var/STAGING_GLOB]

    # A SIGTERM landing mid-copy (before publication, while the
    # supervisor traps do not exist yet) must remove the PID-specific
    # staging directory rather than leaving it behind for a later
    # successful recovery to retain.
    early_term_var = testpath/"stub-early-term-var"
    killer_bin = testpath/"stub-killer-bin"
    killer_bin.mkpath
    killer_cp = killer_bin/"cp"
    killer_cp.write <<~CP
      #!/usr/bin/env bash
      # Create the staging destination, signal the launcher waiting on
      # this foreground cp, then exit 0 so its pending TERM trap runs
      # before the marker write and publication.
      for arg in "$@"; do dest="$arg"; done
      mkdir -p "$dest"
      : > "$dest/.slow-cp-started"
      kill -TERM "$PPID"
      exit 0
    CP
    killer_cp.chmod 0755
    early_script = <<~SH
      PATH="#{killer_bin}:#{ENV.fetch("PATH", "")}" ITOP_VAR="#{early_term_var}" \
        #{sync_env} ITOP_PORT=18050 #{stub_launcher} >/dev/null 2>&1 &
      launcher_pid=$!
      for i in $(seq 1 100); do
        ls "#{early_term_var}"/.web-staging-*/.slow-cp-started >/dev/null 2>&1 && break
        sleep 0.05
      done
      wait "$launcher_pid"
      rc=$?
      echo "launcher-exit=$rc"
      exit 0
    SH
    early_output = shell_output(early_script)
    assert_match "launcher-exit=143", early_output
    assert_empty Dir[early_term_var/STAGING_GLOB]
    refute_path_exists early_term_var/"web"
    # The next start recovers normally and leaves no old staging tree.
    early_recovery = shell_output(
      "ITOP_VAR=#{early_term_var} #{sync_env} ITOP_PORT=18050 #{stub_launcher} 2>&1",
    )
    assert_match MATERIALIZED_MSG, early_recovery
    assert_path_exists early_term_var/TREE_MARKER
    assert_empty Dir[early_term_var/STAGING_GLOB]

    # Two launchers sharing a fresh ITOP_VAR serialize first-start
    # initialization: while launcher A is mid-copy (holding the init
    # lock), launcher B waits instead of sweeping A's active staging
    # directory, then rechecks the marker and skips its own copy.
    concurrent_var = testpath/"stub-concurrent-var"
    slow_cp_bin = testpath/"stub-slow-cp-bin"
    slow_cp_bin.mkpath
    slow_cp = slow_cp_bin/"cp"
    slow_cp.write <<~CP
      #!/usr/bin/env bash
      # Hold the -a copy window open (keeping the staging directory
      # live) so the second launcher starts while the first owns the
      # init lock.
      if [[ "${1:-}" == "-a" ]]; then
        src="$2"
        dest="$3"
        touch "#{concurrent_var}/.cp-started"
        mkdir -p "$dest"
        sleep 0.5
        mkdir -p "$dest"
        exec /bin/cp -a "$src/." "$dest/"
      fi
      exec /bin/cp "$@"
    CP
    slow_cp.chmod 0755
    concurrent_a_log = testpath/"concurrent-a.log"
    concurrent_b_log = testpath/"concurrent-b.log"
    concurrent_script = <<~SH
      PATH="#{slow_cp_bin}:#{ENV.fetch("PATH", "")}" ITOP_VAR="#{concurrent_var}" \
        #{sync_env} ITOP_PORT=18050 #{stub_launcher} >"#{concurrent_a_log}" 2>&1 &
      launcher_a=$!
      for i in $(seq 1 100); do
        [[ -e "#{concurrent_var}/.cp-started" ]] && break
        sleep 0.05
      done
      PATH="#{slow_cp_bin}:#{ENV.fetch("PATH", "")}" ITOP_VAR="#{concurrent_var}" \
        #{sync_env} ITOP_PORT=18050 #{stub_launcher} >"#{concurrent_b_log}" 2>&1 &
      launcher_b=$!
      wait "$launcher_a"; rc_a=$?
      wait "$launcher_b"; rc_b=$?
      echo "launcher-a=$rc_a launcher-b=$rc_b"
      exit 0
    SH
    concurrent_output = shell_output(concurrent_script)
    assert_match "launcher-a=0 launcher-b=0", concurrent_output
    assert_path_exists concurrent_var/TREE_MARKER
    assert_path_exists concurrent_var/WEB_INDEX
    assert_empty Dir[concurrent_var/STAGING_GLOB]
    assert_empty Dir[concurrent_var/"web/.web-staging-*"]
    # Exactly one launcher materialized the tree; the other waited on
    # the lock and reused the published marker.
    materialized_lines = [concurrent_a_log, concurrent_b_log].sum do |log|
      log.read.scan(MATERIALIZED_MSG).size
    end
    assert_equal 1, materialized_lines

    # 4. Service wiring and external-database honesty stay documented
    # in caveats: loopback tap port, external MariaDB/MySQL, the
    # chmod 400 generated config, and the service env file override.
    assert_match "127.0.0.1:18050", caveats
    assert_match "MariaDB 10.6-11.8", caveats
    assert_match "mariadb@11.8", caveats
    refute_match "brew install mariadb\n", caveats
    # Fresh Homebrew mariadb@11.8 initializes root@localhost with
    # unix_socket auth and an invalid password plus an all-privilege
    # socket account for the installing OS user: the documented
    # command connects as that user (no -u root -p, which would need
    # sudo) and keeps the -u root -p alternative for an existing server.
    assert_match "unix_socket", caveats
    assert_match "bin/mariadb <<'EOSQL'", caveats
    refute_match "bin/mariadb -u root -p <<'EOSQL'", caveats
    assert_match "-u root -p", caveats
    assert_match "127.0.0.1 as the database server", caveats
    assert_match(/not\s+localhost/, caveats)
    # The DB must be running with the itop database/user created before
    # the wizard opens (a fresh mariadb@11.8 install starts nothing):
    # caveats carry the start + create-database/user commands.
    assert_match "brew services start mariadb@11.8", caveats
    assert_match "CREATE DATABASE itop", caveats
    # The database password must not travel in a command-line
    # argument (process-list snooping, shell mangling): caveats feed
    # the setup statements on stdin via a quoted heredoc instead of
    # `mariadb -e "..."`, with history disabled for the session.
    assert_match "<<'EOSQL'", caveats
    # The outer <<~EOS must not leave indentation on the delimiter:
    # bash only closes <<'EOSQL' when EOSQL is at column zero.
    assert_match(/^EOSQL$/, caveats)
    assert_match "MYSQL_HISTFILE=/dev/null", caveats
    refute_match 'mariadb -u root -p -e "', caveats
    assert_match "chmod u+w", caveats
    assert_match ".itop-tree-complete", caveats
    assert_match "not bundled", caveats.downcase
    assert_match "itop.env", caveats
    assert_match "chmod 600", caveats
    assert_match "chmod 400", caveats
    refute_match "chmod 444", caveats
    assert_match "mutable copy of the web tree", caveats

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
