class Photoview < Formula
  desc "Photo gallery for self-hosted personal servers"
  homepage "https://photoview.github.io/"
  url "https://github.com/photoview/photoview/archive/refs/tags/v2.4.0.tar.gz"
  sha256 "954d1640a1eaef145bdcb3fc6b7e2478cfd05f6709a9a2955c83bb3666b49b62"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "go" => :build
  # Upstream's Dockerfile builds the UI with node:18; node@18 is no longer
  # in homebrew-core, and the pinned Vite 2 build is verified with node@24.
  depends_on "node@24" => :build
  # The pinned libheif Go binding resolves its cgo flags via `pkg-config`
  # at build/cgo time (blank-imported HEIC/AVIF registration); declare it
  # so the bottle builders, which do not put the prefix bin on PATH,
  # provide it. Local dev machines happen to have it linked already,
  # which masked this until CI (both bottle jobs failed on it).
  depends_on "pkgconf" => :build
  # go-face links dlib/openblas/lapack/jpeg-turbo and the blank-imported
  # libheif Go binding registers HEIC/AVIF decoding, so all five are
  # runtime dependencies of the CGO binary (upstream's Docker build stage
  # installs the matching Debian -dev packages).
  depends_on "dlib"
  depends_on "exiftool"
  depends_on "ffmpeg"
  depends_on "jpeg-turbo"
  depends_on "libheif"
  depends_on "openblas"

  # Upstream publishes no binary release assets (only Docker images), so
  # both stages are built from the pinned source tarball, mirroring the
  # upstream Dockerfile: `npm ci --omit=dev --ignore-scripts` +
  # `npm run build -- --base=/` for ui/ (Vite/React, served by the API
  # when PHOTOVIEW_SERVE_UI=1), then a CGO `go build` of api/ with face
  # detection (go-face/dlib) and HEIC support (libheif) enabled. The
  # face-recognition models from api/data/models ship in the keg; the
  # service points PHOTOVIEW_FACE_RECOGNITION_MODELS_PATH at them.
  # ffmpeg/ffprobe and exiftool are exec'd by name at runtime for video
  # encoding/thumbnails and EXIF parsing (declared above); darktable-cli
  # is likewise looked up by name for RAW processing but is NOT bundled
  # (see caveats).

  def install
    ENV["CGO_ENABLED"] = "1"
    # node@24 is keg-only, so prepend its bin to build the UI with the
    # pinned major explicitly (bluesky-pds precedent).
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname
    ENV.prepend_path "PKG_CONFIG_PATH", formula_opt_lib("libheif")/"pkgconfig"
    ENV.append "CGO_CFLAGS", "-I#{formula_opt_include("dlib")}"
    ENV.append "CGO_CXXFLAGS", "-I#{formula_opt_include("dlib")}"
    %w[dlib jpeg-turbo libheif openblas].each do |dep|
      ENV.append "CGO_LDFLAGS", "-L#{formula_opt_lib(dep)}"
    end

    ENV["REACT_APP_BUILD_VERSION"] = "v#{version}"
    ENV["npm_config_cache"] = (buildpath/"npm-cache").to_s
    cd "ui" do
      # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
      # tarball fetches and retry with backoff. Mitigation for registry
      # egress flakes (fider/dasharr precedent), not a cure for runner
      # DNS/outages. Flags verified against brew-bundled npm 11.x.
      system "npm", "ci", "--omit=dev", "--ignore-scripts",
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "build", "--", "--base=/"
    end
    pkgshare.install "ui/dist"
    pkgshare.install "api/data/models"

    cd "api" do
      system "go", "mod", "download"

      # Patch the downloaded go-face module in the module cache, as
      # upstream's Dockerfile does with sed: drop -march=native so bottles
      # stay portable, and link -lopenblas instead of -lcblas (Homebrew's
      # openblas ships libblas/liblapack but no libcblas). Resolve the
      # module directory the build actually selects (a glob .first could
      # pick a stale cached version when several versions are present).
      face_dir = Pathname(Utils.safe_popen_read(
        "go", "list", "-m", "-f", "{{.Dir}}",
        "github.com/Kagami/go-face"
      ).strip)
      odie "go-face module directory not found" if face_dir.blank? || !face_dir.directory?

      face_go = face_dir/"face.go"
      face_go.chmod 0644
      # Rewrite in place (no sibling temp file: Go extracts modules into
      # 0555 directories, and the shared module cache may already carry
      # these patches from an earlier build, so stay idempotent).
      File.write(face_go, face_go.read.gsub("-march=native", "").gsub("-lcblas", "-lopenblas"))

      # The pinned libheif Go binding (v1.15.1, a blank import that only
      # registers HEIC/AVIF image formats) casts C enums through uint32,
      # which current cgo rejects now that C enum typedefs are distinct
      # types. Cast to the C enum types instead; the symbols and values
      # are unchanged against the brewed libheif.
      heif_module_dir = Pathname(Utils.safe_popen_read(
        "go", "list", "-m", "-f", "{{.Dir}}",
        "github.com/strukturag/libheif"
      ).strip)
      odie "libheif Go module directory not found" if heif_module_dir.blank? || !heif_module_dir.directory?

      heif_go = heif_module_dir/"go/heif/heif.go"
      heif_go.chmod 0644
      File.write(heif_go, heif_go.read
        .gsub("uint32(compression)", "C.heif_compression_format(compression)")
        .gsub("uint32(colorspace)", "C.heif_colorspace(colorspace)")
        .gsub("uint32(chroma)", "C.heif_chroma(chroma)")
        .gsub("uint32(channel)", "C.heif_channel(channel)"))

      system "go", "build", *std_go_args(output: bin/"photoview"), "."
    end

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "go",
    )
  end

  # The SQLite database (default service wiring) and the generated media
  # cache live under var/photoview; create the tree on install.
  post_install_steps do
    mkdir_p "photoview/media-cache", base: :var
  end

  def caveats
    <<~EOS
      Photoview (#{version}) is a self-hosted photo/video gallery: a Go
      API plus the Vite/React UI, both built from the pinned source
      tarball (upstream publishes no binary release assets, only Docker
      images). The API serves the UI from #{opt_pkgshare}/dist and
      face-recognition models ship at #{opt_pkgshare}/models (the
      service wires both paths); HEIC/AVIF decoding uses the brewed
      libheif.

      Database: the brew service defaults to a self-contained SQLite
      database at #{var}/photoview/photoview.db
      (PHOTOVIEW_DATABASE_DRIVER=sqlite via the service environment);
      upstream AutoMigrate creates the schema on first start, so no
      external database is required for the default service. To use
      PostgreSQL or MySQL/MariaDB instead, override the driver through
      the per-service environment file described below (its values
      override the service's sqlite settings). Create the database and
      user first, then set (PostgreSQL):
        PHOTOVIEW_DATABASE_DRIVER=postgres
        PHOTOVIEW_POSTGRES_URL=postgres://user:pass@host:5432/photoview?sslmode=disable
      or (MySQL/MariaDB):
        PHOTOVIEW_DATABASE_DRIVER=mysql
        PHOTOVIEW_MYSQL_URL=user:password@tcp(host)/photoview
      Never commit those credentials to this formula's
      environment_variables; supply them through the per-service
      environment file that `brew services` reads on every (re)start
      (Homebrew 6.0.15+; it persists across upgrades). Resolve the
      config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/photoview.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), then restart the
      (non-sudo) user service:
        brew services restart photoview
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or run `photoview` directly with the
      variables set in your shell instead of via the service.

      Port/bind: the service sets PHOTOVIEW_LISTEN_PORT=18054 and
      PHOTOVIEW_LISTEN_IP=127.0.0.1, but upstream passes only the port
      to http.ListenAndServe (api/server.go), so the port always binds
      all interfaces (0.0.0.0) regardless of the IP variable, which only
      composes URLs/logging. Do not expose it raw to the internet: front
      it with a TLS reverse proxy and/or a host firewall, as upstream's
      advanced-setup docs require. Upstream's Docker default is port 80
      (4001 when the UI is not served).

      First start: open the UI and complete the initial-setup wizard; it
      creates the admin account bound to a root photo path on this host.
      The scanner reads that filesystem path directly (there is no
      Docker volume mapping), so the path must be readable by the user
      running the service. Thumbnails and the media cache are generated
      under #{var}/photoview/media-cache (PHOTOVIEW_MEDIA_CACHE); back
      that tree up together with the SQLite database if you use the
      default wiring.

      Runtime helpers: ffmpeg/ffprobe (video encoding, thumbnails and
      metadata) and exiftool (EXIF parsing) are declared runtime
      dependencies, resolved by name from the service PATH. darktable
      is NOT bundled: RAW processing shells out to darktable-cli when
      present on PATH (install the darktable formula separately to
      enable it); without it, RAW files with no JPEG counterpart cannot
      be thumbnailed. Set PHOTOVIEW_DISABLE_RAW_PROCESSING=1 (via the
      env file) to silence that worker, or
      PHOTOVIEW_DISABLE_FACE_RECOGNITION=1 to disable face recognition.
      Other optional upstream variables include MAPBOX_TOKEN (map
      features).

      Manage the service with:
        brew services start photoview
      The service logs to #{var}/log/photoview.log.
    EOS
  end

  service do
    run [opt_bin/"photoview"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, so the scanner's
    # exec.LookPath of ffmpeg/ffprobe/exiftool/darktable-cli by name fails.
    environment_variables PATH:                                   std_service_path_env,
                          PHOTOVIEW_DATABASE_DRIVER:              "sqlite",
                          PHOTOVIEW_FACE_RECOGNITION_MODELS_PATH: opt_pkgshare/"models",
                          PHOTOVIEW_LISTEN_IP:                    "127.0.0.1",
                          PHOTOVIEW_LISTEN_PORT:                  "18054",
                          PHOTOVIEW_MEDIA_CACHE:                  var/"photoview/media-cache",
                          PHOTOVIEW_SERVE_UI:                     "1",
                          PHOTOVIEW_SQLITE_PATH:                  var/"photoview/photoview.db",
                          PHOTOVIEW_UI_PATH:                      opt_pkgshare/"dist"
    log_path var/"log/photoview.log"
    error_log_path var/"log/photoview.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    if OS.linux?
      out = shell_output("ldd #{bin}/photoview 2>&1")
      refute_match(/not found/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{bin}/photoview")
      refute_match(/not found/, out)
    end

    # 2. Keg contents: binary, built UI and face-recognition models.
    assert_predicate bin/"photoview", :executable?
    assert_path_exists pkgshare/"dist/index.html"
    assert_path_exists pkgshare/"models/dlib_face_recognition_resnet_model_v1.dat"
    assert_path_exists pkgshare/"models/mmod_human_face_detector.dat"
    assert_path_exists pkgshare/"models/shape_predictor_5_face_landmarks.dat"

    # 3. Runtime helpers are exec'd by name (see caveats).
    assert_path_exists which("ffmpeg")
    assert_path_exists which("ffprobe")
    assert_path_exists which("exiftool")

    # 4. Caveats must keep the DB wiring and bind limitation visible.
    assert_match "PHOTOVIEW_DATABASE_DRIVER=sqlite", caveats
    assert_match "PHOTOVIEW_POSTGRES_URL", caveats
    assert_match "photoview.env", caveats
    assert_match "chmod 600", caveats
    assert_match "always binds", caveats
    assert_match "darktable-cli", caveats

    # 5. Live server on a temporary SQLite database: AutoMigrate, face
    #    detector initialisation from the keg models, the served UI and
    #    the GraphQL initial-setup check must all succeed.
    require "net/http"
    require "socket"
    port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    work = testpath/"work"
    (work/"cache").mkpath
    env = {
      "PHOTOVIEW_DATABASE_DRIVER"              => "sqlite",
      "PHOTOVIEW_FACE_RECOGNITION_MODELS_PATH" => (pkgshare/"models").to_s,
      "PHOTOVIEW_LISTEN_IP"                    => "127.0.0.1",
      "PHOTOVIEW_LISTEN_PORT"                  => port.to_s,
      "PHOTOVIEW_MEDIA_CACHE"                  => (work/"cache").to_s,
      "PHOTOVIEW_SERVE_UI"                     => "1",
      "PHOTOVIEW_SQLITE_PATH"                  => (work/"photoview.db").to_s,
      "PHOTOVIEW_UI_PATH"                      => (pkgshare/"dist").to_s,
    }
    log_file = testpath/"photoview.log"
    pid = spawn(env, bin/"photoview", chdir: testpath, out: log_file.to_s, err: log_file.to_s)
    begin
      uri = URI("http://127.0.0.1:#{port}/api/graphql")
      payload = '{"operationName":"CheckInitialSetup","variables":{},' \
                '"query":"query CheckInitialSetup { siteInfo { initialSetup }}"}'
      body = nil
      30.times do
        begin
          response = Net::HTTP.post(uri, payload, "Content-Type" => "application/json")
          if response.is_a?(Net::HTTPSuccess)
            body = response.body
            break
          end
        rescue Errno::ECONNREFUSED, IOError
          # Server not listening yet.
        end
        sleep 1
      end
      assert body, "photoview did not answer GraphQL; log:\n#{log_file.read}"
      assert_match '"initialSetup":true', body

      ui_body = Net::HTTP.get(URI("http://127.0.0.1:#{port}/"))
      assert_match "Photoview", ui_body
      assert_match "Initializing face detector", log_file.read
      assert_path_exists work/"photoview.db"
    ensure
      begin
        Process.kill("TERM", pid)
        Process.wait(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
