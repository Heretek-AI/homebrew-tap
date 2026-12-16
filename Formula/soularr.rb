class Soularr < Formula
  desc "Connect Lidarr wanted albums to Soulseek downloads via Slskd"
  homepage "https://soularr.net"
  url "https://github.com/mrusse/soularr/archive/refs/tags/v1.2.3.tar.gz"
  sha256 "1b52a843ee1254d543864b6a258e1c881b203a1cb021504e1da62caa50f1cd30"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "uv" => :build
  depends_on "python@3.12"

  # Soularr (mrusse/soularr) is a Python script that reads wanted
  # albums/artists from Lidarr, finds them on Soulseek through a Slskd
  # server, downloads them, and tells Lidarr to import the completed
  # files. Lidarr and Slskd are external services (see caveats); this
  # formula bundles neither. Upstream ships only Docker images and a
  # source tree (no binary release assets), so the formula builds from
  # the pinned v1.2.3 source tarball and mirrors upstream's Docker
  # entrypoint (run.sh): the long-running service starts the WebUI in
  # the background, then runs the one-shot worker (soularr.py) every
  # SCRIPT_INTERVAL seconds (default 300) until stopped. `soularr run`
  # is that worker on its own and `soularr webui` is the WebUI alone.
  #
  # The WebUI (webui/webui.py, Flask + Waitress) has no authentication
  # and exposes a config editor that reads and writes config.ini —
  # which holds both the Lidarr and Slskd API keys — plus a
  # failed-imports endpoint that deletes folders. Upstream's Docker
  # default binds 0.0.0.0:8265; the launcher defaults to loopback
  # 127.0.0.1:18047 (tap port registry) using the upstream --host/--port
  # flags, and the service sets the same values explicitly. Never
  # expose it unauthenticated beyond loopback (see caveats).
  #
  # Dependencies are upstream's requirements.txt pinned by this tap
  # for python@3.12 and installed as wheels only (`uv pip install
  # --target`, the openregex/taggarr pattern): upstream pins
  # music-tag, pyarr and slskd-api but leaves flask and waitress
  # unpinned, so flask/waitress and the transitive closure are pinned
  # here at the versions resolved and verified for CPython 3.12.
  # music-tag 0.4.3 ships an sdist only (no wheel); it is a pure-Python
  # package whose only runtime dependency (mutagen) is already in the
  # wheel closure, so it is staged from a pinned resource and its
  # music_tag package directory is copied into site-packages instead
  # of invoking its distutils-era build. The launcher refuses other
  # CPython minors (markupsafe ships cp312 wheels).
  #
  # Configuration and worker state live under var/soularr
  # (config.ini, soularr.log, failed_imports.json, search_attempts.json,
  # .soularr.brew.lock), never in the keg. .soularr.brew.lock is only the
  # target of the launcher's kernel advisory lock (lockrun.py) on a
  # pathname upstream never touches, so a killed worker never blocks a
  # later run and upstream's own .soularr.lock cleanup can never remove
  # another live worker's lock.
  # The packaged pristine sample is upstream's config.ini, installed as
  # share/soularr/config.ini.sample and seeded to
  # var/soularr/config.ini on first install only (post_install_steps);
  # upgrades never overwrite a user config. All Lidarr/Slskd settings
  # and API keys live in that file (mode 0600 at seed time), never in
  # the service environment.
  PYTHON_DEPS = %w[
    blinker==1.9.0
    certifi==2026.11.20
    charset-normalizer==3.5.3
    click==8.5.1
    flask==3.1.3
    idna==3.22
    itsdangerous==2.2.0
    jinja2==3.1.6
    markupsafe==3.0.4
    mutagen==1.48.1
    overrides==7.7.0
    pyarr==5.2.0
    requests==2.34.2
    slskd-api==0.1.5
    types-requests==2.33.0.20261030
    urllib3==2.8.1
    waitress==3.0.2
    werkzeug==3.1.9
  ].freeze

  # music-tag 0.4.3: sdist only, pure Python (see class comment). The
  # PyPI file URL is fingerprinted by its package-hash path segment.
  resource "music-tag" do
    url "https://files.pythonhosted.org/packages/fc/f4/" \
        "ebcdd2fc9bfaf569b795250090e4f4088dc65a5a3e32c53baa9bfc3fc296/" \
        "music-tag-0.4.3.tar.gz"
    sha256 "0aab6e6eeda8df0f5316ec2d2190bd74561b7e03562ab091ce8d5687cdbcfff6"
  end

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def install
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # Wheels only, pinned closure: a missing cp312 wheel for this
    # platform must fail the build loudly instead of falling back to
    # a source build (openregex pattern).
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           *PYTHON_DEPS

    # music-tag has no wheel (see class comment): stage the pinned
    # sdist resource and copy its pure-Python package directory in.
    resource("music-tag").stage do
      music_tag_src = Pathname.pwd/"music_tag"
      target = site_packages/"music_tag"
      target.mkpath
      cp_r music_tag_src.children, target
    end

    libexec.install "soularr.py"

    # WebUI tree plus its sibling resources/ directory, preserving
    # upstream's relative layout (webui.py resolves templates/static
    # beside itself and resources/ as ../resources).
    webui_dir = libexec/"webui"
    webui_dir.mkpath
    cp_r buildpath/"webui/.", webui_dir
    cp_r buildpath/"resources", libexec

    # Pristine upstream sample config. Seeded to var/soularr/config.ini
    # by post_install_steps on first install only; never overwritten.
    (pkgshare/"config.ini.sample").write (buildpath/"config.ini").read

    # --- Worker lock --------------------------------------------------
    # Upstream 1.2.3 guards a worker pass with an existence-only
    # .soularr.lock marker and installs no signal handler, so a worker
    # killed mid-scan leaves the file behind and every later run exits
    # "already running" before it can remove it. This helper takes an
    # fcntl.flock() on the same path first: the lock belongs to the open
    # file description, survives the exec below, and is dropped by the
    # kernel however the worker dies, while a live worker still excludes
    # a second pass (daemon loop or manual `soularr run`). The launcher
    # passes --no-lock-file so upstream neither tests nor writes its own
    # marker.
    (libexec/"lockrun.py").write <<~'LOCKRUN'
      #!/usr/bin/env python3
      """Run the Soularr worker under a process-lifetime advisory lock.

      Usage: lockrun.py LOCK_PATH TARGET_SCRIPT [ARGS...]

      The lock is released by the kernel when the worker exits, for any
      reason, so a terminated run cannot leave a marker that blocks the
      next one. It is held on the open file description, so exec, which
      keeps the same description and pid, carries the lock into the
      worker itself.
      """

      import errno
      import fcntl
      import os
      import sys

      USAGE = "soularr: lockrun: usage: LOCK_PATH TARGET_SCRIPT [ARGS...]"


      def main(argv):
          if len(argv) < 3:
              sys.stderr.write(f"{USAGE}\n")
              return 2
          lock_path, target = argv[1], argv[2]
          fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
          try:
              fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
          except OSError as exc:
              if exc.errno not in (errno.EACCES, errno.EAGAIN):
                  raise
              sys.stderr.write(
                  f"soularr: another worker holds {lock_path}; "
                  "not starting a second one\n"
              )
              return 1
          # PEP 446 makes descriptors non-inheritable by default; the lock
          # lives on the description, so keep it open across exec.
          os.set_inheritable(fd, True)
          os.execv(sys.executable, [sys.executable, target, *argv[3:]])
          return 0  # unreachable: execv replaces this process


      if __name__ == "__main__":
          sys.exit(main(sys.argv))
    LOCKRUN
    (libexec/"lockrun.py").chmod 0644

    # --- Launcher -----------------------------------------------------
    # One self-locating launcher (nutify/openregex pattern): libexec
    # is derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from the standalone
    # package. Only the python path and the var default are baked
    # below with placeholders; values are shell-escaped before
    # substitution so install prefixes with spaces/quotes stay safe.
    (libexec/"soularr").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the soularr Homebrew formula. Do not edit.
      set -euo pipefail

      SOULARR_VERSION="__VERSION__"
      SOULARR_PYTHON="__PYTHON__"
      SOULARR_VAR_DEFAULT="__VAR__"

      soularr_usage() {
        cat <<'USAGE'
      Usage: soularr [command] [args]

        (no command)  run the worker loop and the WebUI together
                      (the brew service; mirrors upstream's Docker
                      run.sh: one worker pass every SCRIPT_INTERVAL
                      seconds, WebUI in the background)
        run           run the worker (soularr.py) once and exit
        webui         run only the WebUI (webui.py)

        --help        show this help
        --version     print the Soularr version

      Extra args after run/webui are passed to the underlying script.
      Data dir (config.ini, logs, state): SOULARR_VAR, default the
      Homebrew var/soularr tree baked at install. The WebUI binds
      SOULARR_HOST/SOULARR_PORT (defaults 127.0.0.1/18047; upstream
      Docker default is 0.0.0.0:8265). Daemon knobs: SCRIPT_INTERVAL
      (default 300) and WEBUI_ENABLED (true/false, default true).
      WARNING: the WebUI has no authentication; keep the upstream
      bind on loopback even behind an authenticated reverse proxy
      (see `brew info`).
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          soularr_usage
          exit 0
          ;;
        --version)
          printf 'soularr %s\n' "$SOULARR_VERSION"
          exit 0
          ;;
        ""|run|worker|webui)
          ;;
        *)
          printf 'soularr: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      SOULARR_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      SOULARR_VAR="${SOULARR_VAR:-$SOULARR_VAR_DEFAULT}"
      SOULARR_HOST="${SOULARR_HOST:-127.0.0.1}"
      SOULARR_PORT="${SOULARR_PORT:-18047}"
      SCRIPT_INTERVAL="${SCRIPT_INTERVAL:-300}"
      WEBUI_ENABLED="${WEBUI_ENABLED:-true}"

      # The packaged wheels (markupsafe among them) are CPython 3.12
      # builds, so refuse other minors up front instead of dying on
      # the extension-module import.
      SOULARR_PYTHON_VERSION="$("$SOULARR_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$SOULARR_PYTHON_VERSION" != "3.12" ]]; then
        printf 'soularr: error: requires CPython 3.12 (the packaged wheels are built for it); found %s (%s).\n' \
          "${SOULARR_PYTHON_VERSION:-none}" "$SOULARR_PYTHON" >&2
        exit 1
      fi

      # Validate every rendered/passed value before creating the data
      # tree or starting anything: a non-numeric interval/port or a
      # malformed host must fail fast, not busy-loop or fail inside
      # Waitress/argparse with a misleading error.
      case "${1:-}" in
        ""|webui)
          if [[ ! "$SOULARR_PORT" =~ ^[0-9]+$ ]] \
            || (( SOULARR_PORT < 1 || SOULARR_PORT > 65535 )) \
            || [[ ! "$SOULARR_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
            printf 'soularr: error: invalid SOULARR_HOST/SOULARR_PORT\n' >&2
            exit 1
          fi
          ;;
      esac
      if [[ "${1:-}" == "" ]]; then
        if [[ ! "$SCRIPT_INTERVAL" =~ ^[0-9]+$ ]] || (( SCRIPT_INTERVAL < 1 )); then
          printf 'soularr: error: invalid SCRIPT_INTERVAL (want a positive integer)\n' >&2
          exit 1
        fi
        case "$WEBUI_ENABLED" in
          true|false) ;;
          *)
            printf 'soularr: error: invalid WEBUI_ENABLED (want true or false)\n' >&2
            exit 1
            ;;
        esac
      fi

      export PYTHONPATH="$SOULARR_LIBEXEC/site-packages${PYTHONPATH:+:$PYTHONPATH}"
      # State files are secret-adjacent (API keys in config.ini, log
      # stream, advisory lock): newly created files must be
      # owner-only. Upstream's WebUI writes config.ini with plain
      # open(..., "w"), so umask 022 leaves it 0644 readable by other
      # local users. The post-install seed chmods the seeded file 0600,
      # but a config created later through the WebUI inherits this
      # umask instead.
      umask 077
      mkdir -p "$SOULARR_VAR"

      # Both helpers `exec` so the pid the launcher saves with $! is the
      # process actually running. Without exec the background `&` saves the
      # pid of a Bash wrapper; the EXIT trap then killed only that wrapper
      # and the Python child survived the launcher (the WebUI kept holding
      # SOULARR_PORT, and a worker kept scanning past a "stopped" service).
      soularr_start_webui() {
        exec "$SOULARR_PYTHON" "$SOULARR_LIBEXEC/webui/webui.py" \
          --var-dir "$SOULARR_VAR" --host "$SOULARR_HOST" --port "$SOULARR_PORT" "$@"
      }

      # A worker pass takes a process-lifetime advisory lock (fcntl flock,
      # released by the kernel however the process dies) on a dedicated
      # pathname upstream never touches. It must not be upstream's
      # .soularr.lock: the install still passes --no-lock-file so upstream
      # skips its own existence-only marker creation, but its cleanup
      # paths still delete that pathname (the missing-config branch and
      # the finally block), which would remove another live worker's
      # lock inode and break exclusion. Upstream 1.2.3 leaves
      # .soularr.lock behind when a scan is killed (no TERM handler), so
      # reusing it would also need stale-marker recovery; the dedicated
      # path stays under the kernel lock for the whole pass. The lock is
      # resolved from the effective worker directory below, so forwarded
      # arguments that redirect the worker's state directory redirect the
      # lock with it. A live worker still excludes a second one: the
      # daemon loop and `soularr run` both take this lock.
      soularr_start_worker() {
        # Resolve the effective --var-dir/-v the worker will actually
        # use (argparse, last occurrence wins; upstream uses nargs="?"
        # with a cwd const, so a bare trailing --var-dir/-v takes the
        # cwd default and -vVALUE/--var-dir=VALUE are single tokens).
        # Only the worker's state directory matters for the lock;
        # --config-dir only selects config.ini, so it is ignored here.
        local soularr_lock_dir="$SOULARR_VAR" soularr_arg
        local soularr_take_next=""  # "var", "skip", or empty
        for soularr_arg in "$@"; do
          case "$soularr_take_next" in
            var)
              soularr_take_next=""
              case "$soularr_arg" in
                -*) soularr_lock_dir="$PWD" ;;
                *) soularr_lock_dir="$soularr_arg" ;;
              esac
              ;;
            skip)
              soularr_take_next=""
              ;;
            *)
              if [[ "$soularr_arg" == "--var-dir" || "$soularr_arg" == "-v" ]]; then
                soularr_take_next="var"
              elif [[ "$soularr_arg" == --var-dir=* ]]; then
                soularr_lock_dir="${soularr_arg#--var-dir=}"
              elif [[ "$soularr_arg" == -v?* && "$soularr_arg" != "-v" ]]; then
                soularr_lock_dir="${soularr_arg#-v}"
              # Upstream's -c/--config-dir takes a value too: skip it so
              # a directory-valued config argument is never mistaken for
              # the worker's state directory.
              elif [[ "$soularr_arg" == "--config-dir" || "$soularr_arg" == "-c" ]]; then
                soularr_take_next="skip"
              elif [[ "$soularr_arg" == --config-dir=* ]]; then
                :
              elif [[ "$soularr_arg" == -c?* && "$soularr_arg" != "-c" ]]; then
                :
              fi
              ;;
          esac
        done
        if [[ "$soularr_take_next" == "var" ]]; then
          # Bare trailing flag: upstream's nargs="?" falls back to the
          # cwd const.
          soularr_lock_dir="$PWD"
        fi
        # A worker state directory that exists but is not a directory (a
        # stray file, a FIFO, a dangling symlink) must fail here with a
        # clear error, not be silently redirected. Only fall back to the
        # default when the argument names something absent.
        if [[ -e "$soularr_lock_dir" && ! -d "$soularr_lock_dir" ]]; then
          printf 'soularr: error: --var-dir is not a directory: %s\n' \
            "$soularr_lock_dir" >&2
          return 1
        fi
        mkdir -p "$soularr_lock_dir"
        exec "$SOULARR_PYTHON" "$SOULARR_LIBEXEC/lockrun.py" \
          "$soularr_lock_dir/.soularr.brew.lock" "$SOULARR_LIBEXEC/soularr.py" \
          --config-dir "$SOULARR_VAR" --var-dir "$SOULARR_VAR" --no-lock-file "$@"
      }

      case "${1:-}" in
        webui)
          shift
          soularr_start_webui "$@"
          ;;
        run|worker)
          shift
          soularr_start_worker "$@"
          ;;
      esac

      # Daemon mode (no command): WebUI in the background plus the
      # worker loop, mirroring upstream run.sh. Children run in the
      # background and are awaited, so a TERM/INT trap interrupts the
      # `wait` immediately; the EXIT trap then kills any live child
      # instead of orphaning the WebUI (which would keep holding
      # SOULARR_PORT) or a mid-scan worker. This only reaches the real
      # processes because both helpers exec (see above).
      SOULARR_WEBUI_PID=""
      SOULARR_WORKER_PID=""
      SOULARR_SLEEP_PID=""
      # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
      soularr_cleanup() {
        local pid
        for pid in "$SOULARR_WEBUI_PID" "$SOULARR_WORKER_PID" "$SOULARR_SLEEP_PID"; do
          if [[ -n "$pid" ]]; then
            kill "$pid" 2>/dev/null || true
          fi
        done
      }
      trap soularr_cleanup EXIT
      trap 'exit 143' TERM
      trap 'exit 130' INT

      # kill -0 alone is not enough: a crashed background WebUI sits
      # as an unreaped zombie and still answers it, so also reject
      # the Z (zombie) process state when ps reports one.
      soularr_pid_alive() {
        local pid="$1" state
        kill -0 "$pid" 2>/dev/null || return 1
        state="$(ps -o state= -p "$pid" 2>/dev/null || true)"
        [[ "$state" != *Z* ]]
      }

      soularr_webui_alive() {
        [[ "$WEBUI_ENABLED" != "true" ]] \
          || soularr_pid_alive "$SOULARR_WEBUI_PID"
      }

      if [[ "$WEBUI_ENABLED" == "true" ]]; then
        soularr_start_webui &
        SOULARR_WEBUI_PID=$!
        # Give the WebUI a moment to fail fast (e.g. port in use) so
        # the service reports failure instead of looping worker-only.
        sleep 1 &
        SOULARR_SLEEP_PID=$!
        wait "$SOULARR_SLEEP_PID" || true
        SOULARR_SLEEP_PID=""
        if ! soularr_webui_alive; then
          printf 'soularr: error: WebUI exited during startup (host %s port %s)\n' \
            "$SOULARR_HOST" "$SOULARR_PORT" >&2
          exit 1
        fi
      fi

      while true; do
        soularr_start_worker &
        SOULARR_WORKER_PID=$!
        # Upstream run.sh loops regardless of the worker exit code
        # (a failed scan is retried next interval); keep that.
        wait "$SOULARR_WORKER_PID" || true
        SOULARR_WORKER_PID=""
        if ! soularr_webui_alive; then
          printf 'soularr: error: WebUI exited; stopping so the service manager can restart it\n' >&2
          exit 1
        fi
        printf '%s - Waiting for %s seconds before checking again...\n' \
          "$(date '+%d/%m/%Y %H:%M:%S')" "$SCRIPT_INTERVAL"
        sleep "$SCRIPT_INTERVAL" &
        SOULARR_SLEEP_PID=$!
        wait "$SOULARR_SLEEP_PID" || true
        SOULARR_SLEEP_PID=""
        if ! soularr_webui_alive; then
          printf 'soularr: error: WebUI exited; stopping so the service manager can restart it\n' >&2
          exit 1
        fi
      done
    EOS
    (libexec/"soularr").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__VAR__"     => (var/"soularr").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"soularr", placeholder, escaped
    end

    bin.install_symlink libexec/"soularr"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # First install seeds var/soularr/config.ini from the pristine
  # packaged sample (mode 0600: it will hold both API keys) and
  # creates the data tree. The unless_path_exists guard keeps
  # upgrades from touching a user config.
  post_install_steps do
    mkdir_p "soularr", base: :var
    unless_path_exists "soularr/config.ini", base: :var do
      copy "share/soularr/config.ini.sample", "soularr/config.ini",
           source_base: :prefix, target_base: :var
      set_permissions "soularr/config.ini", "0600", base: :var
    end
  end

  def caveats
    <<~EOS
      Soularr connects Lidarr to Soulseek: it reads your wanted
      albums/artists from Lidarr, downloads them through Slskd (the
      Soulseek client/daemon), and tells Lidarr to import completed
      downloads. Lidarr and Slskd are NOT bundled here; run them
      yourself and make sure all three programs can access the same
      Slskd download directory with a consistent user/group, or
      imports will fail (upstream requirement).

      Configuration (required, holds your API keys):
        #{var}/soularr/config.ini
      A pristine upstream sample was seeded there on first install
      (also at #{pkgshare}/config.ini.sample). Edit it before first
      use, replacing both placeholder API keys and setting:
        [Lidarr] host_url, download_dir (the Slskd download path as
                 Lidarr sees it)
        [Slskd]  api_key (create one in Slskd's configuration),
                 host_url, download_dir (the same shared download
                 path as Soularr/Lidarr see it on this host)
      Then restrict the file (it contains both API keys):
        chmod 600 #{var}/soularr/config.ini
      The WebUI config editor can also create/edit this file in the
      browser — see the security warning below before exposing it.

      Service: the brew service runs the worker once per
      SCRIPT_INTERVAL (default 300 seconds) plus the WebUI, bound to
      127.0.0.1:18047 (tap port registry; upstream's Docker default
      is 0.0.0.0:8265). Non-secret overrides go in the per-service
      environment file that `brew services` reads on every (re)start
      (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/soularr.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), for example:
        SOULARR_PORT=18047
        SCRIPT_INTERVAL=300
        WEBUI_ENABLED=true
      Then restart the (non-sudo) user service:
        brew services restart soularr
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. On Homebrew < 6.0.15 the env file
      is ignored. Never put Lidarr/Slskd API keys in that file:
      Homebrew serializes it into the generated service unit (mode
      0644 on Linux), exposing them to other local users. Keys belong
      only in #{var}/soularr/config.ini (mode 600) above.

      SECURITY WARNING — the WebUI has no authentication. Anyone who
      can reach its port can read and rewrite config.ini (including
      both API keys), view the log stream, and delete failed-import
      folders. The service binds loopback only for this reason. Do
      not bind SOULARR_HOST to 0.0.0.0 or expose the port on an
      untrusted network; if you need remote access, put it behind
      your own authenticated TLS reverse proxy and keep the upstream
      bind on loopback.

      One worker pass without the service (manual run; uses the same
      config/state dir, does not read the service env file):
        soularr run
      WebUI only:
        soularr webui
      Verify while the service runs:
        curl http://127.0.0.1:18047/
      Worker state and logs live in #{var}/soularr (soularr.log is
      the log the WebUI streams; the service's own output goes to
      #{var}/log/soularr.log). Worker runs take a kernel advisory
      lock on #{var}/soularr/.soularr.brew.lock (a launcher pathname
      upstream never removes; upstream's own .soularr.lock marker is
      disabled): the file may remain
      after a run, but the lock itself is released as soon as the
      worker dies, so a worker killed mid-scan never blocks the next
      run and no manual lock cleanup is needed. A second worker
      started while one is live (the service loop or `soularr run`)
      exits with "another worker holds".

      No standalone .tar.zst package is published for soularr yet
      (the Python runtime relocation is deferred, as for taggarr);
      the Homebrew install above is the supported path.
    EOS
  end

  service do
    run [opt_bin/"soularr"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix.
    # Lidarr/Slskd API keys are never set here; they live only in
    # var/soularr/config.ini (see caveats).
    environment_variables PATH:            std_service_path_env,
                          SOULARR_HOST:    "127.0.0.1",
                          SOULARR_PORT:    "18047",
                          SCRIPT_INTERVAL: "300",
                          WEBUI_ENABLED:   "true"
    log_path var/"log/soularr.log"
    error_log_path var/"log/soularr.log"
  end

  test do
    # 1. Wrapper, vendored payload and sample config ship in the keg.
    assert_predicate bin/"soularr", :executable?
    assert_predicate libexec/"soularr", :executable?
    assert_path_exists libexec/"soularr.py"
    assert_path_exists libexec/"lockrun.py"
    assert_path_exists libexec/"webui/webui.py"
    assert_path_exists libexec/"webui/templates/index.html"
    assert_path_exists libexec/"webui/static/app.js"
    assert_path_exists libexec/"resources/banner.png"
    assert_path_exists libexec/"site-packages/music_tag/__init__.py"
    assert_path_exists libexec/"site-packages/flask/__init__.py"
    assert_path_exists libexec/"site-packages/waitress/__init__.py"
    assert_path_exists libexec/"site-packages/pyarr/__init__.py"
    assert_path_exists libexec/"site-packages/slskd_api/__init__.py"
    assert_path_exists pkgshare/"config.ini.sample"
    assert_match "[Lidarr]", (pkgshare/"config.ini.sample").read
    assert_match "[Slskd]", (pkgshare/"config.ini.sample").read
    shell_output("bash -n #{libexec}/soularr")

    # 2. --help/--version are read-only: they must not create the
    # data tree (no mkdir before the help/version exits).
    refute_path_exists testpath/"var"
    help = shell_output("SOULARR_VAR=#{testpath}/var #{bin}/soularr --help")
    assert_match "Usage: soularr", help
    assert_match "18047", help
    version_out = shell_output("SOULARR_VAR=#{testpath}/var #{bin}/soularr --version")
    assert_match "soularr #{version}", version_out
    refute_path_exists testpath/"var"

    # 3. Python wiring: the worker and WebUI imports resolve against
    # the vendored site-packages (sdist-copied music_tag included).
    python = formula_opt_bin("python@3.12")/"python3.12"
    probe = shell_output(
      "PYTHONPATH=#{libexec}/site-packages #{python} -c " \
      "'import music_tag, flask, waitress, slskd_api; " \
      "from pyarr import LidarrAPI; " \
      "print(\"imports-ok\")'",
    )
    assert_match "imports-ok", probe

    # 4. One-shot worker without a config: upstream exits 0 naming
    # the missing config (its missing-config branch and finally block
    # both remove upstream's own .soularr.lock marker, even with
    # IN_DOCKER unset). The launcher holds its advisory lock on the
    # dedicated .soularr.brew.lock pathname instead, released when the
    # worker dies, so the second pass is not refused (upstream's
    # existence-only marker would block it) and upstream's cleanup of
    # its own marker cannot disturb the brew lock.
    worker_var = testpath/"var"
    output = shell_output("SOULARR_VAR=#{worker_var} #{bin}/soularr run 2>&1")
    assert_match "Config file does not exist", output
    assert_path_exists worker_var/".soularr.brew.lock"
    refute_path_exists worker_var/".soularr.lock"
    second = shell_output("SOULARR_VAR=#{worker_var} #{bin}/soularr run 2>&1")
    assert_match "Config file does not exist", second
    refute_match(/already running/i, second)

    # 4b. The brew lock follows the effective --var-dir: forwarded
    # arguments that redirect the worker's state directory redirect
    # the lock with it, so two workers on the same directory still
    # exclude each other even when SOULARR_VAR points elsewhere.
    # The brew lock file persists after a run by design (the kernel
    # releases the flock when the worker exits; only the pathname
    # remains for the next pass), so use a separate state directory
    # here and assert the lock lands in the effective directory.
    eff_default = testpath/"eff-default"
    eff_var = testpath/"eff"
    eff_var.mkpath
    eff_out = shell_output(
      "SOULARR_VAR=#{eff_default} #{bin}/soularr run --var-dir #{eff_var} 2>&1",
    )
    assert_match "Config file does not exist", eff_out
    assert_path_exists eff_var/".soularr.brew.lock"
    refute_path_exists eff_default/".soularr.brew.lock"

    # 4c. Secret-adjacent runtime files are owner-only: the launcher
    # sets umask 077 before creating the data tree, so a directory the
    # launcher creates is 0700, not the umask-022 default 0755
    # (upstream's WebUI writes config.ini with plain open(..., "w"), so
    # a WebUI-saved config inherits this mask and lands 0600; the
    # post-install seed already chmods the seeded copy 0600).
    umask_var = testpath/"umask"
    shell_output("SOULARR_VAR=#{umask_var} #{bin}/soularr webui --help 2>&1")
    assert_equal 0700, (umask_var.stat.mode & 0777)

    # 5. WebUI flags reach upstream argparse, and invalid daemon /
    # WebUI values fail fast before anything starts.
    webui_help = shell_output("SOULARR_VAR=#{testpath}/var #{bin}/soularr webui --help 2>&1")
    assert_match "Soularr Web UI", webui_help
    assert_match "--port", webui_help
    bad_port = shell_output(
      "SOULARR_VAR=#{testpath}/var SOULARR_PORT=abc #{bin}/soularr webui 2>&1", 1
    )
    assert_match "invalid SOULARR_HOST/SOULARR_PORT", bad_port
    bad_interval = shell_output(
      "SOULARR_VAR=#{testpath}/var SCRIPT_INTERVAL=abc #{bin}/soularr 2>&1", 1
    )
    assert_match "invalid SCRIPT_INTERVAL", bad_interval

    # 6. Caveats/service wiring: loopback tap port, the 0600 config
    # (never service env secrets), and the unauthenticated-WebUI
    # warning stay documented; the generated unit carries only the
    # non-secret knobs.
    assert_match "18047", caveats
    assert_match "config.ini", caveats
    assert_match(%r{chmod 600 .*soularr/config\.ini}, caveats)
    assert_match "soularr.env", caveats
    assert_match "SCRIPT_INTERVAL", caveats
    assert_match "no authentication", caveats
    assert_match "advisory lock", caveats
    if OS.linux?
      generated = service.to_systemd_unit
      assert_match "SOULARR_PORT", generated
      assert_match "18047", generated
      assert_match "127.0.0.1", generated
      refute_match(/api_key/, generated)
    end

    # 7. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
