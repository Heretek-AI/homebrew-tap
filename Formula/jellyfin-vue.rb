class JellyfinVue < Formula
  desc "Alternative browser-based web client for Jellyfin (Vue.js)"
  homepage "https://github.com/jellyfin/jellyfin-vue"
  url "https://github.com/jellyfin/jellyfin-vue/archive/112c143f91b7c65c2d9425e4d3292cd46bb458f9.tar.gz"
  version "0.3.1.20261202000227-git112c143"
  sha256 "2ec0cc03e309c6ba60a6496ca5d26c2610a7a314cda2e8b3fa1d1db875f1755d"
  license "GPL-3.0-only"

  livecheck do
    skip "Tracks pinned upstream commit; upstream tags stopped at 0.3.1 and publishes no stable releases"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "node@24" => :build
  depends_on "pnpm" => :build
  depends_on "nginx"

  # Honest assessment, verified against upstream at the pinned commit
  # 112c143f91b7c65c2d9425e4d3292cd46bb458f9 (master, 2026-12-02,
  # package.json 0.3.1; upstream's last tag is the 2023 prerelease
  # 0.3.1 and the README states there are no stable releases yet):
  # Jellyfin Vue (jellyfin/jellyfin-vue) is an experimental,
  # browser-only Vue 3 client for a Jellyfin server -- a pure static
  # SPA with no server process, no database, no account system, and
  # no server-side state. Upstream publishes Docker images
  # (packaging/docker/Dockerfile) built with `node:24-slim`:
  # `corepack pnpm ci && corepack pnpm build` in packages/frontend
  # (engines node >=24.11 <25, packageManager pnpm@12.15.0; Vite
  # build mode production with IS_STABLE=0 and COMMIT_HASH set) and
  # serves packages/frontend/dist/ with nginx using
  # packaging/docker/contents/nginx.conf (index.html fallback for
  # Vue Router history mode). This formula mirrors that build and
  # serving stage from the pinned commit tarball instead of
  # repacking the container image: Node 24 + pnpm are build-only,
  # nginx is the sole runtime dependency, and the keg is text-only
  # (built static site under libexec/site + a self-locating launcher
  # that renders its nginx config under var/jellyfin-vue/run/nginx
  # at every launch and execs brew nginx in the foreground).
  #
  # Runtime configuration mirrors upstream packaging/docker/contents/
  # setup.sh: the upstream image rewrites the mutable assets
  # config.json before nginx starts from HISTORY_ROUTER_MODE,
  # DISABLE_SERVER_SELECTION and DEFAULT_SERVERS. This launcher
  # renders that same config.json into the nginx run tree on every
  # launch from those variables (or copies an operator-supplied
  # JELLYFIN_VUE_CONFIG_FILE verbatim when set); the immutable share/
  # jellyfin-vue/config.json stays the pristine upstream sample for
  # operators and the ProxmoxVE installer to seed an editable copy.
  # The browser fetches config.json relative to / with cache:no-store.
  #
  # The client itself performs the runtime external fetches from the
  # user's browser to whichever Jellyfin server the user points it at
  # (README privacy disclaimer: nothing else is contacted). There are
  # no default accounts or credentials; authentication and media data
  # belong to the user's Jellyfin server, and browser-side state lives
  # in localStorage/IndexedDB on each device.
  #
  # License: GPL-3.0-only (root package.json and LICENSE).
  #
  # Upstream's Vite build uses base "./" and the browser fetches runtime
  # config.json relative to the document URL. A refresh on a nested
  # history route (for example /server/login) would otherwise resolve
  # relative assets and config.json under that route path -- receiving
  # index.html from the SPA fallback instead of the real response -- so
  # anchor the root-mounted site with <base href="/"> before serving.
  def anchor_site_index(site_dir)
    index_file = site_dir/"index.html"
    index_html = index_file.read
    unless index_html.match?(/<head[^>]*>/i)
      odie "static site index.html missing <head> element"
    end
    return if index_html.match?(/<base\b/i)

    anchored = index_html.sub(/<head[^>]*>/i) do |head|
      %Q(#{head}\n    <base href="/">)
    end
    index_file.write(anchored)
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # pnpm store must stay sandbox-local (same pattern as
    # mermaid-live-editor/openregex/phanpy).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # node@24 is keg-only; lifecycle/build scripts resolve `node`/
    # `pnpm` from PATH, so put its bin first (bluesky-pds pattern;
    # harmless while it is linked).
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname

    # Match the published image's build environment: CI disables
    # interactive prompts, IS_STABLE=0 plus COMMIT_HASH=<source sha>
    # mirror the push_release workflow's Docker build args (the
    # upstream unstable image sets IS_STABLE=0 and COMMIT_HASH).
    # Derive the commit identity from the selected commit-archive URL
    # so the updater's URL/version bump keeps upstream's virtual:commit
    # module (the Settings commit link) aligned with the tarball.
    commit_hash = active_spec.url.to_s[%r{/archive/([0-9a-f]{40})\.tar\.gz\z}, 1]
    odie "cannot derive COMMIT_HASH from source URL: #{active_spec.url}" if commit_hash.nil?
    ENV["CI"] = "true"
    ENV["IS_STABLE"] = "0"
    ENV["COMMIT_HASH"] = commit_hash

    # Upstream's Dockerfile builds from packages/frontend with
    # `corepack pnpm ci && corepack pnpm build`; pnpm honors the
    # packageManager pin in package.json/pnpm-lock.yaml and installs
    # the frozen workspace closure. Serialize network fetches and
    # allow generous per-request timeouts (tap egress hardening; pnpm
    # keeps its own retry backoff from pnpm-workspace.yaml).
    Dir.chdir buildpath/"packages/frontend" do
      system "pnpm", "install", "--frozen-lockfile",
             "--network-concurrency=1",
             "--fetch-timeout=120000"
      system "pnpm", "build"
    end

    dist = buildpath/"packages/frontend/dist"
    odie "static site index.html missing from pnpm build output" unless (dist/"index.html").exist?
    odie "runtime config.json missing from pnpm build output" unless (dist/"config.json").exist?

    site_dir = libexec/"site"
    site_dir.mkpath
    cp_r buildpath/"packages/frontend/dist/.", site_dir
    anchor_site_index(site_dir)

    # Pristine upstream sample for operators and the ProxmoxVE
    # installer to seed an editable config.json outside the versioned
    # tap keg; the built site copy is the same file.
    pkgshare.mkpath
    cp buildpath/"packages/frontend/public/config.json", pkgshare/"config.json"

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone
    # (mermaid-live-editor/openregex/phanpy pattern).
    (libexec/"nginx-mime.types").write <<~MIME
      types {
          text/html html htm shtml;
          text/css css;
          text/javascript js mjs;
          text/markdown md;
          text/plain txt;
          text/xml xml;
          application/json json importmap.json;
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
          font/woff woff;
          font/woff2 woff2;
          font/ttf ttf;
          font/otf otf;
          audio/mpeg mp3;
          audio/ogg ogg;
          audio/wav wav;
          video/mp4 mp4;
          video/webm webm;
          video/x-matroska mkv;
      }
    MIME

    # Self-locating launcher (phanpy/mermaid-live-editor pattern):
    # libexec is derived from the script's own real path, so the same
    # script works from the keg (bin/ symlink) and from the standalone
    # package. Only the nginx path and the var default are baked
    # below; the standalone relocation rewrites exactly those two
    # lines.
    (libexec/"jellyfin-vue").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the jellyfin-vue Homebrew formula. Do not edit.
      set -euo pipefail

      JELLYFIN_VUE_VERSION="__VERSION__"
      JELLYFIN_VUE_NGINX="__NGINX__"
      JELLYFIN_VUE_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: jellyfin-vue

      Serves the Jellyfin Vue static web client (upstream
      jellyfin/jellyfin-vue) with nginx in the foreground, mirroring
      upstream's Docker nginx stage. Jellyfin Vue is an experimental
      browser-only Vue client: point the browser at your own Jellyfin
      server; there is no server-side account, database, or state on
      this host.

      Binds JELLYFIN_VUE_HOST/JELLYFIN_VUE_PORT (defaults 127.0.0.1/
      18114; upstream's Docker nginx listens on port 80). The nginx
      config and runtime config.json render under
      $JELLYFIN_VUE_VAR/run/nginx at every launch (default
      var/jellyfin-vue). Set JELLYFIN_VUE_CONFIG_FILE to serve an
      existing config.json verbatim instead of generating one from
      DEFAULT_SERVERS, HISTORY_ROUTER_MODE and DISABLE_SERVER_SELECTION
      (upstream Docker setup.sh semantics).
      USAGE
          exit 0
          ;;
        --version)
          printf 'jellyfin-vue %s (upstream jellyfin/jellyfin-vue %s)\n' \
            "$JELLYFIN_VUE_VERSION" "$JELLYFIN_VUE_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'jellyfin-vue: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      JELLYFIN_VUE_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      JELLYFIN_VUE_VAR="${JELLYFIN_VUE_VAR:-$JELLYFIN_VUE_VAR_DEFAULT}"
      JELLYFIN_VUE_PORT="${JELLYFIN_VUE_PORT:-18114}"
      JELLYFIN_VUE_HOST="${JELLYFIN_VUE_HOST:-127.0.0.1}"
      # These values are rendered into the generated nginx.conf below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$JELLYFIN_VUE_PORT" =~ ^[0-9]+$ ]] \
        || ((10#$JELLYFIN_VUE_PORT < 1 || 10#$JELLYFIN_VUE_PORT > 65535)); then
        printf 'jellyfin-vue: error: invalid JELLYFIN_VUE_PORT: %s\n' "$JELLYFIN_VUE_PORT" >&2
        exit 1
      fi
      if [[ ! "$JELLYFIN_VUE_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'jellyfin-vue: error: invalid JELLYFIN_VUE_HOST: %s\n' "$JELLYFIN_VUE_HOST" >&2
        exit 1
      fi

      run_dir="$JELLYFIN_VUE_VAR/run/nginx"
      # nginx compiles `$` in quoted path tokens as a variable reference
      # even inside double quotes, and `\$` does not escape it, so a
      # package or runtime path containing `$` cannot be served. Fail
      # before writing the config rather than producing an nginx.conf
      # that `nginx -t` rejects at startup. Space/quote/backslash in
      # the path stay supported via the escaping below.
      case "$JELLYFIN_VUE_LIBEXEC:$run_dir" in
      *\$*)
        printf 'jellyfin-vue: error: package path must not contain a literal dollar sign ($)\n' >&2
        exit 1
        ;;
      esac
      mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
        "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
        "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
      # Run-tree directories must stay traversable and config.json
      # world-readable: nginx workers drop privileges after the master
      # starts, and the ProxmoxVE systemd unit uses UMask=0077. The
      # rendered config.json is public browser configuration (plus the
      # public initial-state-site files), never a secret store.
      chmod 0755 "$JELLYFIN_VUE_VAR" "$JELLYFIN_VUE_VAR/run" "$run_dir" \
        "$run_dir/logs" "$run_dir/tmp" "$run_dir/tmp/client_body" \
        "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
        "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
      # In the standalone layout the default state tree is the sibling
      # <package>/var/jellyfin-vue of libexec; mkdir -p above may have
      # created the package-owned <package>/var under a restrictive umask
      # (the ProxmoxVE systemd unit uses UMask=0077), leaving unprivileged
      # nginx workers unable to traverse it. Widen only that package-owned
      # ancestor, never an operator-selected var parent outside the package.
      var_parent="$(dirname -- "$(cd "$JELLYFIN_VUE_VAR" && pwd -P)")"
      package_var="$(cd "$JELLYFIN_VUE_LIBEXEC/.." && pwd -P)/var"
      if [[ "$var_parent" == "$package_var" ]]; then
        chmod 0755 "$package_var"
      fi
      # Canonicalize run_dir before rendering nginx.conf and passing it
      # to nginx: nginx resolves a relative -c filename against the -p
      # prefix, so a relative JELLYFIN_VUE_VAR would look for
      # <run_dir>./state/run/nginx/nginx.conf and fail to start.
      run_dir="$(cd "$run_dir" && pwd -P)"
      # Recheck the canonical runtime path: JELLYFIN_VUE_VAR may
      # traverse a symlink to a directory whose canonical name contains
      # `$`, which the lexical check above cannot see. Fail before
      # copying mime.types or rendering nginx.conf.
      case "$run_dir" in
      *\$*)
        printf 'jellyfin-vue: error: runtime path must not contain a literal dollar sign ($)\n' >&2
        exit 1
        ;;
      esac
      cp "$JELLYFIN_VUE_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
      # Escape path values for the rendered nginx.conf: a quote or
      # backslash in JELLYFIN_VUE_VAR (or in an install prefix) would
      # otherwise terminate the quoted nginx token early and nginx
      # would reject the remainder. Backslashes are escaped first,
      # then quotes.
      nginx_run_dir="${run_dir//\\/\\\\}"
      nginx_run_dir="${nginx_run_dir//\"/\\\"}"
      nginx_libexec="${JELLYFIN_VUE_LIBEXEC//\\/\\\\}"
      nginx_libexec="${nginx_libexec//\"/\\\"}"

      config_tmp="$run_dir/config.json.tmp"
      if [[ -n "${JELLYFIN_VUE_CONFIG_FILE:-}" ]]; then
        # Operator-managed editable config.json (the ProxmoxVE
        # installer seeds one from share/jellyfin-vue/config.json and
        # points JELLYFIN_VUE_CONFIG_FILE at it): serve it verbatim.
        if [[ ! -s "$JELLYFIN_VUE_CONFIG_FILE" ]]; then
          printf 'jellyfin-vue: error: JELLYFIN_VUE_CONFIG_FILE is missing or empty: %s\n' \
            "$JELLYFIN_VUE_CONFIG_FILE" >&2
          exit 1
        fi
        cp "$JELLYFIN_VUE_CONFIG_FILE" "$config_tmp"
      else
        # Mirror upstream packaging/docker/contents/setup.sh:
        # HISTORY_ROUTER_MODE=0 selects hash routes and anything else
        # (including unset) selects history; DISABLE_SERVER_SELECTION=1
        # sets allowServerSelection=false; DEFAULT_SERVERS is a
        # comma-separated list of default Jellyfin server URLs (jq
        # `split(",")` in upstream, with empty entries skipped here).
        if [[ "${HISTORY_ROUTER_MODE:-}" == "0" ]]; then
          router_mode="hash"
        else
          router_mode="history"
        fi
        if [[ "${DISABLE_SERVER_SELECTION:-}" == "1" ]]; then
          allow_server_selection="false"
        else
          allow_server_selection="true"
        fi
        servers_json=""
        if [[ -n "${DEFAULT_SERVERS:-}" ]]; then
          case "$DEFAULT_SERVERS" in
            *'"'* | *\\* | *$'\n'* | *$'\r'* | *$'\t'*)
              printf 'jellyfin-vue: error: DEFAULT_SERVERS contains unsupported characters\n' >&2
              exit 1
              ;;
          esac
          remaining="$DEFAULT_SERVERS"
          while :; do
            if [[ "$remaining" == *","* ]]; then
              server="${remaining%%,*}"
              remaining="${remaining#*,}"
              more=1
            else
              server="$remaining"
              remaining=""
              more=0
            fi
            if [[ -n "$server" ]]; then
              if [[ -n "$servers_json" ]]; then
                servers_json+=", "
              fi
              servers_json+="\"$server\""
            fi
            if ((more == 0)); then
              break
            fi
          done
        fi
        printf '{\n  "defaultServerURLs": [%s],\n  "allowServerSelection": %s,\n  "routerMode": "%s"\n}\n' \
          "$servers_json" "$allow_server_selection" "$router_mode" >"$config_tmp"
      fi
      chmod 0644 "$config_tmp"
      mv -f "$config_tmp" "$run_dir/config.json"

      # Rendered on every launch from the current env, so host/port and
      # config overrides take effect on the next (re)start. config.json
      # is aliased from the writable run tree (upstream chowns its
      # assets/config.json for runtime edits); router history mode
      # needs the index.html fallback (upstream nginx.conf try_files).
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
              listen ${JELLYFIN_VUE_HOST}:${JELLYFIN_VUE_PORT};
              server_name localhost;
              root "$nginx_libexec/site";
              index index.html;
              location = /config.json {
                  alias "$nginx_run_dir/config.json";
                  add_header Cache-Control "no-store";
              }
              location / { try_files \$uri \$uri/ /index.html; }
          }
      }
      EOF
      exec "$JELLYFIN_VUE_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
    EOS
    (libexec/"jellyfin-vue").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"jellyfin-vue").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"jellyfin-vue", placeholder, escaped
    end

    bin.install_symlink libexec/"jellyfin-vue"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node+nginx",
    )
  end

  # The launcher renders its nginx runtime tree (conf, mime copy, logs,
  # temp paths, pid, config.json) under var/jellyfin-vue/run/nginx on
  # every start; create the directories at install time so first start
  # needs no privileged paths.
  post_install_steps do
    mkdir_p "jellyfin-vue/run/nginx/logs", base: :var
    mkdir_p "jellyfin-vue/run/nginx/tmp/client_body", base: :var
    mkdir_p "jellyfin-vue/run/nginx/tmp/proxy", base: :var
    mkdir_p "jellyfin-vue/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "jellyfin-vue/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "jellyfin-vue/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      Jellyfin Vue (jellyfin/jellyfin-vue, https://jellyfin.org/) is an
      experimental, browser-only Vue 3 client for a Jellyfin server:
      upstream is not feature-complete and does not plan to replace the
      main Jellyfin Web client. This formula follows upstream's Docker
      image packaging (build packages/frontend with Node 24 + pnpm,
      serve the static dist/ tree with nginx) on the tap port
      127.0.0.1:18114; upstream's Docker nginx listens on port 80.
      Front the loopback port with your own TLS reverse proxy before
      exposing it beyond loopback.

      There is no server account system, database, or server-side state:
      you point the browser at your own Jellyfin server, accounts and
      preferences live in the browser (localStorage/IndexedDB), and the
      browser connects directly to that Jellyfin server. Upstream notes
      its hosted instance only works for Jellyfin servers already behind
      an HTTPS reverse proxy; if both this client and your Jellyfin
      server are plain HTTP they can talk directly, but when you serve
      this client over HTTPS your Jellyfin server must also be reachable
      over HTTPS (browsers block mixed content) with CORS permitting the
      client's origin or the client served same-origin behind your proxy.

      Runtime config.json is rendered under #{var}/jellyfin-vue/run/nginx
      at every start (served no-store at /config.json) and mirrors
      upstream packaging/docker/contents/setup.sh:
        DEFAULT_SERVERS            comma-separated default Jellyfin server
                                   URLs (default: empty list, user enters
                                   the server URL in the browser)
        HISTORY_ROUTER_MODE        0 selects hash routing; anything else
                                   (including unset) selects history
                                   routing (nginx has an index.html
                                   fallback for both)
        DISABLE_SERVER_SELECTION   1 sets allowServerSelection=false;
                                   anything else keeps server selection
                                   enabled
        JELLYFIN_VUE_CONFIG_FILE   optional path to an existing config.json
                                   served verbatim instead of rendering
                                   the variables above (the ProxmoxVE
                                   installer seeds an editable copy from
                                   #{pkgshare}/config.json and uses this)
      The pristine upstream sample is installed at
      #{pkgshare}/config.json; the built site keeps upstream's default
      copy under #{libexec}/site. Config changes take effect on restart.

      For the brew-managed service, put non-default variables in the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/jellyfin-vue.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), for example:
        JELLYFIN_VUE_HOST=127.0.0.1
        JELLYFIN_VUE_PORT=18114
        DEFAULT_SERVERS=https://jellyfin.example.com
      Then restart the (non-sudo) user service:
        brew services restart jellyfin-vue
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or run `jellyfin-vue` directly with the
      variables set in your shell instead of via the service.

      Verify a running instance with:
        curl http://127.0.0.1:18114/
        curl http://127.0.0.1:18114/config.json
      The launcher renders its nginx config and run tree under
      #{var}/jellyfin-vue/run/nginx at every start; service logs are at
      #{var}/log/jellyfin-vue.log and nginx access/error logs under that
      run tree's logs/ directory. JELLYFIN_VUE_HOST must be a plain host
      name or IPv4 address (no IPv6 literal colons).

      The standalone package (pkg/packages.json) ships the same
      launcher, mime-types copy, built static site and share sample. Its
      relocation rewrites the baked nginx path to `nginx` from PATH (the
      host must provide nginx) and defaults its var tree to
      <package>/var/jellyfin-vue (JELLYFIN_VUE_VAR still overrides), so
      no Homebrew prefix is needed at runtime; run bin/jellyfin-vue from
      the extracted package, with JELLYFIN_VUE_HOST/JELLYFIN_VUE_PORT set
      in your shell if you want a non-default bind.

      Node and pnpm are build-only; no Node runtime is shipped in the
      keg or package. Upstream is licensed GPL-3.0-only.
    EOS
  end

  service do
    run [opt_bin/"jellyfin-vue"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher needs to resolve nginx/the script's `env bash` lookup.
    environment_variables PATH:              std_service_path_env,
                          JELLYFIN_VUE_HOST: "127.0.0.1",
                          JELLYFIN_VUE_PORT: "18114"
    log_path var/"log/jellyfin-vue.log"
    error_log_path var/"log/jellyfin-vue.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only and need no
    # nginx, port, or writable var tree.
    assert_predicate bin/"jellyfin-vue", :executable?
    shell_output("bash -n #{libexec}/jellyfin-vue")
    help = shell_output("#{bin}/jellyfin-vue --help")
    assert_match "Usage: jellyfin-vue", help
    assert_match "18114", help
    assert_match "DEFAULT_SERVERS", help
    version_out = shell_output("#{bin}/jellyfin-vue --version")
    assert_match "jellyfin-vue #{version} (upstream jellyfin/jellyfin-vue #{version})", version_out

    output = shell_output("#{bin}/jellyfin-vue bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Host/port values are rendered into nginx.conf, so anything but a
    # plain host/port is rejected up front.
    output = shell_output("JELLYFIN_VUE_PORT=abc #{bin}/jellyfin-vue 2>&1", 1)
    assert_match "invalid JELLYFIN_VUE_PORT", output
    output = shell_output("JELLYFIN_VUE_PORT=70000 #{bin}/jellyfin-vue 2>&1", 1)
    assert_match "invalid JELLYFIN_VUE_PORT", output
    output = shell_output("JELLYFIN_VUE_HOST='bad host' #{bin}/jellyfin-vue 2>&1", 1)
    assert_match "invalid JELLYFIN_VUE_HOST", output

    # 2. Keg layout: the built static site (upstream
    # packages/frontend/dist output), upstream sample config and mime
    # types copy.
    assert_path_exists libexec/"site/index.html"
    assert_path_exists libexec/"site/config.json"
    assert_path_exists libexec/"site/favicon.ico"
    assert_path_exists libexec/"site/icon.svg"
    assert_path_exists libexec/"site/importmap.json"
    assert_path_exists libexec/"nginx-mime.types"
    assert_path_exists pkgshare/"config.json"
    refute_empty Dir[libexec/"site/assets/*.js"]
    refute_empty Dir[libexec/"site/assets/*.css"]
    assert_match "Jellyfin Vue", (libexec/"site/index.html").read
    assert_match %r{<base href="/">}, (libexec/"site/index.html").read
    sample = JSON.parse((pkgshare/"config.json").read)
    assert_kind_of Array, sample["defaultServerURLs"]
    assert_equal true, sample["allowServerSelection"]
    assert_includes %w[hash history], sample["routerMode"]

    # 3. Launcher rendering, exercised against a stub nginx next to a
    # copy of the launcher so the real site and no real port are
    # touched (phanpy/mermaid-live-editor stub pattern).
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
    stub_launcher = stub_root/"jellyfin-vue"
    stub_launcher.write(
      (libexec/"jellyfin-vue").read.gsub(
        (formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s
      ),
    )
    stub_launcher.chmod 0755
    output = shell_output(
      "JELLYFIN_VUE_VAR=#{testpath}/stub-var " \
      "JELLYFIN_VUE_PORT=18114 #{stub_launcher} 2>&1",
    )
    assert_match "daemon off;", output
    assert_match "listen 127.0.0.1:18114;", output
    assert_match "try_files $uri $uri/ /index.html;", output
    assert_match "location = /config.json", output
    generated = JSON.parse((testpath/"stub-var/run/nginx/config.json").read)
    assert_equal [], generated["defaultServerURLs"]
    assert_equal true, generated["allowServerSelection"]
    assert_equal "history", generated["routerMode"]
    assert_equal "no-store", (testpath/"stub-var/run/nginx/nginx.conf").read[/add_header Cache-Control "([^"]+)"/, 1]

    # setup.sh env mapping: HISTORY_ROUTER_MODE=0 -> hash,
    # DISABLE_SERVER_SELECTION=1 -> false, DEFAULT_SERVERS splits on
    # commas into defaultServerURLs.
    output = shell_output(
      "JELLYFIN_VUE_VAR=#{testpath}/stub-var " \
      "HISTORY_ROUTER_MODE=0 DISABLE_SERVER_SELECTION=1 " \
      "DEFAULT_SERVERS='https://jf.example.test,https://jf2.example.test' " \
      "#{stub_launcher} 2>&1",
    )
    assert_match "listen 127.0.0.1:18114;", output
    generated = JSON.parse((testpath/"stub-var/run/nginx/config.json").read)
    assert_equal ["https://jf.example.test", "https://jf2.example.test"],
                 generated["defaultServerURLs"]
    assert_equal false, generated["allowServerSelection"]
    assert_equal "hash", generated["routerMode"]

    # A JSON-unsafe DEFAULT_SERVERS value is rejected before nginx runs.
    output = shell_output(
      "JELLYFIN_VUE_VAR=#{testpath}/stub-var " \
      "DEFAULT_SERVERS='https://bad\"quote.example' " \
      "#{stub_launcher} 2>&1", 1
    )
    assert_match "DEFAULT_SERVERS contains unsupported characters", output

    # JELLYFIN_VUE_CONFIG_FILE is served verbatim and bypasses the env
    # renderer (the ProxmoxVE installer's editable config path).
    editable = testpath/"editable-config.json"
    editable.write "{\"defaultServerURLs\":[\"https://editable.example\"]," \
                   "\"allowServerSelection\":false,\"routerMode\":\"hash\"}\n"
    output = shell_output(
      "JELLYFIN_VUE_VAR=#{testpath}/stub-var " \
      "JELLYFIN_VUE_CONFIG_FILE=#{editable} " \
      "DEFAULT_SERVERS='https://ignored.example' #{stub_launcher} 2>&1",
    )
    assert_match "listen 127.0.0.1:18114;", output
    assert_equal editable.read, (testpath/"stub-var/run/nginx/config.json").read
    output = shell_output(
      "JELLYFIN_VUE_VAR=#{testpath}/stub-var " \
      "JELLYFIN_VUE_CONFIG_FILE=#{testpath}/missing-config.json " \
      "#{stub_launcher} 2>&1", 1
    )
    assert_match "JELLYFIN_VUE_CONFIG_FILE is missing or empty", output

    # A relative JELLYFIN_VUE_VAR must be canonicalized before nginx
    # sees it: nginx resolves a relative -c filename against the -p
    # prefix, so ./stub-rel-var would look for
    # <run_dir>./stub-rel-var/run/nginx/nginx.conf and fail.
    rel_output = shell_output(
      "cd #{testpath} && JELLYFIN_VUE_VAR=./stub-rel-var " \
      "#{stub_launcher} 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18114;", rel_output

    # A path containing `$` cannot be represented in nginx.conf (nginx
    # expands it as a variable), so reject it before writing the config;
    # a symlinked state path that canonicalizes to `$` must also fail.
    dollar_output = shell_output(
      "JELLYFIN_VUE_VAR=#{testpath}/stub-var-dollar " \
      "#{stub_launcher} 2>&1", 1
    )
    assert_match "literal dollar sign", dollar_output
    refute_path_exists testpath/"stub-var-dollar/run/nginx/nginx.conf"
    dollar_target = testpath/"stub-var$dollar-real"
    dollar_target.mkpath
    dollar_link = testpath/"stub-var-dollar-link"
    File.symlink(dollar_target.to_s, dollar_link.to_s)
    symlink_dollar_output = shell_output(
      "cd #{testpath} && JELLYFIN_VUE_VAR=./stub-var-dollar-link " \
      "#{stub_launcher} 2>&1", 1
    )
    assert_match "literal dollar sign", symlink_dollar_output
    refute_path_exists dollar_target/"run/nginx/mime.types"
    refute_path_exists dollar_target/"run/nginx/nginx.conf"

    # Path values rendered into nginx.conf are quoted: a quote or
    # backslash in JELLYFIN_VUE_VAR must be escaped, or nginx closes
    # the quoted token at the quote and rejects the rest of the path.
    # The real nginx binary (the runtime dependency) must accept the
    # rendered configuration.
    quoted_var = testpath/'stub-var"quo\\te'
    quoted_output = shell_output(
      "JELLYFIN_VUE_VAR='#{quoted_var}' #{stub_launcher} 2>&1",
    )
    quoted_run_dir = File.realpath((quoted_var/"run/nginx").to_s)
    escaped_run_dir = quoted_run_dir.gsub("\\") { "\\\\" }.gsub("\"") { "\\\"" }
    assert_match "pid \"#{escaped_run_dir}/nginx.pid\";", quoted_output
    assert_match "listen 127.0.0.1:18114;", quoted_output
    conf_path = (quoted_var/"run/nginx/nginx.conf").to_s
    real_nginx = (formula_opt_bin("nginx")/"nginx").to_s
    nginx_test_output = shell_output(
      "#{real_nginx} -t -c '#{conf_path}' " \
      "-p '#{quoted_run_dir}' -g 'daemon off;' 2>&1",
    )
    assert_match "syntax is ok", nginx_test_output

    # 4. Service wiring and caveat honesty: loopback tap port, env file
    # override, config semantics, no server-side state, and the
    # upstream HTTPS/mixed-content guidance stay documented.
    assert_match "127.0.0.1:18114", caveats
    assert_match "jellyfin-vue.env", caveats
    assert_match "chmod 600", caveats
    assert_match "DEFAULT_SERVERS", caveats
    assert_match "HISTORY_ROUTER_MODE", caveats
    assert_match "DISABLE_SERVER_SELECTION", caveats
    assert_match "JELLYFIN_VUE_CONFIG_FILE", caveats
    assert_match "GPL-3.0-only", caveats
    assert_match "no server account system", caveats
    assert_match "not feature-complete", caveats
    assert_match "standalone", caveats

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
