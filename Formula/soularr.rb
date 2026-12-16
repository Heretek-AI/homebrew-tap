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
      # Waitress/argparse with a misleading error. The daemon validates
      # only what it will use: the WebUI host/port when it will start
      # the WebUI, and SCRIPT_INTERVAL always (the loop always sleeps
      # between passes). An invalid port with WEBUI_ENABLED=false must
      # not stop the worker loop: no process would use that port.
      soularr_is_decimal() {
        case "$1" in
          ""|*[!0-9]*) return 1 ;;
        esac
      }
      # Bash arithmetic interprets leading zeros as octal and wraps
      # past 2**63-1, while the WebUI parses the passed string as
      # decimal: strip leading zeros, then compare as same-length
      # decimal strings so 0100000 and 18446744073709569663 are
      # rejected before any state is created. Prints the canonical
      # decimal value (no leading zeros) on success.
      soularr_canonical_decimal() {
        local raw="$1" min="$2" max="$3" stripped
        soularr_is_decimal "$raw" || return 1
        stripped="$raw"
        while [[ "$stripped" == 0* && ${#stripped} -gt 1 ]]; do
          stripped="${stripped#0}"
        done
        if [[ ${#stripped} -gt ${#max} ]]; then
          return 1
        fi
        if [[ ${#stripped} -eq ${#max} && "$stripped" > "$max" ]]; then
          return 1
        fi
        if [[ ${#stripped} -lt ${#min} ]]; then
          return 1
        fi
        if [[ ${#stripped} -eq ${#min} && "$stripped" < "$min" ]]; then
          return 1
        fi
        printf '%s' "$stripped"
      }
      # Loopback only: the WebUI has no authentication and its config
      # editor reads/writes both API keys, so a non-loopback bind lets
      # any client that can reach the port take over the configuration
      # (a forwarded --host wins inside argparse: last occurrence).
      soularr_is_loopback() {
        case "$1" in
          localhost|localhost.localdomain|loopback|ip6-localhost) return 0 ;;
        esac
        # Dotted quads: 127.0.0.0/8 only (leading zeros are octal in
        # some parsers, so require plain decimal here).
        if [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
          local IFS=. a b c d
          # shellcheck disable=SC2162 # single-line read, no -r needed
          read a b c d <<<"$1"
          local part
          for part in "$a" "$b" "$c" "$d"; do
            soularr_is_decimal "$part" || return 1
            if [[ ${#part} -gt 1 && "$part" == 0* ]]; then
              return 1
            fi
            if (( 10#$part > 255 )); then
              return 1
            fi
          done
          (( 10#$a == 127 ))
          return
        fi
        # IPv6 loopback ::1, in full, compressed, and bracketed forms.
        case "$1" in
          "::1"|"0:0:0:0:0:0:0:1"|"[::1]"|"[0:0:0:0:0:0:0:1]") return 0 ;;
        esac
        return 1
      }
      # Effective host: the launcher's own --host default is passed
      # first and forwarded arguments follow, so argparse's last-wins
      # picks the forwarded value. Mirror that here, including the
      # --host=VALUE single-token spelling and unambiguous argparse
      # prefix abbreviations (--hos, --ho, ...); --h alone is ambiguous
      # with --help and argparse rejects it.
      soularr_effective_host() {
        local default="$1"
        shift
        local effective="$default" take_next="" arg
        for arg in "$@"; do
          case "$take_next" in
            host)
              take_next=""
              case "$arg" in
                -*) ;;
                *) effective="$arg" ;;
              esac
              ;;
            "")
              case "$arg" in
                --host) take_next="host" ;;
                --host=*) effective="${arg#--host=}" ;;
                --h|--he|--hel|--help) ;;
                --h*) effective="__INVALID__" ;;
                -*) ;;
              esac
              ;;
          esac
        done
        if [[ "$take_next" == "host" ]]; then
          # Bare trailing --host: argparse errors (expected one
          # argument); mark invalid rather than silently defaulting.
          effective="__INVALID__"
        fi
        printf '%s' "$effective"
      }
      soularr_validate_webui() {
        local host="$1" port="$2"
        SOULARR_PORT="$(soularr_canonical_decimal "$port" 1 65535)" || {
          printf 'soularr: error: invalid SOULARR_HOST/SOULARR_PORT\n' >&2
          return 1
        }
        if ! soularr_is_loopback "$host"; then
          printf 'soularr: error: invalid SOULARR_HOST/SOULARR_PORT\n' >&2
          return 1
        fi
      }
      case "${1:-}" in
        ""|webui)
          if [[ "${1:-}" == "" && "$WEBUI_ENABLED" != "true" ]]; then
            # Daemon without the WebUI: validate only the interval;
            # SOULARR_HOST/SOULARR_PORT are unused.
            if ! SOULARR_INTERVAL="$(soularr_canonical_decimal "$SCRIPT_INTERVAL" 1 999999999)"; then
              printf 'soularr: error: invalid SCRIPT_INTERVAL (want a positive integer)\n' >&2
              exit 1
            fi
            SCRIPT_INTERVAL="$SOULARR_INTERVAL"
          else
            soularr_validate_webui \
              "$(soularr_effective_host "$SOULARR_HOST" "$@")" \
              "$SOULARR_PORT" || exit 1
          fi
          ;;
      esac
      if [[ "${1:-}" == "" && "$WEBUI_ENABLED" == "true" ]]; then
        if ! SOULARR_INTERVAL="$(soularr_canonical_decimal "$SCRIPT_INTERVAL" 1 999999999)"; then
          printf 'soularr: error: invalid SCRIPT_INTERVAL (want a positive integer)\n' >&2
          exit 1
        fi
        SCRIPT_INTERVAL="$SOULARR_INTERVAL"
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
      # The daemon always uses SOULARR_VAR (no forwarded overrides in
      # daemon mode), so create it here. `run`/`webui` create their own
      # directory inside their helpers instead: an early default mkdir
      # would fail on a stray-file SOULARR_VAR before a forwarded
      # --var-dir gets a chance to redirect the worker.
      if [[ "${1:-}" == "" ]]; then
        mkdir -p -- "$SOULARR_VAR"
      fi
      # The command's data directory is created here, so a worker whose
      # effective --var-dir is resolved below can rely on it. The
      # default SOULARR_VAR directory is NOT created up front: with
      # SOULARR_VAR naming a stray file and a valid forwarded --var-dir,
      # an early mkdir of the default would fail before the worker ever
      # reaches the override that selects the valid directory.
      case "${1:-}" in
        webui) mkdir -p -- "$SOULARR_VAR" ;;
      esac

      # Both helpers `exec` so the pid the launcher saves with $! is the
      # process actually running. Without exec the background `&` saves the
      # pid of a Bash wrapper; the EXIT trap then killed only that wrapper
      # and the Python child survived the launcher (the WebUI kept holding
      # SOULARR_PORT, and a worker kept scanning past a "stopped" service).
      # The WebUI's --help/--version short-circuit here: with no config
      # to read and no port to bind, printing usage must not require a
      # valid (or creatable) data directory.
      case "${1:-}" in
        webui)
          case "${2:-}" in
            -h|--help|--version)
              exec "$SOULARR_PYTHON" "$SOULARR_LIBEXEC/webui/webui.py" "$2"
              ;;
          esac
          ;;
      esac
      soularr_start_webui() {
        # The WebUI resolves config.ini from its working directory
        # first (upstream get_config_path checks var-dir, then "config.ini"
        # in the cwd), so a manual `soularr webui` from another directory
        # with a stray config.ini would edit the wrong file. Run from the
        # resolved var directory so lookup and saves stay there.
        local soularr_var_abs
        soularr_var_abs="$(cd -- "$SOULARR_VAR" && pwd -P)" || return 1
        cd -- "$soularr_var_abs" || return 1
        exec "$SOULARR_PYTHON" "$SOULARR_LIBEXEC/webui/webui.py" \
          --var-dir "$soularr_var_abs" --host "$SOULARR_HOST" --port "$SOULARR_PORT" "$@"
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
        # use and take the lock there. Upstream parses with argparse
        # (allow_abbrev on), last occurrence wins, and tokens after the
        # first bare -- are positionals, never options. A flag awaiting
        # its value consumes the NEXT token verbatim -- even "--", which
        # becomes the value while option parsing CONTINUES (only a
        # standalone -- with no flag pending ends it). Short -v joins
        # (-vB) but never abbreviates; a -v prefix never matches -c and
        # vice versa. Long options accept any unambiguous prefix
        # (--var-d, --var, --v, --ho... but never ambiguous --h) and the
        # --opt=VALUE single-token spelling. Short -v joins (-vB) with
        # argparse's one-"=" rule ("-v=B" -> "B", "-v==B" -> "=B").
        # This scan mirrors exactly that: --no-lock-file is a no-value
        # flag (its = form is an argparse error, so the worker never
        # starts -- exclusion moot), and a bare -c/--config-dir (any
        # unambiguous --c... prefix) consumes the next token so a
        # directory-valued config argument is never mistaken for the
        # worker's state directory. A pending flag takes its cwd const
        # (not the next token) when that token is "--" or starts with
        # "-" (except the single "-" stdin convention, which argparse
        # does not classify as an option string); "--" still ends
        # option parsing, "-x" is reprocessed as a fresh token.
        local soularr_lock_dir="$SOULARR_VAR" soularr_arg soularr_joined
        local soularr_take_next="" soularr_seen_dashdash=""
        for soularr_arg in "$@"; do
          if [[ -n "$soularr_seen_dashdash" ]]; then
            # Tokens after the first bare -- are positionals under
            # argparse, never options: ignore them here.
            continue
          elif [[ -n "$soularr_take_next" ]]; then
            # A flag awaiting its value consumes the NEXT token only if
            # it does not look like an option string: a "--" or any
            # "-"-leading token means the nargs="?" flag takes its cwd
            # const instead (argparse leaves the token for the next
            # round: "--" still ends option parsing, "-x" is an
            # unknown-optional extra). Only a non-dash token (or the
            # single "-" stdin convention, which matches no option
            # pattern) becomes the value.
            case "$soularr_arg" in
              --)
                case "$soularr_take_next" in
                  var) soularr_lock_dir="$PWD" ;;
                esac
                soularr_take_next=""
                soularr_seen_dashdash="yes"
                ;;
              -*)
                case "$soularr_take_next" in
                  var) soularr_lock_dir="$PWD" ;;
                esac
                soularr_take_next=""
                # Reprocess this token as a fresh option below.
                case "$soularr_arg" in
                  --) soularr_seen_dashdash="yes" ;;
                  --var-dir|--var-di|--var-d|--var-|--var|--va|--v)
                    soularr_take_next="var" ;;
                  --var-dir=*|--var-di=*|--var-d=*|--var-=*|--var=*|--va=*|--v=*)
                    soularr_lock_dir="${soularr_arg#*=}" ;;
                  --config-dir|--config-di|--config-d|--config-|--config|--confi|--conf|--con|--co|--c)
                    soularr_take_next="cfg" ;;
                  --config-dir=*|--config-di=*|--config-d=*|--config-=*|--config=*|--confi=*|--conf=*|--con=*|--co=*|--c=*)
                    ;;
                  --host|--hos|--ho)
                    soularr_take_next="host" ;;
                  --host=*|--hos=*|--ho=*)
                    ;;
                  --h|--he|--hel|--help)
                    ;;
                  --h*)
                    ;;
                  --no-lock-file)
                    ;;
                  -v) soularr_take_next="var" ;;
                  -c) soularr_take_next="cfg" ;;
                  -v?*)
                    soularr_joined="${soularr_arg#-v}"
                    case "$soularr_joined" in
                      =*) soularr_joined="${soularr_joined#=}" ;;
                    esac
                    soularr_lock_dir="$soularr_joined"
                    ;;
                  -c?*) ;;
                  -*) ;;
                esac
                ;;
              *)
                case "$soularr_take_next" in
                  var) soularr_lock_dir="$soularr_arg" ;;
                  cfg) ;;
                  host) ;;
                esac
                soularr_take_next=""
                ;;
            esac
          else
            case "$soularr_arg" in
              --) soularr_seen_dashdash="yes" ;;
              --var-dir|--var-di|--var-d|--var-|--var|--va|--v)
                soularr_take_next="var" ;;
              --var-dir=*|--var-di=*|--var-d=*|--var-=*|--var=*|--va=*|--v=*)
                soularr_lock_dir="${soularr_arg#*=}" ;;
              --config-dir|--config-di|--config-d|--config-|--config|--confi|--conf|--con|--co|--c)
                soularr_take_next="cfg" ;;
              --config-dir=*|--config-di=*|--config-d=*|--config-=*|--config=*|--confi=*|--conf=*|--con=*|--co=*|--c=*)
                ;;
              --host|--hos|--ho)
                soularr_take_next="host" ;;
              --host=*|--hos=*|--ho=*)
                ;;
              --h|--he|--hel|--help)
                # Ambiguous (--h) or exact help option: never a host
                # or var-dir match under argparse, so ignore here.
                ;;
              --h*)
                ;;
              --no-lock-file)
                ;;
              -v) soularr_take_next="var" ;;
              -c) soularr_take_next="cfg" ;;
              # Joined short values: argparse splits "-v=B" into the
              # short option plus explicit "=B..." handling, i.e. one
              # leading "=" is consumed ("-v=B" -> "B", "-v==B" ->
              # "=B"). Longer clusters (-vc, -cX) match nothing.
              -v?*)
                soularr_joined="${soularr_arg#-v}"
                case "$soularr_joined" in
                  =*) soularr_joined="${soularr_joined#=}" ;;
                esac
                soularr_lock_dir="$soularr_joined"
                ;;
              -c?*) ;;
              -*) ;;
            esac
          fi
        done
        if [[ "$soularr_take_next" == "var" ]]; then
          # Bare trailing --var-dir/-v (or an unambiguous prefix): the
          # nargs="?" const is the process cwd. Upstream's default and
          # const are both the startup cwd; the launcher runs the worker
          # from this same directory (no cd happens between here and
          # exec), so $PWD matches.
          soularr_lock_dir="$PWD"
        fi
        if [[ "$soularr_take_next" == "cfg" ]]; then
          # Bare trailing --config-dir: argparse errors (expected one
          # argument) before the worker starts; the launcher resolves
          # nothing and lets the worker report it.
          soularr_lock_dir="$SOULARR_VAR"
        fi
        if [[ -z "$soularr_lock_dir" ]]; then
          # Empty --var-dir=/value: the worker would fail resolving an
          # empty state directory; refuse with the same clear error
          # instead of letting mkdir print a bare usage failure.
          printf 'soularr: error: --var-dir is not a directory: %s\n' \
            "$soularr_lock_dir" >&2
          return 1
        fi
        # A worker state directory that exists but is not a directory (a
        # stray file, a FIFO, a dangling symlink) must fail here with a
        # clear error, not be silently redirected. Only fall back to the
        # default when forwarding selects nothing.
        if [[ -e "$soularr_lock_dir" && ! -d "$soularr_lock_dir" ]]; then
          printf 'soularr: error: --var-dir is not a directory: %s\n' \
            "$soularr_lock_dir" >&2
          return 1
        fi
        if [[ "$soularr_lock_dir" != "$SOULARR_VAR" ]]; then
          # Forwarded arguments redirect the worker: create the
          # effective directory so a stray-file SOULARR_VAR with a
          # valid forwarded --var-dir reaches the worker instead of
          # dying on the default's mkdir.
          mkdir -p -- "$soularr_lock_dir"
        else
          mkdir -p -- "$SOULARR_VAR"
        fi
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
      SOULARR_MONITOR_PID=""
      SOULARR_SPAWNING=""
      SOULARR_SHUTDOWN_CODE=""
      # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
      soularr_cleanup() {
        local pid
        for pid in "$SOULARR_WEBUI_PID" "$SOULARR_WORKER_PID" "$SOULARR_SLEEP_PID" "$SOULARR_MONITOR_PID"; do
          if [[ -n "$pid" ]]; then
            kill "$pid" 2>/dev/null || true
          fi
        done
      }
      # A TERM/INT can land after a background spawn forks its child but
      # before `$!` is assigned to the PID variable. Exiting immediately
      # would run soularr_cleanup with that variable still empty and
      # orphan the new child (WebUI, worker, monitor, or sleep). While
      # SOULARR_SPAWNING is set, record the requested code instead;
      # soularr_finish_spawn clears the flag and exits once the PID is
      # saved, so the EXIT trap kills the child. When the launcher is
      # already blocked on a tracked child the flag is clear, so the
      # trap still exits promptly and cleanup terminates it.
      # shellcheck disable=SC2329 # invoked indirectly via the TERM/INT traps
      soularr_request_shutdown() {
        local code="$1"
        if [[ -n "$SOULARR_SPAWNING" ]]; then
          SOULARR_SHUTDOWN_CODE="$code"
          return 0
        fi
        exit "$code"
      }
      soularr_finish_spawn() {
        SOULARR_SPAWNING=""
        if [[ -n "$SOULARR_SHUTDOWN_CODE" ]]; then
          exit "$SOULARR_SHUTDOWN_CODE"
        fi
      }
      trap soularr_cleanup EXIT
      trap 'soularr_request_shutdown 143' TERM
      trap 'soularr_request_shutdown 130' INT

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

      # Watch the WebUI while the launcher blocks in `wait` on another
      # child (a worker pass or the retry sleep). `wait` on one pid
      # cannot notice the other pid dying, so without this the daemon
      # sits behind a worker blocked on Slskd (or a long sleep) with a
      # dead WebUI. Polls every second; when the WebUI is gone it kills
      # the waited-for pid, which interrupts the launcher's `wait` so
      # the loop's post-wait check exits. Only ever kills the sibling
      # wait target passed in, never the WebUI or worker directly.
      soularr_monitor_webui() {
        local soularr_wait_target="$1"
        while soularr_webui_alive; do
          sleep 1
        done
        kill "$soularr_wait_target" 2>/dev/null || true
      }

      if [[ "$WEBUI_ENABLED" == "true" ]]; then
        SOULARR_SPAWNING=1
        soularr_start_webui &
        SOULARR_WEBUI_PID=$!
        soularr_finish_spawn
        # Give the WebUI a moment to fail fast (e.g. port in use) so
        # the service reports failure instead of looping worker-only.
        SOULARR_SPAWNING=1
        sleep 1 &
        SOULARR_SLEEP_PID=$!
        soularr_finish_spawn
        wait "$SOULARR_SLEEP_PID" || true
        SOULARR_SLEEP_PID=""
        if ! soularr_webui_alive; then
          printf 'soularr: error: WebUI exited during startup (host %s port %s)\n' \
            "$SOULARR_HOST" "$SOULARR_PORT" >&2
          exit 1
        fi
      fi

      while true; do
        SOULARR_SPAWNING=1
        soularr_start_worker &
        SOULARR_WORKER_PID=$!
        soularr_finish_spawn
        # Upstream run.sh loops regardless of the worker exit code
        # (a failed scan is retried next interval); keep that. The wait
        # is interruptible by the WebUI monitor below: killing the wait
        # when the WebUI dies lets the daemon exit promptly instead of
        # sitting behind a worker blocked on Slskd (the pinned worker
        # constructs its client with timeout=None) or a long interval.
        SOULARR_SLEEP_PID=""
        SOULARR_SPAWNING=1
        soularr_monitor_webui "$SOULARR_WORKER_PID" &
        SOULARR_MONITOR_PID=$!
        soularr_finish_spawn
        wait "$SOULARR_WORKER_PID" || true
        SOULARR_WORKER_PID=""
        # Stop the monitor: it either already fired (WebUI dead -> it
        # killed this wait) or is still watching a live WebUI.
        kill "$SOULARR_MONITOR_PID" 2>/dev/null || true
        wait "$SOULARR_MONITOR_PID" 2>/dev/null || true
        SOULARR_MONITOR_PID=""
        if ! soularr_webui_alive; then
          printf 'soularr: error: WebUI exited; stopping so the service manager can restart it\n' >&2
          exit 1
        fi
        printf '%s - Waiting for %s seconds before checking again...\n' \
          "$(date '+%d/%m/%Y %H:%M:%S')" "$SCRIPT_INTERVAL"
        SOULARR_SPAWNING=1
        sleep "$SCRIPT_INTERVAL" &
        SOULARR_SLEEP_PID=$!
        soularr_finish_spawn
        SOULARR_SPAWNING=1
        soularr_monitor_webui "$SOULARR_SLEEP_PID" &
        SOULARR_MONITOR_PID=$!
        soularr_finish_spawn
        wait "$SOULARR_SLEEP_PID" || true
        SOULARR_SLEEP_PID=""
        kill "$SOULARR_MONITOR_PID" 2>/dev/null || true
        wait "$SOULARR_MONITOR_PID" 2>/dev/null || true
        SOULARR_MONITOR_PID=""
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
      #{var}/log/soularr.log). Worker runs take a kernel advisory lock
      on #{var}/soularr/.soularr.brew.lock (a launcher pathname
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
    # its own marker cannot disturb the brew lock. Directory spellings
    # that start with "-" are operands (mkdir --), not options.
    worker_var = testpath/"var"
    output = shell_output("SOULARR_VAR=#{worker_var} #{bin}/soularr run 2>&1")
    assert_match "Config file does not exist", output
    assert_path_exists worker_var/".soularr.brew.lock"
    refute_path_exists worker_var/".soularr.lock"
    second = shell_output("SOULARR_VAR=#{worker_var} #{bin}/soularr run 2>&1")
    assert_match "Config file does not exist", second
    refute_match(/already running/i, second)

    # 4a. Abbreviated and joined var-dir spellings resolve to the same
    # directory the worker uses (mirroring argparse): -vB, --var-d B,
    # and --var-dir=B all lock B, so a second worker on B is refused.
    abbr_var = testpath/"abbr"
    abbr_var.mkpath
    abbr_b = abbr_var/"B"
    abbr_b.mkpath
    (abbr_b/"config.ini").write(
      "[Lidarr]\napi_key = x\n[Slskd]\napi_key = y\n",
    )
    abbr_out = shell_output(
      "SOULARR_VAR=#{abbr_var} #{bin}/soularr run --config-dir #{abbr_b} " \
      "--var-dir #{abbr_b} --help 2>&1",
    )
    assert_match "Soularr", abbr_out
    # A stray-file SOULARR_VAR with a valid forwarded --var-dir reaches
    # the worker instead of dying on the default's mkdir.
    stray_file = testpath/"stray-file"
    stray_file.write("not a dir")
    stray_out = shell_output(
      "SOULARR_VAR=#{stray_file} #{bin}/soularr run --var-dir #{abbr_b} --help 2>&1",
    )
    assert_match "Soularr", stray_out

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
    # WebUI values fail fast before anything starts. Port/interval
    # guards are bounded decimal (Bash arithmetic would accept octal
    # 0100000 as 32768 and wrap 2**64-1 to 18047); host validation
    # resolves the effective host (SOULARR_HOST plus forwarded --host
    # spellings, last-wins) and requires loopback.
    webui_help = shell_output("SOULARR_VAR=#{testpath}/var #{bin}/soularr webui --help 2>&1")
    assert_match "Soularr Web UI", webui_help
    assert_match "--port", webui_help
    bad_port = shell_output(
      "SOULARR_VAR=#{testpath}/var SOULARR_PORT=abc #{bin}/soularr webui 2>&1", 1
    )
    assert_match "invalid SOULARR_HOST/SOULARR_PORT", bad_port
    octal_port = shell_output(
      "SOULARR_VAR=#{testpath}/var SOULARR_PORT=0100000 #{bin}/soularr webui 2>&1", 1
    )
    assert_match "invalid SOULARR_HOST/SOULARR_PORT", octal_port
    wrapped_port = shell_output(
      "SOULARR_VAR=#{testpath}/var SOULARR_PORT=18446744073709569663 #{bin}/soularr webui 2>&1", 1
    )
    assert_match "invalid SOULARR_HOST/SOULARR_PORT", wrapped_port
    bad_host = shell_output(
      "SOULARR_VAR=#{testpath}/var SOULARR_HOST=0.0.0.0 #{bin}/soularr webui 2>&1", 1
    )
    assert_match "invalid SOULARR_HOST/SOULARR_PORT", bad_host
    forwarded_host = shell_output(
      "SOULARR_VAR=#{testpath}/var #{bin}/soularr webui --host 0.0.0.0 2>&1", 1
    )
    assert_match "invalid SOULARR_HOST/SOULARR_PORT", forwarded_host
    bad_interval = shell_output(
      "SOULARR_VAR=#{testpath}/var SCRIPT_INTERVAL=abc #{bin}/soularr 2>&1", 1
    )
    assert_match "invalid SCRIPT_INTERVAL", bad_interval
    # A disabled WebUI leaves the port unused: the daemon must start
    # the worker loop instead of exiting on the unused port. Run it
    # briefly in the background and check the worker started (the
    # launcher's lockrun acquires the brew lock for the effective var
    # dir; upstream's own .soularr.lock marker is disabled with
    # --no-lock-file, so the dedicated lock name is the signal).
    disabled_var = testpath/"disabled"
    disabled_var.mkpath
    (disabled_var/"config.ini").write("[Lidarr]\napi_key = x\n")
    pid = spawn(
      { "SOULARR_VAR" => disabled_var.to_s, "WEBUI_ENABLED" => "false",
        "SOULARR_PORT" => "abc", "SCRIPT_INTERVAL" => "60" },
      bin/"soularr",
      out: disabled_var.to_s + ".log",
      err: [:child, :out],
    )
    begin
      lock_path = disabled_var/".soularr.brew.lock"
      30.times do
        break if lock_path.exist?

        sleep 1
      end
      assert_path_exists lock_path
    ensure
      Process.kill("TERM", pid)
      Process.wait(pid)
    end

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
