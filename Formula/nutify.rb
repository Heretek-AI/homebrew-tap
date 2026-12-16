class Nutify < Formula
  desc "Web-based UPS monitoring dashboard built on Network UPS Tools"
  homepage "https://github.com/DartSteven/Nutify"
  url "https://github.com/DartSteven/Nutify/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "5e48ce211784e61cb89a02377b6b25563d64dcecc73653bc5b737c117237720d"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "node" => :build
  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on :linux
  depends_on "msmtp"
  depends_on "nut"
  depends_on "python@3.13"
  # numpy's vendored libgfortran NEEDs libz.so.1 with only $ORIGIN
  # RPATH, so it resolves against the host system zlib that
  # `brew linkage --test` flags. The install step points each such
  # ELF at the brewed zlib-ng-compat lib dir (cal-com pattern).
  depends_on "zlib-ng-compat"

  # Nutify (DartSteven/Nutify) is a Flask + React web application for
  # monitoring UPS devices through Network UPS Tools (NUT). Upstream
  # ships only Docker images (dartsteven/nutify:*) plus compose files;
  # there are no binary release assets, so the formula builds from the
  # pinned v0.3.0 source tarball exactly like the two upstream Docker
  # build stages (Dockerfile/Dockerfile.AMD64):
  #   * frontend: `npm ci` + `npm run build` (React/Vite) with the
  #     upstream node:22 pin. Homebrew's `node` is build-only here and
  #     the built dist/ is served by Flask, so no Node runtime is
  #     needed after install.
  #   * backend: the pinned pure/wheel dependency closure from
  #     nutify/requirements.txt, installed with `uv pip install
  #     --only-binary :all:` for python@3.13 (the upstream
  #     python:3.13-slim pin; the launcher refuses other CPython
  #     minors because the extension wheels are cp313 builds --
  #     numpy/pandas ship cp313-specific wheels and cryptography
  #     ships cp311-abi3 wheels, which serve cp313).
  #     Two pins are excluded: kaleido==0.2.1 bundles a vendored
  #     Chromium (229MB uncompressed in its wheel), and
  #     Pillow==10.4.0 vendors its libraries auditwheel-style
  #     (hashed sonames in pillow.libs/) that Homebrew linkage
  #     cannot resolve. Nothing imports kaleido (the only raster
  #     export is one fig.write_image call in core/report/report.py,
  #     inside a try/except that degrades to no image), and Pillow
  #     is imported lazily only for notification card PNG rendering
  #     (core/notifications/graphics.py, which raises a clean
  #     RuntimeError without it). The closure is therefore
  #     installed from a filtered requirements copy.
  #
  # NUT is a runtime dependency, not a bundled copy. Upstream's Docker
  # builder compiles NUT 2.8.5 from source with USB, serial, SNMP,
  # neon, freeipmi, nut-scanner and the full driver set; Homebrew's
  # `nut` 2.8.5 builds --with-usb/--with-serial (its driver binaries,
  # e.g. usbhid-ups, live in the keg bin/) but --without-snmp/neon/
  # ipmi and ships no nut-scanner binary. This formula wires the
  # client tools Nutify polls with (`upsc` for data, `upsmon` for
  # monitoring) from the brew `nut` keg through a generated
  # settings_path file (see the launcher), and documents the honest
  # supported scope in caveats: remote monitoring plus netclient
  # mode against a NUT server you operate (the brew `nut` daemon,
  # a NAS, or another host). The wizard's local-driver path
  # (standalone/netserver with an attached UPS) is not claimed
  # here: there is no nut-scanner auto-detection and no SNMP
  # driver, and attached-device/driver management is unverified
  # without hardware -- use the upstream Docker image, which
  # compiles its own full NUT, for a locally attached UPS.
  #
  # Two upstream path quirks are handled without patching Python:
  #   * core/settings/paths.py picks its paths file via the
  #     NUTIFY_PATH_SETTINGS_FILE env override, but only when the
  #     Docker settings file is absent from the packaged tree; the
  #     launcher therefore exports the override pointing at a
  #     generated settings_path file in the keg. The override is
  #     checked before the /.dockerenv test, so it wins everywhere.
  #     The packaged template carries __NUTIFY_VAR__ placeholders
  #     for the var-derived directories; the launcher substitutes
  #     the effective var tree (brew var, NUTIFY_VAR override, or
  #     the standalone package var) into a runtime copy under var
  #     on every start, so all three layouts agree.
  #   * The SQLite database, logs and instance settings live under
  #     the app tree (`instance/`, `logs/`, config/settings.txt).
  #     The launcher copies the packaged app tree into var/nutify/app
  #     on first start (preserving the upstream layout verbatim) and
  #     rewrites only the packaged settings files there to the tap
  #     loopback port and the var paths. Upgrades never touch
  #     var/nutify/app; the packaged tree in the keg is pristine.

  def python_bin
    formula_opt_bin("python@3.13")/"python3.13"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and
    # npm/uv caches must stay sandbox-local (openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # --- Frontend (upstream frontend-builder stage) -------------------
    frontend_src = buildpath/"nutify/frontend/app"
    frontend_src.cd do
      # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
      # tarball fetches and retry with backoff. Mitigation for registry
      # egress flakes (fider/dasharr precedent), not a cure for runner
      # DNS/outages. Flags verified against brew-bundled npm 11.x.
      system "npm", "ci", "--no-audit", "--no-fund",
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "build"
    end
    frontend_dist = libexec/"frontend/app/dist"
    frontend_dist.mkpath
    cp_r frontend_src/"dist/.", frontend_dist

    # --- Backend dependencies -----------------------------------------
    # Wheels only, pinned by nutify/requirements.txt: numpy, pandas,
    # cryptography and friends ship cp313 manylinux wheels, and
    # --only-binary keeps a missing wheel a loud build failure
    # instead of a silent source build. kaleido and Pillow are
    # filtered out (see the header comment): unused/lazy imports
    # whose vendored libraries Homebrew linkage rejects.
    filtered_requirements = buildpath/"nutify-requirements.txt"
    filtered_requirements.write(
      (buildpath/"nutify/requirements.txt").read.lines.reject do |line|
        stripped = line.downcase.strip
        stripped.start_with?("kaleido==", "pillow==")
      end.join,
    )
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           "-r", filtered_requirements.to_s

    # numpy's vendored libgfortran NEEDs libz.so.1 but ships only
    # $ORIGIN RPATH, resolving against the host system zlib that
    # `brew linkage --test` flags as an unwanted system library.
    # Point each such ELF at the brewed zlib-ng-compat lib dir,
    # preserving any existing RPATH (cal-com pattern).
    zlib_lib = formula_opt_lib("zlib-ng-compat").to_s
    Dir[site_packages/"**/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read("patchelf", "--print-needed", path)
      next unless needed.match?(/^libz\.so\.1$/)

      system "patchelf", "--add-rpath", zlib_lib, path
    end

    # --- Python sources (the tree the Docker image copies to /app) ----
    libexec.mkpath
    cp_r buildpath/"nutify/.", libexec
    # The keg copy keeps the built frontend only; the Vite sources
    # and node_modules are build inputs, not runtime payload.
    rm_r(libexec/"frontend/app/node_modules")
    rm_r(libexec/"frontend/app/src")
    logs_dir = libexec/"logs"
    rm_r(logs_dir) if logs_dir.directory?

    # --- Generated NUT paths file -------------------------------------
    # Redirected-in via NUTIFY_PATH_SETTINGS_FILE (see header). The
    # brew `nut` keg supplies upsc/upsmon (its drivers live in the
    # keg bin/); config, run, log and state directories live under
    # the var tree (-- __NUTIFY_VAR__ placeholders below, substituted
    # by the launcher at runtime) so the wizard's generated
    # nut.conf/upsmon.conf (netclient mode) never writes into the
    # nut keg or the host /etc.
    nut_opt = formula_opt_prefix("nut")
    (pkgshare/"settings_path.txt").write <<~PATHS
      NUT_CONF_DIR = __NUTIFY_VAR__/nut
      NUT_DRIVER_DIR = #{nut_opt}/bin
      NUT_CONF_FILE = nut.conf
      UPS_CONF_FILE = ups.conf
      UPSD_CONF_FILE = upsd.conf
      UPSD_USERS_FILE = upsd.users
      UPSMON_CONF_FILE = upsmon.conf
      CERTFILE = upsd.cert
      KEYFILE = upsd.key
      CERTPATH = cert
      UPSC_BIN = #{nut_opt}/bin/upsc
      UPSCMD_BIN = #{nut_opt}/bin/upscmd
      UPSRW_BIN = #{nut_opt}/bin/upsrw
      UPSD_BIN = #{nut_opt}/sbin/upsd
      UPSMON_BIN = #{nut_opt}/sbin/upsmon
      UPSDRVCTL_BIN = #{nut_opt}/sbin/upsdrvctl
      UPSC_CMD = upsc
      UPSCMD_CMD = upscmd
      UPSRW_CMD = upsrw
      UPSD_CMD = upsd
      UPSMON_CMD = upsmon
      UPSDRVCTL_CMD = upsdrvctl
      NUT_START_DRIVER_CMD = #{nut_opt}/sbin/upsdrvctl start
      NUT_START_SERVER_CMD = #{nut_opt}/sbin/upsd
      NUT_START_MONITOR_CMD = #{nut_opt}/sbin/upsmon
      NUT_STOP_DRIVER_CMD = #{nut_opt}/sbin/upsdrvctl stop
      NUT_STOP_SERVER_CMD = #{nut_opt}/sbin/upsd -c stop
      NUT_STOP_MONITOR_CMD = #{nut_opt}/sbin/upsmon -c stop
      NUT_SCANNER_CMD = #{nut_opt}/bin/nut-scanner
      NUT_RUN_DIR = __NUTIFY_VAR__/run/nut
      NUT_LOG_DIR = __NUTIFY_VAR__/log/nut
      NUT_STATE_DIR = __NUTIFY_VAR__/run/nut
      NUT_DRIVER_PID = driver.pid
      NUT_UPSD_PID = upsd.pid
      NUT_UPSMON_PID = upsmon.pid
      NUT_DRIVER_LOG = driver.log
      NUT_SERVER_LOG = server.log
      NUT_UPSMON_LOG = upsmon.log
      NUT_NOTIFIER_LOG = notifier.log
      NUT_PORT = 3493
      NUT_SERVICE_WAIT_TIME = 2
      NUT_SERVICE_START_TIMEOUT = 20
      MSMTP_PATH = #{formula_opt_bin("msmtp")}/msmtp
      TLS_CERT_PATH = /etc/ssl/certs/ca-certificates.crt
      SSL_CERT = __NUTIFY_VAR__/ssl/cert.pem
      SSL_KEY = __NUTIFY_VAR__/ssl/key.pem
    PATHS

    # --- Launcher -------------------------------------------------------
    # One self-locating launcher (openregex pattern): libexec is
    # derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from the standalone
    # package. Only the python/nut tool paths (python/nut from PATH
    # standalone), the settings override, and the var default are
    # baked below; the standalone relocation rewrites those lines.
    (libexec/"nutify").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the nutify Homebrew formula. Do not edit.
      set -euo pipefail

      NUTIFY_VERSION="__VERSION__"
      NUTIFY_PYTHON="__PYTHON__"
      NUTIFY_UPSC="__UPSC__"
      NUTIFY_UPSMON="__UPSMON__"
      NUTIFY_PATH_SETTINGS="__PATH_SETTINGS__"
      NUTIFY_VAR_DEFAULT="__VAR__"

      nutify_usage() {
        cat <<'USAGE'
      Usage: nutify [command]

        (no command)  run the Nutify web application (Flask + Socket.IO)
        --help        show this help
        --version     print the Nutify version

      The web UI binds NUTIFY_HOST/NUTIFY_PORT from the packaged
      config (loopback 127.0.0.1:18039 via the brew service).
      SECRET_KEY is required (see the formula caveats). UPS data
      comes from NUT: configure a remote NUT server (or netclient
      mode) in the setup wizard; see `brew info heretek-ai/tap/nutify`.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          nutify_usage
          exit 0
          ;;
        --version)
          printf 'nutify %s\n' "$NUTIFY_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'nutify: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      NUTIFY_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      NUTIFY_VAR="${NUTIFY_VAR:-$NUTIFY_VAR_DEFAULT}"

      # The packaged wheels are CPython 3.13 builds (upstream's
      # Dockerfile pin), so refuse other minors up front instead of
      # dying on the extension-module import.
      NUTIFY_PYTHON_VERSION="$("$NUTIFY_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$NUTIFY_PYTHON_VERSION" != "3.13" ]]; then
        printf 'nutify: error: requires CPython 3.13 (the packaged wheels are built for it); found %s (%s).\n' \
          "${NUTIFY_PYTHON_VERSION:-none}" "$NUTIFY_PYTHON" >&2
        exit 1
      fi

      # Persistent app tree under var (database, logs, generated NUT
      # config). Created once from the pristine keg copy; upgrades
      # never overwrite it. The copied tree keeps the upstream
      # instance/logs layout verbatim, with only the packaged
      # config files rewritten to the tap loopback port and var
      # paths. INSTANCE_PATH stays the relative upstream default
      # "instance", so settings.py resolves it to
      # <var>/app/instance (base_path / "instance").
      NUTIFY_APP="$NUTIFY_VAR/app"
      if [[ ! -d "$NUTIFY_APP" ]]; then
        mkdir -p "$NUTIFY_VAR" "$NUTIFY_APP"
        # Copy the packaged app tree without the vendored wheels
        # (imported from the keg via PYTHONPATH) or runtime state.
        (cd "$NUTIFY_LIBEXEC" && tar cf - \
          --exclude='./site-packages' --exclude='./logs' \
          --exclude='./instance' .) | (cd "$NUTIFY_APP" && tar xf -)
        mkdir -p "$NUTIFY_APP/logs" "$NUTIFY_APP/instance" \
          "$NUTIFY_VAR/nut" "$NUTIFY_VAR/run/nut" "$NUTIFY_VAR/log/nut" \
          "$NUTIFY_VAR/ssl"
        # Packaged server config: loopback tap port by default.
        cat > "$NUTIFY_APP/config/settings.txt" <<EOF
      # Server Configuration
      DEBUG_MODE = production
      SERVER_PORT = 18039
      SERVER_HOST = 127.0.0.1
      DB_NAME = nutify.db.sqlite
      INSTANCE_PATH = instance
      LOG_LEVEL = INFO
      LOG_WERKZEUG = true
      LOG = true
      SSL_ENABLED = false
      EOF
      fi
      mkdir -p "$NUTIFY_APP/logs" "$NUTIFY_VAR/nut" "$NUTIFY_VAR/run/nut" \
        "$NUTIFY_VAR/log/nut" "$NUTIFY_VAR/ssl"

      # The paths file template is generated into the keg (pkgshare)
      # at install time with __NUTIFY_VAR__ placeholders; materialize
      # the runtime copy under the effective var tree on every start
      # (brew var, NUTIFY_VAR override, or standalone package var).
      # The override wins over the Docker settings file even when
      # /.dockerenv exists (core/settings/paths.py).
      NUTIFY_RUNTIME_SETTINGS="$NUTIFY_VAR/settings_path.txt"
      sed "s#__NUTIFY_VAR__#$NUTIFY_VAR#g" \
        "$NUTIFY_PATH_SETTINGS" > "$NUTIFY_RUNTIME_SETTINGS"
      export NUTIFY_PATH_SETTINGS_FILE="$NUTIFY_RUNTIME_SETTINGS"
      export PYTHONPATH="$NUTIFY_LIBEXEC/site-packages${PYTHONPATH:+:$PYTHONPATH}"
      # Upstream's app imports eventlet before anything else; the
      # interpreter must be the packaged 3.13 with the vendored
      # site-packages first (PYTHONPATH above).
      cd "$NUTIFY_APP"
      exec "$NUTIFY_PYTHON" app.py
    EOS
    (libexec/"nutify").chmod 0755
    {
      "__VERSION__"       => version.to_s,
      "__PYTHON__"        => python_bin.to_s,
      "__UPSC__"          => (formula_opt_bin("nut")/"upsc").to_s,
      "__UPSMON__"        => (formula_opt_prefix("nut")/"sbin/upsmon").to_s,
      "__PATH_SETTINGS__" => (pkgshare/"settings_path.txt").to_s,
      "__VAR__"           => (var/"nutify").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"nutify", placeholder, escaped
    end

    bin.install_symlink libexec/"nutify"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # The launcher seeds var/nutify/app (copy of the keg tree) plus the
  # nut/log/ssl trees on first start; create the directories at
  # install time so the first service start needs no privileged
  # paths and `brew services` log paths exist.
  post_install_steps do
    mkdir_p "nutify/nut", base: :var
    mkdir_p "nutify/run/nut", base: :var
    mkdir_p "nutify/log/nut", base: :var
    mkdir_p "nutify/ssl", base: :var
    mkdir_p "nutify/app", base: :var
    mkdir_p "nutify/app/logs", base: :var
    mkdir_p "nutify/app/instance", base: :var
  end

  def caveats
    <<~EOS
      Nutify is a web dashboard for UPS monitoring on top of Network
      UPS Tools (NUT). This formula runs the Flask/Socket.IO web
      application only, binding 127.0.0.1:18039 (tap port registry;
      upstream's Docker default is 0.0.0.0:5050). Front public
      deployments with your own TLS reverse proxy; SSL_ENABLED stays
      false in the packaged config.

      SECRET_KEY is required. Nutify encrypts provider credentials
      with it; changing it later invalidates stored secrets. Generate
      it once, then supply it through the per-service environment
      file that `brew services` reads on every (re)start
      (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/nutify.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one line (no quotes):
        SECRET_KEY=<openssl rand -hex 32 output>
      Then restart the (non-sudo) user service:
        brew services restart nutify
      WARNING: Homebrew serializes that file into the generated
      systemd unit mode 0644 on Linux, so the secret becomes readable
      by other local users who can traverse your home directory.
      Prefer a single-user host for the brew service, or run
      `nutify` directly with SECRET_KEY in your own shell. Homebrew
      skips the file if it is group- or world-writable (hence 600
      above) and ignores overrides for root/`sudo` services, so keep
      the default user service. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or run `nutify` directly.
      Without SECRET_KEY the web UI still starts in setup mode, but
      encryption-backed features stay disabled (upstream behaviour).

      First start seeds #{var}/nutify/app from the packaged tree
      (SQLite database and logs live there; upgrades never overwrite
      it). Open http://127.0.0.1:18039 and complete the setup wizard.

      NUT scope (honest limitation): this formula declares Homebrew's
      `nut` 2.8.5 as a runtime dependency and wires its client tools
      (upsc/upsmon) into Nutify's generated paths file; generated NUT
      config lives under #{var}/nutify/nut. Homebrew's nut builds
      USB/serial drivers (driver binaries in its keg bin/) but
      --without-snmp/neon/ipmi and with no nut-scanner binary. The
      supported scope here is remote monitoring and netclient mode
      against a NUT server you operate (the brew `nut` daemon, a
      NAS, or another host's upsd on port 3493), including the
      Multi Monitor "Remote NUT Only" topology. The wizard's
      local-driver path (standalone/netserver with an attached UPS
      via usbhid-ups etc.) is not claimed: nut-scanner
      auto-detection and SNMP drivers are unavailable, and
      attached-device/driver management is unverified without
      hardware -- use upstream's Docker image (dartsteven/nutify),
      which compiles its own full NUT, when the UPS is physically
      attached to this host. Email alerts use msmtp (declared
      runtime dependency); point Nutify's mail settings at it in
      the wizard.

      Chart/graphic PNG export is not bundled: upstream's kaleido
      pin carries a vendored Chromium and Pillow vendors its
      libraries auditwheel-style, neither of which Homebrew linkage
      can resolve, so the formula excludes both (kaleido is never
      imported; Pillow is lazy-imported only for notification card
      images). PDF/HTML reports and all live charts work; PNG
      report export and graphic notification cards degrade
      upstream-side with a clean error.

      The standalone package (pkg/packages.json) ships the same
      launcher, Python sources, pinned wheels and built frontend.
      Its relocation rewrites the baked python path to python3.13
      and the nut/msmtp tool paths (launcher and the
      share/nutify/settings_path.txt template) to host tools on
      PATH, and defaults its var tree to <package>/var/nutify
      (NUTIFY_VAR still overrides), so no Homebrew prefix is
      needed at runtime; the host must provide python3.13, the
      `nut` client tools (upsc/upsmon/upsd/upsdrvctl) and msmtp.
      Run bin/nutify from the extracted package.
    EOS
  end

  service do
    run [opt_bin/"nutify"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix.
    environment_variables PATH: std_service_path_env
    log_path var/"log/nutify.log"
    error_log_path var/"log/nutify.log"
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula): the vendored
    # wheels' extension modules must not reference missing libs.
    if OS.linux?
      extensions = Dir[libexec/"site-packages/numpy/_core/_multiarray_umath*.so",
                       libexec/"site-packages/cryptography/hazmat/bindings/_rust*.so"]
      assert_equal 2, extensions.length
      out = shell_output("ldd #{extensions.join(" ")} 2>&1")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: --help/--version are read-only and must not
    # need a writable var tree, SECRET_KEY, or a NUT server.
    assert_predicate bin/"nutify", :executable?
    shell_output("bash -n #{libexec}/nutify")
    help = shell_output("#{bin}/nutify --help")
    assert_match "Usage: nutify", help
    version_out = shell_output("#{bin}/nutify --version")
    assert_match "nutify #{version}", version_out

    # 3. Keg layout: staged Python sources, vendored wheels, built
    # frontend, generated NUT paths file.
    assert_path_exists libexec/"app.py"
    assert_path_exists libexec/"config/settings.txt"
    assert_path_exists libexec/"frontend/app/dist/index.html"
    assert_path_exists pkgshare/"settings_path.txt"
    refute_empty Dir[libexec/"frontend/app/dist/assets/*.js"]
    refute_empty Dir[libexec/"site-packages/flask/__init__.py"]

    # 4. Runtime wiring: the packaged paths template points the NUT
    # client tools at the brew nut keg, carries __NUTIFY_VAR__
    # placeholders for the generated-config dirs (the launcher
    # substitutes the effective var tree at runtime), and the
    # launcher refuses other CPython minors; caveats document the
    # SECRET_KEY service-env-file flow and the tap port.
    paths = (pkgshare/"settings_path.txt").read
    assert_match "upsc", paths
    assert_match "upsmon", paths
    assert_match "__NUTIFY_VAR__/nut", paths
    assert_match "18039", caveats
    assert_match "netclient", caveats
    assert_match "SECRET_KEY", caveats
    assert_match "nutify.env", caveats
    assert_match "chmod 600", caveats
    assert_match "Docker", caveats

    # Generated unit must carry the prefix PATH (so the msmtp exec
    # by absolute keg path and any PATH-resolved upsc work), and
    # must never bake a secret.
    generated = service.to_systemd_unit
    assert_match "PATH=", generated
    refute_match(/SECRET_KEY=[^\\s]/, generated)

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
