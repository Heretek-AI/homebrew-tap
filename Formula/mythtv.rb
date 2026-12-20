class Mythtv < Formula
  desc "Open source digital video recorder (headless backend, setup and services API)"
  homepage "https://github.com/MythTV/mythtv"
  url "https://github.com/MythTV/mythtv/archive/refs/tags/v36.0.tar.gz"
  sha256 "0ff71418a9754e66edfba1eab6796aa62f2f773990840d85cc2f76f93273ca99"
  license "GPL-2.0-only"
  revision 1

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned v36.0 source tarball:
  # MythTV is a large C++/Qt DVR suite whose upstream canonical
  # distribution is source code (mythtv.org "git clone"/tarballs and the
  # Ubuntu packaging PPA); GitHub publishes no release assets for v36.0
  # (the tag carries no assets and there is no GitHub release object).
  # This formula mirrors the upstream CMake superbuild from the pinned
  # v36.0 tarball, but builds only the headless BACKEND-side programs
  # (mythbackend, mythtv-setup, mythfilldatabase, mythmetadatalookup,
  # mythexternrecorder, mythfilerecorder, plus the embedded-FFmpeg
  # mythffmpeg/mythffprobe tools): -DENABLE_FRONTEND=OFF omits
  # the Qt Widgets/OpenGL desktop frontend (mythfrontend), and
  # -DMYTH_BUILD_PLUGINS=OFF omits mythplugins (MythMusic, MythNews,
  # MythWeb, etc.), Python/Perl/PHP bindings, BD-J/Java and QtWebEngine.
  # Hardware video decode/encode paths (VAAPI/VDPAU/NVDEC), desktop
  # audio/display backends (ALSA/PulseAudio/JACK/OSS/X11/Wayland/DRM)
  # and Vulkan rendering (ENABLE_VULKAN=OFF; Qt6's link interface still
  # pulls Vulkan::Vulkan, declared as vulkan-loader) are disabled for
  # this headless build: the backend records and streams transport
  # streams through its embedded FFmpeg and the MythTV services API,
  # and tuner hardware is configured after install.
  # The embedded FFmpeg and MariaDB connector sources in the tarball are
  # built offline (no FetchContent downloads); system libraries declared
  # below supply the remaining build/runtime dependencies.
  #
  # The tarball was exported by git archive, but upstream's
  # cmake/SourceVersion.cmake crashes on a git-less tree when
  # `git describe` fails and no branch is recorded (MYTHTV_SOURCE_BRANCH
  # becomes empty and mythtv/CMakeLists.txt rejects it). install writes
  # mythtv/DESCRIBE with SOURCE_VERSION and BRANCH before configuring,
  # which SourceVersion.cmake reads ahead of git, so the build never
  # shells out to git for version metadata.
  #
  # Upstream's `-DENABLE_FRONTEND=OFF` omits cmake/Frontend.cmake from
  # libmythtv, but the backend-side target sources still reference
  # symbols defined only there (PlayerContext, MythFile wrappers,
  # NetStream, MythVideoProfileItem, TextSubtitleParser), so the helper
  # programs fail to link. install patches the subproject to compile the
  # Frontend.cmake library sources into libmythtv while keeping the
  # frontend programs disabled, and forces BUILD_TESTING=OFF in the
  # subproject (the superbuild's CMDLINE_ARGS does not forward the
  # option through include(CTest)).
  #
  # MySQL/MariaDB is external and not bundled: the operator supplies a
  # server and credentials in config.xml (seeded under etc from the
  # pkgshare sample on first install only, mode 0600, never overwritten
  # on upgrade). The backend initializes the mythconverg schema on its
  # first start (or via mythtv-setup) and requires the MySQL time-zone
  # tables (mysql_tzinfo_to_sql). No tuner hardware, XMLTV grabbers,
  # recording storage, TLS terminator or web frontend is bundled.
  #
  # The Homebrew service binds loopback 127.0.0.1:18146 (the tap port
  # registry port for the HTTP status/services API) and the companion
  # Myth protocol listener on loopback 18147 through the self-locating
  # `mythbackend` launcher's session overrides (upstream defaults bind
  # all interfaces on 6543/6544; override with MYTHTV_HOST/MYTHTV_PORT/
  # MYTHTV_PROTOCOL_PORT). The window between the upstream default and
  # this tap's loopback bind is documented in caveats along with the
  # TLS reverse-proxy requirement for public exposure.
  depends_on "cmake" => :build
  depends_on "nasm" => :build
  depends_on "ninja" => :build
  depends_on "patchelf" => :build
  depends_on "pkgconf" => :build
  # Build-only: mythtv/programs/scripts/CMakeLists.txt invokes
  # ${Python3_EXECUTABLE} python_pathfix.py for each installed helper
  # script even when ENABLE_BINDINGS_PYTHON=OFF, but only finds Python3
  # when bindings are enabled; passing the keg's interpreter explicitly
  # keeps the shebang fixup step working without the bindings.
  depends_on "python@3.13" => :build
  depends_on "aom"
  depends_on "bzip2"
  depends_on "dav1d"
  depends_on "exiv2"
  depends_on "fontconfig"
  depends_on "freetype"
  depends_on "gnutls"
  depends_on "lame"
  depends_on "libass"
  depends_on "libbluray"
  depends_on "libsamplerate"
  depends_on "libudfread"
  depends_on "libxml2"
  depends_on "libzip"
  depends_on :linux
  depends_on "mariadb-connector-c"
  depends_on "mesa"
  depends_on "openssl@4"
  depends_on "qt-mariadb"
  depends_on "qtbase"
  depends_on "sound-touch"
  depends_on "systemd"
  depends_on "taglib"
  depends_on "vulkan-loader"
  depends_on "x264"
  depends_on "x265"
  depends_on "xz"
  depends_on "zlib-ng-compat"

  BACKEND_COMMANDS = %w[
    mythbackend
    mythtv-setup
    mythfilldatabase
    mythmetadatalookup
    mythexternrecorder
    mythfilerecorder
    mythffmpeg
    mythffprobe
  ].freeze

  def append_rpath(path, entries)
    current = Utils.safe_popen_read("patchelf", "--print-rpath", path.to_s).strip
    parts = current.empty? ? [] : current.split(":")
    entries.each { |entry| parts << entry unless parts.include?(entry) }
    system "patchelf", "--set-rpath", parts.join(":"), path.to_s
  end

  def install
    # SourceVersion.cmake reads this before git (see header comment):
    # a git-less tarball otherwise leaves MYTHTV_SOURCE_BRANCH empty.
    (buildpath/"mythtv/DESCRIBE").write <<~DESCRIBE
      SOURCE_VERSION="v#{version}"
      BRANCH=" (fixes/36)"
    DESCRIBE

    # MythTV's SetSearchPaths.cmake appends the install prefix to a CMake
    # PKG_CONFIG_PATH cache variable and UpdatePkgConfig.cmake exports only
    # that list, discarding Homebrew's dependency pkgconfig paths during the
    # embedded FFmpeg configure (gnutls etc. then fail pkg-config probes).
    # Seed the cache variable with the dependency pkgconfig directories.
    dep_pkg_config_dirs = %w[
      aom bzip2 dav1d exiv2 fontconfig freetype gnutls lame libass libbluray
      libsamplerate libudfread libxml2 libzip mariadb-connector-c mesa
      openssl@4 qtbase sound-touch taglib vulkan-loader x264 x265 xz
      zlib-ng-compat
    ].map { |dep| (formula_opt_lib(dep)/"pkgconfig").to_s }.select { |dir| File.directory?(dir) }
    pkg_config_dirs = [ENV["PKG_CONFIG_PATH"].to_s.split(":"), dep_pkg_config_dirs]
                      .flatten.reject(&:empty?).uniq
    ENV["PKG_CONFIG_PATH"] = pkg_config_dirs.join(":")

    # Upstream declares update_version_h ALL without wiring mythbase to it,
    # so parallel Ninja builds can compile mythversion.cpp before version.sh
    # generates version.h. Make the dependency explicit.
    inreplace "mythtv/libs/libmythbase/CMakeLists.txt",
              "  BYPRODUCTS version.h)",
              "  BYPRODUCTS version.h)\nadd_dependencies(mythbase update_version_h)"

    # MythTV's embedded FFmpeg superbuild passes CMAKE_C_COMPILER /
    # CMAKE_CXX_COMPILER to FFmpeg configure --cc/--cxx, which embeds
    # Homebrew's superenv shim paths in FFMPEG_CONFIGURATION inside
    # libmythav* / libmythsw*. Pass compiler basenames instead so superenv
    # shims still resolve via PATH without recording shim paths in ELFs.
    inreplace "cmake/embeddedlibs/FindOrBuildFFmpeg.cmake",
              "      \"--cc=${CMAKE_C_COMPILER}\"\n      \"--cxx=${CMAKE_CXX_COMPILER}\")",
              "      \"--cc=#{File.basename(ENV.cc)}\"\n      \"--cxx=#{File.basename(ENV.cxx)}\")"

    # The superbuild's CMDLINE_ARGS does not forward BUILD_TESTING to the
    # mythtv subproject (include(CTest) recreates the option as ON), so
    # disable the upstream test executables explicitly before configuring.
    inreplace "mythtv/CMakeLists.txt", "include(CTest)",
              "set(BUILD_TESTING OFF CACHE BOOL \"disable upstream tests\" FORCE)\ninclude(CTest)"

    # ENABLE_FRONTEND=OFF leaves libmythtv missing Frontend.cmake symbols
    # that the backend helper programs link against (see header comment):
    # compile those library sources for backend builds too while keeping
    # the frontend programs disabled.
    inreplace "mythtv/libs/libmythtv/CMakeLists.txt",
              "  if(ENABLE_FRONTEND)\n    include(cmake/Frontend.cmake)\n  endif()",
              "  if(ENABLE_FRONTEND OR ENABLE_BACKEND)\n    include(cmake/Frontend.cmake)\n  endif()"
    inreplace "mythtv/libs/libmythtv/cmake/Frontend.cmake",
              "if(NOT ENABLE_FRONTEND)\n  return()\nendif()\n\n", ""
    # Qt's imported target adds the Homebrew prefix include directory as an
    # early system include; any other ffmpeg headers present in the build
    # prefix would otherwise shadow MythTV's embedded FFmpeg headers. Put
    # the embedded libraries' install include directory first on Linux too
    # (upstream only does this for BSD/Darwin).
    inreplace "mythtv/CMakeLists.txt",
              "if(CMAKE_SYSTEM_NAME MATCHES \"BSD\" OR CMAKE_SYSTEM_NAME STREQUAL \"Darwin\")\n  " \
              "include_directories(BEFORE ${CMAKE_INSTALL_FULL_INCLUDEDIR})\n  " \
              "include_directories(BEFORE ${CMAKE_INSTALL_FULL_INCLUDEDIR}/mythtv)\n" \
              "endif()",
              "include_directories(BEFORE ${CMAKE_INSTALL_FULL_INCLUDEDIR})\n" \
              "include_directories(BEFORE ${CMAKE_INSTALL_FULL_INCLUDEDIR}/mythtv)"

    qt_prefix = formula_opt_prefix("qtbase")
    mariadb_prefix = formula_opt_prefix("mariadb-connector-c")
    ff_user_opts = %w[
      --disable-alsa --disable-sdl2 --disable-xlib --disable-libxcb
      --disable-libdrm --disable-v4l2-m2m --disable-vulkan
    ].join(" ")
    cmake_args = %W[
      -DCMAKE_BUILD_TYPE=Release
      -DCMAKE_INSTALL_LIBDIR=lib
      -DPKG_CONFIG_PATH=#{pkg_config_dirs.join(":")}
      -DPython3_EXECUTABLE=#{formula_opt_bin("python@3.13")}/python3.13
      -DQT_VERSION_MAJOR=6
      -DCMAKE_PREFIX_PATH=#{qt_prefix};#{mariadb_prefix};#{HOMEBREW_PREFIX}
      -DFF_USER_OPTS=#{ff_user_opts}
      -DMYTH_BUILD_PLUGINS=OFF
      -DENABLE_FRONTEND=OFF
      -DENABLE_BINDINGS_PYTHON=OFF
      -DENABLE_BINDINGS_PERL=OFF
      -DENABLE_BINDINGS_PHP=OFF
      -DENABLE_QTWEBENGINE=OFF
      -DENABLE_SDL2=OFF
      -DENABLE_BDJAVA=OFF
      -DENABLE_LTO=OFF
      -DENABLE_VALGRIND=OFF
      -DENABLE_VAAPI=OFF
      -DENABLE_VDPAU=OFF
      -DENABLE_NVDEC=OFF
      -DENABLE_X11=OFF
      -DENABLE_JOYSTICK_MENU=OFF
      -DENABLE_WAYLAND=OFF
      -DENABLE_DRM=OFF
      -DENABLE_VULKAN=OFF
      -DENABLE_AUDIO_ALSA=OFF
      -DENABLE_AUDIO_PULSE=OFF
      -DENABLE_AUDIO_PULSEOUTPUT=OFF
      -DENABLE_AUDIO_JACK=OFF
      -DENABLE_AUDIO_OSS=OFF
      -DENABLE_ALSA=OFF
      -DENABLE_LIBCEC=OFF
      -DENABLE_LIBDNS_SD=OFF
    ]
    system "cmake", "-S", ".", "-B", "build", "-G", "Ninja", *cmake_args, *std_cmake_args
    system "cmake", "--build", "build"
    system "cmake", "--install", "build"

    # Keep the compiled ELFs under libexec/mythtv/bin and install
    # self-locating launchers in bin/. The launchers derive the keg (or
    # standalone package) root from their own resolved path, export
    # MYTHTVDIR so the compiled RUNPREFIX never points at the build
    # machine, and only the config/var defaults carry Homebrew paths
    # (relocated by pkg/build-standalone.sh for the standalone package).
    real_bin = libexec/"mythtv/bin"
    real_bin.mkpath
    BACKEND_COMMANDS.each do |cmd|
      odie "MythTV build did not produce bin/#{cmd}" unless (bin/cmd).exist?

      real_bin.install bin/cmd
    end

    (bin/"mythbackend").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the mythtv Homebrew formula. Do not edit.
      set -euo pipefail
      MYTHTV_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"
      MYTHTV_CONFDIR_DEFAULT="__MYTHTV_CONFDIR__"
      MYTHTV_VAR_DEFAULT="__MYTHTV_VAR__"
      MYTHTV_HOST="${MYTHTV_HOST:-127.0.0.1}"
      MYTHTV_PORT="${MYTHTV_PORT:-18146}"
      MYTHTV_PROTOCOL_PORT="${MYTHTV_PROTOCOL_PORT:-18147}"
      MYTHTV_MASTER_NAME="${MYTHTV_MASTER_NAME:-$(hostname)}"
      MYTHTV_LISTEN_ALL=0
      case "$MYTHTV_HOST" in
      0.0.0.0 | ::) MYTHTV_LISTEN_ALL=1 ;;
      *) ;;
      esac
      export MYTHTVDIR="${MYTHTVDIR:-$MYTHTV_ROOT}"
      export MYTHCONFDIR="${MYTHCONFDIR:-$MYTHTV_CONFDIR_DEFAULT}"
      export MYTHTV_VAR="${MYTHTV_VAR:-$MYTHTV_VAR_DEFAULT}"
      exec "$MYTHTV_ROOT/libexec/mythtv/bin/mythbackend" --noupnp \
        -O "ListenOnAllIps=${MYTHTV_LISTEN_ALL}" \
        -O "AllowLinkLocal=0" \
        -O "IPv6Support=0" \
        -O "BackendServerIP=${MYTHTV_HOST}" \
        -O "BackendServerIP6=::1" \
        -O "BackendStatusPort=${MYTHTV_PORT}" \
        -O "BackendServerPort=${MYTHTV_PROTOCOL_PORT}" \
        -O "MasterServerName=${MYTHTV_MASTER_NAME}" \
        "$@"
    EOS
    (bin/"mythbackend").chmod 0755

    (BACKEND_COMMANDS - ["mythbackend"]).each do |cmd|
      (bin/cmd).write <<~EOS
        #!/usr/bin/env bash
        # Generated by the mythtv Homebrew formula. Do not edit.
        set -euo pipefail
        MYTHTV_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"
        MYTHTV_CONFDIR_DEFAULT="__MYTHTV_CONFDIR__"
        MYTHTV_VAR_DEFAULT="__MYTHTV_VAR__"
        export MYTHTVDIR="${MYTHTVDIR:-$MYTHTV_ROOT}"
        export MYTHCONFDIR="${MYTHCONFDIR:-$MYTHTV_CONFDIR_DEFAULT}"
        export MYTHTV_VAR="${MYTHTV_VAR:-$MYTHTV_VAR_DEFAULT}"
        exec "$MYTHTV_ROOT/libexec/mythtv/bin/#{cmd}" "$@"
      EOS
      (bin/cmd).chmod 0755
    end
    # Patch the __MYTHTV_*__ placeholders once, after writing both
    # templates, so the compiled-in Homebrew paths live on exactly the
    # two anchored assignment lines the standalone relocation rewrites.
    BACKEND_COMMANDS.each do |cmd|
      launcher = bin/cmd
      launcher.atomic_write launcher.read
                                    .gsub("__MYTHTV_CONFDIR__", (etc/"mythtv").to_s)
                                    .gsub("__MYTHTV_VAR__", (var/"mythtv").to_s)
      launcher.chmod 0755

      # The upstream RUNPATH ($ORIGIN:$ORIGIN/../lib:$ORIGIN/../lib64) is
      # relative to prefix/bin, where these ELFs were built. They now live
      # in libexec/mythtv/bin, so point them back at the keg lib dirs, and
      # give the embedded FFmpeg/dvdnav shared libraries $ORIGIN so they
      # resolve their sibling SONAMEs without an LD_LIBRARY_PATH.
      append_rpath real_bin/cmd, ["$ORIGIN", "$ORIGIN/../../../lib", "$ORIGIN/../../../lib64"]
    end
    ["lib", "lib64"].each do |libdir|
      dir = prefix/libdir
      next unless dir.directory?

      dir.glob("*.so*").each do |so|
        next if so.symlink? || so.directory?
        next if so.binread(4) != "\x7FELF".b

        append_rpath so, ["$ORIGIN"]
      end
    end

    # Pristine config sample (operator copies/edits the etc copy; the
    # Homebrew service reads etc/mythtv/config.xml via MYTHCONFDIR).
    config_xml = <<~XML
      <?xml version="1.0"?>
      <Configuration>
        <!--
          MythTV #{version} database configuration sample (operator-editable).
          Replace the CHANGE_ME values with your MySQL/MariaDB server details.
          The Homebrew service binds the HTTP status/services API to loopback
          127.0.0.1:18146 (tap port registry) and the Myth protocol port to
          loopback 18147 via its mythbackend launcher; front the HTTP port
          with your own TLS reverse proxy for remote use.
        -->
        <LocalHostName></LocalHostName>
        <Database>
          <PingHost>1</PingHost>
          <Host>127.0.0.1</Host>
          <UserName>mythtv</UserName>
          <Password>CHANGE_ME</Password>
          <DatabaseName>mythconverg</DatabaseName>
          <Port>3306</Port>
        </Database>
        <WakeOnLAN>
          <Enabled>0</Enabled>
          <SQLReconnectWaitTime>0</SQLReconnectWaitTime>
          <SQLConnectRetry>5</SQLConnectRetry>
          <Command>echo 'WOLsqlServerCommand not set'</Command>
        </WakeOnLAN>
      </Configuration>
    XML
    (pkgshare/"config.xml").write config_xml
    (etc/"mythtv").mkpath
    etc_config = etc/"mythtv/config.xml"
    unless etc_config.exist?
      etc_config.write config_xml
      etc_config.chmod 0600
    end
    (var/"mythtv").mkpath
    (var/"log").mkpath

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "qt6",
      builder: "cmake superbuild from pinned v36.0 tarball; headless backend (no frontend or plugins)",
      config:  "etc/mythtv/config.xml (MySQL/MariaDB credentials; loopback HTTP 18146, protocol 18147)",
    )
  end

  # Seed the editable config under etc on first install only. Upgrades
  # must never overwrite operator database credentials or host edits;
  # the pkgshare copy is the pristine reference for resets.
  post_install_steps do
    mkdir_p "mythtv", base: :var
    mkdir_p "log", base: :var
    unless_path_exists "mythtv/config.xml", base: :etc do
      mkdir_p "mythtv", base: :etc
      copy "share/mythtv/config.xml", "mythtv/config.xml", source_base: :prefix, target_base: :etc
      set_permissions "mythtv/config.xml", "0600", base: :etc, recursive: false
    end
  end

  def caveats
    <<~EOS
      This formula installs the MythTV #{version} HEADLESS backend suite
      (mythbackend, mythtv-setup, mythfilldatabase, mythmetadatalookup,
      mythexternrecorder, mythfilerecorder, plus the embedded-FFmpeg
      mythffmpeg/mythffprobe tools). The Qt desktop frontend
      (mythfrontend), mythplugins (including MythWeb), Python/Perl/PHP
      bindings, BD-J/Java, QtWebEngine and hardware video decode/encode
      backends (VAAPI/VDPAU/NVDEC) are not built. Tuner hardware and
      XMLTV grabbers are not bundled.

      MySQL/MariaDB is external and not bundled. The launchers export
      MYTHCONFDIR (default #{etc}/mythtv) so the backend reads config.xml
      from that directory; override MYTHCONFDIR to relocate the config.
      Edit the connection settings in:
        #{etc}/mythtv/config.xml
      (mode 0600; pristine sample at #{pkgshare}/config.xml; upgrades
      never overwrite the etc copy). Create the database and user
      first, and load the MySQL time-zone tables (the backend refuses to
      start without them):
        mysql_tzinfo_to_sql /usr/share/zoneinfo | mysql -u root mysql
        mysql -u root -e "CREATE DATABASE mythconverg CHARACTER SET utf8 COLLATE utf8_general_ci; CREATE USER 'mythtv'@'localhost' IDENTIFIED BY 'your-password'; GRANT ALL ON mythconverg.* TO 'mythtv'@'localhost';"
      On first start against an empty mythconverg database the backend
      initializes the current schema itself and requires either
      DBSchemaAutoUpgrade=1 in the database settings or interactive
      confirmation via mythtv-setup; run `mythtv-setup` (requires a
      display) or the backend's web setup app once to finish tuner and
      storage-group setup. The backend also needs a writable recording
      path configured in its Default storage group.

      The brew service starts `mythbackend` on loopback only:
      HTTP status/services API 127.0.0.1:18146 (the tap port registry
      port) and the Myth protocol listener on loopback 18147 (internal,
      not a tap-facing port), with UPnP disabled. Upstream defaults to
      ListenOnAllIps=1 on 0.0.0.0:6544 status and 0.0.0.0:6543 protocol;
      the launcher passes session overrides for the loopback bind (with
      AllowLinkLocal=0 and IPv6Support=0 so only 127.0.0.1 is used), so
      use MYTHTV_HOST/MYTHTV_PORT/MYTHTV_PROTOCOL_PORT in the service
      environment if you need a different bind, and mirror the same
      BackendStatusPort/BackendServerPort/BackendServerIP settings in
      the database for remote frontends. Check the API with:
        curl http://127.0.0.1:18146/Status/GetStatus
      Front the plain-HTTP loopback port with your own TLS reverse proxy
      before exposing it beyond loopback.

      Manage the service with:
        brew services start heretek-ai/tap/mythtv
      Logs go to #{var}/log/mythtv.log. The standalone package
      (pkg/packages.json) ships the same launchers and headless ELFs
      with $ORIGIN/../lib RPATHs; its host loader path must provide Qt6
      (Core, Gui, Widgets, Network, OpenGL, Sql + MySQL/MariaDB driver
      plugin, Xml, DBus, Test), libmariadb, taglib, libzip, libexiv2,
      libudfread, libbluray, libsamplerate, SoundTouch, lame, libass,
      libgnutls, libxml2, freetype/fontconfig, libcrypto, libvulkan and the
      FFmpeg codec libraries (x264/x265/aom/dav1d/lame/ass/libbluray/
      bzip2/liblzma/libz). No Qt libraries are bundled.
    EOS
  end

  service do
    run [opt_bin/"mythbackend"]
    keep_alive true
    working_dir var/"mythtv"
    environment_variables MYTHTV_HOST: "127.0.0.1",
                          MYTHTV_PORT: "18146",
                          MYTHCONFDIR: (etc/"mythtv").to_s
    log_path var/"log/mythtv.log"
    error_log_path var/"log/mythtv.log"
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula).
    BACKEND_COMMANDS.each do |cmd|
      assert_predicate bin/cmd, :executable?
      assert_path_exists libexec/"mythtv/bin/#{cmd}"
    end
    ldd_out = shell_output("ldd #{libexec}/mythtv/bin/mythbackend 2>&1")
    refute_match(/not found/, ldd_out)

    # 2. CLI behavior (no database/config required for --version/--help).
    version_out = shell_output("#{bin}/mythbackend --version 2>&1")
    assert_match(/MythTV/, version_out)
    assert_match("36", version_out)
    help_out = shell_output("#{bin}/mythbackend --help 2>&1")
    assert_match(/MythBackend/, help_out)
    setup_help = shell_output("#{bin}/mythtv-setup --help 2>&1")
    assert_match(/Mythtv-setup/, setup_help)

    # 3. Launcher/config wiring and sample.
    sample = (pkgshare/"config.xml").read
    assert_includes sample, "<DatabaseName>mythconverg</DatabaseName>"
    assert_includes sample, "<Host>127.0.0.1</Host>"
    assert_match "18146", caveats
    assert_match "18147", caveats
    assert_match "mysql_tzinfo_to_sql", caveats
    assert_match "MYTHCONFDIR", caveats
    service_unit = service.to_systemd_unit
    assert_match "18146", service_unit
    assert_match "MYTHCONFDIR", service_unit
  end
end
