class Overtalkerr < Formula
  include Language::Python::Virtualenv

  desc "Voice interface to Overseerr, Jellyseerr and Ombi"
  homepage "https://github.com/mscodemonkey/overtalkerr"
  url "https://github.com/mscodemonkey/overtalkerr/archive/refs/tags/1.11.tar.gz"
  sha256 "f135ddb645eaf2e903d42bb61745de045f79147ea88a311b99e1cd3d10c5374f"
  # Upstream ships no LICENSE file anywhere in the 1.11 tree (the
  # ct/*.sh installer headers claim MIT, but no license text is
  # present to pin an SPDX identifier to), hence :cannot_represent
  # (the project-maya precedent). Revisit when upstream adds a
  # LICENSE file.
  license :cannot_represent

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Overtalkerr (mscodemonkey/overtalkerr, Heretek-AI/ProxmoxVE#350)
  # is a Flask voice-assistant backend: Alexa (ask-sdk), Siri
  # Shortcuts and Home Assistant Assist webhooks that search a media
  # request backend (Overseerr/Jellyseerr/Ombi, auto-detected) and
  # submit requests through its API. Upstream publishes no binary
  # release assets (the 1.11 release is assets-free; distribution is
  # the Docker image, a Proxmox LXC installer cloning the repo, or a
  # local venv), so this formula builds from the pinned 1.11 source
  # tarball into a keg-owned venv and runs the upstream production
  # server (gunicorn app:app, as in upstream's Dockerfile CMD and
  # systemd unit) bound to loopback instead of upstream's
  # 0.0.0.0:5000. The media backend is external (see caveats);
  # nothing but the app itself is bundled.
  #
  # State never lives in the keg: the launcher cds into
  # var/overtalkerr, so upstream's cwd-relative .env (config.py
  # load_dotenv, config_manager.py ConfigManager) and the default
  # SQLite database (DATABASE_URL, defaulted by the launcher to
  # var/overtalkerr/overtalkerr.db) persist across upgrades. The
  # pristine upstream .env.example ships under pkgshare and is
  # seeded to var/overtalkerr/.env.example on first install only.
  depends_on "uv" => :build
  depends_on "python@3.12"

  # The vendored macOS wheel dylibs (cryptography, pulled in via
  # ask-sdk-webservice-support -> certvalidator) carry delocate's
  # placeholder install names (/DLC/<pkg>/.dylibs/<lib>.dylib) and
  # are loaded via @rpath; Homebrew's keg finish would rewrite
  # every dylib ID to the long opt path, which does not fit the
  # Mach-O headers (MachO::HeaderPadError). Rewrite the placeholder
  # IDs to short relocatable @rpath names in install (the
  # mybibliotheca pattern) and keep brew's finish from rewriting
  # those install names afterwards.
  preserve_rpath

  # Pinned dependency closure for CPython 3.12: upstream's
  # requirements.txt pins (Flask 3.1.0, Werkzeug 3.1.3,
  # SQLAlchemy 2.0.36, gunicorn 23.0.0, rapidfuzz 3.10.1,
  # dateparser 1.2.0, the ask-sdk stack at 1.19.0/1.45.0/1.3.3)
  # plus the transitive closure resolved and verified with
  # `pip install --only-binary :all: -r requirements.txt` on
  # CPython 3.12 at packaging time. Wheels only (the
  # mybibliotheca/openregex pattern): a missing cp312 wheel must
  # fail the build loudly instead of falling back to a source
  # build. The launcher refuses nothing explicitly, but the venv
  # python is the pinned python@3.12.
  PYTHON_DEPS = %w[
    alembic==1.14.0
    asn1crypto==1.5.1
    ask-sdk-core==1.19.0
    ask-sdk-model==1.45.0
    ask-sdk-runtime==1.19.0
    ask-sdk-webservice-support==1.3.3
    blinker==1.9.0
    certifi==2026.11.20
    certvalidator==0.11.1
    cffi==2.1.1
    charset-normalizer==3.5.3
    click==8.5.1
    cryptography==51.0.1
    dateparser==1.2.0
    Flask==3.1.0
    freezegun==1.5.5
    greenlet==3.5.6
    gunicorn==23.0.0
    idna==3.22
    itsdangerous==2.2.0
    Jinja2==3.1.6
    Mako==1.4.3
    MarkupSafe==3.0.4
    oscrypto==1.3.0
    packaging==26.4
    pycparser==3.12
    python-dateutil==4.0.0
    python-dotenv==1.0.1
    python-json-logger==3.2.1
    pytz==2024.2
    RapidFuzz==3.10.1
    regex==2026.12.10
    requests==2.32.3
    six==1.17.0
    SQLAlchemy==2.0.36
    typing_extensions==4.16.0
    urllib3==2.8.1
    Werkzeug==3.1.3
    tzdata==2026.6
    tzlocal==5.4.5
  ].freeze

  def install
    # App sources live under libexec so the launcher can put that
    # directory on PYTHONPATH and exec the venv python with
    # cwd=var/overtalkerr (see the class comment: upstream resolves
    # .env and the default SQLite path from the working directory,
    # while Flask resolves static/ from the app module location).
    # migrate_db.py ships so operators mirroring upstream's manual
    # upgrade path can run it via the overtalkerr-migrate wrapper
    # below (state-aware: it loads var/overtalkerr/.env first); the
    # current schema is created by db.py at import, so no migration
    # step runs at install.
    libexec.install %w[
      VERSION
      alexa_handlers.py
      app.py
      config.py
      config_manager.py
      db.py
      enhanced_search.py
      logger.py
      media_backends.py
      migrate_db.py
      overseerr.py
      unified_voice_handler.py
      voice_assistant_adapter.py
    ]
    libexec.install "static"
    # The Alexa interaction model is uploaded manually in the Alexa
    # developer console; ship it beside the app for reference.
    (libexec/"alexa").mkpath
    (libexec/"alexa/interactionModel.json").write File.read("alexa/interactionModel.json")

    # Pristine config sample: seeded to var/overtalkerr/.env.example
    # on first install by post_install_steps (never overwriting an
    # operator-edited copy on upgrade).
    pkgshare.install ".env.example"

    virtualenv_create(libexec/"venv", "python3.12")
    system "uv", "pip", "install",
           "--python", (libexec/"venv/bin/python").to_s,
           "--only-binary", ":all:",
           "--no-cache",
           *PYTHON_DEPS

    if OS.mac?
      # Find.find, not Dir glob: the vendored libs live in
      # dot-directories (e.g. cryptography/.dylibs/) that a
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

    # The launcher mirrors upstream's production gunicorn invocation
    # (Dockerfile CMD / ct installer's systemd unit: gthread
    # workers, 4 threads, 120s timeout) but binds loopback on the
    # tap port instead of 0.0.0.0:5000. State defaults derive from
    # the launcher's own real location so the keg stays
    # relocatable; OVERTALKERR_VAR / DATABASE_URL /
    # OVERTALKERR_PORT / OVERTALKERR_WORKERS still override.
    (libexec/"overtalkerr").write <<~SH
      #!/usr/bin/env bash
      set -euo pipefail

      case "${1:-}" in
        -h|--help)
          printf '%s\n' \\
            'Usage: overtalkerr [--help|--version]' \\
            "Run the Overtalkerr voice-assistant backend (gunicorn app:app) on" \\
            '127.0.0.1:18056 (OVERTALKERR_PORT overrides) with state under var/overtalkerr.' \\
            'Required configuration (SECRET_KEY, MEDIA_BACKEND_URL,' \\
            'MEDIA_BACKEND_API_KEY) comes from the environment or from' \\
            'var/overtalkerr/.env; see the formula caveats.'
          exit 0
          ;;
        --version)
          printf 'overtalkerr #{version}\n'
          exit 0
          ;;
      esac

      # Resolve the launcher's real directory (libexec) through any
      # symlinks so the venv python and the var default derive from
      # the installed keg location. Read-only --help/--version above
      # create nothing.
      launcher_dir="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
      venv_python="${launcher_dir}/venv/bin/python"

      if [[ ! -x "${venv_python}" ]]; then
        printf 'overtalkerr: venv python not found at %s\\n' "${venv_python}" >&2
        exit 1
      fi

      # State root: operator override wins, otherwise the Homebrew
      # prefix var dir. launcher_dir is <prefix>/Cellar/overtalkerr/
      # <version>/libexec, so four dirname steps reach the prefix.
      var_root="${OVERTALKERR_VAR:-$(dirname -- "$(dirname -- "$(dirname -- "$(dirname -- "${launcher_dir}")")")")/var/overtalkerr}"
      mkdir -p -- "${var_root}"

      # No DATABASE_URL export here: upstream defaults it to
      # sqlite:///./overtalkerr.db (cwd-relative) and both Python
      # invocations below apply the state-root default with
      # os.environ.setdefault *after* loading the state .env, so a
      # DATABASE_URL set in .env is honoured. Exporting a shell
      # default first would pin it into the process environment and
      # load_dotenv(override=False) would then keep it over the
      # .env value. An operator-supplied DATABASE_URL still wins,
      # but only the SQLite form is supported by this formula (no
      # PostgreSQL or MySQL driver is bundled; see caveats).
      export PYTHONPATH="${launcher_dir}${PYTHONPATH:+:${PYTHONPATH}}"

      workers="${OVERTALKERR_WORKERS:-2}"
      case "${workers}" in
        ''|*[!0-9]*) workers=2 ;;
      esac
      while [[ ${#workers} -gt 1 && ${workers} == 0* ]]; do
        workers="${workers#0}"
      done
      if [[ ${#workers} -gt 1 ]]; then workers=8; fi
      if [[ "${workers}" -lt 1 ]]; then workers=2; fi
      if [[ "${workers}" -gt 8 ]]; then workers=8; fi

      # cwd is the state root so upstream's .env lookup
      # (config.py load_dotenv, config_manager.py) and any
      # relative DATABASE_URL resolve there, never in the keg.
      cd -- "${var_root}"

      # Preflight: fail fast on invalid configuration instead of
      # letting gunicorn respawn workers whose app import exits
      # (config.py sys.exit(1) on a missing required variable)
      # forever. Importing app also creates the SQLite tables
      # (db.py create_all at import) exactly once, before any
      # worker spawns: with a fresh database, concurrent workers
      # race create_all and all but one die with "table
      # session_state already exists".
      #
      # Both invocations load the state .env explicitly
      # (override=False, so real environment values still win) and
      # only then apply the DATABASE_URL fallback with setdefault,
      # so a custom database URL supplied only through .env is used.
      # config.py's bare load_dotenv() cannot be relied on here:
      # python-dotenv 1.0.1 searches from the caller's file
      # (libexec) when __main__ has a __file__ (`python -m
      # gunicorn`) and only falls back to the cwd for `python -c`
      # / REPL, so under `-m gunicorn` the workers would miss
      # var/.env even though this cwd-based preflight passes. The
      # same ordering bug applies to DATABASE_URL: exporting a
      # shell default first would pin it into the process
      # environment and load_dotenv(override=False) would keep it
      # over a .env-supplied value, silently using the default
      # database instead of the configured one.
      config_check="$("${venv_python}" -c 'import os; from dotenv import load_dotenv; load_dotenv(dotenv_path=os.path.join(os.getcwd(), ".env"), override=False); os.environ.setdefault("DATABASE_URL", "sqlite:///" + os.path.join(os.getcwd(), "overtalkerr.db")); import app' 2>&1)" || {
        printf '%s\n' "${config_check}" >&2
        printf '%s\n' \\
          'overtalkerr: configuration is incomplete; supply SECRET_KEY,' \\
          'MEDIA_BACKEND_URL and MEDIA_BACKEND_API_KEY via the service env' \\
          'file or var/overtalkerr/.env (see: brew info heretek-ai/tap/overtalkerr).' >&2
        exit 1
      }
      exec "${venv_python}" -c 'import os, sys; from dotenv import load_dotenv; load_dotenv(dotenv_path=os.path.join(os.getcwd(), ".env"), override=False); os.environ.setdefault("DATABASE_URL", "sqlite:///" + os.path.join(os.getcwd(), "overtalkerr.db")); sys.argv[0] = "gunicorn"; from gunicorn.app.wsgiapp import run; run()' \\
        --bind "127.0.0.1:${OVERTALKERR_PORT:-18056}" \\
        --workers "${workers}" \\
        --worker-class gthread \\
        --threads 4 \\
        --timeout 120 \\
        --access-logfile - \\
        --error-logfile - \\
        app:app
    SH
    chmod 0755, libexec/"overtalkerr"
    bin.install_symlink libexec/"overtalkerr" => "overtalkerr"

    # State-aware migration entry point: upstream's migrate_db.py
    # calls bare load_dotenv(), which searches from the caller's
    # file (libexec) when run with the keg python and misses
    # var/overtalkerr/.env, so a DATABASE_URL set only there would
    # be ignored and the wrong database migrated. The wrapper cds
    # into the state root and loads the state .env explicitly
    # (override=False, so real environment values still win) before
    # applying the launcher DATABASE_URL default, exactly like the
    # service launcher above, then runs migrate_db.py as __main__
    # in the same process.
    (libexec/"overtalkerr-migrate").write <<~SH
      #!/usr/bin/env bash
      set -euo pipefail

      case "${1:-}" in
        -h|--help)
          printf '%s\n' \\
            'Usage: overtalkerr-migrate' \\
            'Run upstream migrate_db.py with var/overtalkerr/.env loaded' \\
            '(DATABASE_URL defaults to var/overtalkerr/overtalkerr.db).'
          exit 0
          ;;
      esac

      launcher_dir="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
      venv_python="${launcher_dir}/venv/bin/python"

      if [[ ! -x "${venv_python}" ]]; then
        printf 'overtalkerr-migrate: venv python not found at %s\n' "${venv_python}" >&2
        exit 1
      fi

      # State root: operator override wins, otherwise the Homebrew
      # prefix var dir (same derivation as the service launcher).
      var_root="${OVERTALKERR_VAR:-$(dirname -- "$(dirname -- "$(dirname -- "$(dirname -- "${launcher_dir}")")")")/var/overtalkerr}"
      mkdir -p -- "${var_root}"
      export PYTHONPATH="${launcher_dir}${PYTHONPATH:+:${PYTHONPATH}}"

      # cwd is the state root so the explicit .env load and the
      # relative DATABASE_URL default resolve there, never in the
      # keg. migrate_db.py takes no arguments; it reads DATABASE_URL
      # at import, so the load and the setdefault must happen in
      # this same process before run_path executes it.
      cd -- "${var_root}"

      exec "${venv_python}" -c 'import os, runpy, sys; from dotenv import load_dotenv; load_dotenv(dotenv_path=os.path.join(os.getcwd(), ".env"), override=False); os.environ.setdefault("DATABASE_URL", "sqlite:///" + os.path.join(os.getcwd(), "overtalkerr.db")); runpy.run_path(sys.argv[1], run_name="__main__")' \\
        "${launcher_dir}/migrate_db.py"
    SH
    chmod 0755, libexec/"overtalkerr-migrate"
    bin.install_symlink libexec/"overtalkerr-migrate" => "overtalkerr-migrate"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # Seed the var state root on first install only. The pristine
  # .env.example sample lands next to the operator's .env so the
  # web config UI (config_manager.py, cwd-relative) can copy it;
  # upgrades never overwrite an edited sample or .env.
  post_install_steps do
    mkdir_p "overtalkerr", base: :var
    set_permissions "overtalkerr", "0700", recursive: false, base: :var
    unless_path_exists "overtalkerr/.env.example", base: :var do
      copy "share/overtalkerr/.env.example", "overtalkerr/.env.example", source_base: :prefix, target_base: :var
    end
  end

  def caveats
    <<~EOS
      Overtalkerr (#{version}) is a voice-assistant backend for media
      requests: "Alexa, ask Overtalkerr to download <title>" (also Siri
      Shortcuts and Home Assistant Assist) searches your Overseerr,
      Jellyseerr or Ombi instance, confirms the match conversationally,
      and submits the request. The request backend is external and is
      not bundled; Google Assistant conversational actions were removed
      upstream (Google deprecated them in 2023), so use Alexa, Siri or
      Home Assistant voice.

      Required configuration. Before first start, supply these three
      variables; without them the app exits at import naming the first
      missing one:
        SECRET_KEY             strong random key (openssl rand -hex 32)
        MEDIA_BACKEND_URL      base URL of your Overseerr/Jellyseerr/Ombi
        MEDIA_BACKEND_API_KEY  that service's API key
      Set MOCK_BACKEND=true instead of the MEDIA_BACKEND_* pair only to
      exercise the web test UI without a real backend.

      Preferred path for the brew service: the per-service environment
      file that `brew services` reads on every (re)start (Homebrew
      6.0.15+; it persists across upgrades). Never commit secrets to
      this formula's environment_variables. Resolve the config home
      the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/overtalkerr.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        SECRET_KEY=<openssl rand -hex 32 output>
        MEDIA_BACKEND_URL=https://request.example.com
        MEDIA_BACKEND_API_KEY=<backend api key>
      Then start the (non-sudo) user service:
        brew services start overtalkerr
      Homebrew skips the file if it is group- or world-writable (hence
      600 above). On Homebrew < 6.0.15 the env file is ignored: upgrade
      Homebrew, or run `overtalkerr` directly with the variables set in
      your shell instead of via the service. On Linux, note that
      Homebrew merges service env values into the generated systemd
      user unit (mode 0644), so any local user who can traverse your
      home directory can read the backend API key from the unit; on a
      multi-user host prefer the .env file path below.

      Alternative path: a .env file in the state directory. The
      launcher runs with cwd=#{var}/overtalkerr, and config.py loads
      .env from the working directory. A pristine sample is seeded at
      #{var}/overtalkerr/.env.example (first install only; the keg
      copy is #{pkgshare}/.env.example):
        cp #{var}/overtalkerr/.env.example #{var}/overtalkerr/.env
        chmod 600 #{var}/overtalkerr/.env
        $EDITOR #{var}/overtalkerr/.env
      Fill in SECRET_KEY and the MEDIA_BACKEND_* pair there (the
      sample's placeholder values point at a nonexistent backend).
      Real environment variables win over .env values (python-dotenv
      does not override the process environment), so set each key in
      one place only: a value left in overtalkerr.env shadows the same
      key saved from the web config UI. The /config web UI reads and
      writes this same .env file; after UI saves, apply changes with
      `brew services restart overtalkerr` (the UI's own restart button
      shells out to systemctl/the process signal and does not work
      under brew services).

      The brew service binds 127.0.0.1:18056 (OVERTALKERR_PORT in the
      launcher; upstream's Docker/systemd default is 0.0.0.0:5000).
      Alexa requires a public HTTPS endpoint with a valid certificate
      reaching this service, so front the loopback bind with your own
      TLS reverse proxy (or tunnel) and point PUBLIC_BASE_URL at it;
      TLS termination is not bundled. Upstream does not authenticate
      /voice or verify Alexa signatures on /alexa (its docstring
      notwithstanding), so TLS alone does not protect either route.
      Put /voice behind proxy authentication that Siri Shortcuts can
      send, or keep it private. Expose /alexa only if you accept that
      gap. Forward /homeassistant only on a trusted LAN or with
      HA_WEBHOOK_SECRET set. Forward only the voice webhook routes
      you actually use through the proxy (/alexa for Alexa,
      /voice for Siri Shortcuts) and keep everything else
      private: /, /api/stats, /api/update, /cleanup, /config,
      /api/config and its subpaths, and /test must never be publicly
      reachable without proxy authentication in front of them.
      Upstream's optional BASIC_AUTH_USER/BASIC_AUTH_PASS protect
      only the /test endpoints (see the .env sample); they do not
      protect /api/config, whose unauthenticated POST rewrites .env
      (including MEDIA_BACKEND_URL and MEDIA_BACKEND_API_KEY,
      applied on the next service start), so a client that can
      reach that route can repoint the service at a backend of its
      choosing. The dashboard and test UI are at
      http://127.0.0.1:18056/ , /config and /test ; /health is the
      liveness probe.

      State lives under #{var}/overtalkerr (SQLite database
      overtalkerr.db via the launcher's DATABASE_URL default, .env).
      Only SQLite is supported: no PostgreSQL/MySQL driver is bundled,
      so leave DATABASE_URL unset or point it at a sqlite:/// URL.
      Upstream's one-click dashboard auto-update (git pull inside a
      source checkout) is not available in the keg; upgrade with
      `brew upgrade overtalkerr` instead. Manual database upgrades
      (upstream's migrate_db.py path) run with `overtalkerr-migrate`,
      which loads #{var}/overtalkerr/.env and the DATABASE_URL
      default exactly like the service launcher so the configured
      database is migrated; invoking the keg python on
      libexec/migrate_db.py directly misses the state .env and can
      migrate the wrong file. The service logs to
      #{var}/log/overtalkerr.log.

      Note: no standalone .tar.zst package (pkg/packages.json) is
      published for this formula yet. The keg venv is bound to the
      Homebrew prefix, so a relocatable LXC package needs a
      first-run-venv step (or a first-run venv under var/, as whishper
      and kyojin do); use the bottle/service form above.
    EOS
  end

  service do
    run [opt_bin/"overtalkerr"]
    keep_alive true
    working_dir var
    environment_variables PATH:             std_service_path_env,
                          OVERTALKERR_PORT: "18056"
    log_path var/"log/overtalkerr.log"
    error_log_path var/"log/overtalkerr.log"
  end

  test do
    # 1. Launcher wiring: the bin entry resolves to the keg launcher
    # and the venv python it execs exists.
    assert_predicate bin/"overtalkerr", :executable?
    assert_predicate libexec/"overtalkerr", :executable?
    assert_predicate libexec/"venv/bin/python", :executable?
    assert_predicate libexec/"overtalkerr-migrate", :executable?
    assert_predicate bin/"overtalkerr-migrate", :executable?

    # 2a. The migration wrapper answers --help before any state is
    # created (it handles the flag before mkdir, like the service
    # launcher) and loads the state .env the same way.
    migrate_help = shell_output("OVERTALKERR_VAR=#{testpath}/var-migrate-help #{bin}/overtalkerr-migrate --help")
    assert_match(/overtalkerr-migrate/, migrate_help)
    refute_path_exists testpath/"var-migrate-help"

    # 2. Read-only --version/--help answer before any state is
    # created (the launcher handles them before mkdir).
    assert_match "overtalkerr #{version}",
                 shell_output("OVERTALKERR_VAR=#{testpath}/var-help #{bin}/overtalkerr --version")
    help_out = shell_output("OVERTALKERR_VAR=#{testpath}/var-help #{bin}/overtalkerr --help")
    assert_match(/Usage: overtalkerr/, help_out)
    assert_match(/18056/, help_out)
    refute_path_exists testpath/"var-help"

    # 3. Without required configuration the app exits at import
    # (config.py load -> sys.exit(1)) naming the missing variable,
    # and creates no database. FLASK_ENV defaults to production
    # upstream, so SECRET_KEY is reported first.
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} " \
      "OVERTALKERR_VAR=#{testpath}/var-check #{bin}/overtalkerr 2>&1", 1
    )
    assert_match "Required environment variable SECRET_KEY is not set", output
    refute_path_exists testpath/"var-check/overtalkerr.db"

    # 4. Live startup with required settings supplied ONLY through
    # var/.env: the launcher must load that file in the process
    # that starts gunicorn (config.py's bare load_dotenv() searches
    # from libexec under `python -m gunicorn`, not from the
    # cwd=var state dir, so workers would exit on the missing
    # SECRET_KEY even though the -c preflight above passes).
    require "net/http"
    require "socket"
    port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    var_run = testpath/"var-run"
    var_run.mkpath
    (var_run/".env").write <<~EOS
      SECRET_KEY=test-only-from-dotenv-file
      MOCK_BACKEND=true
    EOS
    log_file = testpath/"overtalkerr.log"
    pid = spawn(
      { "OVERTALKERR_VAR"       => var_run.to_s,
        "OVERTALKERR_PORT"      => port.to_s,
        "SECRET_KEY"            => nil,
        "MEDIA_BACKEND_URL"     => nil,
        "MEDIA_BACKEND_API_KEY" => nil,
        "MOCK_BACKEND"          => nil,
        "DATABASE_URL"          => nil },
      bin/"overtalkerr", out: log_file.to_s, err: log_file.to_s
    )
    begin
      uri = URI("http://127.0.0.1:#{port}/health")
      body = nil
      30.times do
        begin
          response = Net::HTTP.get_response(uri)
          if response.is_a?(Net::HTTPSuccess)
            body = response.body
            break
          end
        rescue Errno::ECONNREFUSED, IOError
          # Server not listening yet.
        end
        sleep 1
      end
      assert body, "overtalkerr did not answer /health with settings only in var/.env; log: " + log_file.read
      assert_match "healthy", body
      assert_path_exists var_run/"overtalkerr.db"
    ensure
      begin
        Process.kill("TERM", pid)
        Process.wait(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end

    # 5. The packaged .env.example sample ships in the keg with the
    # required backend keys; the seeded var copy is sample content
    # only (post_install_steps), so assert against pkgshare.
    assert_predicate pkgshare/".env.example", :file?
    sample = (pkgshare/".env.example").read
    assert_includes sample, "MEDIA_BACKEND_URL="
    assert_includes sample, "MEDIA_BACKEND_API_KEY="

    # 6. Caveat/service contract stays visible: loopback tap port,
    # env-file secrets, .env precedence, no in-keg auto-update.
    assert_match(/127\.0\.0\.1:18056/, caveats)
    assert_match "/alexa", caveats
    assert_match "/api/config", caveats
    assert_match "overtalkerr.env", caveats
    assert_match "overtalkerr-migrate", caveats
    assert_match "chmod 600", caveats
    assert_match ".env.example", caveats
    assert_match "brew upgrade overtalkerr", caveats

    # 7. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
