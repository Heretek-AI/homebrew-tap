class YacReaderLibrary < Formula
  desc "Headless YACReader comic library server"
  homepage "https://github.com/YACReader/yacreader"
  url "https://github.com/YACReader/yacreader/archive/refs/tags/10.6.0.tar.gz"
  sha256 "7ec55bb41869de15ed5ef83856d8c8cefcd317691a27f3601fe0d050b77499e0"
  license "GPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    rebuild 1
    manifest_sha256 "b25f124571cdab41613c69ed258a24e24693588a2f9742cf7e5a691cde4548a6"
    sha256 x86_64_linux: "02b8dd9a7f6e3f7ef8f1109d8c727760b46d99310ba753a0234805479bbdbc93"
  end

  depends_on "cmake" => :build
  depends_on "pkgconf" => :build
  depends_on "qttools" => :build
  depends_on "libarchive"
  depends_on :linux
  depends_on "mesa"
  depends_on "poppler-qt6"
  depends_on "qt5compat"
  depends_on "qtbase"
  depends_on "qtimageformats"

  # Upstream's headless server is a first-class build target: INSTALL.md
  # ("To build only YACReaderLibraryServer (headless server):
  # cmake -DBUILD_SERVER_STANDALONE=ON") and the top-level CMakeLists.txt
  # gate it behind BUILD_SERVER_STANDALONE ("Server standalone install
  # (Linux only)"), which needs only Qt6 Core, Core5Compat, Gui,
  # LinguistTools, Network and Sql (no Widgets/Quick/Qml GUI stack) and
  # skips the YACReader and YACReaderLibrary GUI executables. Homebrew
  # core ships only a macOS cask for the desktop GUI apps, so the server
  # is built here from the pinned source tarball, mirroring upstream's
  # own docker/Dockerfile builder stage. The Linux-only declaration is
  # upstream's, not a tap invention: the standalone option is documented
  # Linux-only, the libarchive decompression backend fatals on
  # non-Linux, and the poppler PDF backend fatals on macOS
  # (cmake/PdfBackend.cmake).
  #
  # Backends are upstream's Linux defaults: libarchive for comic
  # archives (INSTALL.md: "the libarchive backend is recommended for
  # packaging") and poppler for PDF rendering. The 7zip backend is
  # deliberately not used: it downloads its sources via FetchContent at
  # configure time, which Homebrew's build forbids, and upstream only
  # needs the downloaded 7z.so for that backend. poppler-qt6 ships no
  # CMake config, so upstream's FindPopplerQt6 module resolves it via
  # pkg-config (hence the pkgconf build dependency).
  #
  # QtGui's WrapOpenGL dependency otherwise resolves to the host's
  # glvnd libGLX.so.0/libOpenGL.so.0 under /usr/lib, which
  # `brew linkage --test` flags as unwanted system libraries (the
  # brewed mesa ships libGL.so.1, with no glvnd split, and brewed
  # libQt6Gui already links that internally). Pointing FindOpenGL at
  # the brewed mesa libGL makes the link drop the unused GL DT_NEEDED
  # entries entirely (the server itself references no GL symbols).
  #
  # Homebrew splits Qt into qtbase/qt5compat/qttools/... kegs and
  # Qt6Config searches components with NO_DEFAULT_PATH anchored at the
  # qtbase prefix, so the sibling prefixes are passed explicitly via
  # QT_ADDITIONAL_PACKAGES_PREFIX_PATH; without it configure fails with
  # "Failed to find required Qt component Core5Compat".
  #
  # Runtime configuration: the server has no --host flag. It reads
  # [listener] host/port from YACReaderLibrary.ini in its settings
  # directory (QStandardPaths AppLocalDataLocation, which honours
  # XDG_DATA_HOME), defaulting to any-address port 8080 upstream. The
  # service block sets XDG_DATA_HOME=#{var}, so the live settings file
  # is var/YACReader/YACReaderLibrary/YACReaderLibrary.ini; a pristine
  # sample seeding host=127.0.0.1 port=18025 ships in pkgshare and
  # post_install_steps copies it there on first install only (never
  # overwriting an edited file). The --port CLI option is documented
  # upstream as temporary, so the service does not use it.
  #
  # Upstream's port probe (yacreader_http_server.cpp) falls back to a
  # random ephemeral port and writes it back into [listener] port when
  # the configured port is busy, silently stranding the documented
  # loopback URL/proxy until the INI is hand-edited. install patches
  # that fallback out: startup now returns before the HTTP listener is
  # created, the standalone main sees isRunning() == false and exits
  # 1, and the configured port stays in the INI so the next start
  # retries it. A free configured port is unaffected. The probe tests
  # the configured [listener] host (empty meaning any-address, exactly
  # as HttpListener binds), not the wildcard: an occupier on another
  # loopback address (e.g. 127.0.0.2) must not fail a free 127.0.0.1
  # bind.

  def install
    # Patch out upstream's random-port fallback (see the runtime
    # configuration note above): a busy configured port must fail
    # startup without rewriting [listener] port in the INI.
    port_conflict_fallback = [
      '        if (!testServer.listen(QHostAddress::Any, listenerSettings->value("port").toInt())) {',
      '            qDebug("Port is busy.");',
      "            // get random port",
      "            testServer.listen(QHostAddress::Any, 0);",
      '            listenerSettings->setValue("port", testServer.serverPort());',
      "        }",
    ].join("\n")
    port_conflict_fix = [
      '        QString host = listenerSettings->value("host").toString();',
      "        if (!testServer.listen(host.isEmpty() ? QHostAddress::Any : QHostAddress(host),",
      '                              listenerSettings->value("port").toInt())) {',
      '            qDebug("Port is busy.");',
      "            return;",
      "        }",
    ].join("\n")
    inreplace "YACReaderLibrary/server/yacreader_http_server.cpp",
              port_conflict_fallback, port_conflict_fix

    qt_prefixes = %w[qtbase qt5compat qttools qtdeclarative qtshadertools].map do |name|
      formula_opt_prefix(name).to_s
    end
    mesa_lib = "#{formula_opt_lib("mesa")}/libGL.so"
    args = [
      "-DBUILD_SERVER_STANDALONE=ON",
      "-DBUILD_TESTS=OFF",
      "-DDECOMPRESSION_BACKEND=libarchive",
      "-DPDF_BACKEND=poppler",
      "-DQT_ADDITIONAL_PACKAGES_PREFIX_PATH=#{qt_prefixes.join(";")}",
      "-DOPENGL_opengl_LIBRARY=#{mesa_lib}",
      "-DOPENGL_glx_LIBRARY=#{mesa_lib}",
      "-DOPENGL_gl_LIBRARY=#{mesa_lib}",
      "-DOPENGL_INCLUDE_DIR=#{formula_opt_include("mesa")}",
    ]
    system "cmake", "-S", ".", "-B", "build", *args, *std_cmake_args
    system "cmake", "--build", "build"
    system "cmake", "--install", "build"

    # Upstream installs a systemd *user* unit whose ExecStart hardcodes
    # /usr/bin/YACReaderLibraryServer; the brew service block below is
    # the service definition for this prefix, so drop the upstream unit.
    rm_r lib/"systemd" if (lib/"systemd").exist?

    # Pristine settings sample (see post_install_steps). Only the
    # [listener] group is seeded; the server fills in its remaining
    # defaults (thread counts, size limits, docroot path) on first
    # start, exactly as it does for a fresh user profile.
    (pkgshare/"YACReaderLibrary.ini").write <<~INI
      [listener]
      host=127.0.0.1
      port=18025
    INI

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "qt6",
      builder: "cmake BUILD_SERVER_STANDALONE=ON, libarchive + poppler backends (upstream INSTALL.md)",
      config:  "var/YACReader/YACReaderLibrary/YACReaderLibrary.ini via XDG_DATA_HOME=var (loopback 127.0.0.1:18025)",
    )
  end

  post_install_steps do
    mkdir_p "YACReader/YACReaderLibrary", base: :var
    unless_path_exists "YACReader/YACReaderLibrary/YACReaderLibrary.ini", base: :var do
      copy "share/yac-reader-library/YACReaderLibrary.ini",
           "YACReader/YACReaderLibrary/YACReaderLibrary.ini",
           source_base: :prefix, target_base: :var
    end
  end

  def caveats
    <<~EOS
      YACReaderLibraryServer is upstream's headless comic library
      server (REST API + bundled web UI). The brew service binds
      127.0.0.1:18025: upstream has no --host flag and defaults to
      any-address port 8080, so the loopback bind comes from the
      seeded [listener] section of the live settings file at
      #{var}/YACReader/YACReaderLibrary/YACReaderLibrary.ini
      (pristine sample: #{pkgshare}/YACReaderLibrary.ini; copied on
      first install only, never overwritten on upgrade). Edit host/port
      there to change the bind; the service sets XDG_DATA_HOME=#{var}
      so the server finds exactly that file. If the configured port
      is already occupied, startup fails without rewriting the
      configured port (upstream's random-port fallback is patched
      out); free the port and restart the service. Open the web UI at
      http://127.0.0.1:18025/webui/ (the root path redirects there).
      Front the service with your own TLS reverse proxy before exposing
      it beyond loopback.

      Create a library from a folder of comics (.cbz/.cbr/.pdf/...),
      then start (or restart) the service. The CLI must use the same
      XDG_DATA_HOME as the service, or the library registers in a
      different settings file and the service will not see it:
        export XDG_DATA_HOME="#{var}"
        #{bin}/YACReaderLibraryServer create-library "My Comics" "/path/to/comics"
        brew services start yac-reader-library
      Each library folder gains a .yacreaderlibrary/ subdirectory
      (SQLite database and generated covers). Refresh it after adding
      or removing files with:
        XDG_DATA_HOME="#{var}" #{bin}/YACReaderLibraryServer update-library "/path/to/comics"
      List registered libraries with `list-libraries` (same env).

      PDFs render through poppler and archives through libarchive
      (upstream's Linux defaults and the declared runtime
      dependencies); cover image formats such as WebP/TIFF come from
      the qtimageformats plugins. The upstream systemd user unit
      (which hardcodes /usr/bin/YACReaderLibraryServer) is not
      installed; use the brew service above.
    EOS
  end

  service do
    run [opt_bin/"YACReaderLibraryServer", "start"]
    keep_alive true
    working_dir var
    # AppLocalDataLocation ($XDG_DATA_HOME/YACReader/YACReaderLibrary)
    # is where the server reads YACReaderLibrary.ini, including the
    # seeded [listener] loopback bind; anchoring it at var keeps all
    # settings and logs under the Homebrew prefix instead of $HOME.
    environment_variables XDG_DATA_HOME: var
    log_path var/"log/yac-reader-library.log"
    error_log_path var/"log/yac-reader-library.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit (Linux-only formula)
    out = shell_output("ldd #{bin}/YACReaderLibraryServer 2>&1")
    refute_match(/not found/, out)

    # 2. CLI behaviour: --version/--help exit 0 without a display or
    # any library, and help names the persistent settings file.
    assert_predicate bin/"YACReaderLibraryServer", :executable?
    assert_match "YACReaderLibraryServer #{version}",
                 shell_output("#{bin}/YACReaderLibraryServer --version")
    help_out = shell_output("#{bin}/YACReaderLibraryServer --help 2>&1")
    assert_match "YACReaderLibrary.ini", help_out
    assert_match "create-library", help_out

    # 3. Standalone server install payload: web UI docroot under
    # share/yacreader (the compiled-in DATADIR location) plus the
    # pristine loopback settings sample in pkgshare.
    assert_path_exists prefix/"share/yacreader/server/docroot"
    assert_path_exists prefix/"share/yacreader/server/docroot/css/webui.css"
    sample = (pkgshare/"YACReaderLibrary.ini").read
    assert_includes sample, "host=127.0.0.1"
    assert_includes sample, "port=18025"

    # 4. Caveats/service wiring: loopback port, settings path and the
    # XDG_DATA_HOME-pinned create-library flow are documented, and the
    # generated unit carries the same XDG_DATA_HOME anchor.
    assert_match "18025", caveats
    assert_match "YACReaderLibrary.ini", caveats
    assert_match "create-library", caveats
    assert_match "XDG_DATA_HOME", caveats
    assert_match "without rewriting the", caveats
    assert_match "XDG_DATA_HOME", service.to_systemd_unit

    # 5. Library lifecycle smoke: create-library against an isolated
    # XDG_DATA_HOME registers a library (SQLite DB via the qtbase
    # QSQLITE driver) that list-libraries then reports.
    comics = testpath/"comics"
    comics.mkpath
    xdg_home = testpath/"xdg"
    create_out = shell_output(
      "XDG_DATA_HOME=#{xdg_home} #{bin}/YACReaderLibraryServer " \
      "create-library TestLib #{comics} 2>&1",
    )
    assert_match "Done!", create_out
    assert_path_exists comics/".yacreaderlibrary/library.ydb"
    list_out = shell_output(
      "XDG_DATA_HOME=#{xdg_home} #{bin}/YACReaderLibraryServer list-libraries 2>&1",
    )
    assert_match "TestLib", list_out

    # 6. Port-conflict regression: with the configured port already
    #    occupied, `start` must fail (exit 1, via the standalone main's
    #    isRunning check) without rewriting the configured [listener]
    #    port to upstream's random fallback port; once the port is
    #    free, the next start still binds the configured port. The
    #    port is allocated ephemerally (port 0) and that allocating
    #    socket kept as the occupier, so the test cannot collide with
    #    an installed service already listening on the packaged
    #    sample's 18025 (asserted separately in step 3 above); the
    #    isolated XDG_DATA_HOME alone would not isolate TCP ports.
    require "socket"

    conflict_xdg = testpath/"xdg-conflict"
    conflict_ini_dir = conflict_xdg/"YACReader/YACReaderLibrary"
    conflict_ini_dir.mkpath
    conflict_ini = conflict_ini_dir/"YACReaderLibrary.ini"
    occupier = TCPServer.new("127.0.0.1", 0)
    conflict_port = occupier.addr[1]
    conflict_ini.write <<~INI
      [listener]
      host=127.0.0.1
      port=#{conflict_port}
    INI
    begin
      conflict_out = shell_output(
        "XDG_DATA_HOME=#{conflict_xdg} #{bin}/YACReaderLibraryServer start 2>&1",
        1,
      )
      assert_match "Unable to start HTTP server", conflict_out
      assert_includes conflict_ini.read, "port=#{conflict_port}"
    ensure
      occupier.close
    end

    pid = spawn(
      { "XDG_DATA_HOME" => conflict_xdg.to_s },
      (bin/"YACReaderLibraryServer").to_s, "start",
      out: (testpath/"yac-conflict-free.log").to_s,
      err: [:child, :out]
    )
    begin
      listening = false
      50.times do
        TCPSocket.new("127.0.0.1", conflict_port).close
        listening = true
        break
      rescue Errno::ECONNREFUSED
        sleep 0.2
      end
      assert listening,
             "server did not listen on the configured #{conflict_port} after the conflict cleared"
      assert_includes conflict_ini.read, "port=#{conflict_port}"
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

    # 7. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
