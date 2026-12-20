class Owntone < Formula
  desc "Music server for AirPlay, DAAP, Spotify, internet radio and MPD clients"
  homepage "https://github.com/owntone/owntone-server"
  url "https://github.com/owntone/owntone-server/releases/download/29.4/owntone-29.4.tar.xz"
  sha256 "124f22ede1ab6c5ee256feb4b3a75443e1c15e447829632befe309db2a3bed8c"
  license "GPL-2.0-or-later"
  revision 1

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "pkgconf" => :build
  depends_on "avahi"
  depends_on "confuse"
  depends_on "curl"
  # Debian 13 trixie (the standalone LXC base) ships ffmpeg 7.1
  # (libavcodec61/libavformat61/libavutil59/libavfilter10/libswscale8/
  # libswresample5). Build against the matching Homebrew ffmpeg@7 so the
  # standalone binary's DT_NEEDED sonames match the container runtime
  # packages; owntone 29.4's configure checks support ffmpeg 7
  # (USE_AVCODEC_GET_SUPPORTED_CONFIG guards the newer API).
  depends_on "ffmpeg@7"
  depends_on "json-c"
  depends_on "libevent"
  depends_on "libgcrypt"
  depends_on "libgpg-error"
  depends_on "libplist"
  depends_on "libsodium"
  depends_on "libunistring"
  depends_on "libwebsockets"
  depends_on "libxml2"
  depends_on :linux
  depends_on "protobuf-c"
  depends_on "sqlite"
  depends_on "util-linux"
  depends_on "zlib-ng-compat"

  deny_network_access!

  def install
    # Upstream publishes only source tarballs (the official container
    # image and distro packages are built separately), so build the
    # pinned 29.4 release tarball. The release tarball ships generated
    # configure/parser sources, so no autotools run is needed.
    #
    # Local audio outputs (ALSA/PulseAudio/PipeWire) are explicitly
    # disabled: this is a headless media/AirPlay/DAAP/streaming server
    # and keeping them off avoids optional auto-detection pulling
    # undeclared keg dependencies. Chromecast stays at upstream's
    # default off; Spotify, LastFM, MPD, the web interface and AirPlay
    # (with the declared Avahi/libwebsockets/protobuf-c deps) stay on.
    system "./configure", "--disable-silent-rules",
           "--sysconfdir=#{etc}",
           "--localstatedir=#{var}",
           "--sbindir=#{bin}",
           "--disable-install_conf_file",
           "--disable-install_systemd",
           "--disable-install_user",
           "--with-avahi",
           "--without-alsa",
           "--without-pulseaudio",
           "--without-pipewire",
           *std_configure_args
    system "make", "-j#{ENV.make_jobs}"
    system "make", "install"

    # Move the upstream server binary beside the launcher; bin/owntone is
    # the self-locating launcher symlink (so `brew linkage` still scans
    # the real ELF).
    libexec.mkpath
    (bin/"owntone").rename(libexec/"owntone.real")

    # Start from the upstream template (preserves its documented
    # configuration sections/defaults) and make the safe Homebrew/LXC
    # defaults explicit: loopback-only bind on the tap registry port
    # 18104 (upstream default binds all interfaces on 3689), state,
    # database, cache, log and music directory under var/owntone, and
    # uid "nobody" (the code only drops privileges when started as root;
    # a non-root brew service resolves the user and runs as itself).
    var_root = (var/"owntone").to_s
    sample = (buildpath/"owntone.conf.in").read
    sample.gsub!("@OWNTONE_USER@", "nobody")
    sample.gsub!("@localstatedir@", var_root)
    sample.gsub!("@PACKAGE@", "owntone")
    sample.sub!(/^([ \t]*)uid = "nobody"$/) do
      indent = Regexp.last_match(1)
      [
        "#{indent}uid = \"nobody\"",
        "#{indent}# Editable state/database/cache/log paths (created on install).",
        "#{indent}db_path = \"#{var_root}/songs3.db\"",
        "#{indent}cache_dir = \"#{var_root}/cache\"",
        "#{indent}# Loopback by default (tap registry port 18104 below). Change to",
        "#{indent}# \"::\" or a LAN address only behind your own TLS reverse proxy.",
        "#{indent}bind_address = \"127.0.0.1\"",
      ].join("\n")
    end
    sample.sub!(/^([ \t]*)logfile = .*$/, "\\1logfile = \"#{var_root}/owntone.log\"")
    sample.sub!(/^([ \t]*)port = 3689$/, "\\1port = 18104")
    sample.sub!(%r{^([ \t]*)directories = \{ "/srv/music" \}$},
                "\\1directories = { \"#{var_root}/music\" }")
    sample = <<~CONF + sample
      # OwnTone #{version} sample configuration (Homebrew tap, password-free).
      #
      # The launcher seeds the editable copy at #{var_root}/owntone.conf on
      # first run when it does not exist and never overwrites it afterwards.
      # This packaged sample is the pristine reference for resets. Web UI,
      # DAAP/API and streaming listen on 127.0.0.1:18104 by default
      # (upstream defaults to all interfaces on 3689). The service also
      # listens on loopback for the live web UI websocket (upstream default
      # 3688) and MPD clients (upstream default 6600); set their ports to 0
      # to disable them. For LAN/public use change bind_address/port here,
      # set a strong admin_password (the installer generates one in the LXC;
      # use `openssl rand -hex 32` for the brew service), restrict
      # trusted_networks, and front the plain-HTTP bind with your own TLS
      # reverse proxy.
    CONF
    (pkgshare/"owntone.conf").write sample
    (var/"owntone").mkpath

    # Self-locating launcher (bin/owntone -> libexec/owntone). It seeds the
    # editable config on first run from the pkgshare sample, lets the
    # standalone relocation substitute __OWNTONE_VAR_TOKEN__ with the
    # package/operator var root, and passes the packaged web root and
    # sqlite extension explicitly (`-w`/`-s`) because the compiled DATADIR/
    # PKGLIBDIR paths point at the Homebrew build Cellar. An explicit `-c`
    # anywhere in argv wins and is also the path checked for seeding;
    # `-v`/`--version` and `-h`/`--help` are answered before any config
    # write so they never seed a file.
    (libexec/"owntone").write <<~'EOS'
      #!/usr/bin/env bash
      # owntone __OWNTONE_VERSION__ launcher: seed the editable config on
      # first run, then exec the server. (Sentinel strings keep this heredoc
      # body literal; paths are substituted below.)
      set -euo pipefail
      OWNTONE_VERSION="__OWNTONE_VERSION__"
      OWNTONE_REAL_BIN="__OWNTONE_LIBEXEC__/owntone.real"
      OWNTONE_SAMPLE="__OWNTONE_PKG_SHARE__/owntone.conf"
      OWNTONE_PKG_SHARE="__OWNTONE_PKG_SHARE__"
      OWNTONE_VAR_DEFAULT="__OWNTONE_VAR_ROOT__"
      OWNTONE_SQLITE_EXT="__OWNTONE_LIB__/owntone/owntone-sqlext.so"

      OWNTONE_VAR_ROOT="${OWNTONE_VAR:-$OWNTONE_VAR_DEFAULT}"
      OWNTONE_CONFIG="${OWNTONE_CONFIG:-$OWNTONE_VAR_ROOT/owntone.conf}"
      OWNTONE_WEBROOT="$OWNTONE_PKG_SHARE/htdocs"

      usage() {
        cat <<USAGE
      Usage: owntone [options]
        -c <file>       use <file> as the configuration file
        -f              run in foreground
        -P <file>       write PID to the specified file
        -d <number>     log level (0-5)
        -D <dom,...>    log domains
        -w <directory>  web root directory for static files
        -s <path>       sqlite extension path (owntone-sqlext.so)
        -v, --version   print version and exit
        -b <id>         ffid to broadcast
        --mdns-no-rsp|--mdns-no-daap|--mdns-no-cname|--mdns-no-web
      Environment:
        OWNTONE_CONFIG  editable config path (default: <var>/owntone.conf)
        OWNTONE_VAR     state/db/cache/log/music root (default: baked var or
                        the standalone package var/owntone)
      The launcher seeds the editable config from the packaged sample on
      first run when it does not exist and never overwrites an existing
      file. The default bind is loopback 127.0.0.1:18104.
      USAGE
      }

      # Portable in-place sed: same-directory temp file, works with GNU and
      # BSD sed and never follows a symlinked target.
      owntone_sed_inplace() {
        local _file="$1"
        shift
        local _tmp
        _tmp="$(mktemp "$(dirname -- "$_file")/.owntone-sed.XXXXXX")"
        if ! sed "$@" "$_file" >"$_tmp"; then
          rm -f -- "$_tmp"
          return 1
        fi
        chmod --reference="$_file" "$_tmp" 2>/dev/null || chmod "$(stat -f %Lp "$_file" 2>/dev/null || stat -c %a "$_file")" "$_tmp"
        mv -f -- "$_tmp" "$_file"
      }

      case "${1:-}" in
        -h | --help)
          usage
          exit 0
          ;;
        *)
          ;;
      esac

      # Scan argv before any config write: the last -c operand selects the
      # effective config; -v/--version is handled during upstream option
      # parsing and exits without reading any config. -c consumes its
      # operand so a version-looking filename is not treated as an option.
      OWNTONE_HAS_CONFIG=0
      OWNTONE_EFFECTIVE_CONFIG="$OWNTONE_CONFIG"
      OWNTONE_EXPECT_CFG=0
      for OWNTONE_ARG in "$@"; do
        if [[ "$OWNTONE_EXPECT_CFG" -eq 1 ]]; then
          OWNTONE_EFFECTIVE_CONFIG="$OWNTONE_ARG"
          OWNTONE_HAS_CONFIG=1
          OWNTONE_EXPECT_CFG=0
          continue
        fi
        case "$OWNTONE_ARG" in
          --)
            break
            ;;
          -c)
            OWNTONE_EXPECT_CFG=1
            ;;
          -v | --version)
            printf 'owntone %s (upstream owntone/owntone-server %s)\n' \
              "$OWNTONE_VERSION" "$OWNTONE_VERSION"
            exit 0
            ;;
          *)
            ;;
        esac
      done

      if [[ ! -x "$OWNTONE_REAL_BIN" ]]; then
        echo "owntone: error: server binary not found at $OWNTONE_REAL_BIN" >&2
        exit 1
      fi

      # Seed the editable config on first run only; a pre-existing file is
      # never overwritten (operator edits persist across upgrades). Atomic
      # tempfile + mv -n keeps a concurrent first launch from racing a
      # half-written config.
      mkdir -p -- "$(dirname -- "$OWNTONE_EFFECTIVE_CONFIG")"
      if [[ ! -e "$OWNTONE_EFFECTIVE_CONFIG" ]]; then
        if [[ ! -r "$OWNTONE_SAMPLE" ]]; then
          echo "owntone: error: packaged sample config not found at $OWNTONE_SAMPLE" >&2
          exit 1
        fi
        umask 077
        OWNTONE_SEED_TMP="$(mktemp "${OWNTONE_EFFECTIVE_CONFIG}.tmp.XXXXXX")"
        trap 'rm -f -- "$OWNTONE_SEED_TMP"' EXIT
        cp -- "$OWNTONE_SAMPLE" "$OWNTONE_SEED_TMP"
        # Standalone relocation rewrites the baked var root in the sample
        # to __OWNTONE_VAR_TOKEN__; substitute the effective var root (the
        # operator's OWNTONE_VAR or the package-relative default) here so
        # keg and standalone layouts share the same seed path.
        if grep -q -- "__OWNTONE_VAR_TOKEN__" "$OWNTONE_SEED_TMP"; then
          OWNTONE_ESCAPED_VAR="$(printf '%s' "$OWNTONE_VAR_ROOT" | sed 's/[&|\\]/\\&/g')"
          owntone_sed_inplace "$OWNTONE_SEED_TMP" "s|__OWNTONE_VAR_TOKEN__|$OWNTONE_ESCAPED_VAR|g"
          if grep -q -- "__OWNTONE_VAR_TOKEN__" "$OWNTONE_SEED_TMP"; then
            echo "owntone: error: failed to relocate the seeded config var paths" >&2
            exit 1
          fi
        fi
        chmod 600 "$OWNTONE_SEED_TMP"
        if ! mv -n -- "$OWNTONE_SEED_TMP" "$OWNTONE_EFFECTIVE_CONFIG"; then
          echo "owntone: error: could not create the config at $OWNTONE_EFFECTIVE_CONFIG" >&2
          exit 1
        fi
        trap - EXIT
        echo "owntone: seeded $OWNTONE_EFFECTIVE_CONFIG (mode 600)" >&2
      fi

      OWNTONE_EXEC_ARGS=(-w "$OWNTONE_WEBROOT" -s "$OWNTONE_SQLITE_EXT")
      if [[ "$OWNTONE_HAS_CONFIG" -eq 0 ]]; then
        OWNTONE_EXEC_ARGS+=(-c "$OWNTONE_EFFECTIVE_CONFIG")
      fi
      exec "$OWNTONE_REAL_BIN" "${OWNTONE_EXEC_ARGS[@]}" "$@"
    EOS

    launcher_path = libexec/"owntone"
    launcher_text = launcher_path.read
                                 .gsub("__OWNTONE_VERSION__", version.to_s)
                                 .gsub("__OWNTONE_LIBEXEC__", libexec.to_s)
                                 .gsub("__OWNTONE_PKG_SHARE__", pkgshare.to_s)
                                 .gsub("__OWNTONE_VAR_ROOT__", var_root)
                                 .gsub("__OWNTONE_LIB__", lib.to_s)
    File.binwrite launcher_path, launcher_text
    launcher_path.chmod 0755
    bin.install_symlink libexec/"owntone"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      builder: "./configure --with-avahi --without-alsa --without-pulseaudio " \
               "--without-pipewire --disable-install_conf_file " \
               "--disable-install_systemd --disable-install_user && make install",
      config:  "var/owntone/owntone.conf seeded by the launcher on first run " \
               "(loopback 127.0.0.1:18104, state/db/cache/log/music under " \
               "var/owntone); pkgshare/owntone.conf is the pristine sample",
    )
  end

  # Create the writable state/music/log directories on install, including
  # bottle pours. The launcher seeds var/owntone/owntone.conf on first run.
  post_install_steps do
    mkdir_p "owntone", base: :var
    mkdir_p "owntone/music", base: :var
    mkdir_p "owntone/cache", base: :var
    mkdir_p "log", base: :var
  end

  def caveats
    <<~EOS
      OwnTone (#{version}, formerly forked-daapd) is a media server that
      streams local music, internet radio and Spotify to AirPlay 1/2 and
      web players and serves DAAP/RSP/MPD/JSON API clients. It is built
      from the pinned 29.4 source tarball (upstream publishes source only)
      against Homebrew ffmpeg@7. Local audio outputs (ALSA/PulseAudio/
      PipeWire) are deliberately disabled in this headless build, and
      Chromecast is left at upstream's default off; Spotify, LastFM, MPD,
      AirPlay and the player web UI are enabled. Avahi mdns needs a
      running avahi-daemon on the host for AirPlay/DAAP discovery on a
      LAN; without it the loopback web/API/streaming server still runs.

      The brew service binds 127.0.0.1:18104 (tap port registry; upstream
      defaults to all interfaces on 3689) and logs under
      #{var}/owntone/owntone.log. The editable configuration lives at:
        #{var}/owntone/owntone.conf
      It is seeded with mode 600 on first start from the pristine sample at
      #{pkgshare}/owntone.conf, persists across upgrades, and is never
      overwritten. State (songs3.db, cache/) and the indexed music library
      live under #{var}/owntone; add your audio under
      #{var}/owntone/music or edit `library { directories = { ... } }` in
      the config and restart. The sample also leaves upstream's live web
      UI websocket (websocket_port, loopback 3688) and MPD port (6600,
      loopback) enabled; set either to 0 in the config to disable it. For
      LAN/public use, change `bind_address`/`port` in the config, set a
      strong `general { admin_password = "..." }` (`openssl rand -hex 32`),
      restrict `trusted_networks` so only your proxy is trusted, and front
      the plain-HTTP listener with your own TLS reverse proxy; do not
      expose it raw to the internet.

      The sample's `uid = "nobody"` is used by upstream only to drop
      privileges when started as root; the normal non-sudo `brew services`
      user runs as itself. When launching as root (e.g. a container), set
      `uid` to a user that can read the config/music and write
      #{var}/owntone. Spotify playback requires a Premium account and uses
      the interactive login URL shown in the web interface; Chromecast is
      not enabled in this build. Upstream is licensed GPL-2.0-or-later.

      `brew uninstall owntone` does not delete #{var}/owntone; remove it
      manually to reclaim the library database/cache.
    EOS
  end

  service do
    run [opt_bin/"owntone", "-f"]
    keep_alive true
    working_dir var/"owntone"
    environment_variables OWNTONE_VAR:    (var/"owntone").to_s,
                          OWNTONE_CONFIG: (var/"owntone/owntone.conf").to_s
    log_path var/"log/owntone.log"
    error_log_path var/"log/owntone.log"
  end

  test do
    assert_path_exists bin/"owntone"
    assert_predicate bin/"owntone", :executable?
    assert_path_exists libexec/"owntone.real"
    assert_path_exists pkgshare/"owntone.conf"
    assert_path_exists pkgshare/"htdocs/index.html"
    assert_path_exists lib/"owntone/owntone-sqlext.so"

    assert_match "owntone #{version}", shell_output("#{bin}/owntone --version")
    assert_match "owntone #{version}", shell_output("#{bin}/owntone -v")
    help_out = shell_output("#{bin}/owntone --help")
    assert_match "Usage: owntone", help_out

    sample_text = (pkgshare/"owntone.conf").read
    assert_match(/bind_address = "127\.0\.0\.1"/, sample_text)
    assert_match(/^\s*port = 18104$/, sample_text)
    assert_match(%r{db_path = "#{var}/owntone/songs3\.db"}, sample_text)
    assert_match(%r{directories = \{ "#{var}/owntone/music" \}}, sample_text)
    assert_match(/uid = "nobody"/, sample_text)

    # Version queries must not seed a config file.
    fresh_config = testpath/"fresh/owntone.conf"
    ENV["OWNTONE_CONFIG"] = fresh_config.to_s
    ENV["OWNTONE_VAR"] = (testpath/"var").to_s
    assert_match "owntone #{version}", shell_output("#{bin}/owntone --version")
    refute_path_exists fresh_config
    assert_match "Usage: owntone", shell_output("#{bin}/owntone --help")
    refute_path_exists fresh_config

    if OS.linux?
      ldd_out = shell_output("ldd #{libexec}/owntone.real 2>&1")
      refute_match(/not found/, ldd_out)
    end

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
