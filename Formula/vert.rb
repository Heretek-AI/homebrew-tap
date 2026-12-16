class Vert < Formula
  desc "Convert images, audio, documents, and video in the browser (VERT)"
  homepage "https://github.com/VERT-sh/VERT"
  url "https://github.com/VERT-sh/VERT/archive/5f014fb6fc9fadf17ac226741dd25058a6092c96.tar.gz"
  version "0.0.1.20261126202441-git5f014fb"
  sha256 "0483b9b0e3c724201c7ae65befccfc820ab71e3e6082986e7042131c9359f24e"
  license "AGPL-3.0-only"

  livecheck do
    skip "Tracks pinned upstream commit; upstream publishes no tags or releases"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "bun" => :build
  depends_on "nginx"

  # Honest assessment, verified against upstream at the pinned commit
  # 5f014fb6fc9fadf17ac226741dd25058a6092c96 (main, 2026-11-26, package.json
  # 0.0.1): VERT (VERT-sh/VERT, https://vert.sh) publishes no GitHub tags or
  # releases -- its canonical distribution is the Docker image
  # ghcr.io/vert-sh/vert, built from the upstream Dockerfile as an
  # oven/bun builder (`bun install`, `bun run build` -> static build/
  # tree) followed by an nginx:stable-alpine stage serving build/ with
  # nginx/default.conf. This formula mirrors that build from the pinned
  # source tarball with Bun and serves the built static site with the
  # brew nginx (the upstream serving stage), packaged as a text-only keg:
  # no ELF binaries, only libexec/site, the nginx mime-types copy and the
  # self-locating launcher below. Bun is build-only; nginx is the sole
  # runtime dependency.
  #
  # The app is a SvelteKit static PWA (@sveltejs/adapter-static). Image,
  # audio, and document conversion runs entirely in the browser via
  # bundled WASM (ImageMagick, wasm-vips, FFmpeg, pandoc, etc.); there is
  # no database, account system, or server-side data store. Some video
  # conversions use server-side vertd (a separate Rust/FFmpeg daemon,
  # VERT-sh/vertd), configured at build time through PUB_* variables
  # baked into the client bundle exactly as the upstream Dockerfile's
  # ARG/ENV values are. The formula bakes:
  #   PUB_ENV=production
  #   PUB_HOSTNAME=localhost (Plausible hostname; analytics disabled)
  #   PUB_PLAUSIBLE_URL="" (no self-hosted Plausible; analytics disabled)
  #   PUB_VERTD_URL=https://vertd.vert.sh (upstream's official vertd)
  #   PUB_DISABLE_ALL_EXTERNAL_REQUESTS=false
  #   PUB_DISABLE_FAILURE_BLOCKS=true (recommended upstream for
  #     plain-HTTP/non-secure-context deployments; avoids the secure-
  #     context hash-block path when failures repeat)
  #   PUB_DONATION_URL="" and PUB_STRIPE_KEY="" (Stripe donation UI
  #     disabled; the upstream image embeds its public donation key)
  # These values cannot be changed at runtime without rebuilding the
  # formula. The UI's Settings > VERTD instance URL can point a browser
  # at a self-hosted vertd (VERT-sh/vertd, default port 24153) without
  # rebuilding; see the caveats for the external-request surface and
  # how to disable it entirely.

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files such as ~/.npmrc, and the Bun cache
    # must stay sandbox-local (lightrag/openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["CI"] = "true"
    # Bun's own lifecycle hooks and postinstall scripts resolve `bun`
    # from PATH; put the brewed bun's bin first (inbox-zero/node pattern).
    ENV.prepend_path "PATH", (formula_opt_bin("bun")/"bun").dirname

    # Upstream Dockerfile build args/defaults, with the privacy/self-host
    # choices documented above. Every PUB_* variable must be present for
    # SvelteKit's static env validation.
    ENV["PUB_ENV"] = "production"
    ENV["PUB_HOSTNAME"] = "localhost"
    ENV["PUB_PLAUSIBLE_URL"] = ""
    ENV["PUB_VERTD_URL"] = "https://vertd.vert.sh"
    ENV["PUB_DISABLE_ALL_EXTERNAL_REQUESTS"] = "false"
    ENV["PUB_DISABLE_FAILURE_BLOCKS"] = "true"
    ENV["PUB_DONATION_URL"] = ""
    ENV["PUB_STRIPE_KEY"] = ""
    # The tarball has no .git directory, so give vite.config.ts the pinned
    # commit (it falls back to SOURCE_COMMIT when set).
    ENV["SOURCE_COMMIT"] = "5f014fb"

    # Upstream Dockerfile builder stage: `bun install` then
    # `bun run build` (paraglide-js compile + vite build via
    # @sveltejs/adapter-static) writes the static site to build/.
    system "bun", "install", "--frozen-lockfile"
    system "bun", "run", "build"
    odie "static site index.html missing from Bun build output" unless (buildpath/"build/index.html").exist?
    odie "service worker sw.js missing from Bun build output" unless (buildpath/"build/sw.js").exist?

    site_dir = libexec/"site"
    site_dir.mkpath
    cp_r buildpath/"build/.", site_dir

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone
    # (mermaid-live-editor/openregex pattern). wasm, webmanifest and
    # the font types are the ones VERT's PWA actually serves.
    (libexec/"nginx-mime.types").write <<~MIME
      types {
          text/html html htm shtml;
          text/css css;
          text/plain txt;
          text/xml xml;
          text/javascript js mjs;
          application/json json;
          application/manifest+json webmanifest;
          application/xml xml;
          application/wasm wasm;
          image/gif gif;
          image/jpeg jpeg jpg;
          image/png png;
          image/svg+xml svg;
          image/webp webp;
          image/x-icon ico;
          image/avif avif;
          font/woff woff;
          font/woff2 woff2;
          font/ttf ttf;
          font/otf otf;
          audio/mpeg mp3;
          audio/ogg ogg;
          audio/wav wav;
          video/mp4 mp4;
          video/webm webm;
      }
    MIME

    # Self-locating launcher (mermaid-live-editor pattern): libexec is
    # derived from the script's own real path, so the same script works
    # from the keg (bin/ symlink) and from a relocated standalone
    # package. Only the nginx path and the var default are baked below;
    # the standalone relocation rewrites exactly those two lines.
    (libexec/"vert").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the vert Homebrew formula. Do not edit.
      set -euo pipefail

      VERT_VERSION="__VERSION__"
      VERT_NGINX="__NGINX__"
      VERT_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: vert

      Serves the VERT file converter static site (upstream VERT-sh/VERT)
      with nginx in the foreground, mirroring upstream's Docker nginx
      stage. Image, audio, and document conversions run entirely in the
      browser via bundled WASM; there is no database, account system, or
      server-side state. Video conversion runs in the browser where
      possible and otherwise uses a vertd daemon: the official upstream
      server (https://vertd.vert.sh, plus its eu/usa endpoints) is baked
      in by default, and Settings > VERTD instance URL can point at a
      self-hosted vertd instead. See the formula caveats for the full
      external-request and account/privacy notes.

      Binds VERT_HOST/VERT_PORT (defaults 127.0.0.1/18127; upstream's
      Docker image listens on all interfaces port 80, exposed as 3000).
      The nginx config and logs are rendered under $VERT_VAR/run/nginx
      at every launch (default var/vert).
      USAGE
          exit 0
          ;;
        --version)
          printf 'vert %s (upstream VERT-sh/VERT %s)\n' "$VERT_VERSION" "$VERT_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'vert: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from a relocated standalone package.
      VERT_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      VERT_VAR="${VERT_VAR:-$VERT_VAR_DEFAULT}"
      VERT_PORT="${VERT_PORT:-18127}"
      VERT_HOST="${VERT_HOST:-127.0.0.1}"
      # These values are rendered into the generated nginx config below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$VERT_PORT" =~ ^[0-9]+$ ]] \
        || ((VERT_PORT < 1 || VERT_PORT > 65535)) \
        || [[ ! "$VERT_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'vert: error: invalid VERT_HOST/VERT_PORT\n' >&2
        exit 1
      fi

      run_dir="$VERT_VAR/run/nginx"
      mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
        "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
        "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
      # Canonicalize run_dir before rendering nginx.conf and passing it
      # to nginx: nginx resolves a relative -c filename against the -p
      # prefix, so a relative VERT_VAR (e.g. ./state) would look for
      # <run_dir>./state/run/nginx/nginx.conf and fail to start.
      run_dir="$(cd "$run_dir" && pwd -P)"
      cp "$VERT_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
      # Escape path values rendered into nginx.conf: a quote or backslash
      # in VERT_VAR (or an install prefix) would otherwise terminate the
      # quoted nginx token early. Backslashes first, then quotes.
      nginx_run_dir="${run_dir//\\/\\\\}"
      nginx_run_dir="${nginx_run_dir//\"/\\\"}"
      nginx_libexec="${VERT_LIBEXEC//\\/\\\\}"
      nginx_libexec="${nginx_libexec//\"/\\\"}"
      # Rendered on every launch from the current env, so host/port and
      # var overrides take effect on the next (re)start. Mirrors
      # upstream nginx/default.conf: SPA try_files/index fallback, 10M
      # body limit, and the four security headers.
      cat > "$run_dir/nginx.conf" <<EOF
      pid "$nginx_run_dir/nginx.pid";
      error_log "$nginx_run_dir/logs/error.log";
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          access_log "$nginx_run_dir/logs/access.log";
          client_body_temp_path "$nginx_run_dir/tmp/client_body";
          proxy_temp_path "$nginx_run_dir/tmp/proxy";
          fastcgi_temp_path "$nginx_run_dir/tmp/fastcgi";
          uwsgi_temp_path "$nginx_run_dir/tmp/uwsgi";
          scgi_temp_path "$nginx_run_dir/tmp/scgi";
          include "$nginx_run_dir/mime.types";
          default_type application/octet-stream;
          sendfile on;
          client_max_body_size 10M;
          server {
              listen ${VERT_HOST}:${VERT_PORT};
              server_name localhost;
              root "$nginx_libexec/site";
              index index.html;
              add_header X-Frame-Options "SAMEORIGIN" always;
              add_header X-Content-Type-Options "nosniff" always;
              add_header Referrer-Policy "strict-origin-when-cross-origin" always;
              add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;
              location / { try_files \$uri \$uri/ /index.html; }
              error_page 404 /index.html;
          }
      }
      EOF
      exec "$VERT_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
    EOS
    (libexec/"vert").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"vert").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"vert", placeholder, escaped
    end

    bin.install_symlink libexec/"vert"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "bun+nginx",
    )
  end

  # The launcher renders its nginx runtime tree (conf, mime copy, logs,
  # temp paths, pid) under var/vert/run/nginx on every start; create the
  # directories at install time so first start needs no privileged paths.
  post_install_steps do
    mkdir_p "vert/run/nginx/logs", base: :var
    mkdir_p "vert/run/nginx/tmp/client_body", base: :var
    mkdir_p "vert/run/nginx/tmp/proxy", base: :var
    mkdir_p "vert/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "vert/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "vert/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      VERT (VERT-sh/VERT, https://vert.sh) is a browser-based file
      converter: images, audio, documents, and supported video formats
      are converted entirely in the browser using bundled WebAssembly
      libraries (FFmpeg, ImageMagick, wasm-vips, pandoc, and others).
      There is no database, account system, or server-side state; user
      settings, cached conversion assets, and the service-worker cache
      live in each browser's local storage/IndexedDB, not on this host.
      Nothing is stored on this host beyond the static site files and
      the nginx runtime tree under #{var}/vert/run/nginx.

      Video conversion: many conversions run in the browser, but some
      use a server-side vertd daemon (VERT-sh/vertd, a separate Rust /
      FFmpeg service). This package bakes upstream's default
      PUB_VERTD_URL=https://vertd.vert.sh (the official VERT service;
      the app also probes its https://eu.vertd.vert.sh and
      https://usa.vertd.vert.sh endpoints when the instance is set to
      auto), so with default settings a file sent for server-side video
      conversion is uploaded to that external service. Upstream's
      privacy note says uploaded videos are deleted after download or
      within an hour unless you allow storage for troubleshooting. To
      keep video processing local, run your own vertd daemon and point
      Settings > VERTD instance URL at it (upstream default port 24153),
      or rebuild the formula with PUB_DISABLE_ALL_EXTERNAL_REQUESTS=true
      (which disables the vertd converter, analytics, donation UI, and
      the GitHub contributors request on the About page, leaving only
      in-browser conversions).

      Build-time configuration baked into this package (cannot be changed
      at runtime without rebuilding the formula): PUB_ENV=production,
      PUB_HOSTNAME=localhost; PUB_PLAUSIBLE_URL="" so Plausible
      analytics is disabled; PUB_VERTD_URL=https://vertd.vert.sh and
      PUB_DISABLE_ALL_EXTERNAL_REQUESTS=false as described above;
      PUB_DISABLE_FAILURE_BLOCKS=true (upstream's recommended value for
      production deployments without HTTPS); and PUB_DONATION_URL="" /
      PUB_STRIPE_KEY="" so the Stripe donation UI is disabled and no
      Stripe or donations request is made. The About page still fetches
      contributor data from api.github.com when external requests are
      enabled (sessionStorage-cached, only when that page is visited).
      The upstream official image instead embeds its public Stripe
      donation key and donations endpoint.

      Service and TLS: the brew service binds 127.0.0.1:18127 via
      VERT_HOST/VERT_PORT (tap registry port; upstream's Docker nginx
      listens on all interfaces port 80, published as port 3000). For
      LAN or public use, set VERT_HOST/VERT_PORT in the per-service
      environment file and front the loopback port with your own TLS
      reverse proxy. Do not expose the plain-HTTP bind raw to the
      internet. VERT's PWA service worker (required for the
      cross-origin-isolated SharedArrayBuffer path used by some WASM
      consumers such as wasm-vips and the vectorizer) only registers in
      a secure context: HTTPS or a localhost/127.0.0.1 origin. Over a
      plain-HTTP LAN address the service worker and PWA install prompt
      are unavailable and some conversions may refuse to run; front
      the app with HTTPS for LAN clients.

      For the brew-managed service, non-secret bind overrides go through
      the per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+; it persists across upgrades):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/vert.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you need
      to change the defaults:
        VERT_HOST=127.0.0.1
        VERT_PORT=18127
        VERT_VAR=#{var}/vert
      Then restart the (non-sudo) user service:
        brew services restart vert
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or run `vert` directly with the
      variables set in your shell instead of via the service.

      Verify a running instance with:
        curl http://127.0.0.1:18127/
      The launcher renders its nginx config under
      #{var}/vert/run/nginx at every start; service logs are at
      #{var}/log/vert.log and nginx access/error logs under that run
      tree's logs/ directory.

      The standalone package (pkg/packages.json) ships the same
      launcher, mime-types copy, and built static site. Its relocation
      rewrites the baked nginx path to `nginx` from PATH (the host must
      provide nginx) and defaults its var tree to
      <package>/var/vert (VERT_VAR still overrides), so no Homebrew
      prefix is needed at runtime; run bin/vert from the extracted
      package with VERT_HOST/VERT_PORT set in your shell if you want a
      non-default bind. Licence: AGPL-3.0-only (upstream VERT-sh/VERT);
      if you modify and network-serve the app, AGPL source-availability
      obligations apply.
    EOS
  end

  service do
    run [opt_bin/"vert"]
    keep_alive true
    working_dir var
    environment_variables PATH:      std_service_path_env,
                          VERT_HOST: "127.0.0.1",
                          VERT_PORT: "18127"
    log_path var/"log/vert.log"
    error_log_path var/"log/vert.log"
  end

  test do
    # 1. CLI behaviour: --help/--version/unknown-command are read-only
    #    and need no nginx, port, or writable var tree.
    assert_predicate bin/"vert", :executable?
    shell_output("bash -n #{libexec}/vert")
    help = shell_output("#{bin}/vert --help")
    assert_match "Usage: vert", help
    assert_match "18127", help
    version_out = shell_output("#{bin}/vert --version")
    assert_match "vert #{version} (upstream VERT-sh/VERT #{version})", version_out
    output = shell_output("#{bin}/vert bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Host/port values are rendered into nginx.conf, so anything but a
    # plain host/port is rejected up front.
    output = shell_output("VERT_PORT=abc #{bin}/vert 2>&1", 1)
    assert_match "invalid VERT_HOST/VERT_PORT", output
    output = shell_output("VERT_HOST='bad host' #{bin}/vert 2>&1", 1)
    assert_match "invalid VERT_HOST/VERT_PORT", output

    # 2. Keg layout: the built static site (upstream Docker COPY of
    #    /app/build) and the mime-types copy the launcher renders from.
    assert_path_exists libexec/"site/index.html"
    assert_path_exists libexec/"site/sw.js"
    assert_path_exists libexec/"site/manifest.json"
    assert_path_exists libexec/"site/about/index.html"
    assert_path_exists libexec/"site/_app/immutable"
    assert_path_exists libexec/"nginx-mime.types"
    refute_empty Dir[libexec/"site/_app/immutable/**/*.wasm"]
    assert_match "VERT", (libexec/"site/index.html").read

    # 3. Launcher rendering, exercised against a stub nginx next to a
    #    copy of the launcher so the real site and no real port are
    #    touched (mermaid-live-editor stub pattern).
    stub_root = testpath/"stub-libexec"
    (stub_root/"site").mkpath
    (stub_root/"site/index.html").write "<html>stub</html>"
    cp libexec/"nginx-mime.types", stub_root/"nginx-mime.types"
    stub_nginx = testpath/"stub-nginx"
    stub_nginx.write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-nginx args: %s\n' "$*"
      while (($#)); do
        case "$1" in
          -c) cat "$2"; shift 2 ;;
          *) shift ;;
        esac
      done
    STUB
    stub_nginx.chmod 0755
    stub_launcher = stub_root/"vert"
    stub_launcher.write(
      (libexec/"vert").read.gsub(
        (formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s
      ),
    )
    stub_launcher.chmod 0755
    output = shell_output(
      "VERT_VAR=#{testpath}/stub-var VERT_PORT=18127 #{stub_launcher} 2>&1",
    )
    assert_match "daemon off;", output
    assert_match "listen 127.0.0.1:18127;", output
    assert_match "try_files $uri $uri/ /index.html;", output
    assert_match "client_max_body_size 10M;", output
    assert_match "X-Frame-Options \"SAMEORIGIN\" always;", output
    stub_root_real = File.realpath((testpath/"stub-libexec").to_s)
    assert_match "root \"#{stub_root_real}/site\";", output

    # A relative VERT_VAR must be canonicalized before nginx sees it:
    # nginx resolves a relative -c filename against the -p prefix, so
    # ./stub-rel-var would look for <run_dir>./stub-rel-var/run/nginx/nginx.conf.
    rel_output = shell_output(
      "cd #{testpath} && VERT_VAR=./stub-rel-var #{stub_launcher} 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18127;", rel_output

    # Path values rendered into nginx.conf are quoted: a quote or
    # backslash in VERT_VAR must be escaped, and the real nginx binary
    # (a runtime dependency) must accept the rendered configuration.
    quoted_var = testpath/'stub-var"quo\\te'
    quoted_output = shell_output(
      "VERT_VAR='#{quoted_var}' #{stub_launcher} 2>&1",
    )
    quoted_run_dir = File.realpath((quoted_var/"run/nginx").to_s)
    escaped_run_dir = quoted_run_dir.gsub("\\") { "\\\\" }.gsub("\"") { "\\\"" }
    assert_match "pid \"#{escaped_run_dir}/nginx.pid\";", quoted_output
    assert_match "listen 127.0.0.1:18127;", quoted_output
    conf_path = (quoted_var/"run/nginx/nginx.conf").to_s
    real_nginx = (formula_opt_bin("nginx")/"nginx").to_s
    nginx_test_output = shell_output(
      "#{real_nginx} -t -c '#{conf_path}' " \
      "-p '#{quoted_run_dir}' -g 'daemon off;' 2>&1",
    )
    assert_match "syntax is ok", nginx_test_output

    # 4. Caveats keep the upstream-vertd disclosure, the baked build
    #    configuration, TLS/PWA notes, and the license honest and visible.
    assert_match "127.0.0.1:18127", caveats
    assert_match "vert.env", caveats
    assert_match "chmod 600", caveats
    assert_match "https://vertd.vert.sh", caveats
    assert_match "PUB_DISABLE_ALL_EXTERNAL_REQUESTS=true", caveats
    assert_match "PUB_STRIPE_KEY", caveats
    assert_match "plain-HTTP LAN", caveats
    assert_match "AGPL-3.0-only", caveats

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "bun+nginx", manifest["runtime"]
  end
end
