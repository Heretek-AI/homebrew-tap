class Pipped < Formula
  desc "Alternative privacy-friendly YouTube frontend"
  homepage "https://github.com/TeamPiped/Piped"
  url "https://github.com/TeamPiped/Piped-Backend/archive/6d0ad0698947ad3b4da72ec89d277c2f9a8ec187.tar.gz"
  version "1.0.20260529230331-git6d0ad06"
  sha256 "99dfa395cabb50d5d229631b37a314748f030e69cce16d710e87780b87461f64"
  license "AGPL-3.0-only"

  livecheck do
    skip "Tracks pinned upstream commits; upstream publishes no tags or releases for any Piped component"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "cmake" => :build
  depends_on "curl" => :build
  depends_on "node@24" => :build
  depends_on "pnpm" => :build
  depends_on "rust" => :build
  depends_on "bun"
  depends_on :linux
  depends_on "nginx"
  depends_on "openjdk@21"

  # Upstream (TeamPiped) publishes no tagged releases or binary assets
  # for any Piped component -- only the rolling :latest Docker images
  # (1337kavin/piped, piped-frontend, piped-proxy, bg-helper-server) --
  # so every component is built from its pinned commit tarball below,
  # mirroring the upstream Dockerfiles:
  #   * backend (this formula's main url, TeamPiped/Piped-Backend,
  #     Java 21): `./gradlew shadowJar` (Kotlin/Java source built with
  #     the Gradle wrapper) producing build/libs/piped-1.0-all.jar.
  #     The backend loads config.properties from its working directory
  #     (upstream Constants.java) and runs embedded Liquibase
  #     migrations against an external PostgreSQL at startup; no
  #     database is bundled (lemmy/cal-com/pgbackweb precedent).
  #   * frontend (TeamPiped/Piped, Vue 3 + Vite): `pnpm install
  #     --frozen-lockfile && pnpm build` plus the upstream
  #     localizefonts.sh font mirroring step from its Dockerfile.
  #     The browser API base URL is the build-time VITE_PIPED_API
  #     value; it is baked here as an https://PIPPED_API_HOST_PLACEHOLDER
  #     token (which overrides the committed .env default
  #     https://pipedapi.kavin.rocks, verified against the pinned
  #     tree) and the launcher rewrites that token to PIPPED_API_URL
  #     in a per-install copy of the built site under var/pipped at
  #     launch -- the same runtime-rewrite mechanism as cal-com's
  #     NEXT_PUBLIC_WEBAPP_URL placeholder and upstream's own
  #     frontend entrypoint sed, but on a writable var copy instead
  #     of the keg. The image-proxy base URL VITE_PIPED_PROXY is
  #     baked the same way as https://PIPPED_PROXY_HOST_PLACEHOLDER
  #     and rewritten to PIPPED_PROXY_URL (default
  #     https://pipedproxy.localhost) so thumbnails go through the
  #     local proxy host instead of the committed public
  #     https://pipedproxy.kavin.rocks default.
  #   * proxy (TeamPiped/piped-proxy, Rust/actix-web):
  #     `cargo install --locked` (std_cargo_args, staged root) with
  #     upstream default features. The proxy honours BIND=host:port,
  #     so the launcher binds it to loopback on an internal port.
  #   * bg-helper (TeamPiped/bg-helper-server, Bun/Elysia): supplies
  #     YouTube PoTokens to the backend (BG_HELPER_URL). Upstream
  #     hardcodes `.listen(3000)` (all interfaces) in src/index.ts;
  #     the build patches that one call to
  #     `.listen({port: Number(process.env.BG_HELPER_PORT || "18261"),
  #     hostname: "127.0.0.1"})` so the helper can bind loopback on
  #     the tap's internal port. The bundle is `bun run build`
  #     output plus the production node_modules (the css-tree import
  #     stays external in upstream's build and resolves from the
  #     bundled node_modules at runtime).
  #
  # Upstream's supported self-hosting (TeamPiped/Piped-Docker) is a
  # host-routed trio behind one reverse-proxy port: the frontend
  # host serves the SPA, the API host proxies to the backend, and
  # the proxy host proxies to piped-proxy (muxed over a Unix socket
  # in the nginx/Caddy variants), with PostgreSQL and bg-helper
  # beside them. This formula mirrors that topology from the pinned
  # sources instead of the images: one launcher supervises backend,
  # proxy, bg-helper and an nginx frontend that renders the same
  # three host-based server blocks on the single loopback tap port
  # (openregex pattern), so a TLS reverse proxy in front forwards
  # the three public hostnames to 127.0.0.1:18158 preserving Host,
  # exactly as upstream's AIO nginx variant expects. The backend
  # itself has no host knob (upstream binds InetSocketAddress(PORT),
  # i.e. all interfaces on its internal port); see caveats for the
  # firewall requirement that follows from that.
  BACKEND_COMMIT = "6d0ad0698947ad3b4da72ec89d277c2f9a8ec187".freeze
  FRONTEND_COMMIT = "6ac2c283dd92429ca4b2ec6ccf05ea9266b60d0a".freeze
  PROXY_COMMIT = "c029b0878f8857d30c2c2abdce5d86bcd4aa6d34".freeze
  BG_HELPER_COMMIT = "8c19b9084f53174d3d1d44e6224f27a2429d69a8".freeze

  resource "frontend" do
    url "https://github.com/TeamPiped/Piped/archive/6ac2c283dd92429ca4b2ec6ccf05ea9266b60d0a.tar.gz"
    sha256 "7253925e34c1e7f7e60a4881a762ceff037a8c464e84af22c11e38777d466f06"
  end

  resource "proxy" do
    url "https://github.com/TeamPiped/piped-proxy/archive/c029b0878f8857d30c2c2abdce5d86bcd4aa6d34.tar.gz"
    sha256 "b3d762d1c1ec64907594006e461b711bc301f1eed7ec997226054bf57a62ed6d"
  end

  resource "bg-helper" do
    url "https://github.com/TeamPiped/bg-helper-server/archive/8c19b9084f53174d3d1d44e6224f27a2429d69a8.tar.gz"
    sha256 "e2940c13fcf74dd0c9f9b80be05f4190ec98247388ffd0ed221a725e50b77111"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # Gradle/pnpm/cargo caches must stay sandbox-local (openregex
    # pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["CARGO_HOME"] = (buildpath/".cargo").to_s

    # node@24 and openjdk@21 are keg-only; their build steps resolve
    # tools from PATH, so put both bins first (openregex pattern).
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname
    java_home = formula_opt_prefix("openjdk@21")
    ENV["JAVA_HOME"] = java_home.to_s
    ENV.prepend_path "PATH", (formula_opt_bin("openjdk@21")/"java").dirname

    libexec.mkpath

    # --- Backend (upstream Dockerfile build stage) --------------------
    system "./gradlew", "--no-daemon", "shadowJar"
    backend_jar = Dir[buildpath/"build/libs/*-all.jar"].first
    odie "backend shadowJar missing from gradle build output" if backend_jar.nil?

    cp backend_jar, libexec/"piped.jar"
    (libexec/"VERSION").write "#{version}\n"

    # --- Frontend (upstream Dockerfile build stage) -------------------
    resource("frontend").stage do
      # The browser API base URL is baked at build time
      # (VITE_PIPED_API, src/composables/useApi.js); a real
      # environment value overrides the committed .env default, so
      # bake the placeholder token the launcher rewrites per install.
      ENV.delete("VITE_PIPED_INSTANCES")
      ENV["VITE_PIPED_API"] = "https://PIPPED_API_HOST_PLACEHOLDER"
      ENV["VITE_PIPED_PROXY"] = "https://PIPPED_PROXY_HOST_PLACEHOLDER"
      frontend_root = Pathname.pwd
      system "pnpm", "install", "--frozen-lockfile",
             "--store-dir", (buildpath/".pnpm-store").to_s
      system "pnpm", "build"
      odie "frontend index.html missing from vite build output" unless (frontend_root/"dist/index.html").exist?

      # Mirror the Dockerfile font-mirroring step: download the
      # fonts the CSS references (fonts.gstatic.com / kavin.rocks)
      # into dist/fonts and rewrite the URLs to local paths.
      system "./localizefonts.sh"

      frontend_dir = libexec/"frontend"
      frontend_dir.mkpath
      cp_r frontend_root/"dist/.", frontend_dir
    end

    # --- Proxy (upstream Dockerfile build stage) ----------------------
    resource("proxy").stage do
      # std_cargo_args installs into prefix/bin by default; stage
      # into a throwaway root and copy the binary into libexec,
      # where the launcher (not a bin/ symlink) invokes it.
      proxy_root = buildpath/"proxy-root"
      system "cargo", "install", *std_cargo_args(root: proxy_root, path: Pathname.pwd.to_s)
      proxy_bin = proxy_root/"bin/piped-proxy"
      odie "piped-proxy binary missing from cargo install output" unless proxy_bin.exist?

      cp proxy_bin, libexec/"piped-proxy"
    end

    # --- BG helper (upstream Dockerfile build stage) ------------------
    resource("bg-helper").stage do
      bg_root = Pathname.pwd
      # Upstream hardcodes an all-interfaces listen on port 3000
      # (src/index.ts); patch the single call (and its log line) to
      # the loopback, env-configured listen the launcher drives.
      inreplace bg_root/"src/index.ts",
                ".listen(3000)",
                '.listen({port: Number(process.env.BG_HELPER_PORT || "18261"), hostname: "127.0.0.1"})'
      inreplace bg_root/"src/index.ts",
                'console.log("Server started at http://0.0.0.0:3000");',
                'console.log(`Server started at http://127.0.0.1:${process.env.BG_HELPER_PORT || "18261"}`);'
      # copyfile backend: real files in node_modules, no links into
      # a .bun store that would dangle once the stage is removed.
      system "bun", "install", "--frozen-lockfile", "--backend=copyfile"
      system "bun", "run", "build"
      odie "bg-helper bundle missing from bun build output" unless (bg_root/"dist/index.js").exist?

      bg_dir = libexec/"bg-helper"
      bg_dir.mkpath
      cp bg_root/"dist/index.js", bg_dir/"index.js"
      cp_r bg_root/"node_modules", bg_dir/"node_modules"
    end

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone
    # (openregex/phanpy pattern).
    (libexec/"nginx-mime.types").write <<~MIME
      types {
          text/html html htm shtml;
          text/css css;
          text/javascript js mjs;
          text/markdown md;
          text/plain txt;
          text/xml xml;
          application/json json;
          application/ld+json jsonld;
          application/pdf pdf;
          application/wasm wasm;
          application/manifest+json webmanifest;
          application/octet-stream bin exe dll deb dmg iso img msi;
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
          video/mp4 mp4;
          video/webm webm;
      }
    MIME

    # Ship a loopback sample config: upstream's defaults point at
    # the public kavin.rocks instances and a Docker-network
    # PostgreSQL host. The immutable sample stays in the versioned
    # keg (pkgshare) for the standalone package; the editable
    # Homebrew config lives under etc (the post_install_steps block
    # below seeds it from this sample on first install, where the
    # backend loads config.properties from its working directory via
    # a symlink the launcher maintains). The sample deliberately
    # carries the upstream template's changeme database password:
    # PostgreSQL credentials and the three public hostnames must be
    # edited before first start (see caveats).
    config_properties = <<~PROPS
      # Pipped backend configuration (TeamPiped/Piped-Backend).
      # Edit this copy before first start: set the database
      # credentials and the three public hostnames below.
      PORT:18259
      HTTP_WORKERS:2
      # Public URL browsers use to reach the stream/image proxy
      # (the PIPPED_PROXY_HOST the launcher's nginx serves).
      PROXY_PART:https://pipedproxy.localhost
      # Captcha (registration); uncomment a real key or set
      # DISABLE_REGISTRATION:true below for a private instance.
      CAPTCHA_BASE_URL:https://api.capmonster.cloud/
      CAPTCHA_API_KEY:INSERT_HERE
      # Public API and frontend URLs (must match the hostnames and
      # PIPPED_API_URL the launcher is configured with).
      API_URL:https://pipedapi.localhost
      FRONTEND_URL:https://localhost
      COMPROMISED_PASSWORD_CHECK:true
      DISABLE_REGISTRATION:false
      FEED_RETENTION:30
      DISABLE_TIMERS:false
      # Return YouTube Dislike proxy (upstream default).
      RYD_PROXY_URL:https://ryd-proxy.kavin.rocks
      SPONSORBLOCK_SERVERS:https://sponsor.ajay.app,https://sponsorblock.kavin.rocks
      DISABLE_RYD:false
      DISABLE_SERVER:false
      DISABLE_LBRY:false
      SUBSCRIPTIONS_EXPIRY:30
      CONSENT_COOKIE:true
      # Matrix federation announcement bot (optional).
      MATRIX_SERVER:https://matrix-client.matrix.org
      #MATRIX_TOKEN:INSERT_HERE
      # YouTube PoToken helper bundled with this formula; keep in
      # sync with PIPPED_BG_HELPER_PORT in the service environment.
      BG_HELPER_URL:http://127.0.0.1:18261
      # External PostgreSQL (required; Liquibase migrations run
      # automatically at backend startup).
      hibernate.connection.url:jdbc:postgresql://127.0.0.1:5432/piped
      hibernate.connection.driver_class:org.postgresql.Driver
      hibernate.connection.username:piped
      hibernate.connection.password:changeme
    PROPS
    (pkgshare/"config.properties").write config_properties
    (etc/"pipped").mkpath
    # Never overwrite an existing editable config on upgrade; only
    # the post_install_steps seed (bottle pours) plus this
    # first-install write create it. The editable copy will hold
    # the database password, so create it owner-only (0600).
    etc_config = etc/"pipped/config.properties"
    unless etc_config.exist?
      etc_config.write config_properties
      etc_config.chmod 0600
    end
    (var/"pipped").mkpath

    # --- Launcher -------------------------------------------------------
    # One self-locating launcher (openregex/phanpy pattern): libexec
    # is derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from the standalone
    # package. Only the tool paths (java/bun/nginx), the var default
    # and the config default are baked below; the standalone
    # relocation rewrites exactly those five lines.
    (libexec/"pipped").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the pipped Homebrew formula. Do not edit.
      set -euo pipefail

      PIPPED_VERSION="__VERSION__"
      PIPPED_BACKEND_COMMIT="__BACKEND_COMMIT__"
      PIPPED_FRONTEND_COMMIT="__FRONTEND_COMMIT__"
      PIPPED_PROXY_COMMIT="__PROXY_COMMIT__"
      PIPPED_BG_HELPER_COMMIT="__BG_HELPER_COMMIT__"
      PIPPED_JAVA="__JAVA__"
      PIPPED_BUN="__BUN__"
      PIPPED_NGINX="__NGINX__"
      PIPPED_VAR_DEFAULT="__VAR__"
      PIPPED_CONFIG_DEFAULT="__CONFIG__"

      pipped_usage() {
        cat <<'USAGE'
      Usage: pipped [command]

        (no command)  run backend, proxy, bg-helper and the nginx
                      frontend/API/proxy router together
        backend       run only the Java backend (needs the editable
                      config.properties and an external PostgreSQL)
        frontend      run only the nginx router (serves the built
                      frontend and proxies the API/proxy hosts)
        proxy         run only the Rust stream/image proxy
        bg-helper     run only the Bun PoToken helper

      PostgreSQL is required (see the formula caveats). The nginx
      router binds PIPPED_HOST/PIPPED_PORT (defaults
      127.0.0.1/18158) and routes by Host: PIPPED_FRONTEND_HOST
      (default localhost), PIPPED_API_HOST (default
      pipedapi.localhost) to the backend PORT read from the config
      file, and PIPPED_PROXY_HOST (default pipedproxy.localhost) to
      the internal proxy port PIPPED_PROXY_PORT (default 18260).
      The bg-helper listens on loopback PIPPED_BG_HELPER_PORT
      (default 18261). PIPPED_API_URL (default
      https://pipedapi.localhost) and PIPPED_PROXY_URL (default
      https://pipedproxy.localhost) are baked into the served
      frontend copy under $PIPPED_VAR/run/frontend at launch.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          pipped_usage
          exit 0
          ;;
        --version)
          printf 'pipped %s (backend %s, frontend %s, proxy %s, bg-helper %s)\n' \
            "$PIPPED_VERSION" "$PIPPED_BACKEND_COMMIT" \
            "$PIPPED_FRONTEND_COMMIT" "$PIPPED_PROXY_COMMIT" \
            "$PIPPED_BG_HELPER_COMMIT"
          exit 0
          ;;
        "") MODE="all" ;;
        backend|frontend|proxy|bg-helper) MODE="$1" ;;
        *)
          printf 'pipped: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      PIPPED_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      PIPPED_VAR="${PIPPED_VAR:-$PIPPED_VAR_DEFAULT}"
      PIPPED_CONFIG="${PIPPED_CONFIG:-$PIPPED_CONFIG_DEFAULT}"
      PIPPED_HOST="${PIPPED_HOST:-127.0.0.1}"
      PIPPED_PORT="${PIPPED_PORT:-18158}"
      PIPPED_FRONTEND_HOST="${PIPPED_FRONTEND_HOST:-localhost}"
      PIPPED_API_HOST="${PIPPED_API_HOST:-pipedapi.localhost}"
      PIPPED_PROXY_HOST="${PIPPED_PROXY_HOST:-pipedproxy.localhost}"
      PIPPED_API_URL="${PIPPED_API_URL:-https://pipedapi.localhost}"
      PIPPED_PROXY_URL="${PIPPED_PROXY_URL:-https://pipedproxy.localhost}"
      PIPPED_PROXY_PORT="${PIPPED_PROXY_PORT:-18260}"
      PIPPED_BG_HELPER_PORT="${PIPPED_BG_HELPER_PORT:-18261}"

      # Host/port/hostname/API-URL values are rendered into the
      # generated nginx.conf and the served frontend copy; reject
      # anything that is not a plain host/port/URL before rendering.
      pipped_validate_common() {
        if [[ ! "$PIPPED_HOST" =~ ^[A-Za-z0-9._-]+$ ]] \
          || [[ ! "$PIPPED_PORT" =~ ^[0-9]+$ ]] \
          || [[ ! "$PIPPED_FRONTEND_HOST" =~ ^[A-Za-z0-9._-]+$ ]] \
          || [[ ! "$PIPPED_API_HOST" =~ ^[A-Za-z0-9._-]+$ ]] \
          || [[ ! "$PIPPED_PROXY_HOST" =~ ^[A-Za-z0-9._-]+$ ]] \
          || [[ ! "$PIPPED_API_URL" =~ ^https?://[A-Za-z0-9._-]+(:[0-9]+)?$ ]] \
          || [[ ! "$PIPPED_PROXY_URL" =~ ^https?://[A-Za-z0-9._-]+(:[0-9]+)?$ ]]; then
          printf 'pipped: error: invalid PIPPED_HOST/PIPPED_PORT/PIPPED_*_HOST/PIPPED_API_URL/PIPPED_PROXY_URL\n' >&2
          exit 1
        fi
      }

      # The backend reads config.properties from its working
      # directory and has no env/port override, so the config file
      # is the single source of truth for its PORT; the nginx API
      # upstream port is parsed from it (never the other way round).
      PIPPED_BACKEND_PORT=""
      pipped_require_config() {
        if [[ ! -f "$PIPPED_CONFIG" ]]; then
          printf 'pipped: error: config file not found: %s (see the formula caveats)\n' \
            "$PIPPED_CONFIG" >&2
          exit 1
        fi
        local parsed
        parsed="$(sed -n 's/^PORT[:=][[:space:]]*\([0-9][0-9]*\).*/\1/p' -- "$PIPPED_CONFIG" | head -n 1)"
        if [[ ! "$parsed" =~ ^[0-9]+$ ]]; then
          printf 'pipped: error: no numeric PORT entry in %s\n' \
            "$PIPPED_CONFIG" >&2
          exit 1
        fi
        PIPPED_BACKEND_PORT="$parsed"
      }

      pipped_start_backend() {
        local run_dir="$PIPPED_VAR/run/backend"
        mkdir -p "$run_dir"
        run_dir="$(cd "$run_dir" && pwd -P)"
        local config_abs
        config_abs="$(cd "$(dirname -- "$PIPPED_CONFIG")" && pwd -P)/$(basename -- "$PIPPED_CONFIG")"
        ln -sf "$config_abs" "$run_dir/config.properties"
        ln -sf "$PIPPED_LIBEXEC/VERSION" "$run_dir/VERSION"
        cd "$run_dir"
        exec "$PIPPED_JAVA" -jar "$PIPPED_LIBEXEC/piped.jar"
      }

      pipped_start_proxy() {
        exec env BIND="127.0.0.1:${PIPPED_PROXY_PORT}" \
          "$PIPPED_LIBEXEC/piped-proxy"
      }

      pipped_start_bg_helper() {
        exec env BG_HELPER_PORT="$PIPPED_BG_HELPER_PORT" \
          "$PIPPED_BUN" "$PIPPED_LIBEXEC/bg-helper/index.js"
      }

      # The built frontend was baked with placeholder API and proxy
      # tokens (VITE_PIPED_API=https://PIPPED_API_HOST_PLACEHOLDER,
      # VITE_PIPED_PROXY=https://PIPPED_PROXY_HOST_PLACEHOLDER), the
      # same runtime-rewrite pattern upstream's frontend entrypoint
      # seds into its container copy. Render a per-install copy under
      # $PIPPED_VAR/run/frontend so the keg stays pristine: reuse
      # the copy while its marker matches the two URLs, otherwise
      # rebuild it from libexec/frontend into a temp dir and swap.
      pipped_render_frontend() {
        local rendered="$PIPPED_VAR/run/frontend"
        local marker="$rendered/.pipped-api-url"
        local expected="${PIPPED_API_URL}"$'\n'"${PIPPED_PROXY_URL}"
        if [[ -f "$rendered/index.html" && -f "$marker" ]] \
          && [[ "$(cat -- "$marker")" == "$expected" ]]; then
          return 0
        fi
        mkdir -p "$PIPPED_VAR/run"
        local tmp
        tmp="$(mktemp -d "$PIPPED_VAR/run/.frontend.XXXXXX")"
        cp -a "$PIPPED_LIBEXEC/frontend/." "$tmp/"
        local api_replacement="${PIPPED_API_URL//\\/\\\\}"
        api_replacement="${api_replacement//&/\\&}"
        local proxy_replacement="${PIPPED_PROXY_URL//\\/\\\\}"
        proxy_replacement="${proxy_replacement//&/\\&}"
        local file
        while IFS= read -r -d '' file; do
          sed -i -e "s|https://PIPPED_API_HOST_PLACEHOLDER|$api_replacement|g" \
                 -e "s|https://PIPPED_PROXY_HOST_PLACEHOLDER|$proxy_replacement|g" "$file"
        done < <(grep -rlZ -F -e "https://PIPPED_API_HOST_PLACEHOLDER" \
                   -e "https://PIPPED_PROXY_HOST_PLACEHOLDER" \
                 "$tmp" 2>/dev/null || true)
        printf '%s\n%s\n' "$PIPPED_API_URL" "$PIPPED_PROXY_URL" > "$tmp/.pipped-api-url"
        rm -rf -- "$rendered"
        mv "$tmp" "$rendered"
      }

      pipped_start_frontend() {
        pipped_render_frontend
        local rendered="$PIPPED_VAR/run/frontend"
        rendered="$(cd "$rendered" && pwd -P)"
        local run_dir="$PIPPED_VAR/run/nginx"
        mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
          "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
          "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
        # Canonicalize run_dir before rendering nginx.conf and
        # passing it to nginx: nginx resolves a relative -c
        # filename against the -p prefix, so a relative PIPPED_VAR
        # (e.g. ./state) would look for
        # <run_dir>./state/run/nginx/nginx.conf and fail to start.
        run_dir="$(cd "$run_dir" && pwd -P)"
        cp "$PIPPED_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
        # Escape path values for the rendered nginx.conf: a quote
        # or backslash in PIPPED_VAR (or in an install prefix) would
        # otherwise terminate the quoted nginx token early and nginx
        # would reject the following characters. Backslashes are
        # escaped first, then quotes (mermaid-live-editor pattern).
        local nginx_run_dir="${run_dir//\\/\\\\}"
        nginx_run_dir="${nginx_run_dir//\"/\\\"}"
        local nginx_rendered="${rendered//\\/\\\\}"
        nginx_rendered="${nginx_rendered//\"/\\\"}"
        # Upstream's ytproxy snippet (TeamPiped/Piped-Docker
        # template/ytproxy.conf), rendered verbatim: the proxy
        # strips forwarding headers itself and must not see the
        # client's real IP.
        cat > "$run_dir/ytproxy.conf" <<EOF
      proxy_buffering on;
      proxy_buffers 1024 16k;
      proxy_set_header X-Forwarded-For "";
      proxy_set_header CF-Connecting-IP "";
      proxy_hide_header "alt-svc";
      sendfile on;
      tcp_nopush on;
      aio threads=default;
      aio_write on;
      directio 16m;
      proxy_hide_header Cache-Control;
      proxy_hide_header etag;
      proxy_http_version 1.1;
      proxy_set_header Connection keep-alive;
      proxy_max_temp_file_size 32m;
      access_log off;
      proxy_pass http://127.0.0.1:${PIPPED_PROXY_PORT};
      EOF
        # Rendered on every launch from the current env, so
        # host/port overrides take effect on the next (re)start.
        # Three host-based server blocks on the one loopback port,
        # mirroring upstream's AIO nginx topology: the first
        # (default) block serves the SPA for any Host, the API host
        # proxies to the backend, the proxy host to piped-proxy.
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
          server {
              listen ${PIPPED_HOST}:${PIPPED_PORT};
              server_name ${PIPPED_FRONTEND_HOST};
              root "$nginx_rendered";
              index index.html;
              location / { try_files \$uri \$uri/ /index.html; }
              location = /sw.js {
                  add_header Cache-Control "no-cache";
              }
          }
          server {
              listen ${PIPPED_HOST}:${PIPPED_PORT};
              server_name ${PIPPED_API_HOST};
              location / {
                  proxy_pass http://127.0.0.1:${PIPPED_BACKEND_PORT};
                  proxy_http_version 1.1;
                  proxy_set_header Host \$host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
                  proxy_set_header X-Forwarded-Proto \$scheme;
                  proxy_set_header Connection keep-alive;
              }
          }
          server {
              listen ${PIPPED_HOST}:${PIPPED_PORT};
              server_name ${PIPPED_PROXY_HOST};
              location ~ (/videoplayback|/api/v4/|/api/manifest/) {
                  include "$nginx_run_dir/ytproxy.conf";
                  add_header Cache-Control private always;
              }
              location / {
                  include "$nginx_run_dir/ytproxy.conf";
                  add_header Cache-Control "public, max-age=604800";
              }
          }
      }
      EOF
        exec "$PIPPED_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
      }

      case "$MODE" in
        backend)
          pipped_require_config
          pipped_start_backend
          ;;
        frontend)
          pipped_validate_common
          pipped_require_config
          pipped_start_frontend
          ;;
        proxy)
          if [[ ! "$PIPPED_PROXY_PORT" =~ ^[0-9]+$ ]]; then
            printf 'pipped: error: invalid PIPPED_PROXY_PORT\n' >&2
            exit 1
          fi
          pipped_start_proxy
          ;;
        bg-helper)
          if [[ ! "$PIPPED_BG_HELPER_PORT" =~ ^[0-9]+$ ]]; then
            printf 'pipped: error: invalid PIPPED_BG_HELPER_PORT\n' >&2
            exit 1
          fi
          pipped_start_bg_helper
          ;;
        all)
          pipped_validate_common
          if [[ ! "$PIPPED_PROXY_PORT" =~ ^[0-9]+$ ]] \
            || [[ ! "$PIPPED_BG_HELPER_PORT" =~ ^[0-9]+$ ]]; then
            printf 'pipped: error: invalid PIPPED_PROXY_PORT/PIPPED_BG_HELPER_PORT\n' >&2
            exit 1
          fi
          pipped_require_config
          # Install cleanup before the first spawn: a SIGTERM
          # landing between spawns must not orphan an
          # already-started component (it would keep holding its
          # port). The PID variables start empty and `jobs -p` in
          # the cleanup also covers the interval between a spawn
          # and its PID assignment. INT/TERM exit via the EXIT trap
          # so cleanup runs on every path (openregex pattern).
          backend_pid=""
          proxy_pid=""
          bg_helper_pid=""
          frontend_pid=""
          # shellcheck disable=SC2329 # invoked indirectly via the EXIT trap
          pipped_cleanup() {
            local pid
            local job_pids
            job_pids="$(jobs -p)"
            # Word-splitting $job_pids is intended: it is a
            # newline-separated list of bare PIDs.
            # shellcheck disable=SC2086
            for pid in "$backend_pid" "$proxy_pid" "$bg_helper_pid" "$frontend_pid" $job_pids; do
              [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
            done
          }
          trap pipped_cleanup EXIT
          trap 'exit 143' TERM
          trap 'exit 130' INT
          pipped_start_backend &
          backend_pid=$!
          pipped_start_proxy &
          proxy_pid=$!
          pipped_start_bg_helper &
          bg_helper_pid=$!
          pipped_start_frontend &
          frontend_pid=$!
          set +e
          wait -n "$backend_pid" "$proxy_pid" "$bg_helper_pid" "$frontend_pid"
          rc=$?
          set -e
          kill "$backend_pid" "$proxy_pid" "$bg_helper_pid" "$frontend_pid" 2>/dev/null || true
          wait "$backend_pid" 2>/dev/null || true
          wait "$proxy_pid" 2>/dev/null || true
          wait "$bg_helper_pid" 2>/dev/null || true
          wait "$frontend_pid" 2>/dev/null || true
          trap - EXIT INT TERM
          exit "$rc"
          ;;
      esac
    EOS
    (libexec/"pipped").chmod 0755
    {
      "__VERSION__"          => version.to_s,
      "__BACKEND_COMMIT__"   => BACKEND_COMMIT,
      "__FRONTEND_COMMIT__"  => FRONTEND_COMMIT,
      "__PROXY_COMMIT__"     => PROXY_COMMIT,
      "__BG_HELPER_COMMIT__" => BG_HELPER_COMMIT,
      "__JAVA__"             => (formula_opt_bin("openjdk@21")/"java").to_s,
      "__BUN__"              => (formula_opt_bin("bun")/"bun").to_s,
      "__NGINX__"            => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"              => (var/"pipped").to_s,
      "__CONFIG__"           => (etc/"pipped/config.properties").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"pipped", placeholder, escaped
    end

    bin.install_symlink libexec/"pipped"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:          "cpu",
      version:          version.to_s,
      arch:             Hardware::CPU.arch.to_s,
      runtime:          "java+rust+bun",
      backend_commit:   BACKEND_COMMIT,
      frontend_commit:  FRONTEND_COMMIT,
      proxy_commit:     PROXY_COMMIT,
      bg_helper_commit: BG_HELPER_COMMIT,
    )
  end

  # Seed the editable config under etc on first install only.
  # Upgrades must never overwrite a user's edited database
  # credentials or public hostnames; the packaged sample in pkgshare
  # is the pristine reference for resets.
  post_install_steps do
    mkdir_p "pipped", base: :var
    mkdir_p "pipped/run/backend", base: :var
    mkdir_p "pipped/run/nginx/logs", base: :var
    mkdir_p "pipped/run/nginx/tmp/client_body", base: :var
    mkdir_p "pipped/run/nginx/tmp/proxy", base: :var
    mkdir_p "pipped/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "pipped/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "pipped/run/nginx/tmp/scgi", base: :var
    unless_path_exists "pipped/config.properties", base: :etc do
      mkdir_p "pipped", base: :etc
      copy "share/pipped/config.properties", "pipped/config.properties", source_base: :prefix, target_base: :etc
      # The editable copy will hold the database password; keep it
      # owner-only (0600) rather than the copy's umask-default mode.
      set_permissions "pipped/config.properties", "0600", base: :etc, recursive: false
    end
  end

  def caveats
    <<~EOS
      Pipped (#{version}; upstream TeamPiped/Piped, Piped-Backend,
      piped-proxy and bg-helper-server at the pinned commits in the
      build manifest) is a privacy-friendly alternative YouTube
      frontend. Upstream publishes no releases or binaries -- only
      :latest Docker images composed by host (frontend, API and
      proxy hostnames) behind one reverse-proxy port, plus
      PostgreSQL and a PoToken helper -- so this formula builds all
      four components from their pinned sources and supervises them
      from one launcher, mirroring upstream's AIO nginx topology.

      PostgreSQL is required and external; no database is bundled.
      Create the database and user first, then edit the editable
      configuration at:
        #{etc}/pipped/config.properties
      The pristine packaged sample is kept at
      #{pkgshare}/config.properties; the etc copy persists across
      upgrades and is created owner-only (0600) because it holds the
      database password. Set hibernate.connection.username/password
      (and .url if your PostgreSQL is not at 127.0.0.1:5432/piped),
      and set the three public URLs to match your deployment:
        PROXY_PART       public proxy URL browsers fetch streams from
        API_URL          public API URL (the API hostname below)
        FRONTEND_URL     public frontend URL
        BG_HELPER_URL    keep http://127.0.0.1:18261 unless you also
                         change PIPPED_BG_HELPER_PORT (see below)
      Embedded Liquibase migrations run against your database
      automatically on first backend start. The backend loads
      config.properties from its working directory; the launcher
      symlinks your etc copy into #{var}/pipped/run/backend. For a
      private instance, set DISABLE_REGISTRATION:true (or supply a
      real CAPTCHA_API_KEY): the sample ships upstream's placeholder
      key, so registration with the sample as-is cannot pass captcha.
      The backend's Matrix announcement thread needs a MATRIX_TOKEN
      to do anything; without one it logs a harmless one-line
      NullPointerException at startup and the API is unaffected.

      THREE HOSTNAMES ARE REQUIRED. The frontend bundle calls the
      API at the absolute URL in PIPPED_API_URL and the backend
      writes absolute proxy URLs from PROXY_PART, so browsers must
      reach three distinct hostnames -- exactly as upstream's
      Docker topology requires. The brew nginx router listens on
      loopback 127.0.0.1:18158 (tap port registry) and routes by
      Host: PIPPED_FRONTEND_HOST (default localhost, also the
      catch-all default server), PIPPED_API_HOST (default
      pipedapi.localhost) to the backend PORT read from
      config.properties (default internal 18259), and
      PIPPED_PROXY_HOST (default pipedproxy.localhost) to the
      internal proxy on 127.0.0.1:18260. Front that one loopback
      port with a TLS reverse proxy forwarding all three public
      hostnames to it preserving Host, for example:
        piped.example.com, pipedapi.example.com, \\
        pipedproxy.example.com {
          reverse_proxy 127.0.0.1:18158
        }
      then set API_URL/PROXY_PART/FRONTEND_URL in config.properties
      and PIPPED_API_URL, PIPPED_PROXY_URL plus the three
      PIPPED_*_HOST values (see the service env file below) to those
      public hostnames, and restart. The served frontend copy under
      #{var}/pipped/run/frontend is re-rendered whenever
      PIPPED_API_URL or PIPPED_PROXY_URL changes; the keg copy is
      never modified.

      WARNING -- internal backend port binds all interfaces: the
      Java backend has no host knob (upstream binds
      InetSocketAddress(PORT)), so it listens on 0.0.0.0:18259 (or
      whatever PORT your config sets), reachable from the LAN
      bypassing the nginx router. Restrict that port with a host
      firewall/LXC rules to the reverse-proxy host before exposing
      the instance. The tap-facing nginx (18158), the proxy
      (127.0.0.1:18260) and the bg-helper (127.0.0.1:18261) bind
      loopback only. Upstream also warns that YouTube bans server
      IPs: for a public instance use the config's REQWEST_PROXY /
      HTTP_PROXY knobs, a VPN, or an IPv6 rotator in front of the
      backend/proxy egress (the Docker-only rotator section of
      upstream's self-hosting docs does not apply to this formula).

      The bg-helper is bundled: upstream hardcodes an
      all-interfaces :3000 listen, so the build patches that one
      call to loopback on PIPPED_BG_HELPER_PORT (default 18261).
      It generates YouTube PoTokens for the backend; without a
      reachable helper, token-gated streams fail upstream-side.
      SponsorBlock, Return YouTube Dislike (via upstream's public
      RYD proxy) and LBRY are upstream config defaults in the
      sample (DISABLE_* keys); the frontend's instance picker also
      lists upstream's public instances at
      https://piped-instances.kavin.rocks/ -- pick your own
      instance (or just reload; your API URL is remembered in
      browser local storage).

      Non-secret overrides (hostnames, PIPPED_API_URL,
      PIPPED_PROXY_URL, ports) go
      through the per-service environment file that `brew services`
      reads on every (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/pipped.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), for example:
        PIPPED_API_URL=https://pipedapi.example.com
        PIPPED_PROXY_URL=https://pipedproxy.example.com
        PIPPED_API_HOST=pipedapi.example.com
        PIPPED_PROXY_HOST=pipedproxy.example.com
        PIPPED_FRONTEND_HOST=piped.example.com
      Then restart the (non-sudo) user service:
        brew services restart pipped
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `pipped` directly with the variables set in your shell
      instead of via the service. Database credentials belong in
      config.properties above, never in this env file.

      Manage the service with:
        brew services start heretek-ai/tap/pipped
      The service logs to #{var}/log/pipped.log; the launcher
      renders its nginx config, the ytproxy snippet and the
      rewritten frontend copy under #{var}/pipped/run/. Verify
      while running:
        curl http://127.0.0.1:18158/
        curl -H 'Host: pipedapi.localhost' http://127.0.0.1:18158/config
        curl -H 'Host: pipedproxy.localhost' http://127.0.0.1:18158/

      The standalone package (pkg/packages.json) ships the same
      launcher, backend jar, built frontend, proxy binary and
      bg-helper bundle with $ORIGIN RPATHs on the proxy ELF. Its
      relocation rewrites the baked java/bun/nginx paths to those
      names on PATH (the host must provide OpenJDK 21+, Bun, nginx
      and glibc) and defaults its var/config tree to
      <package>/var/pipped (PIPPED_VAR/PIPPED_CONFIG still
      override); copy share/pipped/config.properties to
      var/pipped/config.properties there, edit it, and provide
      PostgreSQL separately.
    EOS
  end

  service do
    run [opt_bin/"pipped"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix, which
    # the launcher's `env bash` lookup needs.
    environment_variables PATH:                  std_service_path_env,
                          PIPPED_HOST:           "127.0.0.1",
                          PIPPED_PORT:           "18158",
                          PIPPED_FRONTEND_HOST:  "localhost",
                          PIPPED_API_HOST:       "pipedapi.localhost",
                          PIPPED_PROXY_HOST:     "pipedproxy.localhost",
                          PIPPED_API_URL:        "https://pipedapi.localhost",
                          PIPPED_PROXY_URL:      "https://pipedproxy.localhost",
                          PIPPED_PROXY_PORT:     "18260",
                          PIPPED_BG_HELPER_PORT: "18261"
    log_path var/"log/pipped.log"
    error_log_path var/"log/pipped.log"
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula): the Rust proxy
    # is the only ELF payload in the keg (jar, JS bundles and the
    # static frontend are data files).
    if OS.linux?
      out = shell_output("ldd #{libexec}/piped-proxy 2>&1")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: --help/--version are read-only and need no
    # config, database, or writable var tree.
    assert_predicate bin/"pipped", :executable?
    assert_predicate libexec/"piped-proxy", :executable?
    shell_output("bash -n #{libexec}/pipped")
    help = shell_output("#{bin}/pipped --help")
    assert_match "Usage: pipped", help
    assert_match "18158", help
    assert_match "PIPPED_API_URL", help
    version_out = shell_output("#{bin}/pipped --version")
    assert_match "pipped #{version} (backend #{BACKEND_COMMIT}, " \
                 "frontend #{FRONTEND_COMMIT}, proxy #{PROXY_COMMIT}, " \
                 "bg-helper #{BG_HELPER_COMMIT})",
                 version_out

    # Unknown subcommands are rejected before any component work.
    output = shell_output("#{bin}/pipped bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Rendered values are validated before any rendering: plain
    # host/port/URL shape only.
    output = shell_output("PIPPED_PORT=abc #{bin}/pipped frontend 2>&1", 1)
    assert_match "invalid PIPPED_HOST", output
    output = shell_output(
      "PIPPED_API_URL=ftp://pipedapi.example.com #{bin}/pipped frontend 2>&1",
      1,
    )
    assert_match "invalid PIPPED_HOST", output
    output = shell_output(
      "PIPPED_PROXY_URL=ftp://pipedproxy.example.com #{bin}/pipped frontend 2>&1",
      1,
    )
    assert_match "invalid PIPPED_HOST", output

    # The backend/frontend modes refuse to start without the
    # editable config (it carries the database credentials and the
    # backend PORT); proxy/bg-helper modes do not need it.
    output = shell_output(
      "PIPPED_CONFIG=#{testpath}/missing.properties #{bin}/pipped backend 2>&1",
      1,
    )
    assert_match "config file not found", output
    assert_match "missing.properties", output

    # 3. Keg layout: backend jar + version stamp, built frontend
    # with the placeholder API token baked (and no public-instance
    # API URL), the patched bg-helper bundle with its runtime
    # node_modules, and the loopback sample config.
    assert_path_exists libexec/"piped.jar"
    assert_equal "#{version}\n", (libexec/"VERSION").read
    assert_path_exists libexec/"frontend/index.html"
    refute_empty Dir[libexec/"frontend/assets/*.js"]
    frontend_js = Dir[libexec/"frontend/assets/*.js"]
                  .select { |path| File.read(path).include?("PIPPED_API_HOST_PLACEHOLDER") }
    refute_empty frontend_js
    frontend_proxy_js = Dir[libexec/"frontend/assets/*.js"]
                        .select { |path| File.read(path).include?("PIPPED_PROXY_HOST_PLACEHOLDER") }
    refute_empty frontend_proxy_js
    refute_match(/pipedapi\.kavin\.rocks|pipedproxy\.kavin\.rocks/,
                 Dir[libexec/"frontend/assets/*.js"].map { |path| File.read(path) }.join)
    assert_path_exists libexec/"bg-helper/index.js"
    assert_path_exists libexec/"bg-helper/node_modules/css-tree/package.json"
    bg_bundle = (libexec/"bg-helper/index.js").read
    assert_match "BG_HELPER_PORT", bg_bundle
    assert_match(/hostname:\s*"127\.0\.0\.1"/, bg_bundle)
    refute_match(/0\.0\.0\.0:3000/, bg_bundle)
    sample_config = (pkgshare/"config.properties").read
    assert_match(/^PORT:18259$/, sample_config)
    assert_match(%r{BG_HELPER_URL:http://127\.0\.0\.1:18261}, sample_config)
    assert_match(%r{jdbc:postgresql://127\.0\.0\.1:5432/piped}, sample_config)
    assert_equal sample_config, (etc/"pipped/config.properties").read

    # 4. Launcher wiring, exercised against stub java/bun/nginx/
    # proxy binaries next to a copy of the launcher so no real
    # port, database, or JVM is touched (phanpy/openregex stub
    # pattern): the stub libexec carries just the files the
    # launcher dereferences.
    stub_root = testpath/"stub-libexec"
    (stub_root/"frontend/assets").mkpath
    (stub_root/"frontend/index.html").write "<html>stub</html>"
    (stub_root/"frontend/assets/app.js")
      .write 'fetch("https://PIPPED_API_HOST_PLACEHOLDER/search");' \
             '\nconst thumb = "https://PIPPED_PROXY_HOST_PLACEHOLDER/?host=i.ytimg.com";'
    (stub_root/"frontend/assets/other.js")
      .write 'fetch("https://PIPPED_API_HOST_PLACEHOLDER/other");'
    (stub_root/"bg-helper").mkpath
    (stub_root/"bg-helper/index.js").write "// stub bg-helper\n"
    (stub_root/"piped.jar").write "stub-jar"
    (stub_root/"VERSION").write "stub-version\n"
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
    stub_java = testpath/"stub-java"
    stub_java.write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-java pwd=%s args=%s\n' "$(pwd)" "$*"
      printf 'config=%s\n' "$(cat -- config.properties)"
      printf 'version=%s\n' "$(cat -- VERSION)"
    STUB
    stub_java.chmod 0755
    stub_bun = testpath/"stub-bun"
    stub_bun.write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-bun BG_HELPER_PORT=%s args=%s\n' "${BG_HELPER_PORT:-}" "$*"
    STUB
    stub_bun.chmod 0755
    stub_proxy = stub_root/"piped-proxy"
    stub_proxy.write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-proxy BIND=%s\n' "${BIND:-}"
    STUB
    stub_proxy.chmod 0755
    stub_config = testpath/"stub-config.properties"
    stub_config.write "PORT:18299\nBG_HELPER_URL:http://127.0.0.1:18261\n"
    stub_launcher = stub_root/"pipped"
    stub_launcher.write(
      (libexec/"pipped").read
        .gsub((formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s)
        .gsub((formula_opt_bin("openjdk@21")/"java").to_s, stub_java.to_s)
        .gsub((formula_opt_bin("bun")/"bun").to_s, stub_bun.to_s),
    )
    stub_launcher.chmod 0755
    stub_env = "PIPPED_VAR=#{testpath}/stub-var " \
               "PIPPED_CONFIG=#{stub_config} " \
               "PIPPED_API_URL=https://pipedapi.example.com " \
               "PIPPED_PROXY_URL=https://pipedproxy.example.com " \
               "PIPPED_API_HOST=pipedapi.example.com " \
               "PIPPED_PROXY_HOST=pipedproxy.example.com"

    # Frontend mode renders the copy + three-host nginx config:
    # loopback tap listen, host-based server names, API upstream
    # on the config-parsed backend port (18299, not the default),
    # proxy upstream on the internal loopback port, and the
    # placeholder rewritten to the runtime API URL.
    output = shell_output("#{stub_env} #{stub_launcher} frontend 2>&1")
    assert_match "daemon off;", output
    assert_match "listen 127.0.0.1:18158;", output
    assert_match "server_name localhost;", output
    assert_match "server_name pipedapi.example.com;", output
    assert_match "server_name pipedproxy.example.com;", output
    assert_match "proxy_pass http://127.0.0.1:18299;", output
    assert_match "add_header Cache-Control private always;", output
    assert_match "try_files $uri $uri/ /index.html;", output
    ytproxy = (testpath/"stub-var/run/nginx/ytproxy.conf").read
    assert_match "proxy_pass http://127.0.0.1:18260;", ytproxy
    rendered_js = (testpath/"stub-var/run/frontend/assets/app.js").read
    assert_match "https://pipedapi.example.com/search", rendered_js
    assert_match "https://pipedproxy.example.com/?host=i.ytimg.com", rendered_js
    refute_match(/PIPPED_(API|PROXY)_HOST_PLACEHOLDER/, rendered_js)
    rendered_other = (testpath/"stub-var/run/frontend/assets/other.js").read
    assert_match "https://pipedapi.example.com/other", rendered_other
    refute_match "PIPPED_API_HOST_PLACEHOLDER", rendered_other
    assert_equal "https://pipedapi.example.com\nhttps://pipedproxy.example.com\n",
                 (testpath/"stub-var/run/frontend/.pipped-api-url").read

    # An unchanged PIPPED_API_URL reuses the rendered copy (the
    # sentinel survives); a changed one re-renders it.
    sentinel = testpath/"stub-var/run/frontend/SENTINEL"
    sentinel.write "keep me\n"
    shell_output("#{stub_env} #{stub_launcher} frontend 2>&1")
    assert_path_exists sentinel
    changed_env = stub_env.gsub("https://pipedapi.example.com",
                                "https://api2.example.com")
    shell_output("#{changed_env} #{stub_launcher} frontend 2>&1")
    refute_path_exists sentinel
    assert_match "https://api2.example.com/search",
                 (testpath/"stub-var/run/frontend/assets/app.js").read
    changed_proxy_env = stub_env.gsub("https://pipedproxy.example.com",
                                      "https://proxy2.example.com")
    shell_output("#{changed_proxy_env} #{stub_launcher} frontend 2>&1")
    assert_match "https://proxy2.example.com/?host=i.ytimg.com",
                 (testpath/"stub-var/run/frontend/assets/app.js").read
    assert_match "https://pipedapi.example.com/search",
                 (testpath/"stub-var/run/frontend/assets/app.js").read

    # A relative PIPPED_VAR must be canonicalized before nginx
    # sees it (nginx resolves a relative -c against the -p prefix).
    rel_output = shell_output(
      "cd #{testpath} && PIPPED_CONFIG=#{stub_config} " \
      "PIPPED_VAR=./stub-rel-var #{stub_launcher} frontend 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18158;", rel_output

    # Backend mode runs the jar from the run dir holding the
    # config + VERSION symlinks (the backend reads both from cwd).
    output = shell_output("#{stub_env} #{stub_launcher} backend 2>&1")
    assert_match "stub-java pwd=#{testpath}/stub-var/run/backend", output
    assert_match "-jar #{stub_root}/piped.jar", output
    assert_match "config=PORT:18299", output
    assert_match "version=stub-version", output

    # Proxy/bg-helper modes bind loopback internal ports by env.
    output = shell_output("#{stub_env} #{stub_launcher} proxy 2>&1")
    assert_match "stub-proxy BIND=127.0.0.1:18260", output
    output = shell_output("#{stub_env} #{stub_launcher} bg-helper 2>&1")
    assert_match "stub-bun BG_HELPER_PORT=18261", output
    assert_match "bg-helper/index.js", output
    output = shell_output(
      "PIPPED_BG_HELPER_PORT=19047 #{stub_launcher} bg-helper 2>&1",
    )
    assert_match "stub-bun BG_HELPER_PORT=19047", output

    # 5. Service wiring and honesty stays documented in caveats:
    # external PostgreSQL, three hostnames, the wildcard internal
    # backend bind, and the env-file override. No database secret
    # may leak into the generated unit.
    assert_match "PostgreSQL is required", caveats
    assert_match "THREE HOSTNAMES ARE REQUIRED", caveats
    assert_match "binds all interfaces", caveats
    assert_match "18158", caveats
    assert_match "18259", caveats
    assert_match "pipped.env", caveats
    assert_match "chmod 600", caveats
    generated = service.to_systemd_unit
    assert_match "PIPPED_PORT", generated
    assert_match "PIPPED_PROXY_URL", generated
    assert_match "18158", generated
    assert_match "18260", generated
    assert_match "18261", generated
    refute_match(/changeme/, generated)

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal BACKEND_COMMIT, manifest["backend_commit"]
    assert_equal FRONTEND_COMMIT, manifest["frontend_commit"]
    assert_equal PROXY_COMMIT, manifest["proxy_commit"]
    assert_equal BG_HELPER_COMMIT, manifest["bg_helper_commit"]
  end
end
