class ArtworkUploaderForPlex < Formula
  desc "Custom artwork uploader for Plex from ThePosterDB and MediUX"
  homepage "https://github.com/mscodemonkey/artwork-uploader-plex"
  url "https://github.com/mscodemonkey/artwork-uploader-plex/releases/download/v1.7.1/artwork-uploader-plex-1.7.1-source.tar.gz"
  sha256 "68e6cc4b62fa1736974f1d70aee143435359ae5e6a4c695b612c0a9e8c0dbf5b"
  # Upstream's core/__version__.py declares MIT, but the repository ships
  # no LICENSE file anywhere in the source asset, so there is no license
  # text to pin an SPDX identifier to (overtalkerr precedent). Revisit when
  # upstream adds a LICENSE file.
  license :cannot_represent

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    manifest_sha256 "a0dd56d0d98a89013b58fe9c2f5abeb0cd224990a97b73fdaf64b86d5ef278c9"
    sha256 cellar: :any, x86_64_linux: "60b4683858ec04468afee9ade3946e0176bae8c67e2581e5b5b55f78459fc108"
  end

  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on :linux
  depends_on "python@3.14"
  # Pillow's cp314 wheels vendor their own image codecs but link the host
  # libz.so.1, which `brew linkage --test` flags as an unwanted system
  # library. The install step points those ELFs at the brewed zlib-ng-compat
  # lib dir (lightrag/nutify pattern).
  depends_on "zlib-ng-compat"

  # Upstream (mscodemonkey/artwork-uploader-plex, Heretek-AI/ProxmoxVE#351)
  # is a Flask + Flask-SocketIO web application that scrapes ThePosterDB and
  # MediUX sets and applies the artwork to a Plex server, with a built-in
  # bulk-import scheduler, run history and ThePosterDB user cache. Upstream
  # publishes source release assets plus a Docker image; this formula
  # installs the pinned v1.7.0 release source tarball (the URL is the
  # release asset, not an auto-generated git archive) and the exact
  # requirements.txt wheel closure into libexec/site-packages using
  # python@3.14, matching the upstream Dockerfile's python:3.14-slim base.
  # The launcher refuses any other CPython minor because the extension
  # wheels are cp314 builds (Pillow, bcrypt, MarkupSafe, PyYAML,
  # charset-normalizer/mypyc).
  #
  # Upstream has two cwd-relative assumptions this formula adapts without
  # changing behavior:
  #   * core/constants.py hardcodes DEFAULT_WEB_HOST = "0.0.0.0" and
  #     artwork_uploader.py passes it to SocketIO.run with no --host flag or
  #     env knob. The staged artwork_uploader.py is patched to read
  #     ARTWORK_UPLOADER_HOST (default 127.0.0.1), so the brew service and
  #     standalone package bind loopback on the tap port 18151 instead of
  #     exposing the unauthenticated-by-default web UI on every interface.
  #   * UtilityService.get_exe_dir() derives the app root from its own
  #     __file__ (services/utility_service.py). The launcher runs from
  #     var/artwork-uploader-for-plex so config/, bulk_imports/, logs/ and
  #     the launcher's uploads/downloads directories persist across
  #     upgrades; get_exe_dir() is patched to return os.getcwd() so
  #     BulkFileService and the upload/download routes agree with the
  #     cwd-relative constants.
  # Upstream's config/config.json.example ships in pkgshare as the pristine
  # sample; post_install_steps seeds an editable var/artwork-uploader-for-plex
  # /config/config.json once when absent and never overwrites an operator's
  # file. The Plex server is external (base URL + token entered in the web
  # UI Settings tab); no database, Plex server or Docker daemon is bundled.

  def python_bin
    formula_opt_bin("python@3.14")/"python3.14"
  end

  def install
    # Isolate HOME and the uv cache inside buildpath (openregex/nutify
    # pattern): the build sandbox denies reads of credential rc files.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # Pinned requirements.txt closure as wheels only: a missing cp314 wheel
    # must fail the build loudly instead of falling back to a source build.
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           "-r", (buildpath/"requirements.txt").to_s

    # Vendored ELF fixes (lightrag/nutify pattern): wheels shipping a
    # libz.so.1 NEED get the brewed zlib-ng-compat lib dir on their RPATH,
    # and Pillow's auditwheel-style pillow.libs/*.so* get $ORIGIN so their
    # hashed sibling sonames resolve when loaded directly.
    zlib_lib = formula_opt_lib("zlib-ng-compat").to_s
    Dir[site_packages/"**/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read("patchelf", "--print-needed", path)
      next unless needed.match?(/^libz\.so\.1$/)

      system "patchelf", "--add-rpath", zlib_lib, path
    end
    Dir[site_packages/"pillow.libs/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      rpath = Utils.safe_popen_read("patchelf", "--print-rpath", path)
      next if rpath.include?("$ORIGIN")

      system "patchelf", "--add-rpath", "$ORIGIN", path
    end

    # Application sources (the tree the upstream Dockerfile copies to
    # /artwork-uploader). Screenshots/assets and the PyInstaller spec are
    # not runtime payload; templates/ and static/ are served by Flask.
    libexec.mkpath
    libexec.install %w[
      artwork_uploader.py
      web_routes.py
      logging_config.py
      core
      models
      plex
      processors
      scrapers
      services
      kometa
      utils
      templates
      static
    ]
    pkgshare.mkpath
    pkgshare.install "config/config.json.example" => "config.json.example"

    # Loopback-capable bind: upstream has no --host flag or env knob and
    # hardcodes DEFAULT_WEB_HOST = "0.0.0.0" (see header comment).
    inreplace libexec/"artwork_uploader.py",
              "web_routes.start_web_server(web_app, DEFAULT_WEB_HOST, port or DEFAULT_WEB_PORT, globals.debug)",
              "web_routes.start_web_server(web_app, " \
              'os.environ.get("ARTWORK_UPLOADER_HOST", "127.0.0.1"), ' \
              "port or DEFAULT_WEB_PORT, globals.debug)"

    # State-root agreement: the launcher cds to the var tree, so make
    # UtilityService.get_exe_dir() resolve relative to that cwd instead of
    # the versioned keg's libexec directory (see header comment).
    inreplace libexec/"services/utility_service.py",
              "return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))",
              "return os.getcwd()"

    # Self-locating launcher: libexec and the var default derive from the
    # script's own real path, so the same script works from the Homebrew
    # keg (bin/ symlink) and from the standalone package. The three top
    # assignments are exactly the lines the standalone relocation rewrites.
    (libexec/"artwork-uploader-for-plex").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the artwork-uploader-for-plex Homebrew formula. Do not edit.
      set -euo pipefail

      ARTWORK_UPLOADER_VERSION="__VERSION__"
      ARTWORK_UPLOADER_PYTHON="__PYTHON__"
      ARTWORK_UPLOADER_VAR_DEFAULT="__VAR__"

      artwork_uploader_usage() {
        cat <<'USAGE'
      Usage: artwork-uploader-for-plex [--version|--help] [upstream args]

        (no arguments)   start the web UI/API server on 127.0.0.1:18151
                         (ARTWORK_UPLOADER_HOST / ARTWORK_UPLOADER_PORT
                         override; upstream defaults to 0.0.0.0:4567)
        --version        print the launcher version and exit
        --help           show this help and exit
        <upstream args>  passed unchanged to upstream artwork_uploader.py,
                         e.g. a poster-set URL or `bulk <file>` for a
                         one-shot CLI scrape

      State lives under ARTWORK_UPLOADER_VAR (default:
      var/artwork-uploader-for-plex): config/config.json (Plex token,
      auth/OIDC settings and schedules; mode 600), config/asset_index.db,
      config/run_history.json, bulk_imports/ and logs/. The web UI is at
      http://127.0.0.1:18151/api/health for health, / for the interface.
      Configure the external Plex URL/token and libraries in Settings.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          artwork_uploader_usage
          exit 0
          ;;
        --version)
          printf 'artwork-uploader-for-plex %s\n' "$ARTWORK_UPLOADER_VERSION"
          exit 0
          ;;
        *)
          # Any other invocation proceeds to the runtime checks.
          ;;
      esac

      ARTWORK_UPLOADER_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      ARTWORK_UPLOADER_VAR="${ARTWORK_UPLOADER_VAR:-$ARTWORK_UPLOADER_VAR_DEFAULT}"
      ARTWORK_UPLOADER_HOST="${ARTWORK_UPLOADER_HOST:-127.0.0.1}"
      ARTWORK_UPLOADER_PORT="${ARTWORK_UPLOADER_PORT:-18151}"

      case "$ARTWORK_UPLOADER_HOST" in
        ''|*[!A-Za-z0-9_.:-]*)
          printf 'artwork-uploader-for-plex: invalid ARTWORK_UPLOADER_HOST: %s\n' "$ARTWORK_UPLOADER_HOST" >&2
          exit 1
          ;;
        *)
          # A hostname or IP-literal character set passes; bind failures are fatal at startup.
          ;;
      esac
      case "$ARTWORK_UPLOADER_PORT" in
        ''|*[!0-9]*)
          printf 'artwork-uploader-for-plex: invalid ARTWORK_UPLOADER_PORT: %s\n' "$ARTWORK_UPLOADER_PORT" >&2
          exit 1
          ;;
        *)
          # All-digit port; the range check below applies.
          ;;
      esac
      if ((ARTWORK_UPLOADER_PORT < 1 || ARTWORK_UPLOADER_PORT > 65535)); then
        printf 'artwork-uploader-for-plex: ARTWORK_UPLOADER_PORT out of range (1-65535): %s\n' "$ARTWORK_UPLOADER_PORT" >&2
        exit 1
      fi

      if [[ ! -x "$ARTWORK_UPLOADER_PYTHON" ]] && ! command -v "$ARTWORK_UPLOADER_PYTHON" >/dev/null 2>&1; then
        printf 'artwork-uploader-for-plex: python runtime not found: %s\n' "$ARTWORK_UPLOADER_PYTHON" >&2
        exit 1
      fi
      python_minor="$("$ARTWORK_UPLOADER_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$python_minor" != "3.14" ]]; then
        printf 'artwork-uploader-for-plex: requires CPython 3.14 (the packaged wheels are cp314 builds); found %s (%s).\n' \
          "${python_minor:-none}" "$ARTWORK_UPLOADER_PYTHON" >&2
        exit 1
      fi
      unset python_minor

      mkdir -p -- "$ARTWORK_UPLOADER_VAR/config" "$ARTWORK_UPLOADER_VAR/bulk_imports" "$ARTWORK_UPLOADER_VAR/logs"
      chmod 700 "$ARTWORK_UPLOADER_VAR" 2>/dev/null || true

      export ARTWORK_UPLOADER_HOST ARTWORK_UPLOADER_PORT
      export PYTHONPATH="$ARTWORK_UPLOADER_LIBEXEC/site-packages:$ARTWORK_UPLOADER_LIBEXEC${PYTHONPATH:+:$PYTHONPATH}"
      cd -- "$ARTWORK_UPLOADER_VAR"
      if (($# == 0)); then
        set -- --port "$ARTWORK_UPLOADER_PORT"
      fi
      exec "$ARTWORK_UPLOADER_PYTHON" "$ARTWORK_UPLOADER_LIBEXEC/artwork_uploader.py" "$@"
    EOS
    chmod 0755, libexec/"artwork-uploader-for-plex"
    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__VAR__"     => (var/"artwork-uploader-for-plex").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"artwork-uploader-for-plex", placeholder, escaped
    end
    bin.install_symlink libexec/"artwork-uploader-for-plex"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # Create the state tree and seed the editable config once from the
  # pristine packaged sample; an existing config.json is never overwritten.
  post_install_steps do
    mkdir_p "artwork-uploader-for-plex/config", base: :var
    mkdir_p "artwork-uploader-for-plex/bulk_imports", base: :var
    mkdir_p "artwork-uploader-for-plex/logs", base: :var
    set_permissions "artwork-uploader-for-plex", "0700", recursive: false, base: :var
    unless_path_exists "artwork-uploader-for-plex/config/config.json", base: :var do
      copy "share/artwork-uploader-for-plex/config.json.example", "artwork-uploader-for-plex/config/config.json",
           source_base: :prefix, target_base: :var
    end
    set_permissions "artwork-uploader-for-plex/config/config.json", "0600", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      Artwork Uploader for Plex (#{version}) is a Flask web UI and
      scheduler that applies custom posters, covers, backgrounds and
      episode title cards from ThePosterDB and MediUX to a Plex library
      (scraped sets, uploaded ZIPs or pasted URLs, with scheduled bulk
      imports, Sonarr/Radarr webhooks, run history and an optional Kometa
      asset-directory mode). Upstream publishes the app as a Docker image
      and a source release; this formula installs the pinned v1.7.0
      release source tarball and its exact requirements.txt wheel closure
      for CPython 3.14. The keg is Linux-only (the cp314 wheels and
      standalone package target linux-x86_64).

      Plex is external and required for artwork operations: the server
      must start with your Plex base URL and token entered in Settings,
      and this formula bundles no Plex server. The web UI still starts
      without a reachable Plex server and reports the connection failure
      as a warning; /api/health answers regardless. Open
      http://127.0.0.1:18151/ on first start, then configure:
        - Plex base URL (for example http://your-plex:32400) and token
        - TV and movie library names
        - artwork filters, Kometa options and optional schedules
      Upstream authentication is OFF by default and TLS termination alone
      does not provide access control: remote access beyond loopback
      requires both TLS and access control. Enable Basic Auth or OIDC in
      Settings or enforce access control at your reverse proxy, and
      terminate TLS at your proxy so credentials are not sent in
      cleartext; otherwise keep the loopback bind as the default. TLS
      termination is not bundled.

      The brew service binds 127.0.0.1:18151 via ARTWORK_UPLOADER_HOST /
      ARTWORK_UPLOADER_PORT (launcher defaults; upstream hardcodes
      0.0.0.0:4567 with no host flag, so the installed source is patched
      to honor ARTWORK_UPLOADER_HOST). Override the non-secret bind values
      in the brew-services env file if needed, never secrets: Plex token,
      OIDC client secret, webhook token and basic-auth hash live in
      #{var}/artwork-uploader-for-plex/config/config.json (mode 600),
      which the app creates or seeds from the pristine sample at
      #{pkgshare}/config.json.example. Keep config.json private and
      back it up with the var tree.

      State lives under #{var}/artwork-uploader-for-plex: config/
      (config.json, .plex_client_id, SQLite asset_index.db, run_history.json),
      bulk_imports/ and logs/. The launcher runs with that directory as
      cwd and the installed app's UtilityService.get_exe_dir() is patched
      to return the cwd so bulk_imports/, uploads/ and downloads/ all
      resolve under the state tree instead of the versioned keg. The
      service logs to #{var}/log/artwork-uploader-for-plex.log and each
      run log to #{var}/artwork-uploader-for-plex/logs/.

      Optional integrations that need external infrastructure:
        - Plex local media assets mode writes alongside media files and
          needs the service user to have read/write access to those
          folders (configure path mappings if Plex and this host see
          different paths).
        - Kometa asset directory mode needs only a writable operator
          directory (kometa_base). Kometa auto-run ("Run Kometa on new or
          updated assets") requires the Docker CLI and a reachable Docker
          daemon/socket running a Kometa container, as in the upstream
          Docker Compose example. This formula and the standalone package
          bundle neither Docker nor a Kometa container, so auto-run is
          unavailable here; use the Kometa asset directory with your own
          Kometa schedule instead.
        - Sonarr/Radarr webhooks need the webhook token set in Settings
          and a reachable network path from those apps to the port.

      The standalone package (pkg/packages.json) ships the same launcher,
      Python sources and pinned cp314 wheels. Its relocation rewrites the
      baked Python path to python3.14 from PATH and defaults the var tree
      to <package>/var/artwork-uploader-for-plex (ARTWORK_UPLOADER_VAR
      still overrides). The host must provide CPython 3.14 and the usual
      glibc/zlib loader libraries; run bin/artwork-uploader-for-plex from
      the extracted package with ARTWORK_UPLOADER_HOST/PORT in the
      environment for a non-default bind.

      License: upstream's core/__version__.py declares MIT, but the
      project publishes no LICENSE file in the source release, so this
      formula's metadata is :cannot_represent; consult upstream for the
      actual terms and do not redistribute without clarifying them.
    EOS
  end

  service do
    run [opt_bin/"artwork-uploader-for-plex"]
    keep_alive true
    working_dir var
    environment_variables PATH:                  std_service_path_env,
                          ARTWORK_UPLOADER_HOST: "127.0.0.1",
                          ARTWORK_UPLOADER_PORT: "18151"
    log_path var/"log/artwork-uploader-for-plex.log"
    error_log_path var/"log/artwork-uploader-for-plex.log"
  end

  test do
    # 1. Launcher wiring and metadata.
    assert_predicate bin/"artwork-uploader-for-plex", :executable?
    assert_predicate libexec/"artwork-uploader-for-plex", :executable?
    assert_predicate libexec/"artwork_uploader.py", :file?
    assert_predicate libexec/"site-packages/flask/__init__.py", :file?
    assert_predicate pkgshare/"config.json.example", :file?

    # 2. Read-only --version/--help answer before any state is created.
    assert_match "artwork-uploader-for-plex #{version}",
                 shell_output("ARTWORK_UPLOADER_VAR=#{testpath}/var-help #{bin}/artwork-uploader-for-plex --version")
    help_out = shell_output("ARTWORK_UPLOADER_VAR=#{testpath}/var-help #{bin}/artwork-uploader-for-plex --help")
    assert_match "Usage: artwork-uploader-for-plex", help_out
    assert_match "ARTWORK_UPLOADER_HOST", help_out
    assert_match "18151", help_out
    refute_path_exists testpath/"var-help"

    # 3. Invalid bind values fail closed before any state is created.
    bad_port = shell_output(
      "ARTWORK_UPLOADER_VAR=#{testpath}/var-bad ARTWORK_UPLOADER_PORT=99999 #{bin}/artwork-uploader-for-plex 2>&1", 1
    )
    assert_match "out of range", bad_port
    refute_path_exists testpath/"var-bad"

    # 4. Live loopback startup from an isolated var tree: the patched
    #    ARTWORK_UPLOADER_HOST binds 127.0.0.1:18151 and /api/health
    #    answers healthy. Upstream cmdline default 4567 is replaced by the
    #    launcher's --port 18151.
    require "net/http"
    require "socket"
    port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    var_run = testpath/"var-run"
    log_file = testpath/"artwork-uploader.log"
    pid = spawn(
      {
        "ARTWORK_UPLOADER_VAR"      => var_run.to_s,
        "ARTWORK_UPLOADER_HOST"     => "127.0.0.1",
        "ARTWORK_UPLOADER_PORT"     => port.to_s,
        "PLEXAPI_HEADER_IDENTIFIER" => nil,
      },
      bin/"artwork-uploader-for-plex", out: log_file.to_s, err: log_file.to_s
    )
    begin
      uri = URI("http://127.0.0.1:#{port}/api/health")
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
      assert body, "artwork-uploader-for-plex did not answer /api/health; log: " + log_file.read
      assert_match "healthy", body
      assert_path_exists var_run/"config/config.json"
      assert_path_exists var_run/"logs"
    ensure
      begin
        Process.kill("TERM", pid)
        Process.wait(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end

    # 5. Caveat/service contract: loopback tap port, external Plex, state
    #    placement, config sample, standalone scope, license honesty.
    caveat_text = caveats.gsub(/\s+/, " ")
    assert_match(/127\.0\.0\.1:18151/, caveats)
    assert_match "config/config.json", caveats
    assert_match "(mode 600)", caveats
    assert_match "ARTWORK_UPLOADER_HOST", caveats
    assert_match "TLS termination alone does not provide access control", caveat_text
    assert_match "access control at your reverse proxy", caveat_text
    assert_match "remote access beyond loopback requires both TLS and access control", caveat_text
    assert_match "terminate TLS at your proxy so credentials are not sent in cleartext", caveat_text
    assert_match "Docker CLI", caveats
    assert_match "python3.14", caveats
    assert_match "cannot_represent", caveats

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
