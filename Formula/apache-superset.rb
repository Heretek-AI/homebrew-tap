class ApacheSuperset < Formula
  desc "Modern, enterprise-ready business intelligence web application"
  homepage "https://superset.apache.org/"
  url "https://files.pythonhosted.org/packages/d8/36/1d76a639eecdd1c77ae9d0947cf69d0fa75bd4f7181d9c2c692d048ad343/apache_superset-6.1.0.tar.gz"
  sha256 "56976e5773864f906e30a689dec2641e554286e8be860ecc1e3d4ff5ff6b2e32"
  license "Apache-2.0"

  livecheck do
    url :stable
    strategy :pypi
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Apache Superset (apache/superset) is a Python/Flask business
  # intelligence platform with a prebuilt React frontend. Upstream
  # publishes no standalone server binary assets; the official
  # artifacts are the PyPI sdist/wheel (built by the release pipeline
  # with the webpack frontend assets already compiled into
  # superset/static/assets) and the Docker images. This formula
  # installs the pinned 6.1.0 PyPI sdist into libexec/site-packages
  # with CPython 3.12, mirroring upstream's Dockerfile (PY_VER=3.12):
  # the sdist's compiled static assets are installed verbatim, so no
  # Node/webpack build runs, and the Python dependency closure is the
  # pinned requirements/base.txt set from the same 6.1.0 tree plus the
  # apache-superset-core==0.1.0 package (base.txt's editable local
  # core reference) and psycopg2-binary==2.9.9 (the upstream
  # `postgres` extra's pinned driver, present in the default dev
  # image). All wheels are used where published; the three pure-Python
  # sdist-only distributions (odfpy, pgsanity, wtforms-json) build
  # without a compiler. Optional third-party database drivers and
  # extras (DuckDB, BigQuery, MySQL, ClickHouse, ...) are not bundled:
  # PostgreSQL is the packaged metadata/examples driver, exactly as in
  # upstream's compose stack.
  #
  # Superset is Linux-only in this tap (the standalone pipeline and
  # LXC installer are Linux x86_64; macOS wheels are not packaged or
  # validated here).
  #
  # Runtime services are external, as in upstream's non-dev Compose
  # stack: PostgreSQL holds the metadata database, and Redis backs the
  # cache plus Celery (alerts/reports, async SQL Lab, thumbnails). The
  # launcher reads configuration from SUPERSET_CONFIG_PATH (default
  # var/apache-superset/superset_config.py): the packaged pristine
  # sample in pkgshare documents SECRET_KEY, SQLALCHEMY_DATABASE_URI
  # and the Redis/Celery cache config; an operator copies it to var/,
  # chmods it 600, and sets real values. No secret is baked into the
  # formula or service unit. The launcher refuses to start while the
  # sample's placeholder SECRET_KEY or database password remains, and
  # upstream Superset also refuses its own default SECRET_KEY.
  # `apache-superset db upgrade`, `apache-superset fab create-admin`
  # and `apache-superset init` pass through to the bundled CLI, and
  # `worker`/`beat` run the Celery processes. The brew service only
  # runs the Gunicorn web server on loopback 127.0.0.1:18126 (upstream
  # Docker default is 0.0.0.0:8088); it does not auto-migrate or create
  # the admin user.
  PYTHON_DEPS = %w[
    alembic==1.15.2
    amqp==5.3.1
    annotated-types==0.7.0
    apache-superset-core==0.1.0
    apispec==6.6.1
    apsw==3.50.1.0
    async-timeout==4.0.3
    attrs==25.3.0
    babel==2.17.0
    backoff==2.2.1
    bcrypt==4.3.0
    billiard==4.2.1
    blinker==1.9.0
    bottleneck==1.5.0
    brotli==1.2.0
    cachelib==0.13.0
    cachetools==6.2.1
    cattrs==25.1.1
    celery==5.5.2
    certifi==2025.6.15
    cffi==2.0.0
    charset-normalizer==3.4.2
    click-didyoumean==0.3.1
    click-option-group==0.5.7
    click-plugins==1.1.1
    click-repl==0.3.0
    click==8.2.1
    colorama==0.4.6
    cron-descriptor==1.4.5
    croniter==6.0.0
    cryptography==46.0.5
    defusedxml==0.7.1
    deprecated==1.2.18
    deprecation==2.1.0
    dnspython==2.7.0
    email-validator==2.2.0
    et-xmlfile==2.0.0
    filelock==3.20.3
    flask-appbuilder==5.0.2
    flask-babel==3.1.0
    flask-caching==2.3.1
    flask-compress==1.17
    flask-cors==6.0.2
    flask-jwt-extended==4.7.1
    flask-limiter==3.12
    flask-login==0.6.3
    flask-migrate==3.1.0
    flask-session==0.8.0
    flask-sqlalchemy==2.5.1
    flask-talisman==1.1.0
    flask-wtf==1.2.2
    flask==2.3.3
    geographiclib==2.0
    geopy==2.4.1
    google-auth==2.43.0
    greenlet==3.1.1
    gunicorn==23.0.0
    h11==0.16.0
    hashids==1.3.1
    holidays==0.82
    humanize==4.12.3
    idna==3.10
    isodate==0.7.2
    itsdangerous==2.2.0
    jinja2==3.1.6
    jsonpath-ng==1.7.0
    jsonschema-specifications==2025.4.1
    jsonschema==4.23.0
    kombu==5.5.3
    limits==5.1.0
    mako==1.3.10
    markdown-it-py==3.0.0
    markdown==3.8
    markupsafe==3.0.2
    marshmallow-sqlalchemy==1.4.0
    marshmallow-union==0.1.15
    marshmallow==3.26.2
    mdurl==0.1.2
    msgpack==1.0.8
    msgspec==0.19.0
    nh3==0.2.21
    numexpr==2.10.2
    numpy==1.26.4
    odfpy==1.4.1
    openapi-schema-validator==0.6.3
    openpyxl==3.1.5
    ordered-set==4.1.0
    outcome==1.3.0.post0
    packaging==25.0
    pandas==2.1.4
    paramiko==3.5.1
    parsedatetime==2.6
    pgsanity==0.2.9
    pillow==11.3.0
    platformdirs==4.3.8
    ply==3.11
    polyline==2.0.2
    prison==0.2.1
    prompt-toolkit==3.0.51
    psycopg2-binary==2.9.9
    pyarrow==16.1.0
    pyasn1-modules==0.4.2
    pyasn1==0.6.2
    pycparser==2.22
    pydantic-core==2.33.2
    pydantic==2.11.7
    pygeohash==3.2.2
    pygments==2.19.1
    pyjwt==2.10.1
    pynacl==1.6.2
    pyopenssl==25.3.0
    pyparsing==3.2.3
    pysocks==1.7.1
    python-dateutil==2.9.0.post0
    python-dotenv==1.1.0
    pytz==2025.2
    pyxlsb==1.0.10
    pyyaml==6.0.2
    redis==5.3.1
    referencing==0.36.2
    requests-cache==1.2.1
    requests==2.32.4
    rfc3339-validator==0.1.4
    rich==13.9.4
    rpds-py==0.25.0
    rsa==4.9.1
    selenium==4.32.0
    setuptools==80.9.0
    shillelagh==1.4.3
    simplejson==3.20.1
    six==1.17.0
    slack-sdk==3.35.0
    sniffio==1.3.1
    sortedcontainers==2.4.0
    sqlalchemy-utils==0.42.0
    sqlalchemy==1.4.54
    sqlglot==28.10.0
    sshtunnel==0.4.0
    tabulate==0.9.0
    trio-websocket==0.12.2
    trio==0.30.0
    typing-extensions==4.15.0
    typing-inspection==0.4.1
    tzdata==2025.2
    url-normalize==2.2.1
    urllib3==2.6.3
    vine==5.1.0
    watchdog==6.0.0
    wcwidth==0.2.13
    websocket-client==1.8.0
    werkzeug==3.1.6
    wrapt==1.17.2
    wsproto==1.2.0
    wtforms-json==0.3.5
    wtforms==3.2.1
    xlrd==2.0.1
    xlsxwriter==3.0.9
    zstandard==0.23.0
  ].freeze

  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on :linux
  depends_on "python@3.12"
  # numpy/pyarrow/Pillow wheels NEED the system libz.so.1; declaring the
  # brewed zlib-ng-compat keg keeps `brew linkage --test` clean after the
  # install pass rewrites those RPATHs onto it.
  depends_on "zlib-ng-compat"

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def install
    # Isolate caches inside the build sandbox (the Homebrew Landlock
    # sandbox denies reads of $HOME, and uv needs a writable cache).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s
    ENV["UV_NO_PROGRESS"] = "1"

    site_packages = libexec/"site-packages"
    site_packages.mkpath
    # Install the pinned closure as normal wheels, then the 6.1.0 project
    # from the pinned sdist without dependency re-resolution. The three
    # pure-Python sdist-only distributions build with setuptools inside
    # uv's isolated build env (no compiler needed); all native
    # extensions come from cp312 manylinux wheels.
    system "uv", "pip", "install",
           "--python", python_bin.to_s,
           "--target", site_packages.to_s,
           "--no-cache",
           *PYTHON_DEPS
    system "uv", "pip", "install",
           "--python", python_bin.to_s,
           "--target", site_packages.to_s,
           "--no-cache",
           "--no-deps",
           "."

    # The console scripts uv writes under site-packages/bin carry an
    # absolute build-interpreter shebang and are not used (the launcher
    # invokes the bundled CLI shim, gunicorn and celery as modules), so
    # drop them from the keg to keep no baked interpreter path in the
    # package.
    rm_r site_packages/"bin" if (site_packages/"bin").exist?

    # Vendored manylinux ELFs link the system libz.so.1 with only
    # $ORIGIN-relative RPATHs; point those NEEDs at the declared
    # zlib-ng-compat keg and keep them as DT_RPATH for brew linkage
    # (mybibliotheca pattern). Other wheel libraries stay on the
    # existing $ORIGIN/../*.libs RPATHs they ship with.
    zlib_lib = formula_opt_lib("zlib-ng-compat").to_s
    Dir["#{site_packages}/**/*.so*"].uniq.each do |path|
      next if File.symlink?(path) || !File.file?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read("patchelf", "--print-needed", path)
      next unless needed.match?(/^libz\.so\.1$/)

      existing = Utils.safe_popen_read("patchelf", "--print-rpath", path).strip
      new_rpath = existing.empty? ? zlib_lib : "#{existing}:#{zlib_lib}"
      next if existing.split(":").include?(zlib_lib)

      system "patchelf", "--force-rpath", "--set-rpath", new_rpath, path
    end

    # Pristine operator configuration sample (secrets are placeholders;
    # never copied automatically). The launcher default path is
    # var/apache-superset/superset_config.py in the keg and
    # <package>/var/apache-superset/superset_config.py standalone.
    pkgshare.mkpath
    (pkgshare/"superset_config.py.sample").write <<~PY
      # Apache Superset configuration sample (upstream 6.1.0 packaged by
      # heretek-ai/tap). Copy this file to:
      #   $(brew --prefix)/var/apache-superset/superset_config.py
      # (or <package>/var/apache-superset/superset_config.py for the
      # standalone package), restrict it to mode 600, and replace the
      # placeholders below. SUPERSET_CONFIG_PATH must point at the copy;
      # the launcher and brew service set it by default. This file is
      # imported by upstream superset.config, so treat it as Python code
      # and keep it private: it holds SECRET_KEY and the database password.
      import os

      from celery.schedules import crontab

      # Required: strong random secret. Generate once with:
      #   openssl rand -base64 42
      # Keep it stable across restarts and upgrades: Superset encrypts stored
      # database credentials with it and signs session data. Upstream refuses
      # to start while the placeholder below is still in place.
      SECRET_KEY = "CHANGE_ME_TO_A_COMPLEX_RANDOM_SECRET"

      # Required: external PostgreSQL metadata database. Create the database
      # and role first, e.g.:
      #   createuser --createdb superset
      #   createdb -O superset superset
      # psycopg2-binary is bundled; the PostgreSQL server is not.
      SQLALCHEMY_DATABASE_URI = (
          "postgresql+psycopg2://superset:CHANGE_ME@127.0.0.1:5432/superset"
      )

      # External Redis (upstream's non-dev Compose config): caches query
      # metadata/results and backs Celery. Run Redis on loopback or point
      # these environment variables at your infrastructure; no Redis server
      # is bundled by the formula. For an authenticated Redis, also edit the
      # broker_url/result_backend URLs below to include the password.
      REDIS_HOST = os.environ.get("REDIS_HOST", "127.0.0.1")
      REDIS_PORT = int(os.environ.get("REDIS_PORT", "6379"))
      REDIS_CELERY_DB = os.environ.get("REDIS_CELERY_DB", "0")
      REDIS_RESULTS_DB = os.environ.get("REDIS_RESULTS_DB", "1")

      CACHE_CONFIG = {
          "CACHE_TYPE": "RedisCache",
          "CACHE_DEFAULT_TIMEOUT": 300,
          "CACHE_KEY_PREFIX": "superset_",
          "CACHE_REDIS_HOST": REDIS_HOST,
          "CACHE_REDIS_PORT": REDIS_PORT,
          "CACHE_REDIS_DB": REDIS_RESULTS_DB,
      }
      DATA_CACHE_CONFIG = CACHE_CONFIG
      THUMBNAIL_CACHE_CONFIG = CACHE_CONFIG


      class CeleryConfig:
          broker_url = f"redis://{REDIS_HOST}:{REDIS_PORT}/{REDIS_CELERY_DB}"
          imports = (
              "superset.sql_lab",
              "superset.tasks.scheduler",
              "superset.tasks.thumbnails",
              "superset.tasks.cache",
          )
          result_backend = f"redis://{REDIS_HOST}:{REDIS_PORT}/{REDIS_RESULTS_DB}"
          worker_prefetch_multiplier = 1
          task_acks_late = False
          beat_schedule = {
              "reports.scheduler": {
                  "task": "reports.scheduler",
                  "schedule": crontab(minute="*", hour="*"),
              },
              "reports.prune_log": {
                  "task": "reports.prune_log",
                  "schedule": crontab(minute=10, hour=0),
              },
          }


      CELERY_CONFIG = CeleryConfig
    PY

    # Small CLI shim so the launcher can invoke the Click group with the
    # packaged CPython (relocated to python3.12 on standalone hosts)
    # without relying on an installed console-script shebang.
    (libexec/"superset-cli.py").write <<~PY
      import sys

      from superset.cli.main import superset

      if __name__ == "__main__":
          sys.exit(superset())
    PY

    # Self-locating service launcher (lightrag pattern): derive libexec
    # from its own real path so it works from the keg bin/ symlink and
    # from the extracted standalone package. Only the python path and
    # var default are baked absolute; relocate_apache_superset in
    # pkg/build-standalone.sh rewrites exactly those two lines.
    (libexec/"apache-superset").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the apache-superset Homebrew formula. Do not edit.
      set -euo pipefail

      APACHE_SUPERSET_VERSION="__VERSION__"
      APACHE_SUPERSET_PYTHON="__PYTHON__"
      APACHE_SUPERSET_VAR_DEFAULT="__VAR__"

      apache_superset_usage() {
        cat <<'USAGE'
      Usage: apache-superset [command] [args]

        (no args) or `start`
            run the Gunicorn web server (gthread worker) on
            SUPERSET_BIND_ADDRESS:SUPERSET_PORT (defaults 127.0.0.1:18126;
            upstream's Docker default is 0.0.0.0:8088)
        db upgrade | init | fab ... | <superset cli args>
            pass through to the bundled Superset CLI, e.g.
              apache-superset db upgrade
              apache-superset fab create-admin --username admin \
                --email admin@example.com --password '<strong>' \
                --firstname Superset --lastname Admin
              apache-superset init
        worker
            run a Celery worker (alerts/reports, async SQL Lab, thumbnails)
        beat
            run Celery beat (scheduler for reports/cache warm-up tasks)

      External PostgreSQL (metadata database; psycopg2-binary driver
      included) and Redis (cache/Celery) are required. Configuration is
      read from the Python file named by SUPERSET_CONFIG_PATH (default
      <var>/apache-superset/superset_config.py, mode 600). Copy
      share/apache-superset/superset_config.py.sample there and replace
      the placeholder SECRET_KEY and database password before first use;
      see `brew info apache-superset` caveats for the full setup steps.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          apache_superset_usage
          exit 0
          ;;
        --version)
          printf 'apache-superset %s (upstream Apache Superset %s)\n' \
            "$APACHE_SUPERSET_VERSION" "$APACHE_SUPERSET_VERSION"
          exit 0
          ;;
      esac

      APACHE_SUPERSET_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      APACHE_SUPERSET_PREFIX="$(dirname -- "$APACHE_SUPERSET_LIBEXEC")"
      APACHE_SUPERSET_SAMPLE="$APACHE_SUPERSET_PREFIX/share/apache-superset/superset_config.py.sample"
      APACHE_SUPERSET_VAR="${SUPERSET_VAR:-$APACHE_SUPERSET_VAR_DEFAULT}"
      APACHE_SUPERSET_CONFIG="${SUPERSET_CONFIG_PATH:-$APACHE_SUPERSET_VAR/superset_config.py}"

      if [[ ! -f "$APACHE_SUPERSET_CONFIG" ]]; then
        printf 'apache-superset: error: config file not found: %s\n' "$APACHE_SUPERSET_CONFIG" >&2
        printf 'Create it (mode 600) from %s and set a strong SECRET_KEY, SQLALCHEMY_DATABASE_URI and Redis settings; see the caveats.\n' "$APACHE_SUPERSET_SAMPLE" >&2
        exit 1
      fi
      if [[ ! -r "$APACHE_SUPERSET_CONFIG" ]]; then
        printf 'apache-superset: error: config file is not readable: %s\n' "$APACHE_SUPERSET_CONFIG" >&2
        exit 1
      fi
      if grep -Eq '^[[:space:]]*SECRET_KEY[[:space:]]*=[[:space:]]*"CHANGE_ME_TO_A_COMPLEX_RANDOM_SECRET"' "$APACHE_SUPERSET_CONFIG"; then
        printf 'apache-superset: error: %s still contains the placeholder SECRET_KEY; generate one with `openssl rand -base64 42` and set it before starting.\n' "$APACHE_SUPERSET_CONFIG" >&2
        exit 1
      fi
      if grep -q 'CHANGE_ME@127.0.0.1:5432/superset' "$APACHE_SUPERSET_CONFIG"; then
        printf 'apache-superset: error: %s still contains the placeholder database password; set SQLALCHEMY_DATABASE_URI to your PostgreSQL connection string before starting.\n' "$APACHE_SUPERSET_CONFIG" >&2
        exit 1
      fi

      APACHE_SUPERSET_PYTHON_VERSION="$("$APACHE_SUPERSET_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$APACHE_SUPERSET_PYTHON_VERSION" != "3.12" ]]; then
        printf 'apache-superset: error: requires CPython 3.12 (the packaged wheels are built for it); found %s (%s).\n' \
          "${APACHE_SUPERSET_PYTHON_VERSION:-none}" "$APACHE_SUPERSET_PYTHON" >&2
        exit 1
      fi

      export PYTHONPATH="$APACHE_SUPERSET_LIBEXEC/site-packages${PYTHONPATH:+:$PYTHONPATH}"
      export SUPERSET_CONFIG_PATH="$APACHE_SUPERSET_CONFIG"
      export SUPERSET_HOME="${SUPERSET_HOME:-$APACHE_SUPERSET_VAR}"
      export SUPERSET_ENV="${SUPERSET_ENV:-production}"
      mkdir -p "$SUPERSET_HOME"
      cd "$SUPERSET_HOME"

      case "${1:-start}" in
        start)
          shift || true
          bind_address="${SUPERSET_BIND_ADDRESS:-127.0.0.1}"
          bind_port="${SUPERSET_PORT:-18126}"
          exec "$APACHE_SUPERSET_PYTHON" -m gunicorn \
            --bind "${bind_address}:${bind_port}" \
            --access-logfile "${ACCESS_LOG_FILE:--}" \
            --error-logfile "${ERROR_LOG_FILE:--}" \
            --workers "${SERVER_WORKER_AMOUNT:-1}" \
            --worker-class "${SERVER_WORKER_CLASS:-gthread}" \
            --threads "${SERVER_THREADS_AMOUNT:-20}" \
            --log-level "${GUNICORN_LOGLEVEL:-info}" \
            --timeout "${GUNICORN_TIMEOUT:-60}" \
            --keep-alive "${GUNICORN_KEEPALIVE:-2}" \
            --max-requests "${WORKER_MAX_REQUESTS:-0}" \
            --max-requests-jitter "${WORKER_MAX_REQUESTS_JITTER:-0}" \
            --limit-request-line "${SERVER_LIMIT_REQUEST_LINE:-0}" \
            --limit-request-field_size "${SERVER_LIMIT_REQUEST_FIELD_SIZE:-0}" \
            "superset.app:create_app()" "$@"
          ;;
        worker)
          shift
          exec "$APACHE_SUPERSET_PYTHON" -m celery \
            --app=superset.tasks.celery_app:app worker -O fair -l INFO \
            --concurrency="${CELERYD_CONCURRENCY:-2}" "$@"
          ;;
        beat)
          shift
          exec "$APACHE_SUPERSET_PYTHON" -m celery \
            --app=superset.tasks.celery_app:app beat \
            --pidfile="${CELERYBEAT_PIDFILE:-$SUPERSET_HOME/celerybeat.pid}" \
            -l INFO -s "$SUPERSET_HOME/celerybeat-schedule" "$@"
          ;;
        *)
          exec "$APACHE_SUPERSET_PYTHON" "$APACHE_SUPERSET_LIBEXEC/superset-cli.py" "$@"
          ;;
      esac
    EOS
    (libexec/"apache-superset").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__VAR__"     => (var/"apache-superset").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"apache-superset", placeholder, escaped
    end

    bin.install_symlink libexec/"apache-superset"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # State and operator config live under var/apache-superset (config
  # file, metadata cache/upload scratch and Celery beat schedule); create
  # the directory on install. The launcher also creates it on first use.
  post_install_steps do
    mkdir_p "apache-superset", base: :var
  end

  def caveats
    <<~EOS
      Apache Superset (#{version}) is a Python/Flask business
      intelligence platform with a prebuilt React frontend. The
      formula installs the pinned 6.1.0 PyPI sdist (built by the
      upstream release pipeline with the compiled web assets under
      superset/static/assets, so no Node/webpack build runs) plus the
      pinned requirements/base.txt closure into a CPython 3.12
      site-packages tree under libexec. Bundled Python scope: core
      Superset, the Flask/FAB stack, Celery, Gunicorn, Selenium, and the
      PostgreSQL driver psycopg2-binary. Not bundled: additional
      database driver extras (DuckDB, BigQuery, MySQL, ClickHouse,
      Snowflake, ...), Chromium/Chrome for report screenshots, and the
      PostgreSQL/Redis service binaries themselves. Bundled third-party
      subcomponents carry separate notices in the upstream NOTICE
      (including Inter and Fira Code fonts under SIL OFL-1.1); the
      project is Apache-2.0.

      Two external services are required, as in upstream's non-dev
      Compose stack; neither is bundled by this formula:
        1. PostgreSQL 16/17 (metadata database). Create the role and
           database first, e.g.:
             createuser --createdb superset
             createdb -O superset superset
        2. Redis 7 (cache and Celery broker/result backend). Run it on
           loopback (e.g. brew services start redis) or point the
           Redis settings in the config file at your server.

      Configuration: copy the packaged pristine sample and edit it,
      restricting it to mode 600 (it holds SECRET_KEY and the database
      password):
        cp #{pkgshare}/superset_config.py.sample #{var}/apache-superset/superset_config.py
        chmod 600 #{var}/apache-superset/superset_config.py
        $EDITOR #{var}/apache-superset/superset_config.py
      Replace at least:
        SECRET_KEY = "$(openssl rand -base64 42)"
        SQLALCHEMY_DATABASE_URI = "postgresql+psycopg2://superset:<password>@127.0.0.1:5432/superset"
      The launcher refuses while the sample's placeholder SECRET_KEY or
      database password is still present, and upstream Superset also
      refuses its own default SECRET_KEY. Keep SECRET_KEY stable across
      restarts and upgrades: Superset encrypts stored database
      credentials with it (a new key cannot decrypt existing encrypted
      values) and signs sessions. The file is referenced only through
      SUPERSET_CONFIG_PATH in the service environment, so the brew
      services environment file is not used for secrets and Homebrew's
      generated systemd unit (mode 0644) contains no secret values.
      Redis host/port can also be overridden with REDIS_HOST/REDIS_PORT
      in the service environment or edited in the config file; for an
      authenticated Redis also add the password to the Celery URLs.

      Initialize the metadata schema, create the first admin account,
      and sync roles/permissions once before starting the service (the
      launcher and brew service deliberately do not auto-migrate or
      create users). The commands need the same SUPERSET_CONFIG_PATH the
      service uses (set here in your shell; do not commit secrets):
        export SUPERSET_CONFIG_PATH="#{var}/apache-superset/superset_config.py"
        apache-superset db upgrade
        apache-superset fab create-admin --username admin --email admin@example.com --password '<strong password>' --firstname Superset --lastname Admin
        apache-superset init
      Re-run `apache-superset db upgrade` and `apache-superset init`
      after every formula upgrade (upstream's init container runs both
      idempotently). Sign in and change the admin password if you used
      a placeholder; there are no shipped default credentials.

      Port/bind: the brew service binds 127.0.0.1:18126
      (SUPERSET_BIND_ADDRESS/SUPERSET_PORT in the service environment;
      the launcher defaults to the same loopback bind, while upstream's
      Docker default listens on 0.0.0.0:8088). The server speaks plain
      HTTP; front it with your own TLS reverse proxy for LAN or public
      access. Keep SUPERSET_ENV=production (the service default) so
      Flask-Limiter rate limiting is active. Manage the service with:
        brew services start heretek-ai/tap/apache-superset
      The service logs to #{var}/log/apache-superset.log.

      Celery worker/beat (scheduled queries, alerts/reports, thumbnails
      and cache warm-up) are not started by the brew service. Run them
      explicitly with the same config environment when you need those
      features:
        apache-superset worker
        apache-superset beat
      Report/dashboard screenshot generation uses Selenium and needs a
      Chrome/Chromium browser binary on PATH, which is not bundled.
      Runtime config state lives under #{var}/apache-superset (config
      file, uploaded/cached data and Celery beat schedule) and persists
      across upgrades; back it up together with the PostgreSQL database.
      `brew uninstall apache-superset` does not delete it.

      The standalone package (pkg/packages.json) ships the same launcher,
      superset-cli shim, pinned wheels/site-packages and config sample.
      Its relocation rewrites the baked python path to python3.12 from
      PATH and defaults SUPERSET_VAR to <package>/var/apache-superset
      (SUPERSET_VAR still overrides), so host CPython 3.12, the base
      glibc/zlib/libstdc++ loader libraries, external PostgreSQL and
      external Redis are required. No brew post_install runs for the
      standalone package: create <package>/var/apache-superset and seed
      superset_config.py there from share/apache-superset/
      superset_config.py.sample, chmod 600, then run bin/apache-superset
      with SUPERSET_CONFIG_PATH pointing at it.
    EOS
  end

  service do
    run [opt_bin/"apache-superset"]
    keep_alive true
    working_dir var
    environment_variables PATH:                  std_service_path_env,
                          SUPERSET_VAR:          (var/"apache-superset").to_s,
                          SUPERSET_CONFIG_PATH:  (var/"apache-superset/superset_config.py").to_s,
                          SUPERSET_BIND_ADDRESS: "127.0.0.1",
                          SUPERSET_PORT:         "18126",
                          SUPERSET_ENV:          "production"
    log_path var/"log/apache-superset.log"
    error_log_path var/"log/apache-superset.log"
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula): the vendored wheel
    # extensions must not reference missing libs.
    extensions = [
      Dir[libexec/"site-packages/numpy/core/_multiarray_umath.cpython-312-*.so"].first,
      Dir[libexec/"site-packages/pyarrow/_compute.cpython-312-*.so"].first,
    ]
    extensions.each { |ext| assert ext, "expected a vendored wheel extension in the keg" }
    out = shell_output("ldd #{extensions.join(" ")} 2>&1")
    refute_match(/not found/, out)

    # 2. Launcher CLI behaviour: --help/--version answer without a
    # config, DB, Redis, or writable var tree.
    assert_predicate bin/"apache-superset", :executable?
    assert_predicate libexec/"apache-superset", :executable?
    assert_predicate libexec/"superset-cli.py", :file?
    shell_output("bash -n #{libexec}/apache-superset")
    phantom_var = testpath/"must-not-be-created"
    help = shell_output("SUPERSET_VAR=#{phantom_var} #{bin}/apache-superset --help")
    assert_match "Usage: apache-superset", help
    assert_match "18126", help
    version_out = shell_output("SUPERSET_VAR=#{phantom_var} #{bin}/apache-superset --version")
    assert_match "apache-superset #{version} (upstream Apache Superset #{version})", version_out
    refute_path_exists phantom_var

    # 3. Missing config fails closed naming the path/sample and creates
    # no state; placeholder secret/password are refused before startup.
    output = shell_output(
      "SUPERSET_VAR=#{phantom_var} #{bin}/apache-superset db upgrade 2>&1", 1
    )
    assert_match "config file not found", output
    assert_match "superset_config.py.sample", output
    refute_path_exists phantom_var

    sentinel_config = testpath/"sentinel_config.py"
    sentinel_config.write 'SECRET_KEY = "CHANGE_ME_TO_A_COMPLEX_RANDOM_SECRET"' + "\n"
    output = shell_output(
      "SUPERSET_CONFIG_PATH=#{sentinel_config} #{bin}/apache-superset db upgrade 2>&1", 1
    )
    assert_match "placeholder SECRET_KEY", output
    refute_path_exists phantom_var

    placeholder_db_config = testpath/"placeholder_db_config.py"
    placeholder_db_config.write <<~CONFIG
      SECRET_KEY = "real-secret"
      SQLALCHEMY_DATABASE_URI = "postgresql+psycopg2://superset:CHANGE_ME@127.0.0.1:5432/superset"
    CONFIG
    output = shell_output(
      "SUPERSET_CONFIG_PATH=#{placeholder_db_config} #{bin}/apache-superset db upgrade 2>&1", 1
    )
    assert_match "placeholder database password", output
    refute_path_exists phantom_var

    # 4. Keg layout: pinned wheel closure, built web assets, package
    # metadata and sample config. No baked interpreter console scripts.
    assert_path_exists libexec/"site-packages/superset/config.py"
    assert_path_exists libexec/"site-packages/superset/static/assets/manifest.json"
    assert_path_exists libexec/"site-packages/superset/migrations/alembic.ini"
    assert_path_exists libexec/"site-packages/apache_superset-6.1.0.dist-info"
    assert_path_exists libexec/"site-packages/apache_superset_core-0.1.0.dist-info"
    assert_path_exists libexec/"site-packages/gunicorn/__init__.py"
    assert_path_exists libexec/"site-packages/celery/__init__.py"
    assert_path_exists libexec/"site-packages/psycopg2/__init__.py"
    refute_path_exists libexec/"site-packages/bin"
    assert_path_exists pkgshare/"superset_config.py.sample"
    sample = (pkgshare/"superset_config.py.sample").read
    assert_match "CHANGE_ME_TO_A_COMPLEX_RANDOM_SECRET", sample
    assert_match "SQLALCHEMY_DATABASE_URI", sample
    assert_match "CHANGE_ME@127.0.0.1:5432/superset", sample
    assert_match "RedisCache", sample

    # 5. Runtime wiring: imports and package metadata resolve against
    # the vendored site-packages without a config or network.
    python = formula_opt_bin("python@3.12")/"python3.12"
    probe = shell_output(
      "PYTHONPATH=#{libexec}/site-packages #{python} -c '" \
      "import gunicorn, celery, psycopg2, superset; " \
      "from importlib.metadata import version; " \
      "print(version(\"apache_superset\"))'",
    )
    assert_match version.to_s, probe
    launcher = (libexec/"apache-superset").read
    assert_match "18126", launcher
    assert_match "3.12", launcher
    assert_match "SUPERSET_CONFIG_PATH", launcher
    assert_match "superset_config.py", caveats
    assert_match "chmod 600", caveats
    assert_match "SECRET_KEY", caveats
    assert_match "SQLALCHEMY_DATABASE_URI", caveats
    assert_match "PostgreSQL", caveats
    assert_match "Redis", caveats
    assert_match "db upgrade", caveats
    assert_match "fab create-admin", caveats
    assert_match "127.0.0.1:18126", caveats
    assert_match "python3.12", caveats
    assert_match "Not bundled", caveats
    assert_match "Apache-2.0", caveats

    # 6. Generated unit carries only loopback/bind/config path and PATH;
    # no credentials are baked into it.
    generated = service.to_systemd_unit
    assert_match "18126", generated
    assert_match "127.0.0.1", generated
    assert_match "SUPERSET_CONFIG_PATH=#{var}/apache-superset/superset_config.py", generated
    refute_match(%r{SECRET_KEY|SQLALCHEMY_DATABASE_URI|postgresql://}, generated)

    # 7. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "python", manifest["runtime"]
  end
end
