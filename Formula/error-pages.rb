class ErrorPages < Formula
  desc "Tiny HTTP server and static generator for pretty, themeable error pages"
  homepage "https://github.com/tarampampam/error-pages"
  url "https://github.com/tarampampam/error-pages/archive/refs/tags/v4.2.8.tar.gz"
  sha256 "38237a38a269b2c9c8ed657aac93b93fb3d13aa6ee7898a3421f3b7993881f16"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "go" => :build

  # Honest assessment, verified against upstream at the pinned tag
  # (v4.2.8): error-pages (tarampampam/error-pages) is a genuine
  # server application, not a static-only site. Upstream ships two
  # Go binaries built from the same zero-dependency (stdlib-only)
  # module: `error-pages`, a tiny HTTP/1.1+h2c server that renders
  # themed, localized error pages (HTML/JSON/XML/plain text) with
  # all templates embedded in the binary, and `builder`, a utility
  # that pre-renders the built-in templates into a static file tree.
  # Its Dockerfile (golang:1.27-alpine compile stage) runs
  # `go generate -skip readme ./...` and builds both binaries with
  # the version stamped via
  # -X .../internal/appmeta.version=$APP_VERSION; this formula
  # mirrors that build from the pinned source tarball instead of
  # repacking upstream's prebuilt release binaries or its scratch
  # Docker image. Unlike phanpy/mermaid-live-editor there is no
  # nginx stage to mirror: the upstream server IS the service.
  #
  # The builder is installed as `error-pages-builder` rather than
  # upstream's bare `builder` name, which is far too generic to
  # link into a shared prefix PATH (tap collision-avoidance rule);
  # its flags are otherwise upstream's verbatim.
  #
  # The server defaults to 0.0.0.0:8080 upstream. The brew service
  # overrides the bind through the documented HTTP_ADDR/HTTP_PORT
  # environment variables (127.0.0.1:18043); no config file or
  # server-side state exists. Upstream's default response mode
  # returns HTTP 200 with the rendered error body so a reverse
  # proxy can intercept and substitute only the body; the
  # SEND_SAME_HTTP_CODE=true knob (documented in caveats) makes a
  # direct backend return the rendered status code itself.
  def install
    # Mirror the upstream Dockerfile compile stage: regenerate the
    # embedded template/localization sources (stdlib-only
    # generators; identical on the release tarball) and stamp the
    # version the way upstream's APP_VERSION ldflag does (its
    # Version() strips the leading v).
    system "go", "generate", "-skip", "readme", "./..."
    ldflags = "-X gh.tarampamp.am/error-pages/v4/internal/appmeta.version=v#{version}"

    system "go", "build",
           *std_go_args(output: bin/"error-pages", ldflags: ldflags),
           "./cmd/error-pages"
    system "go", "build",
           *std_go_args(output: bin/"error-pages-builder", ldflags: ldflags),
           "./cmd/builder"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "go",
    )
  end

  def caveats
    <<~EOS
      error-pages (tarampampam/error-pages) is a tiny zero-dependency
      Go HTTP server that renders pretty, themeable, localized HTTP
      error pages, plus a static-site generator. This formula builds
      both upstream binaries from the pinned v#{version} source
      tarball (mirroring upstream's Dockerfile: `go generate`, then
      both commands with the version stamped via ldflags); all
      templates are embedded in the binaries, so there are no
      template files to install or keep in sync, and no database or
      server-side state.

      The brew service binds 127.0.0.1:18043 (HTTP_ADDR/HTTP_PORT in
      the service environment; upstream's default is 0.0.0.0:8080,
      tap port 18043). Front it with your own TLS reverse proxy
      before exposing it beyond loopback, e.g. as an nginx/Traefik
      error-page backend: the server picks the error code from the
      request path (/404, /503.json, ...), the X-Code header, or
      --default-error-page (default 404). The default built-in HTML
      template is `app-down`; set TEMPLATE_NAME (or pass
      --template-name) for app-down/cats/connection/ghost/
      hacker-terminal/l7/lost-in-space/noise/orient/shuffle/win98,
      or the --html-template/--json-template/--xml-template/
      --plaintext-template flags for a custom template (file path,
      URL, or inline text, read at startup). Note the `cats`
      template is the only one that fetches external resources (cat
      pictures); every other built-in template is fully
      self-contained.

      Upstream's default response mode answers HTTP 200 with the
      rendered error body, so an intercepting reverse proxy sends
      the original status itself. When error-pages is the direct
      backend (standalone testing, a catch-all route, a Kubernetes
      default backend), make it return the rendered code itself by
      adding SEND_SAME_HTTP_CODE=true to the service environment
      (see below).

      The static generator ships as `error-pages-builder` (upstream
      names the binary just `builder`, too generic for a shared
      PATH). It renders every built-in template into per-template
      subdirectories under an existing output directory:
        mkdir -p ./error-pages
        error-pages-builder --out ./error-pages --index
      With --template <file|url> only that template is rendered,
      into the root of --out.

      Non-secret bind overrides go through the per-service
      environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/error-pages.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        HTTP_ADDR=127.0.0.1
        HTTP_PORT=18043
        # SEND_SAME_HTTP_CODE=true   (direct-backend status codes)
      Then restart the (non-sudo) user service:
        brew services restart error-pages
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `error-pages` directly with the variables set in your shell
      instead of via the service.

      Verify a running instance with:
        curl http://127.0.0.1:18043/healthz
        curl http://127.0.0.1:18043/version
        curl http://127.0.0.1:18043/404
      Service logs are at #{var}/log/error-pages.log.

      The standalone package (pkg/packages.json) ships the same two
      binaries with no Homebrew-prefix references; run
      bin/error-pages from the extracted package with
      HTTP_ADDR/HTTP_PORT set in your shell if you want a
      non-default bind.
    EOS
  end

  service do
    run [opt_bin/"error-pages"]
    keep_alive true
    working_dir var
    environment_variables HTTP_ADDR: "127.0.0.1",
                          HTTP_PORT: "18043"
    log_path var/"log/error-pages.log"
    error_log_path var/"log/error-pages.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    if OS.linux?
      out = shell_output("ldd #{bin}/error-pages #{bin}/error-pages-builder 2>&1")
      refute_match(/not found/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{bin}/error-pages")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: both upstream binaries answer --help and
    # --version (stamped via ldflags at build time) without
    # starting a server or needing any config.
    assert_predicate bin/"error-pages", :executable?
    assert_predicate bin/"error-pages-builder", :executable?
    help = shell_output("#{bin}/error-pages --help")
    assert_match "Start the HTTP server to serve the error pages", help
    assert_match "template-name", help
    version_out = shell_output("#{bin}/error-pages --version")
    assert_match "#{version} (go", version_out
    builder_help = shell_output("#{bin}/error-pages-builder --help")
    assert_match "static error pages", builder_help
    builder_version = shell_output("#{bin}/error-pages-builder --version")
    assert_match "#{version} (go", builder_version

    # 3. Builder: renders every built-in template's per-code pages
    # into the existing output directory.
    rendered = testpath/"rendered"
    rendered.mkpath
    system bin/"error-pages-builder", "--out", rendered.to_s
    assert_path_exists rendered/"app-down/404.html"
    assert_path_exists rendered/"ghost/404.html"
    assert_path_exists rendered/"win98/404.html"
    assert_match "Not Found", (rendered/"app-down/404.html").read

    # 4. Live server on an ephemeral port (never the tap port, so
    # a busy 18043 cannot flake the test): the health/version
    # probes answer, and a /503 JSON request renders code 503 with
    # upstream's default HTTP 200 (proxy-intercept mode).
    require "net/http"
    require "socket"
    port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    log_file = testpath/"error-pages.log"
    pid = spawn(
      { "HTTP_ADDR" => "127.0.0.1", "HTTP_PORT" => port.to_s },
      (bin/"error-pages").to_s,
      out: log_file.to_s,
      err: [:child, :out],
    )
    begin
      listening = false
      50.times do
        TCPSocket.new("127.0.0.1", port).close
        listening = true
        break
      rescue Errno::ECONNREFUSED
        sleep 0.2
      end
      assert listening, "error-pages did not listen; log:\n#{log_file.read}"

      health = Net::HTTP.get(URI("http://127.0.0.1:#{port}/healthz"))
      assert_equal "OK", health.strip

      version_body = Net::HTTP.get(URI("http://127.0.0.1:#{port}/version"))
      assert_match "\"version\":\"#{version}\"", version_body

      request = Net::HTTP::Get.new("/503")
      request["Accept"] = "application/json"
      response = Net::HTTP.start("127.0.0.1", port) { |http| http.request(request) }
      assert_equal "200", response.code
      assert_match "\"code\": 503", response.body
      assert_match "Service Unavailable", response.body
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

    # 5. Service wiring and upstream-semantics honesty stay
    # documented in caveats: loopback tap port, the service env
    # file override, and the direct-backend status-code knob.
    assert_match "127.0.0.1:18043", caveats
    assert_match "error-pages.env", caveats
    assert_match "chmod 600", caveats
    assert_match "SEND_SAME_HTTP_CODE=true", caveats
    assert_match "error-pages-builder", caveats

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
