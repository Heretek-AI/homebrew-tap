class AdsbFeederImage < Formula
  desc "ADS-B/SDR feeder setup web UI and container orchestration stack"
  homepage "https://github.com/dirkhh/adsb-feeder-image"
  url "https://github.com/dirkhh/adsb-feeder-image/archive/refs/tags/v3.0.16.tar.gz"
  sha256 "85810757ffa7e9a77c750457aebe75d2e2fce3274c4f69ab02f8e82af7c55480"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream (dirkhh/adsb-feeder-image) builds turn-key SD-card images
  # (CustomPiOS) and also ships the adsb.im feeder application stack for
  # existing Debian systems via src/tools/app-install.sh: the Flask
  # setup/management UI under
  # src/modules/adsb-feeder/filesystem/root/opt/adsb/adsb-setup plus its
  # shell orchestration scripts, compose templates and static assets.
  # That application stack is what this text keg packages (not an SBC
  # image build). The setup UI listens on port 1099 when installed in
  # upstream app mode (80 on image builds) on all interfaces; this
  # formula patches the Flask bind to honor ADSBIM_HOST/ADSBIM_PORT with
  # a loopback default 127.0.0.1:18103 (tap port registry).
  #
  # Python runtime dependencies mirror the upstream app's Debian chroot
  # install (python3-flask, python3-requests, python3-cryptography) as
  # pinned wheels under libexec/site-packages for CPython 3.12; upstream
  # pyproject.toml also lists shapely/humanize/djlint for optional tools
  # and development, but the setup app itself imports only Flask,
  # requests and cryptography. The optional push_multioutline script
  # needs shapely and is not part of the setup UI start path (its
  # upstream script apt-installs python3-shapely on demand).
  #
  # The feeder containers themselves (ultrafeeder/readsb/tar1090,
  # dump978, acarshub, airspy, sdrplay, shipfeeder, radiosonde, Dozzle,
  # etc.) are upstream ghcr.io images pulled and orchestrated by the
  # UI through Docker Compose. They are NOT bundled in the keg; a host
  # needs Docker Engine + the Compose plugin (and USB/network SDR
  # hardware passthrough) for actual reception. The standalone package
  # (pkg/packages.json) ships the same keg with relocation so an LXC
  # installer can pin the runtime base at upstream's /opt/adsb path.
  depends_on "uv" => :build
  depends_on :linux
  depends_on "python@3.12"

  PYTHON_DEPS = %w[
    blinker==1.9.0
    certifi==2026.11.20
    cffi==2.1.1
    charset-normalizer==3.5.3
    click==8.5.1
    cryptography==51.0.1
    Flask==3.1.3
    idna==3.22
    itsdangerous==2.2.0
    Jinja2==3.1.6
    MarkupSafe==3.0.4
    pycparser==3.12
    requests==2.34.2
    urllib3==2.8.1
    Werkzeug==3.1.9
  ].freeze

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files and the uv cache must stay
    # sandbox-local (nutify/openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # Python dependency closure as wheels only (upstream's app install
    # uses Debian python3-* packages; no upstream lockfile exists).
    site_packages = libexec/"site-packages"
    site_packages.mkpath
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           *PYTHON_DEPS

    # Upstream's installed app tree (the /opt/adsb tree that
    # src/tools/app-install.sh copies on a Debian host).
    app_root = libexec/"adsb-root"
    app_root.mkpath
    source_root = buildpath/"src/modules/adsb-feeder/filesystem/root/opt/adsb"
    odie "upstream adsb-setup tree missing: #{source_root}" unless (source_root/"adsb-setup/app.py").file?
    cp_r source_root.children, app_root

    # Patch the Flask bind so operator host/port knobs and the loopback
    # tap default take effect (upstream hardcodes 0.0.0.0 and reads only
    # the persisted webport config value).
    app_py = app_root/"adsb-setup/app.py"
    inreplace app_py,
              'host="0.0.0.0",',
              'host=os.environ.get("ADSBIM_HOST", "127.0.0.1"),'
    inreplace app_py,
              'port=self._d.env_by_tags("webport").valueint,',
              'port=int(os.environ.get("ADSBIM_PORT") or self._d.env_by_tags("webport").valueint),'

    # Pristine environment seed: upstream's docker.image.versions plus
    # the two version keys upstream app-install.sh appends and the tap
    # loopback port/app-mode defaults. The editable copy lives outside
    # the keg under the runtime base's config/.env and is written only
    # when absent; upgrades never overwrite operator edits.
    docker_versions = (app_root/"docker.image.versions").read.chomp
    env_sample = <<~ENV
      # ADS-B Feeder Image setup app environment seed (mode 0600 once copied).
      # Apply edits with: systemctl restart adsb-feeder-image
      # Upstream's docker.image.versions pins the feeder container tags;
      # _ADSBIM_BASE_VERSION / _ADSBIM_CONTAINER_VERSION are the app-install
      # version markers, AF_WEBPORT is the tap loopback port, and
      # AF_APP_INIT_DONE stops app mode from rewriting the port to 1099.
      #{docker_versions}
      _ADSBIM_BASE_VERSION=#{version}
      _ADSBIM_CONTAINER_VERSION=#{version}
      AF_WEBPORT=18103
      AF_APP_INIT_DONE=True
    ENV
    (pkgshare/"env.sample").write env_sample

    (libexec/"adsb-feeder-image-sync.py").write <<~'SYNC'
      #!/usr/bin/env python3
      """Sync the upstream ADS-B Feeder Image app tree into its runtime base.

      The upstream stack treats its install directory (/opt/adsb) as both
      program tree and mutable config/state directory. Keep program files
      in the versioned keg, copy them into the editable runtime base on
      every start, and preserve operator configuration and generated
      files. Seed config/.env from the pristine sample only when absent.
      """

      import argparse
      import os
      import shutil
      from pathlib import Path

      PRESERVED_TOP = {"config", "state", "logs", "data", "rb"}
      PRESERVED_FILES = {
          "adsb.im.hotspot_disabled",
          "adsb.im.passwd.and.keys",
          "adsb.im.previous-version",
          "adsb.im.secure_image",
          "adsb.im.version",
          "app.adsb.feeder.image",
          "feeder-image.name",
          "finish-update.done",
          "verbose",
      }
      PRESERVED_NESTED = {
          "extras/adsb-temperature.default",
          "hfdlobserver/compose/settings.yaml",
          "hfdlobserver/compose/settings.yaml.bak",
          "radiosonde/station.cfg",
          "radiosonde/station.cfg.bak",
      }
      ENV_KEYS = (
          ("AF_WEBPORT", "port"),
          ("AF_APP_INIT_DONE", "True"),
          ("_ADSBIM_BASE_VERSION", "version"),
          ("_ADSBIM_CONTAINER_VERSION", "version"),
      )


      def copy_entry(src: Path, dst: Path) -> None:
          dst.parent.mkdir(parents=True, exist_ok=True)
          if dst.is_symlink() or dst.exists():
              if dst.is_dir() and not dst.is_symlink():
                  shutil.rmtree(dst)
              else:
                  dst.unlink()
          if src.is_symlink():
              os.symlink(os.readlink(src), dst)
          else:
              shutil.copy2(src, dst)


      def sync_tree(source: Path, dest: Path) -> None:
          for root, dirs, files in os.walk(source):
              rel_root = Path(root).relative_to(source)
              if rel_root == Path("."):
                  dirs[:] = [d for d in dirs if d not in PRESERVED_TOP]
              dirs[:] = [d for d in dirs if d != "__pycache__"]
              for name in files:
                  rel = rel_root / name if rel_root != Path(".") else Path(name)
                  rel_str = rel.as_posix()
                  if len(rel.parts) == 1 and rel_str in PRESERVED_FILES:
                      continue
                  if rel_str in PRESERVED_NESTED and (dest / rel).exists():
                      continue
                  if len(rel.parts) == 1 and name.endswith(".yml"):
                      # Upstream app mode moves top-level yml templates into
                      # config/ on first start; seed only when absent so
                      # operator edits are never overwritten.
                      target = dest / "config" / name
                      if not target.exists():
                          copy_entry(Path(root) / name, target)
                      continue
                  copy_entry(Path(root) / name, dest / rel)


      def seed_env(dest: Path, sample: str, version: str, port: str) -> None:
          env_path = dest / "config" / ".env"
          if env_path.exists():
              return
          values = {}
          if sample and Path(sample).is_file():
              for raw in Path(sample).read_text(encoding="utf-8").splitlines():
                  if "=" in raw and not raw.lstrip().startswith("#"):
                      key, value = raw.split("=", 1)
                      values[key.strip()] = value.strip()
          for key, value in (
              ("AF_WEBPORT", port),
              ("AF_APP_INIT_DONE", "True"),
              ("_ADSBIM_BASE_VERSION", version),
              ("_ADSBIM_CONTAINER_VERSION", version),
          ):
              if key in ("_ADSBIM_BASE_VERSION", "_ADSBIM_CONTAINER_VERSION"):
                  values[key] = value
              elif key == "AF_APP_INIT_DONE":
                  values.setdefault(key, value)
              else:
                  values[key] = value
          if not values:
              raise SystemExit("adsb-feeder-image-sync: env seed sample missing")
          lines = []
          emitted = set()
          if sample and Path(sample).is_file():
              for raw in Path(sample).read_text(encoding="utf-8").splitlines():
                  if "=" in raw and not raw.lstrip().startswith("#"):
                      key = raw.split("=", 1)[0].strip()
                      if key in values:
                          if key in emitted:
                              continue
                          emitted.add(key)
                          lines.append(f"{key}={values[key]}")
                          continue
                  lines.append(raw)
          else:
              versions = dest / "docker.image.versions"
              if versions.is_file():
                  lines.extend(versions.read_text(encoding="utf-8").splitlines())
          for key, _value in ENV_KEYS:
              if key not in emitted:
                  lines.append(f"{key}={values.get(key, '')}")
          tmp = env_path.with_name(".env.tmp")
          tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
          os.chmod(tmp, 0o600)
          os.replace(tmp, env_path)


      def main() -> int:
          parser = argparse.ArgumentParser()
          parser.add_argument("--source", required=True)
          parser.add_argument("--dest", required=True)
          parser.add_argument("--version", required=True)
          parser.add_argument("--port", required=True)
          parser.add_argument("--env-sample", default="")
          args = parser.parse_args()

          source = Path(args.source).resolve()
          dest = Path(args.dest).resolve()
          if not (source / "adsb-setup" / "app.py").is_file():
              raise SystemExit(f"adsb-feeder-image-sync: source missing app tree: {source}")
          if dest == Path(dest.anchor) or dest == source or source in dest.parents:
              raise SystemExit(f"adsb-feeder-image-sync: refusing unsafe dest: {dest}")
          dest.mkdir(parents=True, exist_ok=True)
          dest.chmod(0o755)
          config_dir = dest / "config"
          if not config_dir.exists():
              config_dir.mkdir(parents=True)
              config_dir.chmod(0o700)
          for name in ("state", "logs", "data", "rb"):
              (dest / name).mkdir(parents=True, exist_ok=True)
          sync_tree(source, dest)
          (dest / "adsb.im.version").write_text(f"{args.version}\n", encoding="utf-8")
          if not (dest / "adsb.im.previous-version").exists():
              (dest / "adsb.im.previous-version").write_text("app-install\n", encoding="utf-8")
          if not (dest / "feeder-image.name").exists():
              (dest / "feeder-image.name").write_text(
                  "ADS-B Feeder Image (Heretek homebrew-tap)\n", encoding="utf-8"
              )
          (dest / "app.adsb.feeder.image").touch()
          seed_env(dest, args.env_sample, args.version, args.port)
          env_path = dest / "config" / ".env"
          if env_path.exists():
              env_path.chmod(0o600)
          return 0


      if __name__ == "__main__":
          raise SystemExit(main())
    SYNC

    (libexec/"adsb-feeder-image").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the adsb-feeder-image Homebrew formula. Do not edit.
      set -euo pipefail

      ADSB_FEEDER_IMAGE_VERSION="__VERSION__"
      ADSB_FEEDER_IMAGE_PYTHON="__PYTHON__"
      ADSB_FEEDER_IMAGE_VAR_DEFAULT="__VAR_DEFAULT__"
      ADSB_FEEDER_IMAGE_PORT_DEFAULT=18103
      ADSB_FEEDER_IMAGE_HOST_DEFAULT=127.0.0.1

      SCRIPT_PATH="$(readlink -f -- "${BASH_SOURCE[0]}")"
      LIBEXEC="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
      PREFIX="$(cd -- "$LIBEXEC/.." && pwd -P)"
      APP_ROOT="$LIBEXEC/adsb-root"
      SITE_PACKAGES="$LIBEXEC/site-packages"
      ENV_SAMPLE="$PREFIX/share/adsb-feeder-image/env.sample"
      SYNC_HELPER="$LIBEXEC/adsb-feeder-image-sync.py"

      usage() {
        cat <<'USAGE'
      Usage: adsb-feeder-image [--version|--help|--check|--prepare]

        (no options)  start the ADS-B/SDR Feeder setup web UI
        --version     print the packaged upstream version
        --help        show this help
        --check       verify the bundled Python runtime/imports only
        --prepare     sync the app tree and seed the runtime base, then exit

      Environment:
        ADSB_FEEDER_IMAGE_HOST   Bind address (default 127.0.0.1)
        ADSB_FEEDER_IMAGE_PORT   Bind port (default 18103)
        ADSB_FEEDER_IMAGE_BASE   Editable runtime base (default var path;
                                 ADSB_BASE_DIR is also honored)
        ADSB_FEEDER_IMAGE_VAR    Override the var default (standalone)
      USAGE
      }

      die() {
        printf 'adsb-feeder-image: %s\n' "$*" >&2
        exit 1
      }

      validate_port() {
        local port="$1"
        case "$port" in
          '' | *[!0-9]*) return 1 ;;
          *) ;;
        esac
        ((port >= 1 && port <= 65535))
      }

      validate_host() {
        local host="$1"
        [[ -n "$host" ]] || return 1
        [[ "$host" =~ ^[A-Za-z0-9.:-]+$ ]]
      }

      MODE="serve"
      while (($#)); do
        case "$1" in
          -h | --help) usage; exit 0 ;;
          --version)
            printf 'adsb-feeder-image %s (upstream v%s setup stack)\n' \
              "$ADSB_FEEDER_IMAGE_VERSION" "$ADSB_FEEDER_IMAGE_VERSION"
            exit 0
            ;;
          --check) MODE="check"; shift ;;
          --prepare) MODE="prepare"; shift ;;
          *) die "unknown option: $1 (try --help)" ;;
        esac
      done

      PYTHON_BIN="$(command -v -- "$ADSB_FEEDER_IMAGE_PYTHON" 2>/dev/null || true)"
      [[ -n "$PYTHON_BIN" ]] || die "python runtime not found: $ADSB_FEEDER_IMAGE_PYTHON"
      [[ -f "$APP_ROOT/adsb-setup/app.py" ]] || die "packaged app tree missing under $APP_ROOT"

      if [[ "$MODE" == "check" ]]; then
        PYTHONPATH="$SITE_PACKAGES${PYTHONPATH:+:$PYTHONPATH}" "$PYTHON_BIN" - <<'PY'
      import flask
      import requests
      import cryptography
      print("ok")
      PY
        exit 0
      fi

      HOST="${ADSB_FEEDER_IMAGE_HOST:-$ADSB_FEEDER_IMAGE_HOST_DEFAULT}"
      PORT="${ADSB_FEEDER_IMAGE_PORT:-$ADSB_FEEDER_IMAGE_PORT_DEFAULT}"
      validate_host "$HOST" || die "invalid ADSB_FEEDER_IMAGE_HOST: $HOST"
      validate_port "$PORT" || die "invalid ADSB_FEEDER_IMAGE_PORT: $PORT"
      BASE="${ADSB_FEEDER_IMAGE_BASE:-${ADSB_BASE_DIR:-$ADSB_FEEDER_IMAGE_VAR_DEFAULT}}"
      case "$BASE" in
        '' | '/') die "refusing unsafe runtime base: ${BASE:-<empty>}" ;;
        *) ;;
      esac

      mkdir -p -- "$BASE"
      PYTHONPATH="$SITE_PACKAGES${PYTHONPATH:+:$PYTHONPATH}" "$PYTHON_BIN" "$SYNC_HELPER" \
        --source "$APP_ROOT" --dest "$BASE" --version "$ADSB_FEEDER_IMAGE_VERSION" \
        --port "$PORT" --env-sample "$ENV_SAMPLE"

      if [[ "$MODE" == "prepare" ]]; then
        printf '%s\n' "$BASE"
        exit 0
      fi

      export ADSB_BASE_DIR="$BASE"
      export ADSBIM_HOST="$HOST"
      export ADSBIM_PORT="$PORT"
      export PYTHONPATH="$SITE_PACKAGES${PYTHONPATH:+:$PYTHONPATH}"
      cd -- "$BASE"
      exec "$PYTHON_BIN" "$BASE/adsb-setup/app.py"
    EOS

    inreplace libexec/"adsb-feeder-image", "__VERSION__", version.to_s
    inreplace libexec/"adsb-feeder-image", "__PYTHON__", python_bin.to_s
    inreplace libexec/"adsb-feeder-image", "__VAR_DEFAULT__", (var/"adsb-feeder-image").to_s
    chmod 0755, [libexec/"adsb-feeder-image", libexec/"adsb-feeder-image-sync.py"]
    bin.install_symlink libexec/"adsb-feeder-image"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python@3.12 wheels under libexec/site-packages",
      tree:    "upstream src/modules/adsb-feeder/filesystem/root/opt/adsb app stack",
      port:    18103,
    )
  end

  post_install_steps do
    mkdir_p "adsb-feeder-image/config", base: :var
    mkdir_p "adsb-feeder-image/state", base: :var
    mkdir_p "adsb-feeder-image/logs", base: :var
  end

  service do
    run [opt_bin/"adsb-feeder-image"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix.
    environment_variables PATH:                   std_service_path_env,
                          ADSB_FEEDER_IMAGE_HOST: "127.0.0.1",
                          ADSB_FEEDER_IMAGE_PORT: "18103",
                          ADSB_FEEDER_IMAGE_BASE: (var/"adsb-feeder-image").to_s
    log_path var/"log/adsb-feeder-image.log"
    error_log_path var/"log/adsb-feeder-image.log"
  end

  def caveats
    <<~EOS
      adsb-feeder-image is the ADS-B/SDR Feeder setup and management
      stack from dirkhh/adsb-feeder-image (GPL-3.0-only). This text keg
      mirrors upstream's Debian app-install tree (the Flask setup UI and
      its orchestration scripts/compose templates); it is NOT the
      turn-key Raspberry Pi / x86 SD-card image builder. The feeder
      containers (ultrafeeder/readsb/tar1090, dump978, acarshub, airspy,
      sdrplay, shipfeeder, radiosonde, Dozzle, ...) are upstream
      ghcr.io images pulled through Docker Compose and are NOT bundled.
      A host running actual reception needs Docker Engine + the Compose
      plugin, root privileges for the upstream system/network actions,
      and USB/network SDR hardware passed through to the host/container
      (LXC USB passthrough is not standard in Proxmox VE; passing an SDR
      through to a VM is the upstream-documented path).

      The Flask setup UI binds loopback 127.0.0.1:18103 by default (tap
      port registry; upstream app mode listens all interfaces on 1099,
      images on 80) and speaks plain HTTP. Put your own TLS reverse proxy
      in front for any non-loopback/LAN exposure; do not expose it raw
      to the internet. The launcher writes the editable runtime tree
      under:
        #{var}/adsb-feeder-image
      and seeds config/.env from #{pkgshare}/env.sample only when absent.
      config/.env (mode 600) and config/config.json hold the app's
      operator settings and generated web-auth secret/API keys; they are
      preserved across upgrades. Upstream's setup app generates its own
      web-auth secret and login credentials on first use (no default
      credentials are installed; the login is disabled until enabled in
      the UI).

      Many upstream helper scripts and compose templates hardcode the
      install root /opt/adsb. For full container orchestration either
      set ADSB_FEEDER_IMAGE_BASE=/opt/adsb (the standalone LXC package
      does this and seeds /opt/adsb) or use the ProxmoxVE LXC installer,
      which also provisions Docker and the pinned CPython 3.12 runtime.

      Python runtime dependencies are the Flask, requests and
      cryptography wheel closure matching upstream's Debian chroot
      install (python3-flask, python3-requests, python3-cryptography);
      optional multi-outline tooling needs shapely and is not part of
      the setup UI start path. This formula is Linux-only and a
      text-keg wrapper: keg contents (Python sources, templates, scripts,
      pinned wheels) are functional without a compile step, and no
      upstream release binary is published for the app stack.
    EOS
  end

  test do
    assert_match "adsb-feeder-image #{version}", shell_output("#{bin}/adsb-feeder-image --version")
    assert_match "Usage: adsb-feeder-image", shell_output("#{bin}/adsb-feeder-image --help")
    assert_match "ok", shell_output("#{bin}/adsb-feeder-image --check")

    base = testpath/"base"
    output = shell_output("ADSB_FEEDER_IMAGE_BASE=#{base} #{bin}/adsb-feeder-image --prepare")
    assert_match base.to_s, output
    assert_path_exists base/"adsb-setup/app.py"
    assert_path_exists base/"adsb-setup/utils/paths.py"
    assert_equal "#{version}\n", (base/"adsb.im.version").read
    assert_path_exists base/"app.adsb.feeder.image"
    env_file = base/"config/.env"
    assert_match(/^AF_WEBPORT=18103$/, env_file.read)
    assert_match(/^_ADSBIM_BASE_VERSION=#{version}$/, env_file.read)
    assert_match(%r{^ULTRAFEEDER_CONTAINER=ghcr\.io/sdr-enthusiasts/docker-adsb-ultrafeeder:}, env_file.read)
    assert_equal "600", (env_file.stat.mode & 0777).to_s(8)
    app_text = (base/"adsb-setup/app.py").read
    assert_match 'host=os.environ.get("ADSBIM_HOST", "127.0.0.1")', app_text
    assert_match "port=int(os.environ.get(\"ADSBIM_PORT\") or " \
                 'self._d.env_by_tags("webport").valueint)', app_text

    # Existing operator config is preserved across a re-sync and the
    # generated auth-secret file is not clobbered.
    (base/"config/.env").atomic_write("CUSTOM_OPERATOR_SETTING=keep\n")
    (base/"config/config.json").atomic_write("{\"secret\":\"keep\"}\n")
    shell_output("ADSB_FEEDER_IMAGE_BASE=#{base} #{bin}/adsb-feeder-image --prepare")
    assert_equal "CUSTOM_OPERATOR_SETTING=keep\n", (base/"config/.env").read
    assert_equal "{\"secret\":\"keep\"}\n", (base/"config/config.json").read
  end
end
