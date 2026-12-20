class EnteIo < Formula
  desc "End-to-end encrypted photo storage and 2FA platform (self-hosted)"
  homepage "https://github.com/ente-io/ente"
  url "https://github.com/ente-io/ente/archive/c6fa1324da92856e318c9edb3b0fb5c5464bc43f.tar.gz"
  version "0.0.0.20261219230910-gitc6fa132"
  sha256 "e1d69e5ea3d9e08025a7cfb6d352ec272da3aa7fe632a419703eca366a077a5b"
  license "AGPL-3.0-only"

  livecheck do
    skip "Tracks pinned upstream commit; upstream tags components separately"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "go" => :build
  depends_on "node@24" => :build
  depends_on "rustup" => :build
  depends_on arch: :x86_64
  depends_on :linux
  depends_on "nginx"

  # Honest assessment, verified against the pinned upstream commit
  # 65a5ee9 (2026-12-16) tarball: ente-io/ente is a monorepo whose
  # self-hosted stack is multi-container by default (server/compose.yaml
  # runs museum API, Postgres 15 and MinIO, plus ghcr.io/ente/web
  # serving ten static Next.js app exports). Upstream publishes no
  # release binaries/tarballs for the server or web apps, only rolling
  # Docker images, so this formula builds the self-host stack's
  # components from the pinned commit tarball instead of repacking the
  # images:
  #   * museum (server/): the single Go API server built with
  #     CGO_ENABLED=0 (upstream server/Dockerfile), static, with the
  #     configurations/, migrations/ (356 SQL migrations),
  #     mail-templates/ and web-templates/ trees it loads relative to
  #     its working directory. museum applies its embedded-on-disk SQL
  #     migrations on startup (cmd/museum/main.go).
  #   * web photos + albums exports: `npm ci` then the upstream
  #     `npm run build:photos` and `npm run build:albums` scripts from
  #     web/ (Node 24 per web/Dockerfile; Rust wasm32-unknown-unknown
  #     toolchain for the prelogin/photos wasm crates; Next.js static
  #     export output). The built NEXT_PUBLIC_ENTE_ENDPOINT placeholder
  #     (ENTE_API_ORIGIN_PLACEHOLDER) is rewritten by the launcher at
  #     first start, mirroring the web image entrypoint. The other eight
  #     web apps in the upstream image (accounts, auth, cast, share,
  #     embed, paste, locker, memories/legacy/space) are NOT bundled:
  #     upstream's own quickstart enables only Photos (3000) and public
  #     Albums (3002), and mobile/desktop clients talk to museum alone.
  #   * nginx: serves the static Photos app and an embedded same-origin
  #     reverse proxy (API paths -> museum, optional bucket paths ->
  #     S3) on the tap port 127.0.0.1:18101; albums is served on
  #     upstream's loopback default 127.0.0.1:3002 (museum config
  #     apps.public-albums points there by default).
  # museum's hardcoded metrics listener (:2112, all interfaces upstream)
  # is patched to 127.0.0.1:2112 so no unintended public port is opened.
  #
  # External services are required and never bundled: PostgreSQL (the
  # operator supplies ENTE_DB_USER/ENTE_DB_PASSWORD and a reachable
  # database named ente_db unless overridden) and S3-compatible object
  # storage (ENTE_S3_B2_EU_CEN_* credentials/endpoint/bucket; upstream's
  # compose uses MinIO). The required encryption/hash/JWT secrets
  # (ENTE_KEY_ENCRYPTION, ENTE_KEY_HASH, ENTE_JWT_SECRET) are never
  # generated or baked here: museum's local.yaml ships fixed self-host
  # defaults that must NOT be used for a real instance; generate fresh
  # values (see caveats) and supply them via the brew service env file.
  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files, and the Go module cache, npm and
    # wasm-pack caches must stay sandbox-local (phanpy/openregex
    # pattern). The committed web/.npmrc sets ignore-scripts=true
    # exactly as upstream builds with; the wasm-pack CLI downloads its
    # binary on first invocation and its wasm-bindgen/wasm-opt tools
    # into the isolated HOME cache.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # Go API server (upstream server/Dockerfile: CGO_ENABLED=0,
    # -trimpath). The Go module cache stays under the isolated HOME; no
    # Homebrew prefix path is baked into the binary.
    ENV["CGO_ENABLED"] = "0"
    ENV["GIT_COMMIT"] = version.to_s

    # Patch the hardcoded metrics listener to loopback (upstream binds
    # :2112 on every interface). A source patch keeps the pinned code in
    # place and is documented in caveats; an in-place check fails the
    # build if upstream changes the line rather than silently missing it.
    main_go = buildpath/"server/cmd/museum/main.go"
    metrics_line = 'metricsServer := &http.Server{Addr: ":2112"}'
    odie "metrics listener line not found in server/cmd/museum/main.go" unless main_go.read.include?(metrics_line)
    inreplace main_go, metrics_line, 'metricsServer := &http.Server{Addr: "127.0.0.1:2112"}'

    # Go API server (upstream server/Dockerfile: CGO_ENABLED=0,
    # -trimpath). The Go module cache stays under the build directory's
    # default HOME; no Homebrew prefix path is baked into the binary.
    (libexec/"museum").mkpath
    (buildpath/"server").cd do
      system "go", "build",
             *std_go_args(output: libexec/"museum/museum", ldflags: "-s -w"),
             "-trimpath", "./cmd/museum"
    end
    (libexec/"museum").install "server/configurations",
                               "server/migrations",
                               "server/mail-templates",
                               "server/web-templates"

    # --- Rust wasm toolchain (web/Dockerfile: rustup stable +
    # wasm32-unknown-unknown) -----------------------------------------
    ENV["RUSTUP_HOME"] = (buildpath/".rustup").to_s
    ENV["CARGO_HOME"] = (buildpath/".cargo").to_s
    rustup = formula_opt_bin("rustup")/"rustup"
    system rustup, "toolchain", "install", "stable",
           "--profile", "minimal", "--no-self-update",
           "--target", "wasm32-unknown-unknown"
    system rustup, "default", "stable"
    toolchain_bin = buildpath/".rustup/toolchains/stable-x86_64-unknown-linux-gnu/bin"
    odie "pinned Rust stable toolchain missing: #{toolchain_bin}" unless toolchain_bin.directory?
    ENV.prepend_path "PATH", toolchain_bin.to_s
    ENV.prepend_path "PATH", (formula_opt_bin("rustup")/"rustup").dirname
    ENV["RUSTC"] = (toolchain_bin/"rustc").to_s
    ENV["RUSTDOC"] = (toolchain_bin/"rustdoc").to_s
    ENV["RUSTUP_TOOLCHAIN"] = "stable"
    # Homebrew superenv injects RUSTC_WRAPPER/HOMEBREW_RUSTFLAGS with the
    # host x86_64 target-cpu (e.g. emeraldrapids on hosted runners). That
    # flag is invalid for wasm32-unknown-unknown: `rustc --print cfg`
    # reports no target features, wasm-bindgen's build script then omits
    # the externref exports, and its CLI fails looking for
    # `__wbindgen_externref_table_dealloc`. Clear both for the wasm build.
    ENV.delete("RUSTC_WRAPPER")
    ENV.delete("HOMEBREW_RUSTFLAGS")

    # --- Web static exports (photos + public albums) ------------------
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname
    ENV["NEXT_TELEMETRY_DISABLED"] = "1"
    ENV["NEXT_PUBLIC_ENTE_ENDPOINT"] = "ENTE_API_ORIGIN_PLACEHOLDER"
    ENV["CI"] = "true"

    web_src = buildpath/"web"
    web_src.cd do
      # npm fetch hardening (tap standard, see CONTRIBUTING.md).
      system "npm", "ci", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "build:photos"
      system "npm", "run", "build:albums"
    end

    photos_out = web_src/"apps/photos/out"
    albums_out = web_src/"apps/albums/out"
    odie "Next.js Photos export missing at #{photos_out}" unless (photos_out/"index.html").exist?
    odie "Next.js Albums export missing at #{albums_out}" unless (albums_out/"index.html").exist?
    web_dest = libexec/"web"
    (web_dest/"photos").mkpath
    (web_dest/"albums").mkpath
    cp_r photos_out/".", web_dest/"photos"
    cp_r albums_out/".", web_dest/"albums"

    # Media types for the rendered nginx config, shipped in the keg so
    # the launcher works identically under Homebrew and standalone.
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
          application/manifest+json webmanifest;
          application/pdf pdf;
          application/wasm wasm;
          application/octet-stream bin exe dll deb dmg iso img msi;
          image/gif gif;
          image/jpeg jpeg jpg;
          image/png png;
          image/svg+xml svg;
          image/webp webp;
          image/x-icon ico;
          image/avif avif;
          image/heic heic;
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

    # Self-locating launcher: libexec comes from the launcher's own real
    # path, so the same script works in the Homebrew keg (bin symlink)
    # and in the standalone package. Only the nginx path and the var
    # default are baked below; relocate_ente_io in build-standalone.sh
    # rewrites exactly those two lines for standalone hosts.
    (libexec/"ente-io").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the ente-io Homebrew formula. Do not edit.
      set -euo pipefail

      ENTE_VERSION="__VERSION__"
      ENTE_NGINX="__NGINX__"
      ENTE_VAR_DEFAULT="__VAR__"
      ENTE_GIT_COMMIT="__GIT_COMMIT__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: ente-io

      Runs the self-hosted Ente stack built from upstream ente-io/ente:
      the museum Go API server plus the static Ente Photos and public
      Albums web apps, supervised together with one embedded nginx.
      nginx serves Photos on ENTE_HOST:ENTE_PORT (default
      127.0.0.1:18101), proxies museum API paths on that same origin to
      the internal museum listener (127.0.0.1:8080), optionally proxies
      local S3 bucket paths (ENTE_S3_PROXY_TARGET, default disabled),
      and serves Albums on ENTE_ALBUMS_HOST:ENTE_ALBUMS_PORT (default
      127.0.0.1:3002, matching museum's apps.public-albums default).

      Required environment variables before startup (see formula
      caveats for how to generate the secrets):
        ENTE_KEY_ENCRYPTION                base64 32 random bytes
        ENTE_KEY_HASH                      base64 64 random bytes
        ENTE_JWT_SECRET                    base64url 32 random bytes
        ENTE_DB_USER, ENTE_DB_PASSWORD     PostgreSQL role/password
        ENTE_S3_B2_EU_CEN_KEY              S3 access key
        ENTE_S3_B2_EU_CEN_SECRET           S3 secret key
        ENTE_S3_B2_EU_CEN_ENDPOINT         S3 endpoint URL
        ENTE_S3_B2_EU_CEN_REGION           S3 region
        ENTE_S3_B2_EU_CEN_BUCKET           S3 bucket name

      Optional: ENTE_API_ORIGIN (public origin the built web apps call;
      default http://127.0.0.1:ENTE_PORT, rewritten into the static JS
      bundles on first start), ENTE_APPS_PUBLIC_ALBUMS (default
      http://127.0.0.1:ENTE_ALBUMS_PORT), ENTE_S3_PROXY_TARGET (e.g.
      http://127.0.0.1:3200 to proxy /b2-eu-cen/ and the other
      configured bucket paths on the Photos origin), ENTE_DB_HOST/PORT/
      NAME/SSLMODE, ENTE_API_HOST/ENTE_API_PORT (internal museum bind,
      defaults 127.0.0.1:8080), ENTE_ALBUMS_HOST/ENTE_ALBUMS_PORT
      (default 127.0.0.1:3002), ENTE_S3_ARE_LOCAL_BUCKETS,
      ENTE_S3_USE_PATH_STYLE_URLS and the other ENTE_* config keys.
      USAGE
          exit 0
          ;;
        --version)
          printf 'ente-io %s (upstream ente-io/ente %s)\n' \
            "$ENTE_VERSION" "$ENTE_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'ente-io: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      ENTE_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      ENTE_VAR="${ENTE_VAR:-$ENTE_VAR_DEFAULT}"
      ENTE_HOST="${ENTE_HOST:-127.0.0.1}"
      ENTE_PORT="${ENTE_PORT:-18101}"
      ENTE_API_HOST="${ENTE_API_HOST:-127.0.0.1}"
      ENTE_API_PORT="${ENTE_API_PORT:-8080}"
      ENTE_ALBUMS_HOST="${ENTE_ALBUMS_HOST:-127.0.0.1}"
      ENTE_ALBUMS_PORT="${ENTE_ALBUMS_PORT:-3002}"

      # Hosts are rendered into the generated nginx.conf; accept only a
      # plain host/IPv4 character set, and numeric ports in range.
      host_re='^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$'
      for host in "$ENTE_HOST" "$ENTE_API_HOST" "$ENTE_ALBUMS_HOST"; do
        if [[ ! "$host" =~ $host_re ]]; then
          printf 'ente-io: error: invalid ENTE_HOST/ENTE_API_HOST/ENTE_ALBUMS_HOST: %s\n' "$host" >&2
          exit 1
        fi
      done
      for port in "$ENTE_PORT" "$ENTE_API_PORT" "$ENTE_ALBUMS_PORT"; do
        if [[ ! "$port" =~ ^[0-9]+$ ]] || ((10#$port < 1 || 10#$port > 65535)); then
          printf 'ente-io: error: invalid ENTE_PORT/ENTE_API_PORT/ENTE_ALBUMS_PORT: %s\n' "$port" >&2
          exit 1
        fi
      done
      if [[ "$ENTE_PORT" == "$ENTE_API_PORT" || "$ENTE_PORT" == "$ENTE_ALBUMS_PORT" || "$ENTE_API_PORT" == "$ENTE_ALBUMS_PORT" ]]; then
        printf 'ente-io: error: ENTE_PORT, ENTE_API_PORT and ENTE_ALBUMS_PORT must differ\n' >&2
        exit 1
      fi

      origin_valid() {
        local origin="$1" port
        [[ "$origin" =~ ^https?://[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*(:[0-9]{1,5})?$ ]] || return 1
        if [[ "$origin" =~ :([0-9]+)$ ]]; then
          port="${BASH_REMATCH[1]}"
          if ((10#$port < 1 || 10#$port > 65535)); then
            return 1
          fi
        fi
        return 0
      }
      if [[ -z "${ENTE_API_ORIGIN:-}" ]]; then
        ENTE_API_ORIGIN="http://127.0.0.1:${ENTE_PORT}"
      fi
      if [[ -z "${ENTE_APPS_PUBLIC_ALBUMS:-}" ]]; then
        ENTE_APPS_PUBLIC_ALBUMS="http://127.0.0.1:${ENTE_ALBUMS_PORT}"
      fi
      if ! origin_valid "$ENTE_API_ORIGIN"; then
        printf 'ente-io: error: invalid ENTE_API_ORIGIN: %s (expected a bare http(s) origin)\n' "$ENTE_API_ORIGIN" >&2
        exit 1
      fi
      if ! origin_valid "$ENTE_APPS_PUBLIC_ALBUMS"; then
        printf 'ente-io: error: invalid ENTE_APPS_PUBLIC_ALBUMS: %s (expected a bare http(s) origin)\n' "$ENTE_APPS_PUBLIC_ALBUMS" >&2
        exit 1
      fi
      if [[ -n "${ENTE_S3_PROXY_TARGET:-}" ]] && ! origin_valid "$ENTE_S3_PROXY_TARGET"; then
        printf 'ente-io: error: invalid ENTE_S3_PROXY_TARGET: %s (expected a bare http(s) origin)\n' "$ENTE_S3_PROXY_TARGET" >&2
        exit 1
      fi

      # Required secrets and service endpoints: fail closed naming every
      # missing variable, before touching the var tree or starting any
      # process. The built-in local.yaml defaults are dev placeholders.
      missing=0
      for var in \
        ENTE_KEY_ENCRYPTION ENTE_KEY_HASH ENTE_JWT_SECRET \
        ENTE_DB_USER ENTE_DB_PASSWORD \
        ENTE_S3_B2_EU_CEN_KEY ENTE_S3_B2_EU_CEN_SECRET \
        ENTE_S3_B2_EU_CEN_ENDPOINT ENTE_S3_B2_EU_CEN_REGION \
        ENTE_S3_B2_EU_CEN_BUCKET; do
        if [[ -z "${!var:-}" ]]; then
          printf 'ente-io: %s is not set (see formula caveats / --help)\n' "$var" >&2
          missing=1
        fi
      done
      if ((missing)); then
        exit 1
      fi

      export ENTE_DB_HOST="${ENTE_DB_HOST:-127.0.0.1}"
      export ENTE_DB_PORT="${ENTE_DB_PORT:-5432}"
      export ENTE_DB_NAME="${ENTE_DB_NAME:-ente_db}"
      export ENTE_DB_SSLMODE="${ENTE_DB_SSLMODE:-disable}"
      export ENTE_HTTP_HOST="$ENTE_API_HOST"
      export ENTE_HTTP_PORT="$ENTE_API_PORT"
      export ENTE_APPS_PUBLIC_ALBUMS
      export GIT_COMMIT="${GIT_COMMIT:-$ENTE_GIT_COMMIT}"

      # Render the static web exports into the var tree once per
      # package version + API origin (the placeholder rewrite is
      # one-shot, mirroring the upstream web image entrypoint).
      # Create the var root and any missing ancestors traversable even
      # under a restrictive supervisor umask (077): nginx workers run
      # unprivileged and must reach the public web tree. Private run/log
      # files still inherit the caller's umask below.
      (umask 022; mkdir -p "$ENTE_VAR")
      var_dir_abs="$(cd "$ENTE_VAR" && pwd -P)"
      run_dir="$ENTE_VAR/run"
      mkdir -p "$run_dir/logs" \
        "$run_dir/tmp/client_body" "$run_dir/tmp/proxy" \
        "$run_dir/tmp/fastcgi" "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
      run_dir="$(cd "$run_dir" && pwd -P)"
      web_dir="$ENTE_VAR/web"
      web_marker="${ENTE_VERSION}|${ENTE_API_ORIGIN}"
      if [[ ! -f "$web_dir/photos/index.html" ||
            ! -f "$web_dir/albums/index.html" ||
            "$(cat "$web_dir/.ente-web-origin" 2>/dev/null || true)" != "$web_marker" ]]; then
        rm -rf "$web_dir"
        mkdir -p "$web_dir"
        cp -R "$ENTE_LIBEXEC/web/photos" "$web_dir/photos"
        cp -R "$ENTE_LIBEXEC/web/albums" "$web_dir/albums"
        replacement="${ENTE_API_ORIGIN//\\/\\\\}"
        replacement="${replacement//&/\\&}"
        replacement="${replacement//|/\\|}"
        while IFS= read -r -d '' file; do
          if grep -qF "ENTE_API_ORIGIN_PLACEHOLDER" "$file" 2>/dev/null; then
            sed -i "s|ENTE_API_ORIGIN_PLACEHOLDER|${replacement}|g" "$file"
          fi
        done < <(find "$web_dir" -type f -name '*.js' -print0)
        printf '%s\n' "$web_marker" > "$web_dir/.ente-web-origin"
      fi
      # Explicit worker-readable public assets and traversal on their
      # ancestors on EVERY start, including when the cache marker above
      # preserved an existing owner-only (0700/0600) tree: a root
      # standalone launch under umask 077 otherwise leaves files nginx's
      # unprivileged workers cannot serve. Keep run/log files private.
      pkg_root="$(dirname "$ENTE_LIBEXEC")"
      repair_dir="$var_dir_abs"
      while [[ "$repair_dir" == "$pkg_root"/* ]]; do
        chmod 0755 "$repair_dir"
        repair_dir="$(dirname "$repair_dir")"
      done
      chmod 0755 "$var_dir_abs" "$web_dir"
      find "$web_dir" -type d -exec chmod 0755 {} +
      find "$web_dir" -type f -exec chmod 0644 {} +

      cp "$ENTE_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
      # Escape path/quotes for the nginx heredoc below.
      nginx_run_dir="${run_dir//\\/\\\\}"
      nginx_run_dir="${nginx_run_dir//\"/\\\"}"
      nginx_web_dir="${web_dir//\\/\\\\}"
      nginx_web_dir="${nginx_web_dir//\"/\\\"}"
      nginx_museum_dir="${ENTE_LIBEXEC//\\/\\\\}"
      nginx_museum_dir="${nginx_museum_dir//\"/\\\"}"

      s3_proxy_conf=""
      if [[ -n "${ENTE_S3_PROXY_TARGET:-}" ]]; then
        s3_proxy_conf="    location ~ ^/(b2-eu-cen|wasabi-eu-central-2-v3|scw-eu-fr-v3)(/|\$) {
              proxy_pass ${ENTE_S3_PROXY_TARGET};
              proxy_set_header Host \$http_host;
              proxy_http_version 1.1;
              proxy_request_buffering off;
              proxy_buffering off;
              proxy_read_timeout 300s;
          }"
      fi

      rm -f "$run_dir/nginx.pid"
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
          server_tokens off;
          client_max_body_size 0;
          proxy_request_buffering off;
          proxy_http_version 1.1;
          server {
              listen ${ENTE_HOST}:${ENTE_PORT};
              server_name localhost;
              root "$nginx_web_dir/photos";
              index index.html;
              location = /passkeys/finish { try_files /passkeys/finish.html =404; }
              location = /passkeys/recover { try_files /passkeys/recover.html =404; }
              location ~ ^/(account|admin|anon-identity|anon-profiles|attachments|authenticator|billing|cast|collection|collection-actions|collections|comments|comments-reactions|contacts|conversations|custom-domain|diff|discount|discussions|email|email-hash|emails-from-hashes|email-subscriptions|emergency-contacts|entity|events|family|feed|file|file-data|file-link|files|fire|friends|info|key|legacy-kits|link|listmonk|mail|memory-share|messages|multipart-upload-url|notifications|participants|pass-info|passkeys|paste|pending-files|ping|posts|pq-key|profile|public-collection|public-memory|push|reactions|remote-store|rotate|slug|social|space|spaces|storage-bonus|thumbnail|trash|unread|upload-url|uploads|user|user-entity|users|verify-password)(/|\$) {
                  proxy_pass http://${ENTE_API_HOST}:${ENTE_API_PORT};
                  proxy_set_header Host \$http_host;
                  proxy_set_header X-Real-IP \$remote_addr;
                  proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
                  proxy_set_header X-Forwarded-Proto \$scheme;
                  proxy_read_timeout 300s;
              }
      ${s3_proxy_conf}
              location / { try_files \$uri \$uri.html \$uri/ /index.html; }
          }
          server {
              listen ${ENTE_ALBUMS_HOST}:${ENTE_ALBUMS_PORT};
              server_name localhost;
              root "$nginx_web_dir/albums";
              index index.html;
              location / { try_files \$uri \$uri.html \$uri/ /index.html; }
          }
      }
      EOF

      museum_pid=""
      nginx_pid=""
      cleanup() {
        trap - EXIT INT TERM
        if [[ -n "$nginx_pid" ]]; then kill "$nginx_pid" 2>/dev/null || true; fi
        if [[ -n "$museum_pid" ]]; then kill "$museum_pid" 2>/dev/null || true; fi
        wait 2>/dev/null || true
      }
      trap cleanup EXIT INT TERM

      (cd "$nginx_museum_dir/museum" && exec "$nginx_museum_dir/museum/museum") &
      museum_pid=$!
      "$ENTE_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;' &
      nginx_pid=$!

      status=0
      while kill -0 "$museum_pid" 2>/dev/null && kill -0 "$nginx_pid" 2>/dev/null; do
        sleep 1
      done
      if ! kill -0 "$museum_pid" 2>/dev/null; then
        wait "$museum_pid" || status=$?
      else
        wait "$nginx_pid" || status=$?
      fi
      cleanup
      if ((status == 0)); then
        printf 'ente-io: museum or nginx exited unexpectedly\n' >&2
        exit 1
      fi
      exit "$status"
    EOS
    (libexec/"ente-io").chmod 0755
    {
      "__VERSION__"    => version.to_s,
      "__NGINX__"      => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"        => (var/"ente-io").to_s,
      "__GIT_COMMIT__" => "65a5ee9",
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"ente-io", placeholder, escaped
    end

    bin.install_symlink libexec/"ente-io"

    pkgshare.mkpath
    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:    "cpu",
      version:    version.to_s,
      arch:       Hardware::CPU.arch.to_s,
      runtime:    "go+node+nginx",
      upstream:   "ente-io/ente@65a5ee938a5c790647458f9a883c1048d3b3daee",
      components: ["museum", "photos-web", "albums-web"],
    )
  end

  def caveats
    <<~EOS
      ente-io (#{version}) packages the self-hosted Ente stack from the
      pinned upstream commit 65a5ee9: the museum Go API server plus the
      static Ente Photos and public Albums web apps, supervised together
      with an embedded nginx. Upstream's own quickstart stack is multi-
      container (museum, Postgres 15, MinIO/S3 and the ghcr.io/ente/web
      image); this keg replaces the images with a source build and runs
      museum + nginx as one service. The other upstream web apps
      (accounts, auth, cast, share, embed, paste, locker, memories,
      legacy, space, photobook) are NOT bundled; upstream's quickstart
      enables only Photos and Albums, and the mobile/desktop apps talk
      to museum directly.

      Services and ports (all plain HTTP; front with your own TLS reverse
      proxy for LAN/public use):
        Photos + API/S3 proxy   ENTE_HOST:ENTE_PORT  default 127.0.0.1:18101
        Albums (public links)   ENTE_ALBUMS_HOST:ENTE_ALBUMS_PORT
                                default 127.0.0.1:3002
        museum internal API     ENTE_API_HOST:ENTE_API_PORT
                                default 127.0.0.1:8080
        museum metrics (patched) 127.0.0.1:2112
      nginx proxies museum API paths on the Photos origin to the internal
      museum listener, so ENTE_API_ORIGIN can be the same origin as the
      Photos app (default http://127.0.0.1:18101). Set
      ENTE_APPS_PUBLIC_ALBUMS to the public origin where the Albums app is
      reachable; museum embeds it in public share links. Both origins
      are baked into the web bundles at FIRST start only (mirroring the
      upstream web image entrypoint, which replaces
      ENTE_API_ORIGIN_PLACEHOLDER in the built JS); to change them later,
      remove $ENTE_VAR/web or reinstall. The launcher rewrites the web
      copy under var/ente-io/web (ENTE_VAR overrides the default var
      path).

      PostgreSQL is required and not bundled. Create a database and role
      (upstream's compose uses database ente_db) and supply at least:
        ENTE_DB_USER, ENTE_DB_PASSWORD
      Optional ENTE_DB_HOST/PORT/NAME/SSLMODE default to
      127.0.0.1/5432/ente_db/disable. museum applies its 356 SQL
      migrations automatically on every start (golang-migrate Up).

      S3-compatible object storage is required and not bundled. Upstream's
      compose provisions a local MinIO with buckets b2-eu-cen,
      wasabi-eu-central-2-v3 and scw-eu-fr-v3; any S3-compatible endpoint
      works. Required minimum (bucket b2-eu-cen is the hot store):
        ENTE_S3_B2_EU_CEN_KEY, ENTE_S3_B2_EU_CEN_SECRET,
        ENTE_S3_B2_EU_CEN_ENDPOINT, ENTE_S3_B2_EU_CEN_REGION,
        ENTE_S3_B2_EU_CEN_BUCKET
      For a local HTTP MinIO, set ENTE_S3_ARE_LOCAL_BUCKETS=true and
      ENTE_S3_USE_PATH_STYLE_URLS=true. The endpoint must be reachable
      by BOTH the museum server and users' browsers because museum
      returns presigned S3 URLs. To keep a local MinIO behind the single
      Photos origin, set ENTE_S3_B2_EU_CEN_ENDPOINT to that origin and
      set ENTE_S3_PROXY_TARGET=http://127.0.0.1:3200: nginx then proxies
      /b2-eu-cen/, /wasabi-eu-central-2-v3/ and /scw-eu-fr-v3/ paths to
      the target while preserving the Host header (SigV4 signature).
      Otherwise point the bucket endpoint directly at your external S3
      service and leave ENTE_S3_PROXY_TARGET unset.

      Generate the required secrets FRESH; do not use museum's shipped
      local.yaml development defaults (the launcher still requires these
      variables to be set explicitly, but they must be real values):
        ENTE_KEY_ENCRYPTION  openssl rand -base64 32   (32 bytes, base64)
        ENTE_KEY_HASH        openssl rand -base64 64   (64 bytes, base64)
        ENTE_JWT_SECRET      openssl rand -base64 32 | tr '+/' '-_'  (32 bytes, base64url)
      Losing ENTE_KEY_ENCRYPTION/ENTE_KEY_HASH makes stored user email
      encryption/hashes unrecoverable; keep backups offline.

      For the brew-managed service, supply all required variables via
      the per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+; it persists across upgrades).
      Never commit them to this formula's environment_variables. Resolve
      the config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/ente-io.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), e.g. the secrets
      above, ENTE_DB_USER/ENTE_DB_PASSWORD and the five
      ENTE_S3_B2_EU_CEN_* variables, then restart the (non-sudo) user
      service:
        brew services restart ente-io
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or run `ente-io` directly with the
      variables set in your shell instead of via the service. On a
      multi-user host note that Homebrew emits the generated user unit
      mode 0644 with the merged environment; avoid the brew service with
      real secrets there and use your own supervisor.

      Configure optional museum integrations (SMTP for OTP emails,
      WeChat/Stripe/Apple billing, passkeys, admin list) with the
      corresponding ENTE_* environment variables (nested keys map to
      uppercase with dots/hyphens replaced by underscores, e.g.
      smtp.host -> ENTE_SMTP_HOST, apps.public-albums ->
      ENTE_APPS_PUBLIC_ALBUMS) or place a custom museum.yaml in the
      working directory; see server/configurations/local.yaml in the
      pinned source for the full surface. Without SMTP configured,
      verification OTPs appear only in the museum logs
      (#{var}/log/ente-io.log for the brew service).

      Verify a running instance from the host:
        curl http://127.0.0.1:18101/ping
      (returns a JSON message "pong" once museum has connected to
      PostgreSQL and run its migrations). The Photos UI is at
      http://127.0.0.1:18101/ and its API proxy paths live on the same
      origin. The internal album server on 127.0.0.1:3002 must be
      exposed via your reverse proxy (as its own hostname/origin) for
      public album links to open; configure ENTE_APPS_PUBLIC_ALBUMS to
      that public origin.

      Licence: upstream ente-io/ente is AGPL-3.0-only. Running a modified
      version as a network service carries AGPL source-offer
      obligations; review upstream LICENSE. Use the service on loopback
      or behind TLS only; never expose the plain-HTTP binds raw to an
      untrusted network.

      The standalone package (pkg/packages.json) ships the same launcher,
      museum binary/trees/static exports and nginx mime types. Its
      relocation rewrites the baked nginx path to `nginx` from PATH (the
      host must provide nginx) and the var default to
      <package>/var/ente-io (ENTE_VAR still overrides), so no Homebrew
      prefix is needed at runtime.
    EOS
  end

  service do
    run [opt_bin/"ente-io"]
    keep_alive true
    working_dir var
    environment_variables PATH:                    std_service_path_env,
                          ENTE_HOST:               "127.0.0.1",
                          ENTE_PORT:               "18101",
                          ENTE_API_ORIGIN:         "http://127.0.0.1:18101",
                          ENTE_APPS_PUBLIC_ALBUMS: "http://127.0.0.1:3002"
    log_path var/"log/ente-io.log"
    error_log_path var/"log/ente-io.log"
  end

  test do
    assert_predicate bin/"ente-io", :executable?
    shell_output("bash -n #{libexec}/ente-io")

    help = shell_output("#{bin}/ente-io --help")
    assert_match "Usage: ente-io", help
    assert_match "18101", help
    assert_match "ENTE_KEY_ENCRYPTION", help
    assert_match "ENTE_S3_B2_EU_CEN", help

    version_out = shell_output("#{bin}/ente-io --version")
    assert_match "ente-io #{version} (upstream ente-io/ente #{version})", version_out

    # Invalid bind/port values are rejected before any filesystem or
    # nginx work.
    output = shell_output("ENTE_PORT=abc #{bin}/ente-io 2>&1", 1)
    assert_match "invalid ENTE_PORT", output
    output = shell_output("ENTE_HOST='bad host' #{bin}/ente-io 2>&1", 1)
    assert_match "invalid ENTE_HOST", output

    # Required secrets/endpoints are checked before touching the var
    # tree; with a scrubbed environment the launcher names the missing
    # variables and exits 1.
    output = shell_output(
      "env -i PATH=#{ENV.fetch("PATH", nil)} HOME=#{testpath} #{bin}/ente-io 2>&1",
      1,
    )
    assert_match "ENTE_KEY_ENCRYPTION", output
    assert_match "ENTE_DB_PASSWORD", output
    assert_match "ENTE_S3_B2_EU_CEN_BUCKET", output

    # Keg layout: museum binary + runtime trees and the two static web
    # exports.
    assert_predicate libexec/"museum/museum", :executable?
    assert_path_exists libexec/"museum/configurations/local.yaml"
    refute_empty Dir[libexec/"museum/migrations/*.sql"]
    refute_empty Dir[libexec/"museum/mail-templates/*.html"]
    refute_empty Dir[libexec/"museum/web-templates/*"]
    assert_path_exists libexec/"web/photos/index.html"
    assert_path_exists libexec/"web/albums/index.html"
    refute_empty Dir[libexec/"web/photos/**/*.js"]
    refute_empty Dir[libexec/"web/albums/**/*.js"]
    assert_path_exists libexec/"nginx-mime.types"

    launcher = (libexec/"ente-io").read
    assert_match "ENTE_API_ORIGIN_PLACEHOLDER", launcher
    assert_match "proxy_pass http://${ENTE_API_HOST}:${ENTE_API_PORT}", launcher

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
