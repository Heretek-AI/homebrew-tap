class Stump < Formula
  desc "Comics, manga and digital book server with OPDS support"
  homepage "https://github.com/stumpapp/stump"
  url "https://github.com/stumpapp/stump/releases/download/v0.1.16/linux-build-results.zip"
  sha256 "93323096a707641c7ed472c43bdf3472b98d8a5ab0cd5e63bf1d0ec4032db84e"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  on_macos do
    on_intel do
      url "https://github.com/stumpapp/stump/releases/download/v0.1.16/macos-intel-build-results.zip"
      sha256 "5a68440ee2b95f9b7982ea93bd5a3752b623c5beb9135ff902457ca65c1f4396"
    end
    on_arm do
      url "https://github.com/stumpapp/stump/releases/download/v0.1.16/macos-arm-build-results.zip"
      sha256 "50cbbbde2c6244205c037d711013e153fa110f5727f6fc6e1a0f10cc79b33c8a"
    end
  end
  on_linux do
    on_intel do
      url "https://github.com/stumpapp/stump/releases/download/v0.1.16/linux-build-results.zip"
      sha256 "93323096a707641c7ed472c43bdf3472b98d8a5ab0cd5e63bf1d0ec4032db84e"
    end
    on_arm do
      url "https://github.com/stumpapp/stump/releases/download/v0.1.16/linux-arm-build-results.zip"
      sha256 "3dfe4d32fc21510938de2a11034c2e0b5490f2e6416e3a673144c065c6bc3f1b"
    end
  end

  # Upstream publishes per-platform binary bundles for v0.1.16 (a zip
  # holding the `stump_server` binary plus the `client` web bundle),
  # so this formula installs the pinned release binary instead of a
  # cargo source build: the workspace pins rust 1.97.1
  # (rust-toolchain.toml) and a source build would also need the yarn
  # frontend build and the desktop workspace member removed (as
  # upstream docker/build_server.sh does). The server embeds its
  # SQLite database in the config directory (stump.db, created on
  # first run alongside Stump.toml); no external database is bundled
  # or required. Configuration loads Stump.toml from
  # $STUMP_CONFIG_DIR (default ~/.stump), with STUMP_* environment
  # variables taking precedence over the file, so the brew service
  # pins STUMP_IP/STUMP_PORT/STUMP_CONFIG_DIR/STUMP_CLIENT_DIR below
  # instead of relying on the upstream defaults (0.0.0.0:10801 and a
  # ./client directory relative to the working directory).
  # PDFium is not bundled: only upstream's Docker image ships
  # libpdfium, the binary releases do not, and opening a PDF without
  # it fails with PdfConfigurationError (see caveats).
  def install
    bin.install "stump_server"
    chmod 0755, bin/"stump_server"
    pkgshare.install "client"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version,
      arch:    Hardware::CPU.arch.to_s,
      builder: "pinned upstream v#{version} binary release (stump_server + client web bundle)",
      config:  "env STUMP_IP=127.0.0.1 STUMP_PORT=18027 STUMP_CONFIG_DIR=var/stump",
    )
  end

  post_install_steps do
    mkdir_p "stump", base: :var
    # stump.db holds bcrypt password hashes; keep the state dir
    # owner-only regardless of umask (also tightens pre-existing
    # dirs on upgrade). set_permissions is the post_install_steps
    # DSL form (cf. kanidm/bluesky-pds); (var/"stump").chmod is
    # not available inside this BasicObject DSL block.
    set_permissions "stump", "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      Stump (#{version}) is a comics, manga and digital book server
      (OPDS v1.2/v2, EPUB/PDF/CBZ/CBR) serving its web UI from the
      client bundle installed at #{pkgshare}/client. This formula
      installs the pinned upstream binary release; no database
      server is bundled or required (SQLite lives in the config
      directory).

      The brew service binds 127.0.0.1:18027 via
      STUMP_IP/STUMP_PORT in its environment and points
      STUMP_CONFIG_DIR at #{var}/stump and STUMP_CLIENT_DIR at the
      packaged client bundle. Environment variables override
      #{var}/stump/Stump.toml, so edit the service environment (not
      just Stump.toml) to change the bind or port. On first start
      Stump creates Stump.toml and stump.db (plus cache/thumbnail
      directories) in the config directory; an unclaimed server
      prompts for initialization and the first registered account
      becomes the server owner, so register it immediately on the
      loopback bind. Put a TLS reverse proxy in front of
      127.0.0.1:18027 for non-loopback use. Add libraries after
      first start from the web UI; manage accounts from the CLI
      (stump_server account list / reset-password /
      reset-owner) with STUMP_CONFIG_DIR set the same way.

      PDFium is not bundled (upstream binary releases ship none;
      only the Docker image does). Without it, opening/rendering
      PDFs fails with PdfConfigurationError. To enable PDF support,
      download libpdfium for your platform from
      bblanchon/pdfium-binaries and point PDFIUM_PATH (or the
      pdfium_path key in Stump.toml) at the library file itself,
      for example:
        PDFIUM_PATH=/path/to/libpdfium.so stump_server

      Manage the service with:
        brew services start heretek-ai/tap/stump
      The service logs to #{var}/log/stump.log.

      The standalone package (pkg/packages.json) ships the same
      binary with a $ORIGIN/../lib RPATH for root consumption
      inside LXCs; run it with a writable STUMP_CONFIG_DIR (e.g.
      <package>/var/stump), STUMP_CLIENT_DIR=<package>/share/stump/client
      and STUMP_IP=127.0.0.1 STUMP_PORT=18027 in the environment.
      The host loader path must resolve libstdc++.so.6,
      libgcc_s.so.1, libm.so.6 and libc.so.6; PDFium (PDFIUM_PATH
      above) is likewise host-supplied there.
    EOS
  end

  service do
    run [opt_bin/"stump_server"]
    keep_alive true
    working_dir var
    environment_variables STUMP_CONFIG_DIR: var/"stump",
                          STUMP_CLIENT_DIR: opt_pkgshare/"client",
                          STUMP_IP:         "127.0.0.1",
                          STUMP_PORT:       "18027"
    log_path var/"log/stump.log"
    error_log_path var/"log/stump.log"
  end

  test do
    # 1. CLI behaviour: --version/--help are answered by clap before
    # any server or database startup.
    assert_predicate bin/"stump_server", :executable?
    assert_match(/stump #{version}/,
                 shell_output("#{bin}/stump_server --version"))
    help_out = shell_output("#{bin}/stump_server --help 2>&1")
    assert_match(/A CLI for Stump/, help_out)
    assert_match(/account/, help_out)
    assert_match(/library/, help_out)

    # 2. The packaged web client bundle ships in the keg.
    assert_predicate pkgshare/"client/index.html", :file?

    # 3. Caveats must keep the loopback service bind, the config-dir
    # mechanism and the PDFium limitation visible to service users.
    assert_match(/127\.0\.0\.1:18027/, caveats)
    assert_match(/STUMP_CONFIG_DIR/, caveats)
    assert_match(/STUMP_CLIENT_DIR/, caveats)
    assert_match(/PDFIUM_PATH/, caveats)
    assert_match(/PdfConfigurationError/, caveats)

    # 4. Dynamic linker audit: the pinned binary links only system
    # libraries and must not have unresolved libraries.
    if OS.linux?
      ldd_out = shell_output("ldd #{bin}/stump_server 2>&1")
      refute_match(/not found/, ldd_out)
    elsif OS.mac?
      otool_out = shell_output("otool -L #{bin}/stump_server")
      refute_match(/not found/, otool_out)
    end

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
