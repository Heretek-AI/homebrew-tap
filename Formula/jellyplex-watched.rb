class JellyplexWatched < Formula
  desc "Sync watched history between Plex, Jellyfin and Emby servers"
  homepage "https://github.com/luigi311/JellyPlex-Watched"
  url "https://github.com/luigi311/JellyPlex-Watched/archive/refs/tags/v9.1.0.tar.gz"
  sha256 "c3d6909ec9b9e14f0b7737388b3d2ef5661967af8cd4f04a2b1f9f738bff99c3"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "uv" => :build
  depends_on :linux
  depends_on "python@3.13"

  # JellyPlex-Watched (luigi311/JellyPlex-Watched) is a Python daemon that
  # periodically synchronizes watched/in-progress history between Plex,
  # Jellyfin and Emby servers, matching items by provider ids and file
  # locations and mapping usernames/libraries per server. Upstream
  # publishes no binary release assets for v9.1.0 (the GitHub release
  # carries only notes and the Docker images luigi311/jellyplex-watched are
  # built from the repo), so this formula builds the pinned v9.1.0 source
  # tarball mirroring the upstream Docker image:
  #   * dependency closure: `uv export --frozen --no-dev` from the committed
  #     uv.lock (Python 3.13, matching .python-version and Dockerfile),
  #     installed as cp313 manylinux wheels with `uv pip install --target
  #     --only-binary :all:` into libexec/site-packages. The only ELF
  #     payloads are pydantic-core, PyYAML and charset-normalizer's cp313
  #     extension wheels, which link only system libc/libgcc_s/libpthread/
  #     librt/libdl (verified locally with readelf; no bundled zlib or
  #     OpenSSL lookup is involved). `--only-binary :all:` keeps a missing
  #     wheel a loud build failure instead of a silent source build.
  #   * source: main.py, src/, sample.config.yaml and LICENSE are staged in
  #     libexec/app (a read-only text keg), and the self-locating launcher
  #     libexec/jellyplex-watched puts libexec/site-packages and libexec/app
  #     on PYTHONPATH.
  #   * configuration: upstream's config.yaml/sample.config.yaml and legacy
  #     .env formats are supported; credentials (Plex token, Jellyfin/Emby
  #     API keys) are operator-supplied and never baked into this formula.
  #     dryrun defaults to true upstream, so the sample cannot mutate
  #     watched state until the operator edits the config and sets
  #     dryrun: false (or JPW_DRYRUN=false). The pristine sample ships in
  #     share/jellyplex-watched/config.yaml; the editable brew copy at
  #     etc/jellyplex-watched/config.yaml is seeded once mode 0600 from
  #     that sample (post_install_steps below for bottle pours) and is
  #     never overwritten by upgrades.
  #   * no listening socket: the daemon only makes outbound HTTP(S)
  #     requests to the configured media servers at the interval in
  #     sleep_duration. Tap port 18129 is reserved-only in
  #     scripts/port_registry.json (configurable: false); nothing binds
  #     locally.
  def python_bin
    formula_opt_bin("python@3.13")/"python3.13"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files, and the uv cache must stay
    # sandbox-local (openregex/nutify pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # Export the locked runtime closure from the pinned tarball's uv.lock
    # rather than carrying a second hand-maintained pin list. Remove any
    # editable/self reference so the staged source tree is not reinstalled
    # over the keg (defensive: current uv export emits no `-e .` line).
    requirements = buildpath/"requirements.txt"
    system "uv", "export",
           "--frozen", "--no-dev", "--no-hashes",
           "--format", "requirements-txt",
           "--output-file", requirements.to_s
    filtered = requirements.read.lines.reject { |line| line.strip == "-e ." }
    requirements.unlink
    requirements.write(filtered.join)

    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           "-r", requirements.to_s

    app = libexec/"app"
    app.mkpath
    cp buildpath/"main.py", app
    cp_r buildpath/"src", app
    cp buildpath/"sample.config.yaml", app/"sample.config.yaml"
    cp buildpath/"LICENSE", app

    pkgshare.mkpath
    cp buildpath/"sample.config.yaml", pkgshare/"config.yaml"

    # Editable brew config lives under etc, seeded once mode 0600 from the
    # pristine sample above; upgrades never overwrite operator credentials.
    etc_config = etc/"jellyplex-watched/config.yaml"
    etc_config.dirname.mkpath
    unless etc_config.exist?
      etc_config.write (buildpath/"sample.config.yaml").read
      etc_config.chmod 0600
    end
    (var/"jellyplex-watched").mkpath

    (libexec/"jellyplex-watched").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the jellyplex-watched Homebrew formula. Do not edit.
      set -euo pipefail

      JELLYPLEX_WATCHED_VERSION="__VERSION__"
      JELLYPLEX_WATCHED_PYTHON="__PYTHON__"
      JELLYPLEX_WATCHED_VAR_DEFAULT="__VAR__"

      jellyplex_watched_usage() {
        cat <<'USAGE'
      Usage: jellyplex-watched [login plex]
             jellyplex-watched --help
             jellyplex-watched --version

        (no arguments)  run the watched-history sync daemon
        login plex      link a Plex account and print its token
                        (runs before configuration is loaded)
        --help          print this help
        --version       print the installed version

      JellyPlex-Watched syncs watched and in-progress history between
      Plex, Jellyfin and Emby servers at the configured interval. It
      binds no listening socket (tap port 18129 is reserved only); all
      traffic is outbound HTTP(S) to the media servers you configure.
      Configuration is read from YAML_FILE (default:
      ${JELLYPLEX_WATCHED_VAR:-var/jellyplex-watched}/config.yaml),
      or legacy dotenv ENV_FILE / .env; environment variables prefixed
      with JPW_ override YAML fields. dryrun defaults to true upstream:
      set dryrun: false in the YAML (or JPW_DRYRUN=false) to apply
      watched updates. Keep config.yaml owner-only (0600): it holds your
      Plex token and Jellyfin/Emby API keys.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          jellyplex_watched_usage
          exit 0
          ;;
        --version)
          printf 'jellyplex-watched %s\n' "$JELLYPLEX_WATCHED_VERSION"
          exit 0
          ;;
        *)
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the relocated standalone package.
      JELLYPLEX_WATCHED_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      JELLYPLEX_WATCHED_APP="$JELLYPLEX_WATCHED_LIBEXEC/app"
      JELLYPLEX_WATCHED_SITE="$JELLYPLEX_WATCHED_LIBEXEC/site-packages"
      JELLYPLEX_WATCHED_VAR="${JELLYPLEX_WATCHED_VAR:-$JELLYPLEX_WATCHED_VAR_DEFAULT}"

      if [[ ! -x "$JELLYPLEX_WATCHED_PYTHON" && "${JELLYPLEX_WATCHED_PYTHON}" == /* ]]; then
        printf 'jellyplex-watched: Python runtime not found: %s\n' "$JELLYPLEX_WATCHED_PYTHON" >&2
        exit 1
      fi
      if [[ ! -f "$JELLYPLEX_WATCHED_APP/main.py" ]]; then
        printf 'jellyplex-watched: application entrypoint missing under %s\n' "$JELLYPLEX_WATCHED_APP" >&2
        exit 1
      fi

      export YAML_FILE="${YAML_FILE:-$JELLYPLEX_WATCHED_VAR/config.yaml}"
      export PYTHONPATH="$JELLYPLEX_WATCHED_SITE:$JELLYPLEX_WATCHED_APP${PYTHONPATH:+:$PYTHONPATH}"
      export PYTHONUNBUFFERED=1
      mkdir -p -- "$JELLYPLEX_WATCHED_VAR"
      exec "$JELLYPLEX_WATCHED_PYTHON" -u "$JELLYPLEX_WATCHED_APP/main.py" "$@"
    EOS
    (libexec/"jellyplex-watched").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__VAR__"     => (var/"jellyplex-watched").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"jellyplex-watched", placeholder, escaped
    end

    bin.install_symlink libexec/"jellyplex-watched"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python-3.13",
      builder: "uv export --frozen && uv pip install --only-binary :all: (cp313 wheels)",
      config:  "config.yaml via YAML_FILE (dryrun defaults true; no listening socket, 18129 reserved only)",
    )
  end

  # Seed the editable config under etc on first install only. Upgrades and
  # bottle pours must never overwrite a user's edited servers or credentials;
  # the pristine sample in pkgshare is the reset reference.
  post_install_steps do
    mkdir_p "jellyplex-watched", base: :var
    unless_path_exists "jellyplex-watched/config.yaml", base: :etc do
      mkdir_p "jellyplex-watched", base: :etc
      copy "share/jellyplex-watched/config.yaml", "jellyplex-watched/config.yaml",
           source_base: :prefix, target_base: :etc
      # The editable copy holds media-server credentials; keep it owner-only
      # (0600) rather than the copy's umask-default mode.
      set_permissions "jellyplex-watched/config.yaml", "0600", base: :etc, recursive: false
    end
  end

  def caveats
    <<~EOS
      JellyPlex-Watched (#{version}) periodically syncs watched and
      in-progress history between Plex, Jellyfin and Emby servers,
      matching items by provider ids and file locations and mapping
      usernames/libraries per server. Plex, Jellyfin and Emby themselves
      are external components and are not bundled here.

      Edit the configuration before the first meaningful sync:
        #{etc}/jellyplex-watched/config.yaml
      It is seeded owner-only (0600) from the pristine upstream
      sample.config.yaml packaged at
      #{pkgshare}/config.yaml and persists across upgrades (upgrades
      never overwrite etc). Replace the placeholder URLs and
      PLEX_TOKEN_HERE / JELLYFIN_API_KEY_HERE / EMBY_API_KEY_HERE values
      with your server addresses and credentials, and configure
      sync_to directions, user/library mappings, filters and
      sleep_duration. Credentials are operator-supplied and never baked
      into this formula or printed. The YAML holds them in plaintext,
      so keep it mode 0600 and never commit it. Upstream also supports
      legacy dotenv ENV_FILE/.env files and JPW_-prefixed environment
      overrides (for example JPW_DRYRUN=false or
      JPW_SERVER_TOKENS='{"plex-main":"token"}'); environment values
      override YAML fields. Run `jellyplex-watched login plex` to link
      a Plex account and obtain a long-lived token (it prints only the
      token and works before config.yaml exists; never use a Plex
      server's own token).

      Upstream defaults dryrun to true, so the sample logs what it would
      change without writing watched history. Set `dryrun: false` in
      config.yaml (or JPW_DRYRUN=false) once you have checked the
      servers, mappings and filters. The daemon runs one pass and
      sleeps `sleep_duration` seconds (default 3600); set
      `run_only_once: true` for a single pass. Logs go to `log_file`
      (default log.log, relative to the working directory
      #{var}/jellyplex-watched for the brew service, which also
      captures the service output in #{var}/log/jellyplex-watched.log)
      and the mark file defaults to mark.log in that same directory.

      JellyPlex-Watched binds no network port: it is an outbound-only
      periodic sync client toward the media-server hosts you configure,
      so nothing listens locally. Reserved tap port = 18129 in
      scripts/port_registry.json only (configurable: false); do not
      expect a local endpoint or web interface. Manage the daemon with:
        brew services start heretek-ai/tap/jellyplex-watched
      Run it directly with `jellyplex-watched` (honors YAML_FILE and
      JPW_* variables). Transcription of upstream behavior is limited
      to supported APIs and best-effort item matching; unsupported
      media types and unmatched users/libraries are skipped, and sync
      quality depends on consistent metadata. Upstream is licensed
      GPL-3.0-only.

      The standalone package (pkg/packages.json) ships the same Python
      source and uv.lock-pinned cp313 wheels with a relocated launcher
      (`JELLYPLEX_WATCHED_PYTHON` rewritten to `python3.13` on PATH and
      the default state directory to <package>/var/jellyplex-watched).
      The host must provide CPython 3.13 (the packaged extension wheels
      are cp313 builds) and the system glibc loader libraries
      (libc/libgcc_s/libpthread/librt/libdl); no Linuxbrew is required.
      Copy share/jellyplex-watched/config.yaml to a writable path,
      chmod 600 it, edit the servers and credentials, and run
      `./bin/jellyplex-watched` with YAML_FILE pointing at your copy
      (or accept the default <package>/var/jellyplex-watched/config.yaml).
    EOS
  end

  service do
    run [opt_bin/"jellyplex-watched"]
    keep_alive true
    working_dir var/"jellyplex-watched"
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin/:/usr/bin:/bin:/usr/sbin:/sbin".
    environment_variables PATH:      std_service_path_env,
                          YAML_FILE: (etc/"jellyplex-watched/config.yaml").to_s
    log_path var/"log/jellyplex-watched.log"
    error_log_path var/"log/jellyplex-watched.log"
  end

  test do
    # 1. CLI contract: --help/--version answer before any config/network
    #    work; credentials in the packaged sample stay placeholders.
    assert_predicate bin/"jellyplex-watched", :executable?
    version_out = shell_output("#{bin}/jellyplex-watched --version")
    assert_match "jellyplex-watched #{version}", version_out
    help_out = shell_output("#{bin}/jellyplex-watched --help")
    assert_match "Usage: jellyplex-watched", help_out
    assert_match "login plex", help_out
    assert_match "18129", help_out

    # 2. Staged runtime payload: Python sources, pinned site-packages and
    #    the pristine sample config all live in the keg.
    assert_path_exists libexec/"app/main.py"
    assert_path_exists libexec/"app/src/settings.py"
    assert_path_exists libexec/"site-packages/pydantic_core/__init__.py"
    assert_path_exists libexec/"site-packages/yaml/__init__.py"
    assert_path_exists libexec/"site-packages/plexapi/__init__.py"
    assert_path_exists pkgshare/"config.yaml"
    sample = (pkgshare/"config.yaml").read
    assert_includes sample, "dryrun: true"
    assert_includes sample, "PLEX_TOKEN_HERE"
    assert_includes sample, "JELLYFIN_API_KEY_HERE"
    assert_includes sample, "EMBY_API_KEY_HERE"
    assert_includes sample, "sleep_duration: 3600"

    # 3. The launcher actually executes the staged Python app with the
    #    staged dependencies: an invalid login server is rejected by
    #    argparse (exit 2) only after pydantic/yaml imports succeed, with
    #    no network or media-server access.
    output = shell_output("#{bin}/jellyplex-watched login jellyfin 2>&1", 2)
    assert_match "invalid choice", output

    # 4. Service and port contract: no listening socket, reserved-only tap
    #    port 18129, editable config under etc passed via YAML_FILE.
    assert_match "binds no network port", caveats
    assert_match "18129", caveats
    assert_match "dryrun to true", caveats
    generated = service.to_systemd_unit
    assert_match "YAML_FILE=#{etc}/jellyplex-watched/config.yaml", generated

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "python-3.13", manifest["runtime"]
  end
end
