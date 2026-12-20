class Phanpy < Formula
  desc "Minimalistic opinionated Mastodon web client (PWA)"
  homepage "https://phanpy.social"
  url "https://github.com/cheeaun/phanpy/archive/refs/tags/2026.11.30.d173716.tar.gz"
  version "2026.11.30.d173716"
  sha256 "fa3c0722ec91446f649a1c4a8003d01ab027aaebafea7630adec451b164cfe96"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    rebuild 1
    manifest_sha256 "c5e82d8a1a8f3987b22dbf9d99099c775d2b2ace8eaab74f1ef8f6b7b90f7fe3"
    sha256 cellar: :any_skip_relocation, x86_64_linux: "ea3aa6bd10c509155a14b545f713729bb68611ed2af535cb8c51bf55b0e32039"
  end

  depends_on "node@24" => :build
  depends_on "nginx"

  # Honest assessment, verified against upstream at the pinned tag
  # (2026.11.30.d173716, commit d173716 on the `production` branch):
  # Phanpy (cheeaun/phanpy, https://phanpy.social) is a *pure static*
  # Mastodon web client — a Vite/Preact PWA with hash-based URLs, no
  # server process, no database, and no server-side state. Upstream's
  # own README ("Self-hosting") documents exactly two supported paths:
  # serve the pre-built `phanpy-dist.tar.gz` release asset, or build
  # from source with `npm ci && npm run build` (Node 24 per the
  # upstream prodtag/custom-build workflows; package.json engines
  # floors Node >=22.19) and serve the resulting `dist/` tree. There
  # is no upstream Dockerfile or nginx config to mirror, so this
  # formula follows the mermaid-live-editor pattern instead: build
  # the static tree from the pinned source tarball and serve it with
  # the brew nginx (sole runtime dependency) via a self-locating
  # launcher, on loopback.
  #
  # Build-time configuration is baked into the JS/PWA manifest and
  # cannot be changed at runtime without rebuilding (upstream
  # README/env.schema.json): PHANPY_CLIENT_NAME defaults to "Phanpy",
  # PHANPY_WEBSITE is unset (no canonical/OG URLs and no baked
  # client URL are emitted), PHANPY_TRANSLANG_INSTANCES defaults to
  # the committed .env value `translang.phanpy.social`, and optional
  # integrations (PHANPY_GIPHY_API_KEY, PHANPY_IMG_ALT_API_URL) stay
  # disabled. The pinned commit hash/time are supplied explicitly
  # (PHANPY_COMMIT_HASH/TIME) because the release tarball has no
  # .git directory for vite.config.js to read. Accounts, drafts, and
  # timelines live in the browser (localStorage/IndexedDB) against
  # the user's chosen Mastodon instance; nothing is stored on this
  # host, and the translations service is contacted only when the
  # user translates a post.
  #
  # The keg is text-only: the built static site under libexec/site,
  # the nginx mime-types copy, and a self-locating launcher that
  # renders its nginx config (loopback bind, index.html fallback for
  # client-side routes, plus the compose/ entry and the service
  # worker) under var/phanpy/run/nginx at every launch and execs the
  # brew nginx in the foreground. Node is build-only.
  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # npm cache must stay sandbox-local (openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # node@24 is keg-only; its lifecycle/build scripts resolve
    # `node`/`npm` from PATH, so put its bin first (openregex
    # pattern; harmless while it is linked).
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname

    # Bake the upstream defaults exactly as the pinned .env does:
    # drop any PHANPY_* the builder environment carries so nothing
    # overrides the pinned build, then pin the client name and the
    # commit identity (the tarball has no .git for vite.config.js).
    %w[
      PHANPY_WEBSITE
      PHANPY_DEFAULT_INSTANCE
      PHANPY_DEFAULT_INSTANCE_REGISTRATION_URL
      PHANPY_PRIVACY_POLICY_URL
      PHANPY_DEFAULT_LANG
      PHANPY_REFERRER_POLICY
      PHANPY_LINGVA_INSTANCES
      PHANPY_TRANSLANG_INSTANCES
      PHANPY_IMG_ALT_API_URL
      PHANPY_GIPHY_API_KEY
      PHANPY_DISALLOW_ROBOTS
      PHANPY_APP_ERROR_LOGGING
      PHANPY_DEV
    ].each { |key| ENV.delete(key) }
    ENV["PHANPY_CLIENT_NAME"] = "Phanpy"
    ENV["PHANPY_COMMIT_HASH"] = "077942f"
    ENV["PHANPY_COMMIT_TIME"] = "2026-11-30T09:38:05Z"
    # npm fetch hardening (tap standard, see CONTRIBUTING.md) is applied
    # to the `npm ci` below.
    # The upstream workflows build with CI set (which also disables
    # the sonda bundle visualizer); pin it so local bottle builds
    # match the published dist tree.
    ENV["CI"] = "true"

    # Upstream `npm run build` (= vite build) produces the static
    # site in dist/ (vite.config.js). `npm ci` installs the pinned
    # lockfile closure including the exifreader postinstall bundle
    # step; std_npm_args keeps the install sandbox-local.
    system "npm", "ci", *std_npm_args(prefix: false),
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"
    system "npm", "run", "build"
    odie "static site index.html missing from vite build output" unless (buildpath/"dist/index.html").exist?
    odie "compose entry missing from vite build output" unless (buildpath/"dist/compose/index.html").exist?

    site_dir = libexec/"site"
    site_dir.mkpath
    cp_r buildpath/"dist/.", site_dir

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone
    # (mermaid-live-editor/openregex pattern). webmanifest is the
    # PWA manifest type; wasm is served by the service worker.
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

    # Self-locating launcher (openregex/mermaid pattern): libexec is
    # derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from the standalone
    # package. Only the nginx path and the var default are baked
    # below; the standalone relocation rewrites exactly those two
    # lines.
    (libexec/"phanpy").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the phanpy Homebrew formula. Do not edit.
      set -euo pipefail

      PHANPY_VERSION="__VERSION__"
      PHANPY_NGINX="__NGINX__"
      PHANPY_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: phanpy

      Serves the Phanpy static PWA (upstream cheeaun/phanpy) with
      nginx in the foreground. Phanpy is a pure static Mastodon web
      client: accounts, drafts, and timelines live in the browser
      against the instance you log into; there is no database and
      no server-side state on this host. Post translations contact
      the translang service baked at build time
      (translang.phanpy.social); see the formula caveats.

      Binds PHANPY_HOST/PHANPY_PORT (defaults 127.0.0.1/18032).
      The nginx config and logs render under
      $PHANPY_VAR/run/nginx at every launch (default var/phanpy).
      USAGE
          exit 0
          ;;
        --version)
          printf 'phanpy %s (upstream cheeaun/phanpy %s)\n' \
            "$PHANPY_VERSION" "$PHANPY_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'phanpy: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      PHANPY_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      PHANPY_VAR="${PHANPY_VAR:-$PHANPY_VAR_DEFAULT}"
      PHANPY_PORT="${PHANPY_PORT:-18032}"
      PHANPY_HOST="${PHANPY_HOST:-127.0.0.1}"
      # These values are rendered into the generated nginx.conf below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$PHANPY_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$PHANPY_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'phanpy: error: invalid PHANPY_HOST/PHANPY_PORT\n' >&2
        exit 1
      fi

      run_dir="$PHANPY_VAR/run/nginx"
      mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
        "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
        "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
      # Canonicalize run_dir before rendering nginx.conf and passing
      # it to nginx: nginx resolves a relative -c filename against
      # the -p prefix, so a relative PHANPY_VAR (e.g. ./state) would
      # look for <run_dir>./state/run/nginx/nginx.conf and fail to
      # start. Absolute defaults are unchanged.
      run_dir="$(cd "$run_dir" && pwd -P)"
      cp "$PHANPY_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
      # Rendered on every launch from the current env, so host/port
      # overrides take effect on the next (re)start. Phanpy uses
      # hash-based URLs, so there are no server-side routes: the
      # index.html fallback only covers the static entries (the
      # PWA share target at /share and the compose entry). Path
      # values are quoted so install prefixes containing spaces stay
      # valid.
      cat > "$run_dir/nginx.conf" <<EOF
      pid "$run_dir/nginx.pid";
      error_log "$run_dir/logs/error.log";
      worker_processes 1;
      events { worker_connections 1024; }
      http {
          access_log "$run_dir/logs/access.log";
          client_body_temp_path "$run_dir/tmp/client_body";
          proxy_temp_path "$run_dir/tmp/proxy";
          fastcgi_temp_path "$run_dir/tmp/fastcgi";
          uwsgi_temp_path "$run_dir/tmp/uwsgi";
          scgi_temp_path "$run_dir/tmp/scgi";
          include "$run_dir/mime.types";
          default_type application/octet-stream;
          sendfile on;
          server {
              listen ${PHANPY_HOST}:${PHANPY_PORT};
              server_name localhost;
              root "$PHANPY_LIBEXEC/site";
              index index.html;
              location / { try_files \$uri \$uri/ /index.html; }
              location = /sw.js {
                  add_header Cache-Control "no-cache";
              }
          }
      }
      EOF
      exec "$PHANPY_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
    EOS
    (libexec/"phanpy").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"phanpy").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"phanpy", placeholder, escaped
    end

    bin.install_symlink libexec/"phanpy"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node+nginx",
    )
  end

  # The launcher renders its nginx runtime tree (conf, mime copy, logs,
  # temp paths, pid) under var/phanpy/run/nginx on every start; create
  # the directories at install time so first start needs no privileged
  # paths.
  post_install_steps do
    mkdir_p "phanpy/run/nginx/logs", base: :var
    mkdir_p "phanpy/run/nginx/tmp/client_body", base: :var
    mkdir_p "phanpy/run/nginx/tmp/proxy", base: :var
    mkdir_p "phanpy/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "phanpy/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "phanpy/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      Phanpy (cheeaun/phanpy, https://phanpy.social) is a pure
      static Mastodon web client (PWA): upstream documents
      self-hosting as building the Vite app (`npm ci && npm run
      build`, Node 24) and serving the `dist/` tree, or serving the
      pre-built release dist verbatim. This formula mirrors the
      build-from-source path from the pinned release tag
      (2026.11.30.d173716) and serves the static tree with the brew
      nginx on loopback, on tap port 127.0.0.1:18032; front it with
      your own TLS reverse proxy before exposing it beyond loopback.

      There is no server account system, database, or server-side
      state: you log into your own Mastodon instance from the
      browser, and accounts, drafts, and settings live in the
      browser (localStorage/IndexedDB) on each device. Nothing is
      stored on this host.

      Build-time baked configuration (upstream defaults; changing
      any of it requires rebuilding the formula): the client name
      is "Phanpy" (PHANPY_CLIENT_NAME baked at build), no canonical
      website URL is baked (PHANPY_WEBSITE unset, so no OG/canonical
      tags and no baked OAuth client URL), post translations use
      the committed default translang service at
      translang.phanpy.social (contacted only when you translate a
      post; to use your own translang instance instead, edit
      Formula/phanpy.rb in your local tap before rebuilding: in
      install, after the PHANPY_* variables are deleted, set
      ENV["PHANPY_TRANSLANG_INSTANCES"] to your instance. Merely
      exporting PHANPY_TRANSLANG_INSTANCES before `brew install`
      has no effect -- install deletes it), and
      the optional GIPHY picker and img-alt generator stay disabled
      (no API keys are baked). The PWA service worker (sw.js) and
      web app manifest ship in the keg; install prompts appear once
      the site is served over HTTPS via your reverse proxy.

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
        env_file="$config_home/services/phanpy.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        PHANPY_HOST=127.0.0.1
        PHANPY_PORT=18032
      Then restart the (non-sudo) user service:
        brew services restart phanpy
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `phanpy` directly with the variables set in your shell
      instead of via the service.

      Verify a running instance with:
        curl http://127.0.0.1:18032/
      The launcher renders its nginx config under
      #{var}/phanpy/run/nginx at every start; service logs are at
      #{var}/log/phanpy.log and nginx access/error logs under that
      run tree's logs/ directory.

      The standalone package (pkg/packages.json) ships the same
      launcher, mime-types copy, and built static site. Its
      relocation rewrites the baked nginx path to `nginx` from PATH
      (the host must provide nginx) and defaults its var tree to
      <package>/var/phanpy (PHANPY_VAR still overrides), so no
      Homebrew prefix is needed at runtime; run bin/phanpy from the
      extracted package, with PHANPY_HOST/PHANPY_PORT set in your
      shell if you want a non-default bind.
    EOS
  end

  service do
    run [opt_bin/"phanpy"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH:        std_service_path_env,
                          PHANPY_HOST: "127.0.0.1",
                          PHANPY_PORT: "18032"
    log_path var/"log/phanpy.log"
    error_log_path var/"log/phanpy.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only and need no
    # nginx, port, or writable var tree.
    assert_predicate bin/"phanpy", :executable?
    shell_output("bash -n #{libexec}/phanpy")
    help = shell_output("#{bin}/phanpy --help")
    assert_match "Usage: phanpy", help
    assert_match "18032", help
    version_out = shell_output("#{bin}/phanpy --version")
    assert_match "phanpy #{version} (upstream cheeaun/phanpy #{version})", version_out

    # Unknown subcommands are rejected before any nginx work.
    output = shell_output("#{bin}/phanpy bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Host/port values are rendered into nginx.conf, so anything but
    # a plain host/port is rejected up front.
    output = shell_output(
      "PHANPY_PORT=abc #{bin}/phanpy 2>&1", 1
    )
    assert_match "invalid PHANPY_HOST", output

    # 2. Keg layout: the built static site (upstream dist/ output),
    # including the compose entry and the PWA service worker.
    assert_path_exists libexec/"site/index.html"
    assert_path_exists libexec/"site/compose/index.html"
    assert_path_exists libexec/"site/sw.js"
    assert_path_exists libexec/"site/manifest.webmanifest"
    assert_path_exists libexec/"nginx-mime.types"
    refute_empty Dir[libexec/"site/assets/*.js"]
    refute_empty Dir[libexec/"site/assets/*.css"]
    assert_match "Phanpy", (libexec/"site/index.html").read

    # 3. Launcher rendering, exercised against a stub nginx next to
    # a copy of the launcher so the real site and no real port are
    # touched (mermaid-live-editor/openregex stub pattern): the
    # rendered loopback listen, index.html fallback, and foreground
    # flag must appear.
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
    stub_launcher = stub_root/"phanpy"
    stub_launcher.write(
      (libexec/"phanpy").read.gsub(
        (formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s
      ),
    )
    stub_launcher.chmod 0755
    output = shell_output(
      "PHANPY_VAR=#{testpath}/stub-var " \
      "PHANPY_PORT=18032 #{stub_launcher} 2>&1",
    )
    assert_match "daemon off;", output
    assert_match "listen 127.0.0.1:18032;", output
    assert_match "try_files $uri $uri/ /index.html;", output

    # A relative PHANPY_VAR must be canonicalized before nginx sees
    # it: nginx resolves a relative -c filename against the -p
    # prefix, so ./stub-rel-var would look for
    # <run_dir>./stub-rel-var/run/nginx/nginx.conf and fail.
    rel_output = shell_output(
      "cd #{testpath} && PHANPY_VAR=./stub-rel-var " \
      "#{stub_launcher} 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18032;", rel_output

    # 4. Service wiring and baked-integration honesty stay documented
    # in caveats: loopback tap port, the baked translang default,
    # and the service env file override.
    assert_match "127.0.0.1:18032", caveats
    assert_match "phanpy.env", caveats
    assert_match "chmod 600", caveats
    assert_match "translang.phanpy.social", caveats
    assert_match "static Mastodon", caveats

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
