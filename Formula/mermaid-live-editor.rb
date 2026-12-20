class MermaidLiveEditor < Formula
  desc "Edit, preview and share Mermaid diagrams in the browser (Live Editor)"
  homepage "https://github.com/mermaid-js/mermaid-live-editor"
  url "https://github.com/mermaid-js/mermaid-live-editor/archive/06eddc2f2b595a3cb524a3a957c1b478a8e440c8.tar.gz"
  version "2.0.67.20261217082754-git06eddc2"
  sha256 "466dac18aa6622d579d077200bea8604200ee435a15a3bc61fdd349982587972"
  license "MIT"

  livecheck do
    skip "Tracks pinned upstream commit; upstream publishes no tags or releases"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "node@26" => :build
  depends_on "pnpm" => :build
  depends_on "nginx"

  # Shared keg paths: the launcher file name doubles as the service
  # binary name, and the shipped mime-types / site index are referenced
  # again by the test block.
  SERVICE_NAME = "mermaid-live-editor".freeze
  MIME_TYPES_FILE = "nginx-mime.types".freeze
  SITE_INDEX = "site/index.html".freeze

  # Honest assessment, verified against upstream at the pinned commit:
  # the issue asks for "Mermaid" (mermaid-js/mermaid), which is a
  # JavaScript diagramming *library*, not a server application. Its CLI
  # (mmdc, from mermaid-js/mermaid-cli) already exists in homebrew-core
  # as `mermaid-cli`, so packaging the library/CLI here would duplicate
  # core and offer no service at all. The self-hostable product in the
  # mermaid-js project is the Live Editor
  # (mermaid-js/mermaid-live-editor, https://mermaid.live): a SvelteKit
  # editor/previewer that upstream builds with `pnpm build` into a
  # purely static site (@sveltejs/adapter-static output in docs/) and
  # serves in its published Docker image with nginx (Dockerfile target
  # `mermaid`: nginx serving the static tree with an index.html
  # fallback, port 8080). That nginx stage is the genuine
  # single-service path this formula mirrors, exactly as openregex
  # bundles its upstream nginx frontend stage.
  #
  # Upstream publishes no GitHub releases or tags (the `master`
  # promotion branch publishes the rolling `latest` Docker image; the
  # pinned commit is master HEAD, package.json version 2.0.67), so the
  # formula builds from the pinned commit tarball with the upstream
  # Dockerfile's toolchain (Node 26.13.1 per .node-version/engines and
  # the Dockerfile node:26 pin; pnpm per packageManager) instead of
  # repacking the container image. Build-time MERMAID_* values come
  # from the committed .env exactly as in the published image (the
  # Docker build args are unset there): renderer
  # https://mermaid.ink, Kroki https://kroki.io, analytics disabled,
  # Mermaid Chart promo links enabled. They are baked into the JS at
  # build time and cannot be changed at runtime; diagram preview
  # renders entirely client-side in the browser, and the baked
  # renderer/Kroki URLs are only contacted when the user picks those
  # export actions. There is no database and no server-side state:
  # share links encode the diagram in the URL itself.
  #
  # The keg is text-only: the built static site under libexec/site,
  # the nginx mime-types copy, and a self-locating launcher that
  # renders its nginx config (loopback bind, upstream try_files
  # fallback) under var/mermaid-live-editor/run/nginx at every launch
  # and execs the brew nginx in the foreground. Node/pnpm are
  # build-only; nginx is the sole runtime dependency.

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files such as ~/.npmrc, and the pnpm store
    # must stay sandbox-local (same pattern as openregex/mcaptcha).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # node@26 is keg-only once it stops being the `node` alias; its
    # lifecycle/build scripts resolve `node`/`pnpm` from PATH, so put
    # its bin first (bluesky-pds pattern; harmless while it is linked).
    ENV.prepend_path "PATH", (formula_opt_bin("node@26")/"node").dirname

    # Bake the committed .env defaults exactly as the published Docker
    # image does: drop any MERMAID_* the builder environment carries so
    # nothing overrides the pinned .env, and pin the base path to the
    # root (the tap service serves at / on its loopback port).
    %w[
      MERMAID_DOMAIN
      MERMAID_DOCS_URL
      MERMAID_ANALYTICS_URL
      MERMAID_RENDERER_URL
      MERMAID_KROKI_RENDERER_URL
      MERMAID_IS_ENABLED_MERMAID_CHART_LINKS
      MERMAID_PRIVACY_POLICY_URL
      MERMAID_HIDE_PRIVACY_POLICY
    ].each { |key| ENV.delete(key) }
    ENV["MERMAID_BASE_PATH"] = ""

    # Upstream `pnpm build` (= build:embed + vite build) produces the
    # static site in docs/ (vite.config.js adapter-static pages option).
    system "pnpm", "install", "--frozen-lockfile"
    system "pnpm", "build"
    odie "static site index.html missing from pnpm build output" unless (buildpath/"docs/index.html").exist?

    site_dir = libexec/"site"
    site_dir.mkpath
    cp_r buildpath/"docs/.", site_dir

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone
    # (openregex pattern).
    (libexec/MIME_TYPES_FILE).write <<~MIME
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

    # Self-locating launcher (openregex/bluesky-pds pattern): libexec
    # is derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from the standalone
    # package. Only the nginx path and the var default are baked
    # below; the standalone relocation rewrites exactly those two
    # lines.
    (libexec/SERVICE_NAME).write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the mermaid-live-editor Homebrew formula. Do not edit.
      set -euo pipefail

      MERMAID_LIVE_EDITOR_VERSION="__VERSION__"
      MERMAID_LIVE_EDITOR_NGINX="__NGINX__"
      MERMAID_LIVE_EDITOR_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: mermaid-live-editor

      Serves the Mermaid Live Editor static site (upstream
      mermaid-js/mermaid-live-editor) with nginx in the foreground,
      mirroring upstream's Docker nginx stage. Diagram editing and
      preview run entirely in the browser; there is no database and
      no server-side state (share links encode the diagram in the
      URL). The Actions export links call the renderer and Kroki
      URLs baked at build time (https://mermaid.ink and
      https://kroki.io, upstream's defaults); see the formula
      caveats.

      Binds MERMAID_LIVE_EDITOR_HOST/MERMAID_LIVE_EDITOR_PORT
      (defaults 127.0.0.1/18029; upstream's Docker image listens on
      all interfaces port 8080). The nginx config and logs render
      under $MERMAID_LIVE_EDITOR_VAR/run/nginx at every launch
      (default var/mermaid-live-editor).
      USAGE
          exit 0
          ;;
        --version)
          printf 'mermaid-live-editor %s (upstream mermaid-js/mermaid-live-editor %s)\n' \
            "$MERMAID_LIVE_EDITOR_VERSION" "$MERMAID_LIVE_EDITOR_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'mermaid-live-editor: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      MERMAID_LIVE_EDITOR_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      MERMAID_LIVE_EDITOR_VAR="${MERMAID_LIVE_EDITOR_VAR:-$MERMAID_LIVE_EDITOR_VAR_DEFAULT}"
      MERMAID_LIVE_EDITOR_PORT="${MERMAID_LIVE_EDITOR_PORT:-18029}"
      MERMAID_LIVE_EDITOR_HOST="${MERMAID_LIVE_EDITOR_HOST:-127.0.0.1}"
      # These values are rendered into the generated nginx.conf below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$MERMAID_LIVE_EDITOR_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$MERMAID_LIVE_EDITOR_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'mermaid-live-editor: error: invalid MERMAID_LIVE_EDITOR_HOST/MERMAID_LIVE_EDITOR_PORT\n' >&2
        exit 1
      fi

      run_dir="$MERMAID_LIVE_EDITOR_VAR/run/nginx"
      mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
        "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
        "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
      # Canonicalize run_dir before rendering nginx.conf and passing
      # it to nginx: nginx resolves a relative -c filename against
      # the -p prefix, so a relative MERMAID_LIVE_EDITOR_VAR (e.g.
      # ./state) would look for <run_dir>./state/run/nginx/nginx.conf
      # and fail to start. Absolute defaults are unchanged.
      run_dir="$(cd "$run_dir" && pwd -P)"
      cp "$MERMAID_LIVE_EDITOR_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
      # Escape path values for the rendered nginx.conf: a quote or
      # backslash in MERMAID_LIVE_EDITOR_VAR (or in an install prefix)
      # would otherwise terminate the quoted nginx token early and
      # nginx would reject the following characters. Backslashes are
      # escaped first, then quotes.
      nginx_run_dir="${run_dir//\\/\\\\}"
      nginx_run_dir="${nginx_run_dir//\"/\\\"}"
      nginx_libexec="${MERMAID_LIVE_EDITOR_LIBEXEC//\\/\\\\}"
      nginx_libexec="${nginx_libexec//\"/\\\"}"
      # Rendered on every launch from the current env, so host/port
      # overrides take effect on the next (re)start, with upstream's
      # nginx.conf semantics (static root, index.html fallback for
      # client-side routes). Path values are quoted so install
      # prefixes containing spaces stay valid.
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
              listen ${MERMAID_LIVE_EDITOR_HOST}:${MERMAID_LIVE_EDITOR_PORT};
              server_name localhost;
              root "$nginx_libexec/site";
              index index.html;
              location / { try_files \$uri /index.html; }
          }
      }
      EOF
      exec "$MERMAID_LIVE_EDITOR_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
    EOS
    (libexec/SERVICE_NAME).chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/SERVICE_NAME).to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/SERVICE_NAME, placeholder, escaped
    end

    bin.install_symlink libexec/SERVICE_NAME

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node+nginx",
    )
  end

  # The launcher renders its nginx runtime tree (conf, mime copy, logs,
  # temp paths, pid) under var/mermaid-live-editor/run/nginx on every
  # start; create the directories at install time so first start needs
  # no privileged paths.
  post_install_steps do
    mkdir_p "mermaid-live-editor/run/nginx/logs", base: :var
    mkdir_p "mermaid-live-editor/run/nginx/tmp/client_body", base: :var
    mkdir_p "mermaid-live-editor/run/nginx/tmp/proxy", base: :var
    mkdir_p "mermaid-live-editor/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "mermaid-live-editor/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "mermaid-live-editor/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      This formula packages the Mermaid Live Editor
      (mermaid-js/mermaid-live-editor), the self-hostable editor app
      at https://mermaid.live -- not the mermaid core diagramming
      library and not its mmdc CLI (homebrew-core already ships
      `mermaid-cli`). The editor is a purely static SvelteKit site:
      upstream builds it with `pnpm build` and serves it with nginx
      (its published Docker image listens on all interfaces port
      8080); this formula mirrors that build (Node 26 + pnpm, from
      the pinned upstream commit; upstream publishes no release
      tarballs) and that nginx stage, on loopback.

      There is no database, account system, or server-side state.
      Editing and preview render entirely in the browser, and share
      links encode the diagram in the URL itself, so nothing is
      stored on this host. The brew service binds
      127.0.0.1:18029 (tap port registry); front it with your own
      TLS reverse proxy before exposing it beyond loopback.

      Build-time baked integrations (upstream .env defaults, exactly
      as in the published Docker image; they cannot be changed at
      runtime without rebuilding the formula): the Actions PNG/SVG
      export links call the renderer at https://mermaid.ink and the
      Kroki export calls https://kroki.io, and Mermaid Chart promo
      links are enabled. Those third-party services are contacted
      only when a user picks those actions; core editing/preview
      works without them. Analytics is disabled upstream by default
      (empty MERMAID_ANALYTICS_URL) and stays disabled here. Policy
      and docs links point at https://mermaid.js.org.

      Non-secret bind overrides (host/port) go through the
      per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/mermaid-live-editor.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        MERMAID_LIVE_EDITOR_HOST=127.0.0.1
        MERMAID_LIVE_EDITOR_PORT=18029
      Then restart the (non-sudo) user service:
        brew services restart mermaid-live-editor
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `mermaid-live-editor` directly with the variables set in your
      shell instead of via the service.

      Verify a running instance with:
        curl http://127.0.0.1:18029/
      The launcher renders its nginx config under
      #{var}/mermaid-live-editor/run/nginx at every start; service
      logs are at #{var}/log/mermaid-live-editor.log and nginx
      access/error logs under that run tree's logs/ directory.

      The standalone package (pkg/packages.json) ships the same
      launcher, mime-types copy, and built static site. Its
      relocation rewrites the baked nginx path to `nginx` from PATH
      (the host must provide nginx) and defaults its var tree to
      <package>/var/mermaid-live-editor (MERMAID_LIVE_EDITOR_VAR
      still overrides), so no Homebrew prefix is needed at runtime;
      run bin/mermaid-live-editor from the extracted package, with
      MERMAID_LIVE_EDITOR_HOST/MERMAID_LIVE_EDITOR_PORT set in your
      shell if you want a non-default bind.
    EOS
  end

  service do
    run [opt_bin/SERVICE_NAME]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH:                     std_service_path_env,
                          MERMAID_LIVE_EDITOR_HOST: "127.0.0.1",
                          MERMAID_LIVE_EDITOR_PORT: "18029"
    log_path var/"log/mermaid-live-editor.log"
    error_log_path var/"log/mermaid-live-editor.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only and need no
    # nginx, port, or writable var tree.
    assert_predicate bin/SERVICE_NAME, :executable?
    shell_output(["bash", "-n", (libexec/SERVICE_NAME).to_s].join(" "))
    help = shell_output("#{bin}/mermaid-live-editor --help")
    assert_match "Usage: mermaid-live-editor", help
    assert_match "18029", help
    version_out = shell_output("#{bin}/mermaid-live-editor --version")
    assert_match "mermaid-live-editor #{version} " \
                 "(upstream mermaid-js/mermaid-live-editor #{version})", version_out

    # Unknown subcommands are rejected before any nginx work.
    output = shell_output("#{bin}/mermaid-live-editor bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Host/port values are rendered into nginx.conf, so anything but
    # a plain host/port is rejected up front.
    output = shell_output(
      "MERMAID_LIVE_EDITOR_PORT=abc #{bin}/mermaid-live-editor 2>&1", 1
    )
    assert_match "invalid MERMAID_LIVE_EDITOR_HOST", output

    # 2. Keg layout: the built static site (upstream docs/ output)
    # and the mime-types copy the launcher renders from.
    assert_path_exists libexec/SITE_INDEX
    assert_path_exists libexec/"site/embed.js"
    assert_path_exists libexec/"site/service-worker.js"
    assert_path_exists libexec/MIME_TYPES_FILE
    refute_empty Dir[libexec/"site/_app/immutable/**/*.js"]
    assert_match "Mermaid Live Editor", (libexec/SITE_INDEX).read

    # 3. Launcher rendering, exercised against a stub nginx next to
    # a copy of the launcher so the real site and no real port are
    # touched (cal-com stub pattern): the rendered loopback listen,
    # upstream try_files fallback, and foreground flag must appear.
    stub_root = testpath/"stub-libexec"
    (stub_root/"site").mkpath
    (stub_root/SITE_INDEX).parent.mkpath
    (stub_root/SITE_INDEX).write "<html>stub</html>"
    cp libexec/MIME_TYPES_FILE, stub_root/MIME_TYPES_FILE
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
    stub_launcher = stub_root/SERVICE_NAME
    stub_launcher.write(
      (libexec/SERVICE_NAME).read.gsub(
        (formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s
      ),
    )
    stub_launcher.chmod 0755
    output = shell_output(
      "MERMAID_LIVE_EDITOR_VAR=#{testpath}/stub-var " \
      "MERMAID_LIVE_EDITOR_PORT=18029 #{stub_launcher} 2>&1",
    )
    assert_match "daemon off;", output
    assert_match "listen 127.0.0.1:18029;", output
    assert_match "try_files $uri /index.html;", output

    # A relative MERMAID_LIVE_EDITOR_VAR must be canonicalized
    # before nginx sees it: nginx resolves a relative -c filename
    # against the -p prefix, so ./stub-rel-var would look for
    # <run_dir>./stub-rel-var/run/nginx/nginx.conf and fail.
    rel_output = shell_output(
      "cd #{testpath} && MERMAID_LIVE_EDITOR_VAR=./stub-rel-var " \
      "#{stub_launcher} 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18029;", rel_output

    # Path values rendered into nginx.conf are quoted: a quote or
    # backslash in MERMAID_LIVE_EDITOR_VAR must be escaped, or nginx
    # closes the quoted token at the quote and rejects the rest of
    # the path. The real nginx binary (a runtime dependency) must
    # accept the rendered configuration.
    quoted_var = testpath/'stub-var"quo\\te'
    quoted_output = shell_output(
      "MERMAID_LIVE_EDITOR_VAR='#{quoted_var}' #{stub_launcher} 2>&1",
    )
    quoted_run_dir = File.realpath((quoted_var/"run/nginx").to_s)
    escaped_run_dir = quoted_run_dir.gsub("\\") { "\\\\" }.gsub("\"") { "\\\"" }
    assert_match "pid \"#{escaped_run_dir}/nginx.pid\";", quoted_output
    assert_match "listen 127.0.0.1:18029;", quoted_output
    conf_path = (quoted_var/"run/nginx/nginx.conf").to_s
    real_nginx = (formula_opt_bin("nginx")/"nginx").to_s
    nginx_test_output = shell_output(
      "#{real_nginx} -t -c '#{conf_path}' " \
      "-p '#{quoted_run_dir}' -g 'daemon off;' 2>&1",
    )
    assert_match "syntax is ok", nginx_test_output

    # 4. Service wiring and baked-integration honesty stay documented
    # in caveats: loopback tap port, the external renderer/Kroki
    # URLs baked at build time, and the service env file override.
    assert_match "127.0.0.1:18029", caveats
    assert_match "mermaid-live-editor.env", caveats
    assert_match "chmod 600", caveats
    assert_match "https://mermaid.ink", caveats
    assert_match "https://kroki.io", caveats
    assert_match "not the mermaid core", caveats

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
