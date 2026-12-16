class Lampa < Formula
  desc "Movie and TV catalog web client for online streaming (static frontend)"
  homepage "https://github.com/yumata/lampa"
  url "https://github.com/yumata/lampa/archive/a299315ae0c738e86c22c4b394dbddd7418cc699.tar.gz"
  version "3.5.3.20261213070401-gita299315"
  sha256 "74e8d41f75fd00525dcff8c95a616b9e497952307a26c1bfc79ab2f87a42cbaf"
  license "GPL-2.0-only"

  livecheck do
    skip "Tracks pinned upstream commit; upstream tags are stale (v1.4.1, 2022) " \
         "while the published site on main is app 3.5.3"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "nginx"

  # Honest assessment, verified against upstream at the pinned commit
  # (yumata/lampa a299315, app 3.5.3 per its assembly.json; sources in
  # yumata/lampa-source at the matching app_version 3.5.3):
  #
  # Lampa is a *pure static* web client (a single-page JS app:
  # index.html + app.min.js + css/lang/vender trees, no server
  # process, no database, no server-side state). It is not a media
  # server: catalog data and playback happen in the browser against
  # third-party sources. By default the app talks to the public CUB
  # API (cub.best / cub.black depending on region, upstream
  # src/core/manifest.js), and users can add their own plugins and
  # point the app at an optional Lampac backend (a separate .NET
  # application -- yumata/lampac or lampac-nextgen/lampac -- that
  # serves torrent/stream sources; it is NOT part of this repo and
  # is not packaged here). Serving this frontend locally therefore
  # does not make content offline, does not add a personal media
  # library, and does not stop the browser from contacting those
  # external sources; settings, profile, and bookmarks live in the
  # browser (localStorage) on each device; nginx access/error
  # logs render under var/lampa/run/nginx/logs on this host.
  #
  # yumata/lampa is upstream's published static site (the output of
  # lampa-source's `gulp pack_github` pipeline; the source repo's
  # index/github/ tree is this repo, and upstream's own Docker path
  # copies this tree verbatim into httpd:alpine and sed-substitutes
  # {domain}/{PREFIX} in msx/start.json). A from-source bottle build
  # is not reproducible today: lampa-source exports no one-shot web
  # build (the default gulp task is a watch + BrowserSync dev
  # server, and `pack_github` assumes dest/app.js was already
  # produced by a running watch build, with timer-based file
  # copying). Per this tap's convention of preferring the pinned
  # upstream prebuilt archive where one exists, this formula pins
  # the published tree at a commit and mirrors upstream's Docker
  # serving stage with the brew nginx (sole runtime dependency), on
  # loopback -- the phanpy/mermaid-live-editor pattern. The keg is
  # text-only (no ELF).
  #
  # Port 18064 is the next free sequential tap port. Renumbered
  # twice: 18043 after a live census (16 Dec 2026) showed 18043
  # claimed by error-pages (PR #222, earliest pushed, keeps the
  # port; whisper-asr-webservice PR #223 and soularr PR #224 also
  # initially claimed it before renumbering to 18046/18047), and
  # then 18064 when lightrag PR #241 merged to main owning 18055.
  # The live chain at renumber time (16 Dec 2026, verified against
  # main and every open PR branch registry) is 18043 error-pages
  # (main), 18044 kanidm (main), 18045 prefetcharr (main,
  # reserved-only), 18046 whisper-asr-webservice (PR #223), 18047
  # soularr (PR #224), 18048 gamehub-backlog (PR #239), 18049
  # stremio-service (PR #229), 18050 itop (PR #228), 18051
  # get-iplayer (PR #227), 18052 redmine (PR #230), 18053
  # hickory-dns and 18054 photoview (main), 18055 lightrag (main),
  # 18056 overtalkerr (main), 18057 inbox-zero (PR #251), 18058
  # immich-power-tools (PR #252), 18059 mantisbt (PR #250), 18060
  # timetracker (PR #253), 18061 notifuse (PR #255), 18062 tryton
  # (PR #254) and 18063 vaultls (PR #257), so 18064 is next; no
  # live registry claims 18064. Upstream's Docker default binds
  # all interfaces on port 8080.
  def install
    site_dir = libexec/"site"
    site_dir.mkpath
    # Copy each top-level entry explicitly, skipping build-only
    # files from upstream's Docker stage that are not part of the
    # served site (the Docker image copies the whole tree, but
    # httpd never serves these two). `cp_r buildpath/"."` cannot
    # be used: it loses the trailing "/." to Pathname cleaning and
    # nests the whole tree under site/<tarball-basename>/ instead
    # (verified against the pinned tarball; the docs/. pattern
    # used by mermaid-live-editor only works for a named
    # subdirectory).
    buildpath.children.each do |entry|
      next if %w[Dockerfile .dockerignore].include?(entry.basename.to_s)

      cp_r entry, site_dir
    end

    odie "static site index.html missing from pinned upstream tree" unless (site_dir/"index.html").exist?
    odie "static site app.min.js missing from pinned upstream tree" unless (site_dir/"app.min.js").exist?
    assembly = JSON.parse((site_dir/"assembly.json").read)
    if assembly["app_version"] != "3.5.3"
      odie "upstream app_version drifted from pinned 3.5.3 " \
           "(got #{assembly["app_version"].inspect})"
    end

    # Mirror upstream's Dockerfile substitution for the MSX entry:
    # {domain} is the loopback host:port of this service, {PREFIX}
    # is http://. A proxied deployment must edit msx/start.json in
    # the keg to its public origin (see caveats).
    inreplace site_dir/"msx/start.json", "{domain}", "127.0.0.1:18064"
    inreplace site_dir/"msx/start.json", "{PREFIX}", "http://"

    # Media types for the rendered nginx config. Shipped in the keg
    # (rather than including the nginx formula's etc/nginx/mime.types)
    # so the launcher works identically under Homebrew and standalone
    # (mermaid-live-editor/phanpy pattern). eot covers the SegoeUI
    # webfonts in the upstream tree.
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
          application/vnd.ms-fontobject eot;
          audio/mpeg mp3;
          audio/ogg ogg;
          video/mp4 mp4;
          video/webm webm;
      }
    MIME

    # Self-locating launcher (mermaid-live-editor/phanpy pattern):
    # libexec is derived from the script's own real path, so the
    # same script works from the keg (bin/ symlink) and from the
    # standalone package. Only the nginx path and the var default
    # are baked below; the standalone relocation rewrites exactly
    # those two lines.
    (libexec/"lampa").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the lampa Homebrew formula. Do not edit.
      set -euo pipefail

      LAMPA_VERSION="__VERSION__"
      LAMPA_NGINX="__NGINX__"
      LAMPA_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: lampa

      Serves the Lampa static web client (upstream yumata/lampa)
      with nginx in the foreground, mirroring upstream's Docker
      httpd stage. Lampa is a pure static frontend: catalog data
      and playback happen in the browser against third-party
      sources (by default the public CUB API, plus any plugins or
      optional Lampac backend you configure in the app); there is
      no backend, database, or server-side state on this host.
      See the formula caveats before expecting offline or
      local-library behaviour.

      Binds LAMPA_HOST/LAMPA_PORT (defaults 127.0.0.1/18064;
      upstream's Docker image listens on all interfaces port
      8080). The nginx config and logs render under
      $LAMPA_VAR/run/nginx at every launch (default var/lampa).
      USAGE
          exit 0
          ;;
        --version)
          printf 'lampa %s (upstream yumata/lampa %s)\n' \
            "$LAMPA_VERSION" "$LAMPA_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'lampa: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      LAMPA_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      LAMPA_VAR="${LAMPA_VAR:-$LAMPA_VAR_DEFAULT}"
      LAMPA_PORT="${LAMPA_PORT:-18064}"
      LAMPA_HOST="${LAMPA_HOST:-127.0.0.1}"
      # These values are rendered into the generated nginx.conf below;
      # reject anything that is not a plain host/port before rendering.
      if [[ ! "$LAMPA_PORT" =~ ^[0-9]+$ ]] \
        || [[ ! "$LAMPA_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'lampa: error: invalid LAMPA_HOST/LAMPA_PORT\n' >&2
        exit 1
      fi
      run_dir="$LAMPA_VAR/run/nginx"
      # nginx compiles `$` in `root` (and other quoted path tokens)
      # as a variable reference even inside double quotes, and `\$`
      # does not escape it (verified against nginx 1.31: `root
      # "/pkg/lampa$/site"` fails with `invalid variable name`), so
      # a package path or runtime path containing `$` cannot be
      # served. Fail before writing the config rather than producing
      # an nginx.conf that `nginx -t` rejects at startup.
      # Space/quote/backslash in the path stay supported via the
      # quoting below.
      case "$LAMPA_LIBEXEC:$run_dir" in
      *\$*)
        printf 'lampa: error: package path must not contain a literal dollar sign ($)\n' >&2
        exit 1
        ;;
      esac

      mkdir -p "$run_dir/logs" "$run_dir/tmp/client_body" \
        "$run_dir/tmp/proxy" "$run_dir/tmp/fastcgi" \
        "$run_dir/tmp/uwsgi" "$run_dir/tmp/scgi"
      # Canonicalize run_dir before rendering nginx.conf and passing
      # it to nginx: nginx resolves a relative -c filename against
      # the -p prefix, so a relative LAMPA_VAR (e.g. ./state) would
      # look for <run_dir>./state/run/nginx/nginx.conf and fail to
      # start. Absolute defaults are unchanged.
      run_dir="$(cd "$run_dir" && pwd -P)"
      # Recheck the canonical runtime path: LAMPA_VAR may traverse a
      # symlink to a directory whose canonical name contains `$`,
      # which the lexical check above cannot see. Fail before copying
      # mime.types or rendering nginx.conf.
      case "$run_dir" in
      *\$*)
        printf 'lampa: error: runtime path must not contain a literal dollar sign ($)\n' >&2
        exit 1
        ;;
      esac
      cp "$LAMPA_LIBEXEC/nginx-mime.types" "$run_dir/mime.types"
      # Escape path values for the rendered nginx.conf: a quote or
      # backslash in LAMPA_VAR (or in an install prefix) would
      # otherwise terminate the quoted nginx token early and nginx
      # would reject the following characters. Backslashes are
      # escaped first, then quotes.
      nginx_run_dir="${run_dir//\\/\\\\}"
      nginx_run_dir="${nginx_run_dir//\"/\\\"}"
      nginx_libexec="${LAMPA_LIBEXEC//\\/\\\\}"
      nginx_libexec="${nginx_libexec//\"/\\\"}"
      # Rendered on every launch from the current env, so host/port
      # overrides take effect on the next (re)start. Path values
      # are quoted so install prefixes containing spaces stay valid.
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
              listen ${LAMPA_HOST}:${LAMPA_PORT};
              server_name localhost;
              root "$nginx_libexec/site";
              index index.html;
              location / { try_files \$uri \$uri/ /index.html; }
          }
      }
      EOF
      exec "$LAMPA_NGINX" -c "$run_dir/nginx.conf" -p "$run_dir" -g 'daemon off;'
    EOS
    (libexec/"lampa").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NGINX__"   => (formula_opt_bin("nginx")/"nginx").to_s,
      "__VAR__"     => (var/"lampa").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"lampa", placeholder, escaped
    end

    bin.install_symlink libexec/"lampa"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "nginx",
    )
  end

  # The launcher renders its nginx runtime tree (conf, mime copy, logs,
  # temp paths, pid) under var/lampa/run/nginx on every start; create
  # the directories at install time so first start needs no privileged
  # paths.
  post_install_steps do
    mkdir_p "lampa/run/nginx/logs", base: :var
    mkdir_p "lampa/run/nginx/tmp/client_body", base: :var
    mkdir_p "lampa/run/nginx/tmp/proxy", base: :var
    mkdir_p "lampa/run/nginx/tmp/fastcgi", base: :var
    mkdir_p "lampa/run/nginx/tmp/uwsgi", base: :var
    mkdir_p "lampa/run/nginx/tmp/scgi", base: :var
  end

  def caveats
    <<~EOS
      Lampa (yumata/lampa, sources in yumata/lampa-source) is a
      pure static web client for browsing and streaming movies and
      shows: upstream publishes the built site in the yumata/lampa
      repo and its Docker image serves that tree with httpd on all
      interfaces port 8080. This formula pins that published tree
      at commit a299315 (app 3.5.3; upstream's tags are stale) and
      serves it with the brew nginx on loopback, on tap port
      127.0.0.1:18064; front it with your own TLS reverse proxy
      before exposing it beyond loopback.

      Honest scope: there is no Lampa backend in this formula.
      Catalog data and playback run in the browser against
      third-party sources -- by default the public CUB API
      (cub.best, or cub.black in some regions) -- and any plugins
      or optional Lampac backend URL you configure in the app's
      settings (Lampac is a separate .NET application, yumata/
      lampac or lampac-nextgen/lampac, not packaged here). Serving
      the frontend locally does not make content available
      offline, does not turn this host into a media library, and
      does not stop the browser from contacting those external
      sources; streaming quality and availability depend on them
      and on the viewer's connection. Settings, profile, and
      bookmarks live in the browser (localStorage) on each device;
      only the nginx access/error logs render on this host (under
      var/lampa/run/nginx/logs), and there are no accounts
      to create here.

      The MSX entry (#{libexec}/site/msx/start.json) is baked for
      the loopback bind (http://127.0.0.1:18064/), mirroring
      upstream's Docker build-arg substitution. Behind a reverse
      proxy -- or whenever LAMPA_HOST/LAMPA_PORT change the bind --
      edit that file in the keg to the reachable origin if
      you use the MSX client (this applies to the standalone
      package's staged site copy too).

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
        env_file="$config_home/services/lampa.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        LAMPA_HOST=127.0.0.1
        LAMPA_PORT=18064
      Then restart the (non-sudo) user service:
        brew services restart lampa
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `lampa` directly with the variables set in your shell
      instead of via the service.

      Verify a running instance with:
        curl http://127.0.0.1:18064/
      The launcher renders its nginx config under
      #{var}/lampa/run/nginx at every start; service logs are at
      #{var}/log/lampa.log and nginx access/error logs under that
      run tree's logs/ directory.

      The standalone package (pkg/packages.json) ships the same
      launcher, mime-types copy, and static site. Its relocation
      rewrites the baked nginx path to `nginx` from PATH (the host
      must provide nginx) and defaults its var tree to
      <package>/var/lampa (LAMPA_VAR still overrides), so no
      Homebrew prefix is needed at runtime; run bin/lampa from
      the extracted package, with LAMPA_HOST/LAMPA_PORT set in
      your shell if you want a non-default bind.
    EOS
  end

  service do
    run [opt_bin/"lampa"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH:       std_service_path_env,
                          LAMPA_HOST: "127.0.0.1",
                          LAMPA_PORT: "18064"
    log_path var/"log/lampa.log"
    error_log_path var/"log/lampa.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only and need no
    # nginx, port, or writable var tree.
    assert_predicate bin/"lampa", :executable?
    shell_output("bash -n #{libexec}/lampa")
    help = shell_output("#{bin}/lampa --help")
    assert_match "Usage: lampa", help
    assert_match "18064", help
    version_out = shell_output("#{bin}/lampa --version")
    assert_match "lampa #{version} (upstream yumata/lampa #{version})", version_out

    # Unknown subcommands are rejected before any nginx work.
    output = shell_output("#{bin}/lampa bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Host/port values are rendered into nginx.conf, so anything but
    # a plain host/port is rejected up front.
    output = shell_output(
      "LAMPA_PORT=abc #{bin}/lampa 2>&1", 1
    )
    assert_match "invalid LAMPA_HOST", output

    # 2. Keg layout: the pinned upstream static site, with the
    # Docker-only files dropped and the MSX entry baked for the
    # loopback bind.
    assert_path_exists libexec/"site/index.html"
    assert_path_exists libexec/"site/app.min.js"
    assert_path_exists libexec/"site/css/app.css"
    assert_path_exists libexec/"site/msx/start.json"
    assert_path_exists libexec/"nginx-mime.types"
    refute_path_exists libexec/"site/Dockerfile"
    refute_empty Dir[libexec/"site/vender/**/*.js"]
    assert_match "Lampa", (libexec/"site/index.html").read
    assembly = JSON.parse((libexec/"site/assembly.json").read)
    assert_equal "3.5.3", assembly["app_version"]
    msx = (libexec/"site/msx/start.json").read
    assert_match "127.0.0.1:18064", msx
    refute_match(/\{domain\}|\{PREFIX\}/, msx)

    # 3. Launcher rendering, exercised against a stub nginx next to
    # a copy of the launcher so the real site and no real port are
    # touched (phanpy/mermaid-live-editor stub pattern): the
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
    stub_launcher = stub_root/"lampa"
    stub_launcher.write(
      (libexec/"lampa").read.gsub(
        (formula_opt_bin("nginx")/"nginx").to_s, stub_nginx.to_s
      ),
    )
    stub_launcher.chmod 0755

    # A package/var path containing a literal `$` cannot be served:
    # nginx compiles `$` in `root` as a variable reference even
    # inside double quotes (verified: `root "/pkg/lampa$/site"`
    # fails `nginx -t` with `invalid variable name`, and `\$`
    # does not escape it), so the launcher rejects it before
    # writing nginx.conf. Drive the guard through both a
    # dollar-bearing LAMPA_VAR and a dollar-bearing package path.
    dollar_output = shell_output(
      "cd #{testpath} && LAMPA_VAR='./stub-var$dollar' " \
      "#{stub_launcher} 2>&1", 1
    )
    assert_match(/literal dollar sign/, dollar_output)
    dollar_root = testpath/"stub-libexec$dollar"
    dollar_root.mkpath
    dollar_launcher = dollar_root/"lampa"
    cp stub_launcher, dollar_launcher
    dollar_launcher.chmod 0755
    dollar_pkg_output = shell_output(
      "LAMPA_VAR=#{testpath}/stub-var-dollar '#{dollar_launcher}' 2>&1", 1
    )
    assert_match(/literal dollar sign/, dollar_pkg_output)
    refute_path_exists testpath/"stub-var-dollar/run/nginx/nginx.conf"

    # A relative LAMPA_VAR that resolves through a symlink to a
    # canonical path containing `$` must also be rejected after
    # canonicalization, before mime.types is copied or nginx.conf is
    # rendered. Ordinary relative paths remain supported (covered
    # below).
    dollar_target = testpath/"stub-var$dollar-real"
    dollar_target.mkpath
    dollar_link = testpath/"stub-var-dollar-link"
    File.symlink(dollar_target.to_s, dollar_link.to_s)
    symlink_dollar_output = shell_output(
      "cd #{testpath} && LAMPA_VAR=./stub-var-dollar-link " \
      "#{stub_launcher} 2>&1", 1
    )
    assert_match(/literal dollar sign/, symlink_dollar_output)
    refute_path_exists dollar_target/"run/nginx/mime.types"
    refute_path_exists dollar_target/"run/nginx/nginx.conf"

    output = shell_output(
      "LAMPA_VAR=#{testpath}/stub-var " \
      "LAMPA_PORT=18064 #{stub_launcher} 2>&1",
    )
    assert_match "daemon off;", output
    assert_match "listen 127.0.0.1:18064;", output
    assert_match "try_files $uri $uri/ /index.html;", output

    # A relative LAMPA_VAR must be canonicalized before nginx sees
    # it: nginx resolves a relative -c filename against the -p
    # prefix, so ./stub-rel-var would look for
    # <run_dir>./stub-rel-var/run/nginx/nginx.conf and fail.
    rel_output = shell_output(
      "cd #{testpath} && LAMPA_VAR=./stub-rel-var " \
      "#{stub_launcher} 2>&1",
    )
    rel_run_dir = File.join(
      File.realpath(testpath.to_s), "stub-rel-var/run/nginx"
    )
    assert_match "-c #{rel_run_dir}/nginx.conf -p #{rel_run_dir}", rel_output
    assert_match "listen 127.0.0.1:18064;", rel_output

    # Path values rendered into nginx.conf are quoted: a quote or
    # backslash in LAMPA_VAR must be escaped, or nginx closes the
    # quoted token at the quote and rejects the rest of the path.
    # The real nginx binary (the runtime dependency) must accept
    # the rendered configuration.
    quoted_var = testpath/'stub-var"quo\\te'
    quoted_output = shell_output(
      "LAMPA_VAR='#{quoted_var}' #{stub_launcher} 2>&1",
    )
    quoted_run_dir = File.realpath((quoted_var/"run/nginx").to_s)
    escaped_run_dir = quoted_run_dir.gsub("\\") { "\\\\" }.gsub("\"") { "\\\"" }
    assert_match "pid \"#{escaped_run_dir}/nginx.pid\";", quoted_output
    assert_match "listen 127.0.0.1:18064;", quoted_output
    conf_path = (quoted_var/"run/nginx/nginx.conf").to_s
    real_nginx = (formula_opt_bin("nginx")/"nginx").to_s
    nginx_test_output = shell_output(
      "#{real_nginx} -t -c '#{conf_path}' " \
      "-p '#{quoted_run_dir}' -g 'daemon off;' 2>&1",
    )
    assert_match "syntax is ok", nginx_test_output

    # 4. Service wiring and honest-scope documentation stay in
    # caveats: loopback tap port, the service env file override,
    # and that there is no backend/offline library in this formula.
    assert_match "127.0.0.1:18064", caveats
    assert_match "lampa.env", caveats
    assert_match "chmod 600", caveats
    assert_match "no Lampa backend", caveats
    assert_match "cub.best", caveats
    assert_match "Lampac", caveats

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
