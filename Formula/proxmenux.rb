class Proxmenux < Formula
  desc "Menu-driven Proxmox VE toolkit with a live web monitoring dashboard"
  homepage "https://github.com/MacRimi/ProxMenux"
  url "https://github.com/MacRimi/ProxMenux/archive/refs/tags/v1.2.9.tar.gz"
  sha256 "593a91aaca7dffcc1eb5e96c8ec2d44c6508fa4c4580e3a0931c28a69f195836"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Build dependencies: the Monitor dashboard is a Next.js static export
  # (upstream's Dockerfile builds AppImage/ with Node 22) served by a
  # Flask/gevent Python backend. Runtime uses CPython 3.13 (Debian 13 and
  # the tap LXC base) with pinned manylinux wheels under libexec. Node is
  # build-only: the exported site is plain static files.
  depends_on "node" => :build
  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on "borgbackup"
  depends_on "ipmitool"
  depends_on :linux
  depends_on "lm-sensors"
  depends_on "nut"
  depends_on "python@3.13"
  # Host-side tools the Monitor shells out to for full functionality; the
  # upstream AppImage bundles Debian copies, while the tap formula uses
  # the brewed subscribers and the standalone package resolves them from
  # PATH (the LXC installer installs the Debian packages).
  # Pillow's vendored libs need libz.so.1; Homebrew linkage expects the
  # brewed zlib-ng-compat provider (lightrag/nutify pattern).
  depends_on "zlib-ng-compat"

  # Honest assessment, verified against the pinned v1.2.9 tarball:
  # upstream publishes no release binary assets (only source tarballs;
  # the AppImage binaries are committed inside the repository and the
  # Dockerfile builds the Monitor AppImage from AppImage/ with Node 22,
  # CPython 3.11/3.13 wheels and Debian hardware-tool debs). This formula
  # builds the same Monitor from the pinned source tree instead of
  # repacking the checked-in AppImage:
  #   * frontend: `npm ci --legacy-peer-deps` + `npm run export`
  #     (Next.js static export into web/). The upstream dashboard hardcodes
  #     API_PORT 8008/18111 at build time; a small source patch makes the
  #     browser use the actual page port when no explicit
  #     NEXT_PUBLIC_API_PORT override is baked, so the tap's loopback port
  #     18111 works without rebuilding for a standard-port reverse proxy.
  #   * backend: upstream AppImage/scripts/*.py (Flask + gevent + apprise)
  #     with the pinned wheel closure extracted from the upstream AppImage
  #     (Flask 3.1.3, gevent 26.8.0, cryptography 50.0.2, Pillow 12.3.0,
  #     apprise 2.3.0, ...) installed for CPython 3.13 with uv
  #     `--only-binary :all:`; Node is build-only. Upstream's AppImage
  #     bundles Debian ipmitool/lm-sensors/nut-client/borg at build time;
  #     the formula declares the brewed runtime dependencies instead.
  #   * upstream paths: scripts and the Monitor hardcode
  #     /usr/local/share/proxmenux (plus /var/log/proxmenux,
  #     /var/lib/proxmenux, /etc/proxmenux, /run/proxmenux*) as the combined
  #     code+state root. The formula rewrites those literals to a
  #     launcher-provided PROXMENUX_HOME (self-locating shell variable and
  #     Python builtins via sitecustomize.py) so the read-only keg holds
  #     only immutable code and all mutable state lives under
  #     var/proxmenux (or <package>/var/proxmenux standalone). Upstream
  #     Monitor hardcoded host '::' / port 8008 in flask_server.py; the
  #     formula patches the binds to PROXMENUX_MONITOR_HOST/PORT defaulting
  #     to loopback 127.0.0.1:18111.
  #   * ProxMenux is first and foremost a Proxmox VE host administration
  #     toolkit (package updates, VM/LXC lifecycle, GPU passthrough,
  #     host backup/restore, security hardening). Those host-management
  #     paths genuinely need a Proxmox VE host with root; inside this
  #     LXC/non-PVE Linux host only the Monitor web dashboard and the
  #     local parts of the menu work, and many panels report the host as
  #     unavailable. The caveats state this scope honestly.
  #   * the upstream in-menu self-update downloads and runs
  #     install_proxmenux.sh into /usr/local/share/proxmenux; this
  #     package launches `menu --offline` by default so the in-keg
  #     scripts never self-modify, and operators upgrade with Homebrew /
  #     tap_pkg_update instead.
  PYTHON_DEPS = %w[
    apprise==2.3.0
    beautifulsoup4==4.15.0
    blinker==1.9.0
    certifi==2026.11.20
    cffi==2.1.1
    charset-normalizer==3.5.3
    click==8.5.1
    cryptography==50.0.2
    defusedxml==0.7.1
    Flask==3.1.3
    flask-cors==6.0.5
    flask-sock==0.7.0
    gevent==26.8.0
    gevent-websocket==0.10.1
    greenlet==3.5.5
    h11==0.16.0
    idna==3.20
    itsdangerous==2.2.0
    Jinja2==3.1.6
    Markdown==3.10.3
    MarkupSafe==3.0.4
    oauthlib==4.0.1
    pillow==12.3.0
    psutil==7.2.2
    pycparser==3.11
    PyJWT==2.15.1
    PyOTP==2.12.2
    PyYAML==6.0.4
    requests==2.34.2
    requests-oauthlib==2.0.0
    segno==1.6.6
    simple-websocket==1.1.0
    soupsieve==4.1.5
    typing_extensions==4.16.0
    urllib3==2.8.0
    Werkzeug==3.1.9
    wsproto==1.3.2
    zope.event==6.2
    zope.interface==8.6
  ].freeze

  def python_bin
    formula_opt_bin("python@3.13")/"python3.13"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # credential rc files and npm/uv caches must stay sandbox-local.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s
    ENV["NEXT_TELEMETRY_DISABLED"] = "1"
    ENV["CI"] = "true"

    # --- Monitor frontend: mirror AppImage/scripts/build_appimage.sh ---
    api_config = buildpath/"AppImage/lib/api-config.ts"
    odie "unexpected upstream api-config.ts shape" unless api_config.exist?
    inreplace api_config,
              'export const API_PORT = process.env.NEXT_PUBLIC_API_PORT || "8008"',
              "export const API_PORT = process.env.NEXT_PUBLIC_API_PORT || " \
              '(typeof window !== "undefined" ? (window.location.port || "18111") : "18111")'
    security_tsx = buildpath/"AppImage/components/security.tsx"
    if security_tsx.exist?
      inreplace security_tsx,
                'const port = window.location.port || "8008"',
                'const port = window.location.port || "18111"'
    end

    Dir.chdir buildpath/"AppImage" do
      # npm fetch hardening (tap standard, see CONTRIBUTING.md).
      system "npm", "ci",
             "--no-audit", "--no-fund", "--legacy-peer-deps",
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "export"
    end
    odie "Next.js static export missing" unless (buildpath/"AppImage/out/index.html").exist?

    # --- Monitor backend Python dependency closure (CPython 3.13) ------
    site_packages = libexec/"monitor-site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           *PYTHON_DEPS
    # Python 3.13 removed the stdlib cgi module; upstream's AppImage
    # build_appimage.sh writes this compatibility shim into dist-packages.
    (site_packages/"cgi.py").write <<~CGI
      from typing import Tuple, Dict
      try:
          from html import escape as _html_escape
      except Exception:
          def _html_escape(s, quote=True): return s

      __all__ = ["parse_header", "escape"]

      def escape(s, quote=True):
          return _html_escape(s, quote=quote)

      def parse_header(value: str) -> Tuple[str, Dict[str, str]]:
          if not isinstance(value, str):
              value = str(value or "")
          parts = [p.strip() for p in value.split(";")]
          if not parts:
              return "", {}
          key = parts[0].lower()
          params: Dict[str, str] = {}
          for item in parts[1:]:
              if not item:
                  continue
              if "=" in item:
                  k, v = item.split("=", 1)
                  k = k.strip().lower()
                  v = v.strip().strip('"').strip("'")
                  params[k] = v
              else:
                  params[item.strip().lower()] = ""
          return key, params
    CGI
    (site_packages/"sitecustomize.py").write <<~SITECUSTOMIZE
      # Generated by the proxmenux Homebrew formula. Do not edit.
      # Expose PROXMENUX_BASE to upstream Python modules whose hardcoded
      # /usr/local/share/proxmenux literals were rewritten to this name.
      import builtins
      import os

      builtins.PROXMENUX_BASE = os.environ.get("PROXMENUX_HOME", "/usr/local/share/proxmenux")
    SITECUSTOMIZE

    # Pillow's vendored libraries resolve via $ORIGIN/../pillow.libs;
    # give each vendored shared object its own $ORIGIN, and point ELFs
    # that NEED libz.so.1 at brewed zlib-ng-compat (lightrag pattern).
    zlib_lib = formula_opt_lib("zlib-ng-compat").to_s
    patchelf = (formula_opt_bin("patchelf")/"patchelf").to_s
    Dir[site_packages/"**/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read(patchelf, "--print-needed", path)
      next unless needed.match?(/^libz\.so\.1$/)

      system patchelf, "--add-rpath", zlib_lib, path
    end
    Dir[site_packages/"pillow.libs/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      rpath = Utils.safe_popen_read(patchelf, "--print-rpath", path)
      next if rpath.split(":").include?("$ORIGIN")

      system patchelf, "--add-rpath", "$ORIGIN", path
    end

    # --- Upstream toolkit scripts/menu/lang/json/oci (volatile state
    # lives under PROXMENUX_HOME, never in the keg) ---------------------
    app_root = libexec/"proxmenux-app"
    app_root.mkpath
    %w[menu install_proxmenux.sh version.txt beta_version.txt].each do |name|
      source = buildpath/name
      cp source, app_root/name if source.exist?
    end
    %w[scripts lang json oci].each do |name|
      cp_r buildpath/name, app_root/name if (buildpath/name).exist?
    end

    # --- Monitor app tree (mirroring build_appimage.sh copy list) -------
    monitor = libexec/"monitor-app"
    monitor_bin = monitor/"usr/bin"
    monitor_bin.mkpath
    cp_r buildpath/"AppImage/scripts/.", monitor_bin
    rm_r monitor_bin/"tests" if (monitor_bin/"tests").exist?
    %w[build_appimage.sh AppRun appimage_arch.sh borg_native_arm.sh].each do |name|
      rm(monitor_bin/name) if (monitor_bin/name).exist?
    end
    cp buildpath/"scripts/lxc/plain_lxc_pve.pl", monitor_bin/"plain_lxc_pve.pl"
    cp buildpath/"scripts/lxc/PlainLxcRemoval.pm", monitor_bin/"PlainLxcRemoval.pm"
    cp buildpath/"scripts/global/proxmox_platform.py", monitor_bin/"proxmox_platform.py"
    cp buildpath/"json/app_tracking_hints.json", monitor_bin/"app_tracking_hints.json"
    cp buildpath/"json/runtime_verified_overrides.json", monitor_bin/"runtime_verified_overrides.json"
    %w[en de es fr it pt sk sv].each do |locale|
      dest = monitor/"usr/share/proxmenux/messages/#{locale}"
      dest.mkpath
      cp buildpath/"AppImage/messages/#{locale}/common.json", dest/"common.json"
    end
    (monitor_bin/"config").mkpath
    cp_r buildpath/"AppImage/config/.", monitor_bin/"config"
    (monitor/"web").mkpath
    cp_r buildpath/"AppImage/out/.", monitor/"web"
    cp_r buildpath/"AppImage/public/.", monitor/"web"
    cp buildpath/"AppImage/package.json", monitor/"web/package.json"

    # Patch Monitor binds to loopback tap port by default (upstream
    # hardcodes host '::' and port 8008 in three app.run fallbacks and
    # the gevent WSGIServer).
    flask_server = monitor_bin/"flask_server.py"
    flask_server_text = flask_server.read
    if flask_server_text.include?("                    ('::', 8008),")
      inreplace flask_server,
                "                    ('::', 8008),",
                "                    (os.environ.get('PROXMENUX_MONITOR_HOST', '127.0.0.1'), " \
                "int(os.environ.get('PROXMENUX_MONITOR_PORT', '18111'))),"
    else
      odie "unexpected upstream flask_server.py WSGIServer bind"
    end
    unless flask_server.read.include?("host='::', port=8008")
      odie "unexpected upstream flask_server.py app.run bind"
    end
    inreplace flask_server,
              "host='::', port=8008",
              "host=os.environ.get('PROXMENUX_MONITOR_HOST', '127.0.0.1'), " \
              "port=int(os.environ.get('PROXMENUX_MONITOR_PORT', '18111'))"

    # Rewrite upstream hardcoded base/state path literals to the
    # launcher-provided runtime paths (see the class header comment).
    path_patch = buildpath/"patch_proxmenux_paths.py"
    path_patch.write <<~'PYTHON_PATCH'
      import io
      import pathlib
      import re
      import sys
      import tokenize

      PREFIX_MAP = [
          ("/usr/local/share/proxmenux", ""),
          ("/var/log/proxmenux", "/logs/proxmenux"),
          ("/var/lib/proxmenux", "/state/proxmenux"),
          ("/var/run/proxmenux", "/run/proxmenux"),
          ("/etc/proxmenux", "/etc/proxmenux"),
          ("/run/proxmenux", "/run/proxmenux"),
      ]
      PATTERN = re.compile("|".join(re.escape(p) for p, _ in PREFIX_MAP))
      SUFFIX = dict(PREFIX_MAP)
      FSTRING_MIDDLE = getattr(tokenize, "FSTRING_MIDDLE", -1)


      def offsets(text):
          starts = [0]
          for line in text.splitlines(keepends=True):
              starts.append(starts[-1] + len(line))
          return starts


      def replace_markers(text):
          return PATTERN.sub(lambda m: "{PROXMENUX_BASE}" + SUFFIX[m.group(0)], text)


      def build_expr(body, quote):
          pieces = []
          pos = 0
          lit_buf = ""
          for match in PATTERN.finditer(body):
              lit_buf += body[pos:match.start()]
              if lit_buf:
                  pieces.append(f"{quote}{lit_buf}{quote}")
                  lit_buf = ""
              pieces.append("PROXMENUX_BASE")
              lit_buf = SUFFIX[match.group(0)]
              pos = match.end()
          lit_buf += body[pos:]
          if lit_buf:
              pieces.append(f"{quote}{lit_buf}{quote}")
          return " + ".join(pieces) if pieces else None


      def patch_python(path):
          text = path.read_text(encoding="utf-8", errors="surrogateescape")
          if not PATTERN.search(text):
              return
          starts = offsets(text)

          def pos(rc):
              return starts[rc[0] - 1] + rc[1]

          replacements = []
          for tok in tokenize.generate_tokens(io.StringIO(text).readline):
              if tok.type == tokenize.STRING and PATTERN.search(tok.string):
                  s = tok.string
                  if "'''" in s or '"""' in s:
                      continue
                  qpos = next((i for i, c in enumerate(s) if c in "'\""), None)
                  if qpos is None:
                      continue
                  prefix = s[:qpos]
                  quote = s[qpos]
                  body = s[qpos + 1:-1]
                  if "f" in prefix.lower():
                      new = prefix + quote + replace_markers(body) + quote
                  else:
                      new = build_expr(body, quote)
                      if new is None:
                          continue
                  replacements.append((pos(tok.start), pos(tok.end), new))
              elif tok.type == FSTRING_MIDDLE and PATTERN.search(tok.string):
                  replacements.append((pos(tok.start), pos(tok.end), replace_markers(tok.string)))
          if not replacements:
              return
          for start, end, new in sorted(replacements, reverse=True):
              text = text[:start] + new + text[end:]
          path.write_text(text, encoding="utf-8", errors="surrogateescape")


      for root in sys.argv[1:]:
          for py_path in sorted(pathlib.Path(root).rglob("*.py")):
              patch_python(py_path)
    PYTHON_PATCH
    system python_bin, path_patch, monitor_bin.to_s, app_root.to_s

    # Shell scripts and the menu launcher take the runtime base from
    # PROXMENUX_HOME (exported by the generated launcher).
    Dir[app_root/"**/*"].each do |path|
      next unless File.file?(path)
      next if File.extname(path) == ".py"

      text = File.read(path)
      next unless text.include?("/usr/local/share/proxmenux")

      File.write(path, text.gsub("/usr/local/share/proxmenux", "${PROXMENUX_HOME}"))
    end

    # --- Self-locating launcher ----------------------------------------
    (libexec/"proxmenux").write <<~'LAUNCHER'
      #!/usr/bin/env bash
      # Generated by the proxmenux Homebrew formula. Do not edit.
      set -euo pipefail

      PROXMENUX_VERSION="__VERSION__"
      PROXMENUX_PYTHON="__PYTHON__"
      PROXMENUX_VAR_DEFAULT="__VAR__"
      PROXMENUX_EXTRA_PATH="__EXTRA_PATH__"
      PROXMENUX_MONITOR_HOST_DEFAULT="127.0.0.1"
      PROXMENUX_MONITOR_PORT_DEFAULT="18111"

      usage() {
        cat <<'USAGE'
      Usage: proxmenux [menu|monitor] [options]

      ProxMenux (upstream MacRimi/ProxMenux) is a menu-driven Proxmox VE
      toolkit plus the Monitor web dashboard. This package stages the
      upstream toolkit scripts and a from-source build of the Monitor.

      Commands:
        menu             interactive ProxMenux terminal menu (default)
        monitor [--tui]  run the Monitor web dashboard on loopback
                         (127.0.0.1:18111 by default; --tui runs the
                         console TUI)
        --help           show this message
        --version        print the packaged upstream version

      Environment:
        PROXMENUX_VAR / PROXMENUX_HOME  state/base directory override
        PROXMENUX_MONITOR_HOST / PROXMENUX_MONITOR_PORT
                         Monitor bind (default 127.0.0.1:18111)
        PROXMENUX_CORS_ORIGINS  extra comma-separated allowed origins
        PROXMENUX_MONITOR_SETUP_CODE
                         first-visit setup code written to the mode-0600
                         file under the state directory when missing

      Monitor state (SQLite databases, config.json, auth.json, logs)
      lives under the state directory; the keg is read-only. Most
      host-management features require a real Proxmox VE host with root
      and are unavailable in a plain container or non-Proxmox host.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          usage
          exit 0
          ;;
        --version|-V)
          printf 'proxmenux %s (upstream MacRimi/ProxMenux %s)\n' \
            "$PROXMENUX_VERSION" "$PROXMENUX_VERSION"
          exit 0
          ;;
      esac

      command_name="${1:-menu}"
      case "$command_name" in
        menu|monitor)
          shift
          ;;
        *)
          printf 'proxmenux: unknown command: %s (try --help)\n' "$command_name" >&2
          exit 2
          ;;
      esac

      launcher_dir="$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
      pkg_root="$(cd -- "$launcher_dir/.." && pwd -P)"
      app_dir="$pkg_root/libexec/proxmenux-app"
      monitor_dir="$pkg_root/libexec/monitor-app"
      site_packages="$pkg_root/libexec/monitor-site-packages"

      PROXMENUX_HOME="${PROXMENUX_HOME:-${PROXMENUX_VAR:-$PROXMENUX_VAR_DEFAULT}}"
      export PROXMENUX_HOME
      export PROXMENUX_VERSION

      if [[ -z "$PROXMENUX_HOME" || "$PROXMENUX_HOME" != /* ]]; then
        printf 'proxmenux: state directory must be an absolute path: %s\n' "$PROXMENUX_HOME" >&2
        exit 1
      fi

      prepare_state() {
        mkdir -p \
          "$PROXMENUX_HOME/oci/instances" \
          "$PROXMENUX_HOME/logs/proxmenux/scripts" \
          "$PROXMENUX_HOME/backups/pve-notifications" \
          "$PROXMENUX_HOME/smart/config" \
          "$PROXMENUX_HOME/changes" \
          "$PROXMENUX_HOME/etc/proxmenux/apps" \
          "$PROXMENUX_HOME/state/proxmenux/backup-jobs" \
          "$PROXMENUX_HOME/run/proxmenux" \
          "$PROXMENUX_HOME/home/.config/proxmenux-monitor"
        chmod 700 "$PROXMENUX_HOME/home" "$PROXMENUX_HOME/home/.config" \
          "$PROXMENUX_HOME/home/.config/proxmenux-monitor" 2>/dev/null || true
        ln -sfn "$app_dir/scripts" "$PROXMENUX_HOME/scripts"
        ln -sfn "$app_dir/lang" "$PROXMENUX_HOME/lang"
        ln -sfn "$app_dir/json" "$PROXMENUX_HOME/json"
        ln -sfn "$app_dir/scripts/utils.sh" "$PROXMENUX_HOME/utils.sh"
        ln -sfn "$app_dir/version.txt" "$PROXMENUX_HOME/version.txt"
        if [[ -f "$app_dir/beta_version.txt" ]]; then
          ln -sfn "$app_dir/beta_version.txt" "$PROXMENUX_HOME/beta_version.txt"
        fi
        ln -sfn "$app_dir/oci" "$PROXMENUX_HOME/oci/engine"
        ln -sfn "$monitor_dir" "$PROXMENUX_HOME/monitor-app"
        ln -sfn "$app_dir/menu" "$PROXMENUX_HOME/menu"
        if [[ -f "$app_dir/install_proxmenux.sh" ]]; then
          ln -sfn "$app_dir/install_proxmenux.sh" "$PROXMENUX_HOME/install_proxmenux.sh"
        fi
        local init_file
        for init_file in config.json cache.json components_status.json; do
          if [[ ! -f "$PROXMENUX_HOME/$init_file" ]]; then
            (umask 077; printf '{}\n' > "$PROXMENUX_HOME/$init_file")
          fi
        done
      }

      prepare_state
      export PYTHONPATH="$site_packages${PYTHONPATH:+:$PYTHONPATH}"
      if [[ -n "$PROXMENUX_EXTRA_PATH" ]]; then
        export PATH="$PROXMENUX_EXTRA_PATH:$PATH"
      fi

      if [[ "$command_name" == "menu" ]]; then
        if (($# > 0)); then
          exec bash "$app_dir/menu" "$@"
        fi
        exec bash "$app_dir/menu" --offline
      fi

      if [[ "$PROXMENUX_PYTHON" == /* ]]; then
        if [[ ! -x "$PROXMENUX_PYTHON" ]]; then
          printf 'proxmenux: Python 3.13 runtime not found: %s\n' "$PROXMENUX_PYTHON" >&2
          exit 1
        fi
      elif ! command -v "$PROXMENUX_PYTHON" >/dev/null 2>&1; then
        printf 'proxmenux: Python 3.13 runtime not found on PATH: %s\n' "$PROXMENUX_PYTHON" >&2
        exit 1
      fi
      if [[ ! -f "$monitor_dir/usr/bin/flask_server.py" ]]; then
        printf 'proxmenux: Monitor application is missing from %s\n' "$monitor_dir" >&2
        exit 1
      fi

      export PROXMENUX_MONITOR_HOST="${PROXMENUX_MONITOR_HOST:-$PROXMENUX_MONITOR_HOST_DEFAULT}"
      export PROXMENUX_MONITOR_PORT="${PROXMENUX_MONITOR_PORT:-$PROXMENUX_MONITOR_PORT_DEFAULT}"
      case "$PROXMENUX_MONITOR_HOST" in
        '' | *[!A-Za-z0-9.:-]*)
          printf 'proxmenux: invalid PROXMENUX_MONITOR_HOST: %s\n' "$PROXMENUX_MONITOR_HOST" >&2
          exit 2
          ;;
        *)
          ;;
      esac
      case "$PROXMENUX_MONITOR_PORT" in
        '' | *[!0-9]*)
          printf 'proxmenux: invalid PROXMENUX_MONITOR_PORT: %s\n' "$PROXMENUX_MONITOR_PORT" >&2
          exit 2
          ;;
        *)
          ;;
      esac
      if ((PROXMENUX_MONITOR_PORT < 1 || PROXMENUX_MONITOR_PORT > 65535)); then
        printf 'proxmenux: PROXMENUX_MONITOR_PORT out of range (1-65535): %s\n' "$PROXMENUX_MONITOR_PORT" >&2
        exit 2
      fi
      if [[ -z "${PROXMENUX_CORS_ORIGINS:-}" ]]; then
        export PROXMENUX_CORS_ORIGINS="http://127.0.0.1:${PROXMENUX_MONITOR_PORT},https://127.0.0.1:${PROXMENUX_MONITOR_PORT},http://localhost:${PROXMENUX_MONITOR_PORT},https://localhost:${PROXMENUX_MONITOR_PORT}"
      fi

      export APPDIR="$monitor_dir"
      export HOME="$PROXMENUX_HOME/home"
      umask 077
      if [[ ! -e "$PROXMENUX_HOME/monitor-setup-code" && ! -e "$HOME/.config/proxmenux-monitor/auth.json" ]]; then
        if [[ -n "${PROXMENUX_MONITOR_SETUP_CODE:-}" ]]; then
          printf '%s\n' "$PROXMENUX_MONITOR_SETUP_CODE" > "$PROXMENUX_HOME/monitor-setup-code"
        else
          raw_code="$(LC_ALL=C tr -dc 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789' </dev/urandom 2>/dev/null | head -c 12 || true)"
          if [[ ${#raw_code} -eq 12 ]]; then
            printf '%s-%s-%s\n' "${raw_code:0:4}" "${raw_code:4:4}" "${raw_code:8:4}" > "$PROXMENUX_HOME/monitor-setup-code"
          fi
          unset raw_code
        fi
        if [[ -f "$PROXMENUX_HOME/monitor-setup-code" ]]; then
          chmod 600 "$PROXMENUX_HOME/monitor-setup-code"
        fi
      fi

      if [[ "${1:-}" == "--tui" ]]; then
        shift
        exec "$PROXMENUX_PYTHON" "$monitor_dir/usr/bin/console_tui.py" "$@"
      fi
      exec "$PROXMENUX_PYTHON" "$monitor_dir/usr/bin/flask_server.py" "$@"
    LAUNCHER
    (libexec/"proxmenux").chmod 0755
    extra_path = [
      formula_opt_bin("borgbackup"),
      formula_opt_bin("ipmitool"),
      formula_opt_bin("lm-sensors"),
      formula_opt_bin("nut"),
    ].join(":")
    {
      "__VERSION__"    => version.to_s,
      "__PYTHON__"     => python_bin.to_s,
      "__VAR__"        => (var/"proxmenux").to_s,
      "__EXTRA_PATH__" => extra_path,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"proxmenux", placeholder, escaped
    end

    bin.install_symlink libexec/"proxmenux"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python3.13+node-static",
    )
  end

  post_install_steps do
    mkdir_p "proxmenux", base: :var
  end

  def caveats
    <<~EOS
      ProxMenux (#{version}) is upstream MacRimi/ProxMenux, a Proxmox VE
      host administration toolkit plus the Monitor web dashboard. This
      formula stages the upstream toolkit scripts/menu and builds the
      Monitor dashboard from the pinned v#{version} source tree
      (Next.js static export plus the pinned CPython 3.13 wheel closure;
      upstream publishes no release binary assets, only the checked-in
      AppImage which this formula does not repack). License: GPL-3.0.

      HONEST SCOPE: ProxMenux's host-management features (PVE/apt
      updates, VM/LXC lifecycle, GPU passthrough, host backup/restore,
      cluster/network configuration, security hardening) require a real
      Proxmox VE host with root access to /etc/pve, pvesh, qm/pct,
      systemd and the host kernel. Running inside an unprivileged LXC or
      on non-Proxmox Linux means only the Monitor dashboard and local
      menu parts work; many panels report unavailable or read-only
      container state. The upstream installer targets a Proxmox VE host,
      not a container; use this package for the dashboard/CLI inspection
      and test host-management actions on a real PVE node.

      The brew service runs the Monitor dashboard on loopback
      127.0.0.1:18111 (PROXMENUX_MONITOR_HOST/PROXMENUX_MONITOR_PORT in
      the service environment; upstream hardcodes '::':8008 in
      flask_server.py and this formula patches the bind to those env
      vars). The dashboard is served over plain HTTP with no TLS
      listener; front it with your own TLS reverse proxy for LAN or
      public access. The frontend calls the API on the port the page was
      loaded from (falling back to 18111 when served without a port), so
      keep the browser URL's port matched to PROXMENUX_MONITOR_PORT or
      front it with a standard-port reverse proxy. The built static export
      is staged at libexec/monitor-app/web. The upstream PVE webhook
      loopback listener remains on 127.0.0.1:8009.

      First visit / authentication: on a fresh state directory the
      Monitor requires a one-time setup code before anyone can choose
      the access mode or create the admin account. The launcher writes
      it once to #{var}/proxmenux/monitor-setup-code (mode 0600) from
      PROXMENUX_MONITOR_SETUP_CODE when set, otherwise it generates a
      random XXXX-XXXX-XXXX code there without printing it. Read it as
      the operator (for example: cat #{var}/proxmenux/monitor-setup-code)
      and use it on the first page visit; never commit or share it.
      State (config.json, SQLite databases, changes/, etc/proxmenux,
      logs, home/.config/proxmenux-monitor/auth.json) lives under
      #{var}/proxmenux (PROXMENUX_HOME / PROXMENUX_VAR overrides) and
      persists across upgrades; the keg holds only immutable code.

      For non-secret environment overrides for the Homebrew service,
      use the per-service environment file that brew services reads
      (services/proxmenux.env under the Homebrew config home, mode
      0600). Never put secrets there on Linux: Homebrew merges the
      file into the generated systemd unit (mode 0644). Monitor secrets
      belong in the mode-0600 files under #{var}/proxmenux. Upstream
      hardware tooling shells out to borg, ipmitool, sensors and upsc;
      the formula declares borgbackup, ipmitool, lm-sensors and nut as
      runtime dependencies, and the service PATH includes their kegs.

      The upstream menu self-update (which runs install_proxmenux.sh
      into /usr/local/share/proxmenux) is not used: `proxmenux menu`
      launches the packaged menu with --offline so it never rewrites the
      keg or var tree; upgrade with `brew upgrade proxmenux` instead.
      Commands:
        proxmenux --help
        proxmenux --version
        brew services start heretek-ai/tap/proxmenux   # Monitor dashboard
        proxmenux menu                                 # interactive CLI

      Monitor logs go to #{var}/log/proxmenux.log for the brew service;
      the standalone package (pkg/packages.json) ships the same launcher
      and built trees with relocated Python/state paths
      (relocate_proxmenux in pkg/build-standalone.sh) for root
      consumption inside LXCs (provision python3.13 and, for full
      hardware/backup features, borgbackup/ipmitool/lm-sensors/nut on the
      host PATH; the LXC installer installs the Debian packages).
    EOS
  end

  service do
    run [opt_bin/"proxmenux", "monitor"]
    keep_alive true
    working_dir var
    environment_variables PATH:                   std_service_path_env,
                          PROXMENUX_HOME:         (var/"proxmenux").to_s,
                          PROXMENUX_MONITOR_HOST: "127.0.0.1",
                          PROXMENUX_MONITOR_PORT: "18111"
    log_path var/"log/proxmenux.log"
    error_log_path var/"log/proxmenux.log"
  end

  test do
    assert_predicate bin/"proxmenux", :executable?
    assert_predicate libexec/"proxmenux", :executable?
    assert_predicate libexec/"monitor-app/usr/bin/flask_server.py", :file?
    assert_predicate libexec/"monitor-app/web/index.html", :file?
    assert_predicate libexec/"proxmenux-app/scripts/utils.sh", :file?
    assert_predicate libexec/"proxmenux-app/menu", :file?

    help = shell_output("#{bin}/proxmenux --help")
    assert_match "Usage: proxmenux [menu|monitor]", help
    assert_match "127.0.0.1:18111", help
    assert_match "Proxmox VE host", help
    version_out = shell_output("#{bin}/proxmenux --version")
    assert_match "proxmenux #{version} (upstream MacRimi/ProxMenux #{version})", version_out

    # Service wiring and path-patching invariants.
    assert_match "PROXMENUX_MONITOR_PORT=18111", service.to_systemd_unit
    assert_match "PROXMENUX_MONITOR_HOST=127.0.0.1", service.to_systemd_unit
    server = (libexec/"monitor-app/usr/bin/flask_server.py").read
    refute_match(/host='::'/, server)
    refute_match(/'::', 8008/, server)
    assert_match "PROXMENUX_MONITOR_PORT", server
    assert_match "python3.13", (libexec/"proxmenux").read

    # No baked Homebrew prefix in the standalone-facing launcher scripts.
    # (The keg launcher intentionally bakes opt paths; build-standalone.sh's
    # relocate_proxmenux rewrites them for standalone packages, covered by
    # tests/test_proxmenux_runtime.py.)

    # Caveats cover loopback/TLS, setup code, state persistence, license,
    # host scope and update policy.
    assert_match "127.0.0.1:18111", caveats
    assert_match "plain HTTP", caveats
    assert_match "monitor-setup-code", caveats
    assert_match "PROXMENUX_MONITOR_SETUP_CODE", caveats
    assert_match "GPL-3.0", caveats
    assert_match "Proxmox VE host", caveats
    assert_match "brew upgrade proxmenux", caveats

    # Launch the Monitor on an ephemeral loopback port with a fresh state
    # directory: the static dashboard answers, first-run setup code is
    # required, and the code file is mode 0600 without being printed.
    require "net/http"
    require "socket"
    port = TCPServer.open("127.0.0.1", 0) { |srv| srv.addr[1] }
    state = testpath/"state"
    log = testpath/"monitor.log"
    pid = spawn(
      {
        "PROXMENUX_HOME"         => state.to_s,
        "PROXMENUX_MONITOR_HOST" => "127.0.0.1",
        "PROXMENUX_MONITOR_PORT" => port.to_s,
      },
      (bin/"proxmenux").to_s, "monitor",
      out: log.to_s, err: [:child, :out]
    )
    begin
      response = nil
      deadline = Time.now + 60
      while Time.now < deadline
        begin
          response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/"))
          break if response.code == "200"
        rescue Errno::ECONNREFUSED, Errno::ECONNRESET, Net::OpenTimeout, Net::ReadTimeout
          # still starting
        end
        sleep 0.5
      end
      refute_nil response, "Monitor did not answer on 127.0.0.1:#{port}; log:\n#{log.read}"
      assert_equal "200", response.code
      assert_match "ProxMenux Monitor", response.body

      auth_status = Net::HTTP.get(URI("http://127.0.0.1:#{port}/api/auth/status"))
      assert_match '"setup_code_required":true', auth_status
      assert_path_exists state/"monitor-setup-code"
      assert_equal 0600, (state/"monitor-setup-code").stat.mode & 0777
      code = (state/"monitor-setup-code").read.strip
      refute_match(code, log.read)
    ensure
      begin
        Process.kill("TERM", pid)
      rescue Errno::ESRCH
        nil
      end
      begin
        Process.wait(pid)
      rescue Errno::ECHILD
        nil
      end
    end

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
