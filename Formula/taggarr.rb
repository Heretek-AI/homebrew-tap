class Taggarr < Formula
  desc "Scan media libraries and tag shows by dub language in Sonarr"
  homepage "https://github.com/BassHous3/taggarr"
  url "https://github.com/BassHous3/taggarr/archive/refs/tags/0.4.23.tar.gz"
  sha256 "c5d7c1159d679f437b54f86463d2f451131db67d2901ae8fb386758f392e2573"
  license "GPL-3.0-only"

  livecheck do
    skip "Tracks the latest stable X.Y.Z tag; upstream 0.6.1b is a beta UI release (see formula comment)"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "uv" => :build
  depends_on "libmediainfo"
  depends_on "python@3.12"

  # Upstream (BassHous3/taggarr, "Dub analysis & tagging", GPL-3.0) is a
  # single-file Python daemon: it walks ROOT_TV_PATH, reads each episode's
  # audio-track languages with pymediainfo, classifies every show
  # (dub / semi-dub / wrong-dub / original), writes `<media>/taggarr.json`
  # and matching Kodi/Emby-standard `.nfo` tags, and applies the same tags
  # to Sonarr via its API. The stable Docker image runs exactly that and
  # nothing else (`CMD ["python", "main.py"]`, no exposed port), so this
  # formula pins the latest stable tag, 0.4.23, and mirrors it: one
  # `taggarr` command running the vendored `main.py` in a loop
  # (START_RUNNING=true), or a one-shot scan with `--dry-run`/`--quick`/
  # `--write-mode` when START_RUNNING=false.
  #
  # The 0.6.1b release (GitHub "latest", 2026-04-21) adds a Flask web UI,
  # but upstream ships it as a beta ("This is a beta version ... still
  # proceed with caution", "Vibecoded"), with unpinned `>=` requirements,
  # an entrypoint that starts both `server.py` and main.py's internal UI
  # thread on the same port, and a UI server hardcoded to bind 0.0.0.0
  # (both `server.py` and `start_ui_server()` in main.py) with an
  # unauthenticated POST /api/scan trigger — there is no host knob to
  # restrict it to loopback, which this tap requires of its services.
  # The beta UI is therefore not packaged; if upstream stabilizes it
  # with a configurable bind, the reserved tap port (18042, see
  # scripts/port_registry.json) is held for it. The stable daemon binds
  # no socket at all, so nothing currently listens on 18042.
  #
  # Dependencies are upstream's pinned 0.4.23 requirements.txt, installed
  # as wheels only (`uv pip install --target`, the openregex pattern)
  # instead of a venv. The pymediainfo wheel bundles its own
  # libmediainfo (`.so.0` on Linux, `.dylib` on macOS), and its loader
  # prefers that bundled copy whenever `$PYTHONPATH`-resolved
  # `pymediainfo/` is importable — only falling back to system search
  # paths when the bundled file is absent. The bundled copy links
  # system zlib (`/lib64/libz.so.1`), which `brew linkage` reports as
  # an unwanted system library, so install deletes the bundled copy
  # and declares the brewed `libmediainfo` formula instead. With the
  # bundled copy gone, pymediainfo's loader falls back to the bare
  # library names (`libmediainfo.so.0` / `libmediainfo.0.dylib`), which
  # neither the Linux loader cache nor macOS dyld finds in the Homebrew
  # prefix by default, so the launcher prepends the brewed
  # `libmediainfo` lib directory to `LD_LIBRARY_PATH` (Linux) and
  # `DYLD_FALLBACK_LIBRARY_PATH` (macOS) before starting Python.
  # Required Sonarr/media settings
  # (SONARR_API_KEY, SONARR_URL, ROOT_TV_PATH) have no usable defaults —
  # upstream crashes at import when ROOT_TV_PATH is unset — so they are
  # documented in caveats and supplied through the brew-services env
  # file like pgbackweb, never committed here.

  # Pinned exactly as upstream's 0.4.23 requirements.txt (python:3.11-slim
  # image; all eight wheels also exist for python@3.12).
  PYTHON_DEPS = %w[
    certifi==2025.4.26
    charset-normalizer==3.4.2
    idna==3.10
    pycountry==24.6.1
    pymediainfo==7.0.1
    python-dotenv==1.1.0
    requests==2.32.4
    urllib3==2.4.0
  ].freeze

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def install
    # Keep uv's cache inside the build directory (build sandbox HOME).
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # Wheels only, pinned to upstream's requirements closure: a missing
    # wheel for this platform must fail the build loudly instead of
    # falling back to a source build (openregex pattern).
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           *PYTHON_DEPS

    # Remove the wheel-bundled libmediainfo (see the class comment):
    # pymediainfo's loader prefers the bundled copy, which links system
    # zlib and fails `brew linkage`; with it gone the loader resolves
    # the brewed libmediainfo runtime dependency instead.
    Dir[site_packages/"pymediainfo/libmediainfo.*"].each do |bundled|
      File.unlink bundled
    end

    libexec.install "main.py"

    (bin/"taggarr").write <<~EOS
      #!/bin/bash
      PYTHONPATH="#{opt_libexec}/site-packages${PYTHONPATH:+:$PYTHONPATH}"
      export PYTHONPATH
      DYLD_FALLBACK_LIBRARY_PATH="#{formula_opt_lib("libmediainfo")}${DYLD_FALLBACK_LIBRARY_PATH:+:$DYLD_FALLBACK_LIBRARY_PATH}"
      export DYLD_FALLBACK_LIBRARY_PATH
      LD_LIBRARY_PATH="#{formula_opt_lib("libmediainfo")}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      export LD_LIBRARY_PATH
      LOG_PATH="${LOG_PATH:-#{var}/log/taggarr}"
      export LOG_PATH
      exec "#{python_bin}" "#{opt_libexec}/main.py" "$@"
    EOS
    chmod 0755, bin/"taggarr"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  def caveats
    <<~EOS
      Taggarr (#{version}) scans the media library at ROOT_TV_PATH,
      reads each episode's audio-track languages (via the libmediainfo
      formula declared as a dependency; the wheel-bundled copy is
      removed at install), writes taggarr.json plus Kodi/Emby-standard tags
      into each show's .nfo files, and applies dub / semi-dub /
      wrong-dub tags in Sonarr. The media directory must be writable
      by the service user. In Sonarr, enable METADATA with the
      Kodi/Emby standard and all checkboxes on (upstream requirement).

      Three environment variables are required before the service can
      start (upstream exits immediately without ROOT_TV_PATH):
        SONARR_API_KEY    your Sonarr API key
        SONARR_URL        e.g. http://sonarr:8989
        ROOT_TV_PATH      path to your TV media library on this host

      For the brew-managed service, supply them through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades). Never
      commit them to this formula's `environment_variables`. Resolve
      the config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/taggarr.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        SONARR_API_KEY=<your Sonarr API key>
        SONARR_URL=http://sonarr:8989
        ROOT_TV_PATH=/path/to/your/TV
      Then restart the (non-sudo) user service:
        brew services restart taggarr
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. On Homebrew < 6.0.15 the env file
      is ignored: upgrade Homebrew, or run `taggarr` directly with the
      variables set in your shell instead of via the service.

      First run: upstream recommends a dry run before writing any
      tags. Add DRY_RUN=true to the env file, start the service,
      inspect taggarr.json in ROOT_TV_PATH, then run the first real
      scan with WRITE_MODE=1 (remove DRY_RUN, add WRITE_MODE=1, and
      restart the service): the dry run already saved each season's
      mtime to taggarr.json, so a first normal-mode scan would skip
      unchanged shows without applying any NFO or Sonarr tags.
      After that first real scan completes, remove WRITE_MODE=1
      (restore normal mode) and restart. WRITE_MODE selects
      0 = normal, 1 = rewrite all tags and JSON, 2 = remove Sonarr tags only:
      it removes the dub/semi-dub/wrong-dub Sonarr tags and drops
      each show from taggarr.json, which it rewrites (not deletes).
      Mode 2 skips .nfo updates, so it cannot undo
      tags already written to .nfo files. Other optional variables:
      TARGET_LANGUAGES
      (default english), TARGET_GENRE, QUICK_MODE,
      TAG_DUB/TAG_SEMI/TAG_WRONG, ADD_TAG_TO_GENRE,
      RUN_INTERVAL_SECONDS (default 7200), LOG_LEVEL. The service
      sets LOG_PATH to #{var}/log/taggarr (upstream writes timestamped
      logs there); the service stream itself goes to
      #{var}/log/taggarr.log.

      The stable daemon binds no network port (upstream's Docker image
      exposes none); tap port = 18042 is reserved in
      scripts/port_registry.json for a future stabilized web UI.
      Upstream's beta UI release 0.6.1b is intentionally not packaged
      here: it binds 0.0.0.0 with no host knob, so it cannot be
      restricted to loopback. One-shot scans without the service
      do not read the service env file above, so supply all three
      required variables in your shell first (export them, or
      prefix the command as shown):
        SONARR_API_KEY='<your Sonarr API key>' \
        SONARR_URL=http://sonarr:8989 \
        ROOT_TV_PATH=/path/to/your/TV START_RUNNING=false taggarr --dry-run

      No standalone .tar.zst package is published for taggarr yet
      (the Python runtime relocation is deferred, as for kanidm);
      the Homebrew install above is the supported path.
    EOS
  end

  service do
    run [opt_bin/"taggarr"]
    keep_alive true
    working_dir var
    # Required SONARR_API_KEY/SONARR_URL/ROOT_TV_PATH are supplied via
    # the per-service env file documented in caveats, never here. The
    # stable daemon binds no socket; 18042 is only reserved (see
    # scripts/port_registry.json).
    environment_variables LOG_PATH: var/"log/taggarr"
    log_path var/"log/taggarr.log"
    error_log_path var/"log/taggarr.log"
  end

  test do
    # 1. Wrapper and vendored payload ship in the keg.
    assert_predicate bin/"taggarr", :executable?
    assert_predicate libexec/"main.py", :file?
    assert_path_exists libexec/"site-packages/pymediainfo"
    assert_path_exists libexec/"site-packages/pycountry"
    # The wheel-bundled libmediainfo is removed at install so the brew
    # linkage audit stays clean; the loader resolves the brewed copy.
    assert_empty Dir[libexec/"site-packages/pymediainfo/libmediainfo.*"]
    # Assert on the brewed libmediainfo library (runtime dependency),
    # not on a `mediainfo` CLI: that binary belongs to the separate
    # media-info formula and libmediainfo ships no bin/, so it is
    # absent from a clean prefix. `which("mediainfo")` returned nil
    # under test-bot and assert_path_exists(nil) raised TypeError
    # (File.exist?(nil)); it only passed locally because the dev host
    # has a system /usr/bin/mediainfo.
    libmediainfo_libs = Dir[formula_opt_lib("libmediainfo")/"libmediainfo.*"]
    refute_empty libmediainfo_libs
    assert_path_exists Pathname.new(libmediainfo_libs.first)
    # The launcher must make the brewed library findable by the bare
    # names pymediainfo's loader falls back to once the bundled copy
    # is gone, and must default LOG_PATH to a writable path when the
    # user did not set one (upstream otherwise writes to /logs and
    # fails as a non-root user before argparse runs).
    wrapper = (bin/"taggarr").read
    assert_includes wrapper, "DYLD_FALLBACK_LIBRARY_PATH"
    assert_includes wrapper, "LD_LIBRARY_PATH"
    assert_includes wrapper, formula_opt_lib("libmediainfo").to_s
    assert_includes wrapper, "LOG_PATH="

    # End-to-end loader probe: with the bundled copy removed and the
    # brewed lib directory on the loader path (as the launcher sets
    # it), the pymediainfo loader must resolve the brewed libmediainfo
    # and parse a file. MediaInfo.parse on arbitrary bytes exercises
    # the same dlopen path analyze_audio uses (returns a General track).
    (testpath/"probe.bin").write "not really media"
    python = formula_opt_bin("python@3.12")/"python3.12"
    probe_out = shell_output(
      "PYTHONPATH=#{libexec}/site-packages " \
      "DYLD_FALLBACK_LIBRARY_PATH=#{formula_opt_lib("libmediainfo")} " \
      "LD_LIBRARY_PATH=#{formula_opt_lib("libmediainfo")} " \
      "#{python} -c " \
      "'from pymediainfo import MediaInfo; " \
      "m = MediaInfo.parse(\"#{testpath}/probe.bin\"); " \
      "print([t.track_type for t in m.tracks])'",
    )
    assert_match "General", probe_out

    # 2. Upstream crashes at import without ROOT_TV_PATH
    #    (os.path.join(ROOT_TV_PATH, ...) with None), even for --help;
    #    the traceback's source line names the variable.
    output = shell_output("env -u ROOT_TV_PATH #{bin}/taggarr --help 2>&1", 1)
    assert_match "ROOT_TV_PATH", output

    # 3. --help works once the required environment is present
    #    (upstream's logging setup sleeps ~4s before argparse runs).
    (testpath/"tv").mkpath
    env = "ROOT_TV_PATH=#{testpath}/tv LOG_PATH=#{testpath}/logs"
    help_out = shell_output("#{env} #{bin}/taggarr --help 2>&1")
    assert_match "--write-mode", help_out
    assert_match "--quick", help_out
    assert_match "--dry-run", help_out

    # 3b. With LOG_PATH unset, the launcher's writable default lets
    #     upstream's logging setup start instead of failing on /logs
    #     (it creates that directory before argument parsing).
    no_log_out = shell_output(
      "env -u LOG_PATH ROOT_TV_PATH=#{testpath}/tv #{bin}/taggarr --help 2>&1",
    )
    assert_match "--dry-run", no_log_out

    # 4. One-shot dry-run scan of an empty library writes taggarr.json
    #    and exits 0 without contacting Sonarr (no shows to tag).
    shell_output("#{env} START_RUNNING=false #{bin}/taggarr --dry-run 2>&1")
    data = JSON.parse((testpath/"tv/taggarr.json").read)
    assert_equal version.to_s, data["version"]
    assert_empty data["series"]
    refute_empty Dir[(testpath/"logs/*.log").to_s]

    # 5. Caveats must keep the required-env env-file mechanism, the
    #    dry-run-first guidance and the beta-UI exclusion visible.
    assert_match "taggarr.env", caveats
    assert_match "chmod 600", caveats
    assert_match "ROOT_TV_PATH", caveats
    assert_match "DRY_RUN=true", caveats
    assert_match "WRITE_MODE=1", caveats
    assert_match(/first real\s+scan/, caveats)
    assert_match "TAG_WRONG", caveats
    refute_match "TAG_WRONG_DUB", caveats
    assert_match "0.6.1b", caveats
    assert_match "18042", caveats
    # Mode 2 removes Sonarr tags only: it skips .nfo updates and
    # rewrites taggarr.json, so it cannot undo .nfo tags.
    assert_match "remove Sonarr tags only", caveats
    assert_match(/cannot undo\s+tags already written to \.nfo files/, caveats)
    refute_match(/2 = remove all/, caveats)
    # Direct one-shot runs do not read the service env file, so the
    # example must supply all three required variables explicitly.
    assert_match(/do not read the service env file/, caveats)
    assert_match "ROOT_TV_PATH=/path/to/your/TV START_RUNNING=false taggarr --dry-run", caveats

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
