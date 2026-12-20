class Wygiwyh < Formula
  desc "Self-hosted personal finance tracker with a no-budget approach"
  homepage "https://github.com/eitchtee/WYGIWYH"
  url "https://github.com/eitchtee/WYGIWYH/archive/refs/tags/0.29.0.tar.gz"
  sha256 "3788bd104d0e1e488a8de673f1d65b1eaad52646bcb8d6bee1a48c4dde86d613"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream (eitchtee/WYGIWYH) publishes no binary release assets: the
  # distribution is the Docker image built by docker/prod/django/Dockerfile
  # from this source tag. This formula mirrors that Dockerfile in the
  # Homebrew builddir instead of repacking the image:
  #   * frontend: `npm ci` + `npm run build` in frontend/ (Vite), staged
  #     under libexec/frontend/build where Django's ROOT_DIR expects it.
  #   * backend: the uv.lock-pinned runtime closure is exported at build
  #     time from the same pinned uv.lock (`uv export --frozen --no-dev`)
  #     and installed as cp314 wheels with `uv pip install --target`.
  #   * Django build steps: `manage.py compilemessages --settings
  #     WYGIWYH.settings` (gettext build dep) and `manage.py collectstatic
  #     --noinput` into the staged app tree, as in the Dockerfile.
  #   * PostgreSQL is external and not bundled: SQL_DATABASE, SQL_USER,
  #     SQL_PASSWORD and SECRET_KEY are operator-supplied; the env sample
  #     from upstream is installed read-only under pkgshare, never seeded
  #     with secrets.
  #   * upstream's Docker container starts the web process plus one
  #     `manage.py procrastinate worker` under supervisord, running
  #     migrate/setup_users/setup_oauth at boot. The self-locating launcher
  #     runs those same steps and supervises gunicorn and the procrastinate
  #     worker together so the brew service behaves like the single-container
  #     deployment. One packaging patch lets uploads live outside the
  #     versioned keg: settings.py's ATTACHMENT_MEDIA_ROOT honours
  #     WYGIWYH_ATTACHMENT_MEDIA_ROOT (the launcher points it at
  #     var/wygiwyh/attachments); IMPORT_TEMP_ROOT and CACHE_ROOT already
  #     have upstream environment knobs.
  #   * licence: AGPL-3.0-only (root LICENSE is the GNU AGPL v3 text).
  depends_on "gettext" => :build
  depends_on "node" => :build
  depends_on "uv" => :build
  depends_on :linux
  depends_on "python@3.14"

  def python_bin
    formula_opt_bin("python@3.14")/"python3.14"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files such as ~/.npmrc, and npm/uv caches
    # must stay sandbox-local (openregex/lightrag pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # Gettext's msgfmt is needed by manage.py compilemessages; node's bin
    # dir provides npm/node for the Vite build.
    ENV.prepend_path "PATH", formula_opt_bin("gettext").to_s
    ENV.prepend_path "PATH", (formula_opt_bin("node")/"node").dirname

    # --- Frontend (upstream Dockerfile vite_build stage) ----------------
    Dir.chdir buildpath/"frontend" do
      # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
      # tarball fetches and retry with backoff. Mitigation for registry
      # egress flakes (openregex/fider precedent), not a cure for runner
      # DNS/outages. Flags verified against brew-bundled npm 11.x.
      system "npm", "ci", "--no-audit", "--no-fund",
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "build"
    end
    odie "WYGIWYH frontend build produced no manifest.json" unless (buildpath/"frontend/build/manifest.json").file?

    # --- Backend dependencies (uv.lock-pinned runtime closure) ----------
    # Export the locked closure from the pinned source tree instead of
    # carrying a second hand-maintained pin list in this formula: the
    # export is generated from the same uv.lock the tarball sha256 pins.
    requirements = buildpath/"wygiwyh-requirements.txt"
    system "uv", "export",
           "--frozen", "--no-dev", "--no-hashes",
           "--format", "requirements-txt",
           "--output-file", requirements.to_s
    filtered = requirements.read.lines.reject do |line|
      line.strip == "-e ." || line.strip.start_with?("-e ", "--editable ")
    end
    # Homebrew's Pathname#write refuses to overwrite the file uv export
    # just created, so unlink it first (lightrag pattern).
    requirements.unlink
    requirements.write(filtered.join)

    # Wheels only: the extension packages (psycopg-binary, pydantic-core,
    # cryptography, curl-cffi, numpy, pandas, ...) ship cp314 manylinux
    # wheels, and --only-binary keeps a missing wheel a loud build
    # failure instead of a silent source build.
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           "-r", requirements.to_s

    # --- Writable upload root outside the versioned keg ------------------
    # Upstream stores attachments under BASE_DIR/attachments (a Docker
    # volume); the keg is versioned and may be read-only, so let the
    # launcher supply the stable var path through an env var. The other
    # writable paths (IMPORT_TEMP_ROOT, CACHE_ROOT) already read env.
    settings_file = buildpath/"app/WYGIWYH/settings.py"
    inreplace settings_file,
              'ATTACHMENT_MEDIA_ROOT = BASE_DIR / "attachments"',
              'ATTACHMENT_MEDIA_ROOT = Path(os.getenv("WYGIWYH_ATTACHMENT_MEDIA_ROOT") or BASE_DIR / "attachments")'

    # --- Django build steps (Dockerfile python-run-stage) ---------------
    ENV["PYTHONPATH"] = [site_packages, buildpath/"app"].join(File::PATH_SEPARATOR)
    # The hosted runner exports a POSIX TZ such as UTC0, which Django's
    # zoneinfo validation rejects (upstream settings.py reads TZ directly).
    ENV["TZ"] = "UTC"
    (buildpath/"app").cd do
      system python_bin.to_s, "manage.py", "compilemessages", "--settings", "WYGIWYH.settings"
      system python_bin.to_s, "manage.py", "collectstatic", "--noinput", "--settings", "WYGIWYH.settings"
    end

    # --- Stage app + built frontend -------------------------------------
    cp_r buildpath/"app", libexec
    (libexec/"frontend").mkpath
    cp_r buildpath/"frontend/build", libexec/"frontend"

    # Pristine upstream env sample for the operator; contains placeholders
    # and is never copied into a live environment automatically.
    pkgshare.install buildpath/".env.example"

    # --- Launcher --------------------------------------------------------
    # One self-locating launcher (openregex/lightrag pattern): libexec is
    # derived from the script's own real path, so the same script works
    # from the keg (bin/ symlink) and from the standalone package. Only the
    # python path and var default are baked below; relocate_wygiwyh in
    # pkg/build-standalone.sh rewrites exactly those two lines.
    (libexec/"wygiwyh").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the wygiwyh Homebrew formula. Do not edit.
      set -euo pipefail

      WYGIWYH_VERSION="__VERSION__"
      WYGIWYH_PYTHON="__PYTHON__"
      WYGIWYH_VAR_DEFAULT="__VAR__"

      wygiwyh_usage() {
        cat <<'USAGE'
      Usage: wygiwyh [options]

        (no options)  run the Django web app (gunicorn) and procrastinate
                      worker together, mirroring the upstream production
                      container entrypoint
        --help, -h    show this help
        --version     print the package and upstream version

      Required environment (see formula caveats; for brew services secrets
      come from the owner-only wygiwyh.secrets file and other settings from
      the wygiwyh.env service env file):
        SECRET_KEY               Django secret key (openssl rand -hex 32)
        SQL_DATABASE             PostgreSQL database name
        SQL_USER                 PostgreSQL role
        SQL_PASSWORD             PostgreSQL password
        SQL_HOST (default 127.0.0.1)
        SQL_PORT (default 5432)
      Optional:
        WYGIWYH_HOST (default 127.0.0.1), WYGIWYH_PORT (default 18116),
        WYGIWYH_VAR (state dir, default var/wygiwyh),
        WYGIWYH_SECRETS_FILE (override secrets file path),
        WYGIWYH_ATTACHMENT_MEDIA_ROOT (default <var>/attachments),
        IMPORT_TEMP_ROOT (default <var>/temp), CACHE_ROOT (default <var>/cache),
        DJANGO_ALLOWED_HOSTS, URL (CSRF trusted origins), HTTPS_ENABLED,
        WEB_CONCURRENCY, WEB_THREADS, PROCRASTINATE_WORKER_CONCURRENCY,
        ADMIN_EMAIL/ADMIN_PASSWORD for first-run superuser creation,
        OIDC_* and MCP_* settings documented in the packaged .env.example.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          wygiwyh_usage
          exit 0
          ;;
        --version)
          printf 'wygiwyh %s (upstream eitchtee/WYGIWYH %s)\n' \
            "$WYGIWYH_VERSION" "$WYGIWYH_VERSION"
          exit 0
          ;;
        "")
          # Run the service (default).
          ;;
        *)
          printf 'wygiwyh: unknown option: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      WYGIWYH_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      WYGIWYH_APP="$WYGIWYH_LIBEXEC/app"
      WYGIWYH_VAR="${WYGIWYH_VAR:-$WYGIWYH_VAR_DEFAULT}"
      WYGIWYH_HOST="${WYGIWYH_HOST:-127.0.0.1}"
      WYGIWYH_PORT="${WYGIWYH_PORT:-18116}"

      if [[ ! "$WYGIWYH_PORT" =~ ^[0-9]+$ ]] || ((WYGIWYH_PORT < 1 || WYGIWYH_PORT > 65535)); then
        printf 'wygiwyh: invalid WYGIWYH_PORT: %s\n' "$WYGIWYH_PORT" >&2
        exit 1
      fi
      if [[ ! "$WYGIWYH_HOST" =~ ^[A-Za-z0-9.:-]+$ ]]; then
        printf 'wygiwyh: invalid WYGIWYH_HOST: %s\n' "$WYGIWYH_HOST" >&2
        exit 1
      fi

      # Homebrew merges services/wygiwyh.env into a mode-0644 systemd
      # unit, so secrets live in a separate owner-only file that the
      # launcher reads itself at runtime. Direct environment variables
      # still work for standalone use.
      wygiwyh_config_home() {
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          printf '%s/homebrew\n' "$XDG_CONFIG_HOME"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          printf '%s/homebrew\n' "$HOMEBREW_XDG_CONFIG_HOME"
        else
          printf '%s/.homebrew\n' "${HOME:-}"
        fi
      }

      wygiwyh_load_secrets() {
        local file="$1" line key value perms mode owner
        if [[ -L "$file" || ! -f "$file" || ! -r "$file" ]]; then
          printf 'wygiwyh: secrets file must be a readable regular file: %s\n' "$file" >&2
          exit 1
        fi
        perms="$(stat -c '%a %u' -- "$file")"
        mode="${perms%% *}"
        owner="${perms##* }"
        if [[ "$owner" != "${EUID:-$(id -u)}" ]]; then
          printf 'wygiwyh: secrets file must be owned by the current user: %s\n' "$file" >&2
          exit 1
        fi
        if (( 8#$mode & 077 )); then
          printf 'wygiwyh: secrets file must be owner-only (mode 0600): %s\n' "$file" >&2
          exit 1
        fi
        while IFS= read -r line || [[ -n "$line" ]]; do
          line="${line%$'\r'}"
          if [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]]; then
            continue
          fi
          if [[ ! "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            printf 'wygiwyh: invalid line in secrets file %s: expected KEY=value\n' "$file" >&2
            exit 1
          fi
          key="${BASH_REMATCH[1]}"
          value="${BASH_REMATCH[2]}"
          if [[ -z "${!key:-}" ]]; then
            declare -gx "$key=$value"
          fi
        done < "$file"
      }

      wygiwyh_secrets_file="${WYGIWYH_SECRETS_FILE:-}"
      if [[ -n "$wygiwyh_secrets_file" ]]; then
        wygiwyh_load_secrets "$wygiwyh_secrets_file"
      else
        wygiwyh_secrets_file="$(wygiwyh_config_home)/services/wygiwyh.secrets"
        if [[ -e "$wygiwyh_secrets_file" || -L "$wygiwyh_secrets_file" ]]; then
          wygiwyh_load_secrets "$wygiwyh_secrets_file"
        fi
      fi

      missing=0
      for var in SECRET_KEY SQL_DATABASE SQL_USER SQL_PASSWORD; do
        if [[ -z "${!var:-}" ]]; then
          printf 'wygiwyh: %s is not set (see formula caveats)\n' "$var" >&2
          missing=1
        fi
      done
      if ((missing)); then
        exit 1
      fi

      # The packaged wheels are CPython 3.14 builds (upstream
      # requires-python >=3.14 and the Dockerfile python:3.14 pin), so
      # refuse other minors up front instead of dying on an extension
      # import.
      WYGIWYH_PYTHON_VERSION="$("$WYGIWYH_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$WYGIWYH_PYTHON_VERSION" != "3.14" ]]; then
        printf 'wygiwyh: error: requires CPython 3.14 (the packaged wheels are built for it); found %s (%s).\n' \
          "${WYGIWYH_PYTHON_VERSION:-none}" "$WYGIWYH_PYTHON" >&2
        exit 1
      fi

      mkdir -p "$WYGIWYH_VAR/attachments" "$WYGIWYH_VAR/temp" "$WYGIWYH_VAR/cache"
      # mkdir -p alone does not repair a pre-existing permissive
      # directory, so keep the state root owner-only explicitly.
      chmod 0700 "$WYGIWYH_VAR"
      export PYTHONDONTWRITEBYTECODE=1
      export PYTHONUNBUFFERED=1
      export PYTHONPATH="$WYGIWYH_LIBEXEC/site-packages:$WYGIWYH_APP"
      export APP_VERSION="${APP_VERSION:-$WYGIWYH_VERSION}"
      export SQL_HOST="${SQL_HOST:-127.0.0.1}"
      export SQL_PORT="${SQL_PORT:-5432}"
      export WYGIWYH_ATTACHMENT_MEDIA_ROOT="${WYGIWYH_ATTACHMENT_MEDIA_ROOT:-$WYGIWYH_VAR/attachments}"
      export IMPORT_TEMP_ROOT="${IMPORT_TEMP_ROOT:-$WYGIWYH_VAR/temp}"
      export CACHE_ROOT="${CACHE_ROOT:-$WYGIWYH_VAR/cache}"

      cd "$WYGIWYH_APP"

      # Mirror upstream docker/prod/django/start: migrate, create the
      # optional admin/demo account from env, create/update the optional
      # MCP OAuth application, then queue the startup update check without
      # blocking boot on network access.
      "$WYGIWYH_PYTHON" manage.py migrate --noinput
      "$WYGIWYH_PYTHON" manage.py setup_users
      "$WYGIWYH_PYTHON" manage.py setup_oauth
      "$WYGIWYH_PYTHON" manage.py procrastinate defer check_for_updates || true

      # WEB_CONCURRENCY is read by gunicorn itself; pass --threads only
      # when WEB_THREADS is set, matching upstream's start script. The
      # default bind is the tap loopback port 18116 (upstream Docker
      # default is 0.0.0.0:8000).
      web_args=(WYGIWYH.wsgi:application --bind "${WYGIWYH_HOST}:${WYGIWYH_PORT}" --timeout 600)
      if [[ -n "${WEB_THREADS:-}" ]]; then
        web_args+=(--threads "$WEB_THREADS")
      fi

      web_pid=""
      worker_pid=""
      # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
      wygiwyh_cleanup() {
        local pid
        for pid in "$web_pid" "$worker_pid"; do
          if [[ -n "$pid" ]]; then
            kill "$pid" 2>/dev/null || true
          fi
        done
      }
      trap wygiwyh_cleanup EXIT
      trap 'exit 143' TERM
      trap 'exit 130' INT

      "$WYGIWYH_PYTHON" -m gunicorn "${web_args[@]}" &
      web_pid=$!
      "$WYGIWYH_PYTHON" manage.py procrastinate worker &
      worker_pid=$!

      set +e
      wait -n "$web_pid" "$worker_pid"
      rc=$?
      set -e
      # An unexpected clean exit would leave the supervised service stopped
      # (Homebrew renders keep_alive true as Restart=on-failure), so report it
      # as a failure while preserving nonzero child statuses. Explicit
      # TERM/INT stops exit through the traps above before reaching here.
      if ((rc == 0)); then
        printf 'wygiwyh: child process exited unexpectedly with status 0\n' >&2
        rc=1
      fi
      kill "$web_pid" "$worker_pid" 2>/dev/null || true
      wait "$web_pid" 2>/dev/null || true
      wait "$worker_pid" 2>/dev/null || true
      trap - EXIT INT TERM
      exit "$rc"
    EOS
    (libexec/"wygiwyh").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__VAR__"     => (var/"wygiwyh").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"wygiwyh", placeholder, escaped
    end

    bin.install_symlink libexec/"wygiwyh"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python+node",
    )
  end

  post_install_steps do
    mkdir_p "wygiwyh/attachments", base: :var
    mkdir_p "wygiwyh/temp", base: :var
    mkdir_p "wygiwyh/cache", base: :var
    set_permissions "wygiwyh", "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      WYGIWYH is a Django web app with a Vite frontend and a procrastinate
      background worker. PostgreSQL is external and not bundled: provision
      a database and role first (upstream's compose uses postgres:15/16),
      then supply non-secret settings through the per-service
      wygiwyh.env environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades), and keep
      SECRET_KEY, SQL_PASSWORD (and optional ADMIN_PASSWORD) in a separate
      owner-only wygiwyh.secrets file that the launcher reads at runtime.
      Never put secrets in wygiwyh.env or this formula's
      `environment_variables`: Homebrew merges wygiwyh.env into the
      generated systemd unit mode 0644. Resolve the config home the way
      brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/wygiwyh.env"
        secrets_file="$config_home/services/wygiwyh.secrets"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" "$secrets_file"
        chmod 600 "$env_file" "$secrets_file"
        $EDITOR "$env_file"
        $EDITOR "$secrets_file"
      Add one KEY=value line per variable (no quotes) to wygiwyh.secrets:
        SECRET_KEY       Django secret key; generate once with
                         `openssl rand -hex 32` and keep it stable
        SQL_PASSWORD     PostgreSQL password for the SQL_USER role
        ADMIN_PASSWORD   optional first-run superuser password (remove
                         after the first successful login)
      Add non-secret settings to wygiwyh.env. Required there:
        SQL_DATABASE     PostgreSQL database name (e.g. wygiwyh)
        SQL_USER         PostgreSQL role (e.g. wygiwyh)
      Optional (defaults in parentheses): SQL_HOST (127.0.0.1), SQL_PORT
      (5432), WYGIWYH_HOST (127.0.0.1), WYGIWYH_PORT (18116), URL (CSRF
      trusted origins, e.g. https://finance.example.com for a public TLS
      reverse proxy), DJANGO_ALLOWED_HOSTS (localhost 127.0.0.1),
      HTTPS_ENABLED (false), DEBUG (false), TZ (UTC), WEB_CONCURRENCY (1),
      WEB_THREADS (4), PROCRASTINATE_WORKER_CONCURRENCY (1), ADMIN_EMAIL
      and ADMIN_PASSWORD (create the first superuser on start; remove them
      after the first successful login), CHECK_FOR_UPDATES (true),
      ENABLE_SOFT_DELETE (false), plus the OIDC_* / MCP_* settings from the
      pristine upstream sample installed at #{pkgshare}/.env.example.
      Homebrew skips an env file that is group- or world-writable (hence
      600 above) and merges wygiwyh.env into the generated systemd unit
      mode 0644 on Linux, so secrets never belong there. The launcher
      enforces that wygiwyh.secrets (or WYGIWYH_SECRETS_FILE) is a
      regular file owned by the service user with no group/other
      permissions (mode 0600). Standalone users can still export all
      required variables directly in their own shell.

      The launcher performs upstream's single-container startup steps on
      every service start: `manage.py migrate --noinput`, `setup_users`
      (creates a superuser only when ADMIN_EMAIL and ADMIN_PASSWORD are
      set), `setup_oauth` (only when MCP_OAUTH_* variables are set), and
      queues the GitHub update check without blocking boot; it then
      supervises gunicorn `WYGIWYH.wsgi:application` and
      `manage.py procrastinate worker` together. Because migrations run on
      start, keep the external PostgreSQL reachable before starting the
      service and back up the database before upgrades.

      The brew service binds 127.0.0.1:18116 in plain HTTP (tap port
      registry; upstream's Docker default is 0.0.0.0:8000). Front the
      loopback port with your own TLS reverse proxy for LAN or public use
      and set URL/DJANGO_ALLOWED_HOSTS (and HTTPS_ENABLED=true when the
      proxy terminates TLS); do not expose the plain-HTTP bind raw to the
      internet. Uploaded attachments, import temp files and Django file
      caches live under #{var}/wygiwyh (the launcher points
      WYGIWYH_ATTACHMENT_MEDIA_ROOT, IMPORT_TEMP_ROOT and CACHE_ROOT
      there); back up that tree together with PostgreSQL. The state
      root is kept mode 0700 (owner-only) on install and on every
      launcher start because stored attachments and import files can be
      sensitive; if you explicitly override WYGIWYH_VAR,
      WYGIWYH_ATTACHMENT_MEDIA_ROOT, IMPORT_TEMP_ROOT or CACHE_ROOT,
      keep those directories owner-only (mode 0700) as well, never
      group- or world-readable on a shared host.
      `brew uninstall wygiwyh` does not delete it.

      Licence: AGPL-3.0-only (upstream LICENSE is the GNU Affero General
      Public License v3); review upstream terms if you modify or network-
      host the application.

      The standalone package (pkg/packages.json) ships the same launcher,
      staged Django app, built Vite frontend, compiled translations and
      pinned cp314 wheels with the python path relocated to python3.14 on
      PATH (the host must provide CPython 3.14) and state defaulting to
      <package>/var/wygiwyh; run bin/wygiwyh from the extracted package
      with the same required variables and PostgreSQL above.
    EOS
  end

  service do
    run [opt_bin/"wygiwyh"]
    keep_alive true
    working_dir var
    environment_variables PATH:         std_service_path_env,
                          WYGIWYH_HOST: "127.0.0.1",
                          WYGIWYH_PORT: "18116",
                          WYGIWYH_VAR:  (var/"wygiwyh").to_s
    log_path var/"log/wygiwyh.log"
    error_log_path var/"log/wygiwyh.log"
  end

  test do
    help = shell_output("#{bin}/wygiwyh --help")
    assert_match "Usage: wygiwyh", help
    assert_match "SECRET_KEY", help

    version_out = shell_output("#{bin}/wygiwyh --version")
    assert_match "wygiwyh #{version} (upstream eitchtee/WYGIWYH #{version})", version_out

    # Keg layout: staged Django app, built Vite frontend, collected static
    # files, compiled translations, pinned wheels, pristine env sample.
    assert_path_exists libexec/"app/manage.py"
    assert_path_exists libexec/"app/WYGIWYH/settings.py"
    assert_path_exists libexec/"frontend/build/manifest.json"
    assert_predicate libexec/"app/static_files", :directory?
    refute_empty Dir[libexec/"app/static_files/*"]
    assert_path_exists libexec/"app/locale/de/LC_MESSAGES/django.mo"
    refute_empty Dir[libexec/"site-packages/django/__init__.py"]
    assert_path_exists pkgshare/".env.example"

    # The attachment root patch and launcher defaults keep state under var.
    settings = (libexec/"app/WYGIWYH/settings.py").read
    assert_match "WYGIWYH_ATTACHMENT_MEDIA_ROOT", settings
    launcher = (libexec/"wygiwyh").read
    assert_match "18116", launcher
    assert_match "3.14", launcher
    assert_match "WYGIWYH_ATTACHMENT_MEDIA_ROOT", launcher

    # Runtime wiring: imports resolve against the vendored site-packages
    # and the launcher refuses to start without required secrets.
    python = formula_opt_bin("python@3.14")/"python3.14"
    pythonpath = [libexec/"site-packages", libexec/"app"].join(":")
    probe = shell_output(
      "PYTHONPATH=#{pythonpath} #{python} -c " \
      "'import django, gunicorn, procrastinate, psycopg; " \
      "print(django.get_version())'",
    )
    assert_match(/^5\.2\./, probe)

    output = shell_output(
      "env -u SECRET_KEY -u SQL_DATABASE -u SQL_USER -u SQL_PASSWORD " \
      "-u WYGIWYH_SECRETS_FILE HOME=#{testpath} " \
      "XDG_CONFIG_HOME=#{testpath}/xdg " \
      "#{bin}/wygiwyh 2>&1",
      1,
    )
    assert_match "SECRET_KEY is not set", output

    # Caveats document the external database, env file, port and licence.
    assert_match "wygiwyh.env", caveats
    assert_match "chmod 600", caveats
    assert_match "PostgreSQL", caveats
    assert_match "18116", caveats
    assert_match "0700", caveats
    assert_match "AGPL-3.0-only", caveats
    assert_match "0644", caveats
    assert_match "wygiwyh.secrets", caveats
    assert_match "WYGIWYH_SECRETS_FILE", caveats

    # The generated unit carries only the loopback bind, state path and
    # PATH; no database password or secret is baked into it.
    generated = service.to_systemd_unit
    assert_match "18116", generated
    assert_match "127.0.0.1", generated
    refute_match(/SQL_PASSWORD=/, generated)
    refute_match(/SECRET_KEY=/, generated)

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
