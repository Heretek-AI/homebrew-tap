class Mybibliotheca < Formula
  include Language::Python::Virtualenv

  desc "Self-hosted personal library and reading tracker"
  homepage "https://github.com/pickles4evaaaa/mybibliotheca"
  url "https://github.com/pickles4evaaaa/mybibliotheca/archive/refs/tags/v3.0.4.tar.gz"
  sha256 "d733f5ee2213b2666692fed48426bfcabb291ff9ea1d29c031f612e66f924e00"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream's canonical distribution is the Docker Compose stack in
  # docker-compose.yml (app image pickles4evaaaa/mybibliotheca plus
  # postgres:17-alpine and redis:7.4-alpine sidecars). This formula
  # packages the app alone: the pinned source tarball is installed
  # into a keg-owned venv (requirements.txt minus the test-only
  # pytest stack), and the `mybibliotheca` launcher execs the venv
  # python on run.py's gunicorn invocation with relocatable state
  # paths (see caveats). PostgreSQL stays external, as with fider /
  # pgbackweb / gamevault in this tap: create an empty
  # bibliotheca database and user and supply POSTGRES_* (or
  # POSTGRES_DSN) through the service env file. Redis is optional:
  # upstream treats cache failures as misses
  # (app/infrastructure/redis_cache.py) and the default
  # SESSION_TYPE=filesystem needs no server, so no redis is bundled.
  #
  # Fresh installs bootstrap natively on PostgreSQL
  # (app/infrastructure/persistence_state.py:
  # _bootstrap_native_postgres_install initializes the schema and
  # writes the backend marker on first boot). The embedded KuzuDB
  # server path still ships in the pinned requirements (kuzu is how
  # existing libraries upgrade via the in-app migration wizard), but
  # at v3.0.4 Kuzu mode is not a usable service: every non-wizard
  # route returns 503 postgres_migration_required until cutover
  # (app/__init__.py before_request), so this formula never defaults
  # to it. Upgrades of a legacy Kuzu library follow the wizard in
  # the caveats.
  # PostgreSQL backup/restore (app/services/postgres_backup_service.py)
  # shells out to pg_dump/pg_restore by name (overridable via
  # PG_DUMP_BIN/PG_RESTORE_BIN). The brew libpq keg supplies the
  # client tools without bundling a PostgreSQL server; it is
  # keg-only, so the launcher prepends its bin dir to PATH.
  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on "libpq"
  depends_on "python@3.13"
  # ISBN photo scan execs the tesseract binary by name via
  # pytesseract (app/ocr_scanner.py); pyzbar loads libzbar at import
  # time when the scanner module is exercised. Neither is needed to
  # boot or serve library features (the scanner degrades to
  # OCR_AVAILABLE=False), but scan-a-cover is a headline feature,
  # so declare both rather than leaving them to the host.
  depends_on "tesseract"
  depends_on "zbar"
  # Several vendored wheels (brotli, Pillow, zstd, ...) link the
  # system libz.so.1; declaring the keg-only brew zlib makes that a
  # declared dependency so `brew linkage --test` stays clean
  # instead of flagging an unwanted system library.
  depends_on "zlib"

  # The macOS wheels vendor their libraries as relocatable dylibs
  # loaded via @loader_path/@rpath (see the install-time ID rewrite
  # below); keep brew's keg finish from rewriting those install
  # names to long opt paths that do not fit the Mach-O headers.
  preserve_rpath

  def install
    # App + config live under libexec; the venv sits beside them so
    # the launcher can exec libexec/venv/bin/python with cwd=libexec
    # (run.py/config.py resolve templates, static assets and the
    # data directory relative to the source tree, exactly as in the
    # upstream Docker image layout where WORKDIR=/app).
    libexec.install "app", "config.py", "run.py"
    # prompts/ is read by app/services/ai_service.py relative to the
    # app package root (libexec/prompts/book_extraction.mustache, with
    # an in-code fallback prompt), and pyproject.toml is read by
    # app/auth.py for the displayed app version. Both ship in the
    # upstream Docker image (COPY . .), so install them beside app/.
    libexec.install "prompts", "pyproject.toml"
    libexec.install "requirements.txt" if File.exist?("requirements.txt")

    # Pinned to the exact freeze resolved from upstream
    # requirements.txt (v3.0.4) on CPython 3.13 at packaging time,
    # minus the test-only pytest stack. opencv-python-headless
    # replaces upstream's opencv-python at the same version on
    # Linux only (see the OS.linux? append below): the scanner only
    # uses cv2 image arrays, and the headless wheel needs no
    # libGL/Qt host libraries. psycopg[binary,pool]'s
    # bundled libpq binary wheel lets clients reach an external
    # PostgreSQL server without a system libpq. redis is the
    # optional cache client only (no server bundled).
    #
    # Wheels only (openregex pattern): Homebrew's virtualenv helper
    # forces pip --no-binary=:all:, and kuzu 0.11.3 has no sdist
    # build (its wheel is a prebuilt extension module), so pip would
    # try to compile Kuzu from source and fail. Install the same
    # pinned closure with uv --only-binary into a venv created
    # without pip, and keep uv as a build-only dependency.
    virtualenv_create(libexec/"venv", "python3.13")
    deps = [
      "backports.zstd==1.9.0", "blinker==1.9.0", "brotli==1.2.1",
      "cachelib==0.17.2", "certifi==2026.11.20", "cffi==2.1.1",
      "charset-normalizer==3.5.3", "click==8.5.1",
      "cryptography==50.0.2", "dnspython==2.9.2",
      "email-validator==2.3.0", "Flask-Compress==1.25", "Flask-Mail==0.10.0",
      "Flask-Login==0.6.3", "Flask-Session==0.8.0",
      "Flask-WTF==1.3.0", "Flask==3.1.3", "gunicorn==26.2.0",
      "idna==3.22", "itsdangerous==2.2.0", "Jinja2==3.1.6",
      "kuzu==0.11.3", "MarkupSafe==3.0.4", "mistune==3.4.0",
      "msgspec==0.23.0", "numpy==2.5.4", "packaging==26.4",
      "Pillow==13.0.0", "psutil==7.2.2", "psycopg-binary==3.3.6",
      "psycopg-pool==3.3.4", "psycopg==3.3.6", "pycparser==3.12",
      "pystache==0.6.8", "pytesseract==0.3.13",
      "python-dotenv==1.2.4", "pytz==2026.5", "pyzbar==0.1.9",
      "redis==8.1.0", "requests==2.34.2", "scrypt==0.9.4",
      "typing_extensions==4.16.0", "urllib3==2.8.1",
      "Werkzeug==3.1.9", "WTForms==3.2.2"
    ]
    # opencv-python-headless is Linux-only in this formula: its macOS
    # wheel bundles flat-namespace dylibs (cv2/.dylibs/libb2.1.dylib,
    # libtheoradec.1.dylib, libtheoraenc.1.dylib in 5.0.0.93, also
    # present in 4.10/4.11) that fail Homebrew's installed-formula
    # audit (check_flat_namespace) in test-bot's audit step on macOS;
    # the manylinux wheel has no Mach-O audit. Upstream's scanner
    # imports cv2 inside one try/except (app/ocr_scanner.py sets
    # OCR_AVAILABLE=False without it) and the scan route answers a
    # clean JSON error, so macOS installs lose only ISBN photo scan.
    deps << "opencv-python-headless==5.0.0.93" if OS.linux?
    system "uv", "pip", "install",
           "--python", (libexec/"venv/bin/python").to_s,
           "--only-binary", ":all:",
           "--no-cache",
           *deps

    # The manylinux wheels bundle their own libraries but link the
    # system libz.so.1, which `brew linkage --test` flags as an
    # unwanted system library (declaring zlib alone is not enough:
    # the checker resolves by rpath, and the wheels carry none).
    # Relocate every ELF whose DT_NEEDED includes libz.so.1 onto
    # the declared keg-only brew zlib, mirroring project-maya's
    # patchelf pass. The SONAME matches (brew zlib ships
    # libz.so.1), so no loader change is needed beyond the rpath.
    # The wheels already carry $ORIGIN/../<pkg>.libs rpaths for
    # their bundled libraries, which must be preserved, so append
    # the zlib lib dir to whatever rpath each ELF already has
    # instead of replacing it. --force-rpath keeps the result as
    # DT_RPATH (not DT_RUNPATH): patchelf otherwise converts an
    # existing DT_RPATH to DT_RUNPATH, and brew's linkage checker
    # only honors DT_RPATH when resolving.
    if OS.linux?
      zlib_lib = formula_opt_lib("zlib")
      Dir["#{libexec}/venv/**/*.so", "#{libexec}/venv/**/*.so.*"].uniq.each do |path|
        next if File.symlink?(path) || !File.file?(path)
        next if File.binread(path, 4) != "\x7FELF"

        # readelf pads its columns, so match the soname loosely
        # rather than the full "(NEEDED) Shared library: [...]" line.
        needed = `readelf -d #{path} 2>/dev/null`
        next unless needed.match?(/\(NEEDED\)\s+Shared library: \[libz\.so\.1\]/)

        existing = `patchelf --print-rpath #{path}`.strip
        new_rpath = existing.empty? ? zlib_lib.to_s : "#{existing}:#{zlib_lib}"
        system "patchelf", "--force-rpath", "--set-rpath", new_rpath, path
      end
    end

    # Vendored macOS wheel dylibs (psycopg_binary, Pillow, numpy,
    # scrypt) carry delocate's placeholder install names
    # (/DLC/<pkg>/.dylibs/<lib>.dylib) and are loaded by their
    # consumers via @loader_path. Homebrew's keg finish rewrites
    # every dylib ID to the long opt path, which does not fit these
    # headers (MachO::HeaderPadError, "Failed to fix install
    # linkage" during `brew install --build-bottle`). Rewrite the
    # placeholder IDs to short relocatable @rpath names here (the
    # new name is always shorter than the /DLC/ placeholder;
    # change_dylib_id re-signs on arm64); the preserve_rpath
    # declaration above then makes brew's finish leave the @rpath
    # IDs untouched.
    if OS.mac?
      # Find.find, not Dir glob: the vendored libs live in
      # dot-directories (e.g. psycopg_binary/.dylibs/) that a
      # **/*.dylib glob silently skips without File::FNM_DOTMATCH.
      Find.find(libexec/"venv") do |path|
        next unless path.end_with?(".dylib")
        next if File.symlink?(path) || !File.file?(path)

        macho_path = MachOPathname.wrap(path)
        current_id = macho_path.dylib_id
        next unless current_id&.start_with?("/DLC/")

        new_id = "@rpath/#{File.basename(path)}"
        next if new_id.length > current_id.length

        change_dylib_id macho_path, new_id
      end
    end

    # The launcher is the only entry point. It mirrors the upstream
    # Docker CMD (gunicorn sync workers, no-sendfile, 300s timeout)
    # and the docker-entrypoint worker clamp (Kuzu modes force one
    # worker), but binds loopback on the tap port instead of
    # upstream's 0.0.0.0:5054. State defaults derive from the
    # launcher's own real location so the keg stays relocatable;
    # MYBIBLIOTHECA_VAR / KUZU_DB_PATH / APP_DATA_DIR still override.
    # The keg `data` symlink (created below; state dir protected
    # in post_install_steps) keeps upstream's basedir-relative
    # covers/uploads/flask_sessions under var/mybibliotheca across
    # upgrades.
    (libexec/"mybibliotheca").write <<~SH
      #!/usr/bin/env bash
      set -euo pipefail

      # Resolve the launcher's real directory (libexec) through any
      # symlinks so the venv python, the data/Kuzu defaults and the
      # var default all derive from the installed keg location.
      launcher_dir="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
      venv_python="${launcher_dir}/venv/bin/python"

      # State root: operator override wins, otherwise the Homebrew
      # prefix var dir. launcher_dir is <prefix>/Cellar/mybibliotheca/
      # <version>/libexec, so four dirname steps reach the prefix --
      # the same ../../../../var the keg data symlink points at.
      var_root="${MYBIBLIOTHECA_VAR:-$(dirname -- "$(dirname -- "$(dirname -- "$(dirname -- "${launcher_dir}")")")")/var/mybibliotheca}"
      export KUZU_DB_PATH="${KUZU_DB_PATH:-${var_root}/kuzu}"
      export APP_DATA_DIR="${APP_DATA_DIR:-${var_root}}"
      export GRAPH_DATABASE_ENABLED="${GRAPH_DATABASE_ENABLED:-true}"
      export SESSION_TYPE="${SESSION_TYPE:-filesystem}"
      export PATH="${MYBIBLIOTHECA_PG_BIN:+${MYBIBLIOTHECA_PG_BIN}:}#{formula_opt_bin("libpq")}:${PATH}"

      # Refuse to start outside the keg: a missing venv python means
      # a broken/partial install, not a state problem to paper over.
      if [[ ! -x "${venv_python}" ]]; then
        printf 'mybibliotheca: venv python not found at %s\\n' "${venv_python}" >&2
        exit 1
      fi

      # Run from libexec (as the app does after exec below) so any
      # relative KUZU_DB_PATH / APP_DATA_DIR overrides resolve the
      # same way in this launcher and in the app's persistence code.
      cd -- "${launcher_dir}"

      # PostgreSQL presence decides the backend at first boot
      # (persistence_state._postgres_is_configured): with no
      # POSTGRES_DSN/DATABASE_URL/POSTGRES_HOST+DB+USER the app
      # boots in Kuzu mode, where every non-wizard route answers
      # 503 postgres_migration_required. Fail loudly here with the
      # fix instead of serving a login-only wizard forever.
      postgres_configured=0
      # Upstream lowercases DATABASE_URL before the scheme check
      # (persistence_state._postgres_is_configured); mirror that here.
      database_url_lower="$(printf '%s' "${DATABASE_URL:-}" | tr '[:upper:]' '[:lower:]')"
      if [[ -n "${POSTGRES_DSN:-}" ]]; then
        postgres_configured=1
      elif [[ -n "${database_url_lower}" && \
              ( "${database_url_lower}" == postgres://* || \
                "${database_url_lower}" == postgresql://* || \
                "${database_url_lower}" == postgresql+psycopg://* ) ]]; then
        postgres_configured=1
      elif [[ -n "${POSTGRES_HOST:-}" && -n "${POSTGRES_DB:-}" && -n "${POSTGRES_USER:-}" ]]; then
        postgres_configured=1
      fi
      if [[ "${postgres_configured}" -ne 1 ]]; then
        printf '%b\n' \
          'mybibliotheca: no PostgreSQL configured (POSTGRES_DSN, a postgres DATABASE_URL, or POSTGRES_HOST+POSTGRES_DB+POSTGRES_USER is required).' \
          'Without it the app boots in legacy Kuzu mode, where all library routes return 503 postgres_migration_required.' \
          'Create an empty bibliotheca database/user and supply the POSTGRES_* variables (see: brew info heretek-ai/tap/mybibliotheca).' >&2
        exit 1
      fi

      # Materialize the keg `data` symlink target before exec:
      # config.py resolves data/ from its own __file__ directory
      # (libexec/data) and makedirs covers/uploads there at import,
      # so a dangling symlink (state dir not yet created, e.g. the
      # brew test sandbox) would fail worker boot with
      # PermissionError instead of the PostgreSQL error. Creating
      # the state root here keeps the basedir-relative layout and
      # matches what post_install_steps does for the real prefix.
      # A real libexec/data directory (operator-copied legacy tree)
      # is left untouched.
      if [[ -L "${launcher_dir}/data" && ! -e "${launcher_dir}/data" ]]; then
        mkdir -p -- "${var_root}"
      fi

      # Worker clamp, mirroring docker-entrypoint.sh: PostgreSQL
      # serves the configured WORKERS (default 6); any Kuzu-active
      # or pending-cutover state forces one worker. The state file
      # is read defensively: a malformed state must fail closed
      # rather than guess a backend. Its location mirrors
      # persistence_state._state_path(): the explicit
      # MYBIBLIOTHECA_PERSISTENCE_STATE_PATH override wins, otherwise
      # APP_DATA_DIR (defaulted to the state root above).
      if [[ -n "${MYBIBLIOTHECA_PERSISTENCE_STATE_PATH:-}" ]]; then
        state_path="${MYBIBLIOTHECA_PERSISTENCE_STATE_PATH}"
      else
        state_path="${APP_DATA_DIR}/persistence_state.json"
      fi
      case "${state_path}" in
        /*) ;;
        *) state_path="${launcher_dir}/${state_path}" ;;
      esac
      active_backend="postgres"
      if [[ -f "${state_path}" ]]; then
        active_backend="$("${venv_python}" -c 'import json,sys
      try:
          state = json.load(open(sys.argv[1], encoding="utf-8"))
          backend = state.get("backend", "")
          if backend == "postgres" and not state.get("migration_run_id"):
              raise ValueError("postgres backend has no migration_run_id")
      except Exception as exc:
          print(f"invalid persistence state: {exc}", file=sys.stderr)
          raise SystemExit(1)
      print(backend)' "${state_path}")"
        if [[ "${active_backend}" != "postgres" && "${active_backend}" != "kuzu" ]]; then
          printf 'mybibliotheca: invalid persistence backend in %s\\n' "${state_path}" >&2
          exit 1
        fi
      # Upstream _has_legacy_kuzu_database uses exists(): the
      # database may be a regular file or a directory.
      elif [[ ! -e "${KUZU_DB_PATH}/bibliotheca.db" ]]; then
        active_backend="postgres"
      else
        active_backend="kuzu"
      fi
      pending_cutover_path="$(dirname -- "${state_path}")/persistence_cutover_pending.json"
      if [[ -f "${pending_cutover_path}" ]]; then
        active_backend="pending_cutover"
      fi

      workers="${WORKERS:-6}"
      case "${workers}" in
        ''|*[!0-9]*) workers=6 ;;
      esac
      # Bound the digit string before arithmetic: Bash int64 wraps
      # on oversized inputs (18446744073709551617 -> 1), which would
      # defeat the comparisons below. Strip leading zeros, then any
      # remaining 3+-digit value exceeds the 32 cap.
      while [[ ${#workers} -gt 1 && ${workers} == 0* ]]; do
        workers="${workers#0}"
      done
      if [[ ${#workers} -gt 2 ]]; then workers=32; fi
      if [[ "${workers}" -lt 1 ]]; then workers=6; fi
      if [[ "${workers}" -gt 32 ]]; then workers=32; fi
      if [[ "${active_backend}" == "kuzu" || "${active_backend}" == "pending_cutover" ]]; then
        workers=1
      fi

      cd -- "${launcher_dir}"
      # shellcheck disable=SC2086 # workers/log-level are single args by construction
      exec "${venv_python}" -m gunicorn \
        --worker-class sync --no-sendfile \
        -w "${workers}" --threads 1 \
        -b "127.0.0.1:${MYBIBLIOTHECA_PORT:-18033}" \
        --timeout 300 --graceful-timeout 300 \
        --error-logfile - --access-logfile - \
        run:app
    SH
    chmod 0755, libexec/"mybibliotheca"
    bin.install_symlink libexec/"mybibliotheca" => "mybibliotheca"

    # Keg data symlink: `data` under the app tree -> a RELATIVE
    # link to the prefix var dir (../../../../var/mybibliotheca
    # from Cellar/mybibliotheca/3.0.4/libexec). A relative target
    # survives bottle relocation to any HOMEBREW_PREFIX and lets
    # `brew test` (read-only keg) resolve var/ without writing the
    # Cellar. Created here so it ships in the bottle; the target
    # directories are created in post_install_steps. Never an
    # absolute link: it would escape a relocated prefix and break
    # test-bot's read-only keg.
    data_link = libexec/"data"
    if !data_link.exist? && !data_link.symlink?
      data_link.make_symlink(Pathname.new("../../../../var/mybibliotheca"))
    end

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # The keg `data` symlink (libexec/data -> var/mybibliotheca) keeps
  # upstream's basedir-relative data directory (config.py basedir is
  # the directory holding config.py) persistent across upgrades:
  # the Cellar keg is replaced on upgrade while var/ persists. The
  # link itself ships in the bottle (see install); this step only
  # creates/protects the state directory, like stump/bluesky-pds.
  post_install_steps do
    mkdir_p "mybibliotheca", base: :var
    # Upstream config.py makedirs data/covers,data/uploads and
    # data/flask_sessions at import; pre-create them so first boot
    # (and `brew test` against a read-only keg via the relative
    # data link) never needs to write inside the Cellar.
    mkdir_p "mybibliotheca/covers", base: :var
    mkdir_p "mybibliotheca/uploads", base: :var
    mkdir_p "mybibliotheca/flask_sessions", base: :var
    set_permissions "mybibliotheca", "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      MyBibliotheca (#{version}) is a self-hosted personal library and
      reading tracker (Flask + Bootstrap UI, ISBN/Google Books/OpenLibrary
      metadata, monthly wrap-up images, multi-user auth). Upstream ships
      only a Docker Compose stack (app + PostgreSQL 17 + Redis); this
      formula installs the app alone from the pinned source tarball
      into a keg venv and runs it as a single loopback service.
      PostgreSQL is required and external; Redis is optional (cache
      misses fall back gracefully, sessions default to filesystem).

      PostgreSQL (required before first start):
      Create an empty database and user first, e.g. on a PostgreSQL 17
      server:
        createuser --pwprompt --createdb bibliotheca   # or via your DBA tooling
        createdb -O bibliotheca bibliotheca
      Then supply five variables. A fresh install bootstraps its
      schema natively on PostgreSQL at first boot and records the
      choice in #{var}/mybibliotheca/persistence_state.json; there is
      no migration command to run. Legacy Kuzu libraries are NOT
      auto-migrated: with a bibliotheca.db present the app stays in
      Kuzu mode (all library routes answer 503
      postgres_migration_required) until an administrator completes
      Admin -> Database Migration in the wizard (see Upgrading below).
        SECRET_KEY             strong random key (openssl rand -hex 32)
        SECURITY_PASSWORD_SALT strong random salt (openssl rand -hex 32)
        POSTGRES_HOST / POSTGRES_PORT (default 5432) / POSTGRES_DB=bibliotheca
        POSTGRES_USER=bibliotheca and POSTGRES_PASSWORD=<db password>
      Or set POSTGRES_DSN=postgresql://bibliotheca:<pct-encoded password>@host:5432/bibliotheca
      instead of the POSTGRES_* pieces. Never commit secrets to this
      formula's environment_variables.

      For the brew-managed service, supply the variables through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades).
      Resolve the config home the way brew does (XDG vars win over
      ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/mybibliotheca.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        SECRET_KEY=<openssl rand -hex 32 output>
        SECURITY_PASSWORD_SALT=<openssl rand -hex 32 output>
        POSTGRES_HOST=127.0.0.1
        POSTGRES_PORT=5432
        POSTGRES_DB=bibliotheca
        POSTGRES_USER=bibliotheca
        POSTGRES_PASSWORD=<db password>
      Then start the (non-sudo) user service:
        brew services start mybibliotheca
      Homebrew skips the file if it is group- or world-writable (hence
      600 above). On Homebrew < 6.0.15 the env file is ignored:
      upgrade Homebrew, or run `mybibliotheca` directly with the
      variables set in your shell instead of via the service.
      On Linux, note that Homebrew merges service env values into the
      generated systemd user unit (mode 0644), so any local user who
      can traverse your home directory can read the database password
      from the unit; on a multi-user host run `mybibliotheca` directly
      with the variables in a mode-600 file sourced by your own shell.

      The brew service binds 127.0.0.1:18033 (MYBIBLIOTHECA_PORT in
      the launcher; upstream's default is 0.0.0.0:5054). Override
      MYBIBLIOTHECA_PORT in the same service env file to change it.
      For public use, front it with your own TLS reverse proxy; TLS
      termination is not bundled. On first start, register the
      administrator account promptly on the loopback bind
      (the app creates it via the setup flow).

      State lives under #{var}/mybibliotheca (KuzuDB upgrade path,
      covers, uploads, flask_sessions, backups, and the persistence
      markers). The keg `data` symlink
      (#{libexec}/data -> #{var}/mybibliotheca) keeps upstream's
      basedir-relative data directory there across upgrades; if an
      older keg has a real #{libexec}/data directory instead, move
      its contents into #{var}/mybibliotheca by hand before first
      start (covered by the backup step below).

      Upgrading a legacy Kuzu library (advanced; only for installs
      that already have a Kuzu bibliotheca.db):
      1) Back up #{var}/mybibliotheca AND the PostgreSQL database.
      2) Start the service with POSTGRES_* set. With a legacy
         bibliotheca.db present the app stays on Kuzu (503
         postgres_migration_required on library routes) and the
         admin is routed to Admin -> Database Migration.
      3) In the wizard, in order: create and verify the Kuzu backup,
         run the PostgreSQL check (target must be empty), schedule
         the migration, and confirm PostgreSQL is reported active.
         Keep data/kuzu and the verified backup until confirmed;
         direct rollback to Kuzu is disabled after cutover.

      Backups: the in-app backup manager captures PostgreSQL with
      pg_dump/pg_restore (custom format, validated before publish).
      The brew `libpq` dependency supplies those client tools; the
      launcher prepends its bin dir to PATH and honors PG_DUMP_BIN /
      PG_RESTORE_BIN overrides. The MyBibliotheca database password
      is passed to pg_dump via the PostgreSQL environment, never on
      the command line.

      OCR ISBN scan: scanning a cover photo for an ISBN uses the
      tesseract binary (brew `tesseract` dependency) and libzbar
      (brew `zbar` dependency) for barcode detection; without them
      the feature reports unavailable but the library itself runs.
      opencv is the headless wheel on Linux (no display/GUI libraries
      needed). The macOS bottle ships without the opencv wheel (its
      bundled .dylibs are flat-namespace and fail Homebrew's audit),
      so on macOS the scan feature reports unavailable while the
      library itself runs normally.

      Optional Redis cache: set CACHE_REDIS_URL=redis://127.0.0.1:6379/1
      (and optionally CACHE_REDIS_PREFIX / KUZU_REDIS_CACHE_TTL_SECONDS)
      in the service env file to enable the shared cache. No Redis
      server is bundled; connection failures are treated as cache
      misses. SESSION_TYPE=redis additionally requires REDIS_HOST /
      REDIS_PORT / REDIS_PASSWORD / REDIS_SESSION_DB.

      Update checks: administrators see a "new update available"
      banner when a newer GitHub release exists (checked at most
      every ~6 hours). Set UPDATE_CHECK_ENABLED=false in the env
      file to disable all outbound update checks.

      Manage the service with:
        brew services start mybibliotheca
        brew services stop mybibliotheca
      The service logs to #{var}/log/mybibliotheca.log.

      Note: no standalone .tar.zst package (pkg/packages.json) is
      published for this formula yet. The keg venv is bound to the
      Homebrew prefix and the libexec/data symlink points at the
      prefix var dir, so a relocatable LXC package needs a
      relocate step (or a first-run venv under var/, as whishper
      and kyojin do); use the bottle/service form above.
    EOS
  end

  service do
    run [opt_bin/"mybibliotheca"]
    keep_alive true
    working_dir var
    environment_variables PATH:               std_service_path_env,
                          MYBIBLIOTHECA_PORT: "18033"
    log_path var/"log/mybibliotheca.log"
    error_log_path var/"log/mybibliotheca.log"
  end

  test do
    # 1. Launcher wiring: the bin entry resolves to the keg launcher
    # and the venv python it execs exists.
    assert_predicate bin/"mybibliotheca", :executable?
    assert_predicate libexec/"mybibliotheca", :executable?
    assert_predicate libexec/"venv/bin/python", :executable?

    # 2. Without PostgreSQL configured the launcher refuses to boot
    # (Kuzu mode would serve only the migration wizard behind 503s)
    # and names the missing variables, creating no state.
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} " \
      "MYBIBLIOTHECA_VAR=#{testpath}/var-check #{bin}/mybibliotheca 2>&1", 1
    )
    assert_match "no PostgreSQL configured", output
    assert_match "POSTGRES_DSN", output
    refute_path_exists testpath/"var-check"

    # 3. With PostgreSQL configured but unreachable, startup fails
    # closed on the database connection (native bootstrapping cannot
    # initialize the schema) instead of falling back to Kuzu. The
    # state root is an isolated testpath dir (pre-seeded with the
    # data/* dirs config.py would makedirs at import), because
    # `brew test` runs against a read-only keg: the relative data
    # link resolves into the real prefix var/, so point
    # MYBIBLIOTHECA_VAR at writable testpath storage instead.
    (testpath/"var-check/covers").mkpath
    (testpath/"var-check/uploads").mkpath
    (testpath/"var-check/flask_sessions").mkpath
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} " \
      "SECRET_KEY=test-secret-for-formula-test-only " \
      "SECURITY_PASSWORD_SALT=test-salt-for-formula-test-only " \
      "POSTGRES_HOST=127.0.0.1 POSTGRES_PORT=1 " \
      "POSTGRES_DB=bibliotheca POSTGRES_USER=bibliotheca " \
      "POSTGRES_PASSWORD=test-password " \
      "POSTGRES_CONNECT_TIMEOUT=2 " \
      "MYBIBLIOTHECA_VAR=#{testpath}/var-check #{bin}/mybibliotheca 2>&1", 1
    )
    assert_match(/PoolTimeout|connection failed|ConnectTimeout/, output)
    refute_path_exists testpath/"var-check/persistence_state.json"

    # 3a. Restart with an existing persistence marker: the launcher
    # parses the marker with its embedded Python before exec, so a
    # valid PostgreSQL marker reaches the same unreachable-database
    # failure, and a malformed marker is rejected fail-closed. Both
    # paths go through the state-file branch test 3 cannot reach.
    (testpath/"var-check-state/covers").mkpath
    (testpath/"var-check-state/uploads").mkpath
    (testpath/"var-check-state/flask_sessions").mkpath
    (testpath/"var-check-state/persistence_state.json").write(
      '{"backend": "postgres", "migration_run_id": "formula-test"}',
    )
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} " \
      "SECRET_KEY=test-secret-for-formula-test-only " \
      "SECURITY_PASSWORD_SALT=test-salt-for-formula-test-only " \
      "POSTGRES_HOST=127.0.0.1 POSTGRES_PORT=1 " \
      "POSTGRES_DB=bibliotheca POSTGRES_USER=bibliotheca " \
      "POSTGRES_PASSWORD=test-password " \
      "POSTGRES_CONNECT_TIMEOUT=2 " \
      "MYBIBLIOTHECA_VAR=#{testpath}/var-check-state #{bin}/mybibliotheca 2>&1", 1
    )
    assert_match(/PoolTimeout|connection failed|ConnectTimeout/, output)

    (testpath/"var-check-bad/covers").mkpath
    (testpath/"var-check-bad/uploads").mkpath
    (testpath/"var-check-bad/flask_sessions").mkpath
    (testpath/"var-check-bad/persistence_state.json").write(
      '{"backend": "bogus-backend", "migration_run_id": "formula-test"}',
    )
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} " \
      "SECRET_KEY=test-secret-for-formula-test-only " \
      "SECURITY_PASSWORD_SALT=test-salt-for-formula-test-only " \
      "POSTGRES_HOST=127.0.0.1 POSTGRES_PORT=1 " \
      "POSTGRES_DB=bibliotheca POSTGRES_USER=bibliotheca " \
      "POSTGRES_PASSWORD=test-password " \
      "POSTGRES_CONNECT_TIMEOUT=2 " \
      "MYBIBLIOTHECA_VAR=#{testpath}/var-check-bad #{bin}/mybibliotheca 2>&1", 1
    )
    assert_match "invalid persistence backend", output

    # 3b. Caveat/service contract stays visible: loopback tap port,
    # external PostgreSQL, env-file secrets, Kuzu upgrade path.
    assert_match(/127\.0\.0\.1:18033/, caveats)
    assert_match "mybibliotheca.env", caveats
    assert_match "chmod 600", caveats
    assert_match "postgres_migration_required", caveats
    assert_match "Database Migration", caveats

    # 3c. Runtime client tools for backup/restore and OCR resolve
    # through PATH (libpq is keg-only, so resolve by opt path).
    libpq_bin = formula_opt_bin("libpq")
    assert_predicate libpq_bin/"pg_dump", :executable?
    assert_predicate libpq_bin/"pg_restore", :executable?
    assert_path_exists which("tesseract")

    # 4. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
