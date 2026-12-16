class ThirteenFootladder < Formula
  desc "Self-hosted 13ft paywall-bypass proxy"
  homepage "https://github.com/wasi-master/13ft"
  url "https://github.com/wasi-master/13ft/archive/refs/tags/v0.5.0.tar.gz"
  sha256 "84940dcd009ba8857d2f09d1bfb362c29c03fae4827ae3aab4e95b742df809f4"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Thirteen Foot Ladder (wasi-master/13ft, Heretek-AI/ProxmoxVE#333) is
  # a small Flask/gunicorn service ("My own custom 12ft.io replacement").
  # Upstream publishes no binary release assets (only source, a single
  # bare portable.py release asset, and Docker images), so this formula
  # builds from the pinned v0.5.0 source tarball and runs upstream's
  # production gunicorn invocation (portable:app) bound to loopback
  # instead of upstream's 0.0.0.0:5000. The Python dependency closure is
  # installed as CPython 3.13 wheels (upstream's Dockerfile pin) under
  # libexec/site-packages; the `uv` and `python@3.13` dependencies are
  # build/runtime dependencies respectively. The Homebrew formula name
  # is `thirteen-footladder` because Homebrew formula class names cannot
  # begin with a digit (the ProxmoxVE script keeps the issue slug
  # `13-footladder`).
  #
  # Honest purpose and terms note: upstream's README states the service
  # "pretends to be GoogleBot ... and gets the same content that google
  # will get"; it fetches pages with a Googlebot User-Agent, strips
  # paywall/anti-embedding scripts, and falls back to Freedium,
  # archive.org and archive.today copies. The MIT LICENSE covers the
  # 13ft code only; it does not grant rights to the article content the
  # service fetches or authorize bypassing publishers' terms. It is an
  # unauthenticated arbitrary-URL fetcher (any caller who can reach the
  # service can make the host fetch URLs), so the loopback default is
  # essential: front it with a TLS reverse proxy plus access control if
  # exposed at all, and do not expose it as an open proxy. The package
  # is provided for operators who want to run upstream's open-source
  # tool; review your own legal/ToS position before use.
  #
  # State is in-memory only (jobs/page cache): the launcher runs a single
  # gunicorn worker process with the gthread worker class so the streaming
  # /status endpoint does not block other requests while sharing the
  # per-process job map. It creates var/thirteen-footladder for the
  # conventional var tree and logs.
  # LOCALE selects the upstream UI locale (app/locales/*.json, default
  # en). Upstream's app/gunicorn.conf.py is deliberately not staged:
  # it hardcodes bind 0.0.0.0:$PORT, while the launcher sets the
  # loopback bind from THIRTEEN_FOOTLADDER_HOST/
  # THIRTEEN_FOOTLADDER_PORT.
  PYTHON_DEPS = %w[
    beautifulsoup4==4.15.0
    blinker==1.9.0
    bs4==0.0.2
    certifi==2026.11.20
    charset-normalizer==3.5.3
    click==8.5.1
    flask==3.1.3
    gunicorn==27.0.1
    idna==3.22
    itsdangerous==2.2.0
    jinja2==3.1.6
    markupsafe==3.0.4
    requests==2.34.2
    soupsieve==4.1.5
    typing-extensions==4.16.0
    urllib3==2.8.1
    werkzeug==3.1.9
  ].freeze

  depends_on "uv" => :build
  depends_on :linux
  depends_on "python@3.13"

  def python_bin
    formula_opt_bin("python@3.13")/"python3.13"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files such as ~/.netrc, and the uv cache
    # must stay sandbox-local (lightrag/nutify pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # Wheels only: the pinned closure is pure Python except the
    # charset_normalizer (cd/md) and markupsafe (_speedups) cp313
    # extension wheels, which link only libc/libpthread. --only-binary
    # makes a missing cp313 wheel a loud build failure instead of a
    # source build.
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           "--no-cache",
           *PYTHON_DEPS

    # Stage upstream's app tree exactly as its Dockerfile RUN WORKDIR
    # expects (portable.py beside locales/, with logo.png one level up
    # because favicon.ico reads dirname(__file__)/../logo.png). The
    # upstream app/gunicorn.conf.py is intentionally omitted (see the
    # header comment).
    app_dir = libexec/"app"
    app_dir.mkpath
    cp_r "app/portable.py", app_dir/"portable.py"
    cp_r "app/locales", app_dir/"locales"
    libexec.install "logo.png"
    pkgshare.install "LICENSE", "README.md", "requirements.txt"

    # One self-locating launcher (lightrag/nutify pattern): libexec is
    # derived from the script's own real path, so the same script works
    # from the keg (bin/ symlink) and from the standalone package. Only
    # the python path and var default are baked below; the standalone
    # relocation rewrites exactly those two lines.
    (libexec/"thirteen-footladder").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the thirteen-footladder Homebrew formula. Do not edit.
      set -euo pipefail

      THIRTEEN_FOOTLADDER_VERSION="__VERSION__"
      THIRTEEN_FOOTLADDER_PYTHON="__PYTHON__"
      THIRTEEN_FOOTLADDER_VAR_DEFAULT="__VAR__"

      thirteen_footladder_usage() {
        cat <<'USAGE'
      Usage: thirteen-footladder [--help|--version]

        (no options)  run the 13 Foot Ladder (13ft) Flask/gunicorn web UI

      The service binds THIRTEEN_FOOTLADDER_HOST:THIRTEEN_FOOTLADDER_PORT
      (default 127.0.0.1:18156; upstream's Docker default is 0.0.0.0:5000).
      It is an unauthenticated arbitrary-URL fetch proxy and upstream's
      purpose is bypassing publisher paywalls by impersonating Googlebot;
      keep the loopback bind and front it with a TLS reverse proxy plus
      access control if you expose it. See the formula caveats.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          thirteen_footladder_usage
          exit 0
          ;;
        --version)
          printf 'thirteen-footladder %s\n' "$THIRTEEN_FOOTLADDER_VERSION"
          exit 0
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      THIRTEEN_FOOTLADDER_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      THIRTEEN_FOOTLADDER_VAR="${THIRTEEN_FOOTLADDER_VAR:-$THIRTEEN_FOOTLADDER_VAR_DEFAULT}"

      # The packaged wheels are CPython 3.13 builds (upstream Dockerfile
      # pin), so refuse other minors up front instead of dying on the
      # extension-module import.
      THIRTEEN_FOOTLADDER_PYVER="$("$THIRTEEN_FOOTLADDER_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$THIRTEEN_FOOTLADDER_PYVER" != "3.13" ]]; then
        printf 'thirteen-footladder: requires CPython 3.13 (the packaged wheels are built for it); found %s (%s)\n' \
          "${THIRTEEN_FOOTLADDER_PYVER:-none}" "$THIRTEEN_FOOTLADDER_PYTHON" >&2
        exit 1
      fi

      host="${THIRTEEN_FOOTLADDER_HOST:-127.0.0.1}"
      port="${THIRTEEN_FOOTLADDER_PORT:-18156}"
      case "$port" in
        ''|*[!0-9]*)
          printf 'thirteen-footladder: invalid THIRTEEN_FOOTLADDER_PORT: %s\n' "$port" >&2
          exit 1
          ;;
      esac
      # Bash arithmetic treats a leading zero as octal (09 is a syntax
      # error and 070000 becomes octal 28672); normalize the digit string
      # to decimal and bound its length before arithmetic so a long
      # digit string cannot overflow.
      port_decimal="${port#"${port%%[!0]*}"}"
      if [[ -z "$port_decimal" || ${#port_decimal} -gt 5 ]] ||
         (( 10#$port_decimal < 1 || 10#$port_decimal > 65535 )); then
        printf 'thirteen-footladder: THIRTEEN_FOOTLADDER_PORT out of range (1-65535): %s\n' "$port" >&2
        exit 1
      fi
      port="$port_decimal"
      case "$host" in
        ''|*[!A-Za-z0-9.:-]*)
          printf 'thirteen-footladder: invalid THIRTEEN_FOOTLADDER_HOST: %s\n' "$host" >&2
          exit 1
          ;;
      esac

      mkdir -p -- "$THIRTEEN_FOOTLADDER_VAR"
      export PYTHONPATH="$THIRTEEN_FOOTLADDER_LIBEXEC/site-packages${PYTHONPATH:+:$PYTHONPATH}"
      # Run from the staged app directory so portable.py finds its
      # sibling locales/ directory and logo.png one level up.
      cd -- "$THIRTEEN_FOOTLADDER_LIBEXEC/app"
      exec "$THIRTEEN_FOOTLADDER_PYTHON" -m gunicorn \
        --bind "${host}:${port}" \
        --worker-class gthread \
        --workers 1 \
        --threads 4 \
        --timeout 120 \
        --access-logfile - \
        --error-logfile - \
        portable:app
    EOS
    (libexec/"thirteen-footladder").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__VAR__"     => (var/"thirteen-footladder").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"thirteen-footladder", placeholder, escaped
    end

    bin.install_symlink libexec/"thirteen-footladder" => "thirteen-footladder"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
      builder: "uv pip install --target libexec/site-packages --only-binary :all: " \
               "(upstream requirements.txt closure, CPython 3.13)",
    )
  end

  post_install_steps do
    mkdir_p "thirteen-footladder", base: :var
    mkdir_p "log", base: :var
  end

  def caveats
    <<~EOS
      Thirteen Foot Ladder (#{version}, upstream wasi-master/13ft) is a
      self-hosted 13ft-style service: it fetches a supplied article URL
      with a Googlebot User-Agent, rewrites the page, strips paywall and
      anti-embedding scripts, and falls back to Freedium, archive.org and
      archive.today copies when the site blocks the request.

      Purpose, licence, and terms (read before installing/running):
      The upstream code is MIT licensed, but that licence covers only the
      13ft code. The fetched article HTML remains the publishers'
      copyrighted content, and impersonating Googlebot / stripping
      paywalls can violate those publishers' terms of service. This
      formula packages upstream's open-source program; it grants no
      rights to third-party content and is not legal advice. Review
      whether running it is appropriate for your jurisdiction and use.

      Security: this is an unauthenticated arbitrary-URL fetcher. Any
      client that can reach the listening port can make this host fetch
      URLs server-side (including internal/private network addresses),
      and the fetched publisher scripts are re-served from this origin.
      The brew service binds loopback 127.0.0.1:18156 by default
      (THIRTEEN_FOOTLADDER_HOST / THIRTEEN_FOOTLADDER_PORT override;
      upstream's Docker default binds 0.0.0.0:5000). Keep it on loopback
      and never expose it as an open public proxy; if LAN/public access
      is needed, put your own TLS reverse proxy plus authentication in
      front of it and restrict the port with a host firewall.

      No database, account system, or API credentials are required or
      bundled; all jobs and the page cache are in memory. LOCALE selects
      a packaged UI locale (en, de, es, eu, fr, it, ja, ko, pt, ru, zh;
      default en). Logs go to #{var}/log/thirteen-footladder.log
      (#{var}/thirteen-footladder is created for the runtime tree).
      Upstream's app/gunicorn.conf.py (0.0.0.0:$PORT) is not staged; the
      launcher binds ${THIRTEEN_FOOTLADDER_HOST:-127.0.0.1}:
      ${THIRTEEN_FOOTLADDER_PORT:-18156} with one gthread gunicorn worker
      process and multiple threads (upstream's default in-memory job map
      is per-process).

      Manage the service with:
        brew services start heretek-ai/tap/thirteen-footladder
        curl http://127.0.0.1:18156/

      The standalone package (pkg/packages.json, package name
      `thirteen-footladder`) ships the same launcher, app sources,
      locales and CPython 3.13 wheel closure under libexec with
      $ORIGIN RPATHs on the extension .so files. Standalone relocation
      rewrites the baked python path to `python3.13` from PATH (the
      host must provide CPython 3.13; no Homebrew prefix is required)
      and defaults the var tree to <package>/var/thirteen-footladder.
      Run `./bin/thirteen-footladder` with THIRTEEN_FOOTLADDER_HOST/
      THIRTEEN_FOOTLADDER_PORT set in your shell for a non-default bind.
    EOS
  end

  service do
    run [opt_bin/"thirteen-footladder"]
    keep_alive true
    working_dir var
    environment_variables THIRTEEN_FOOTLADDER_HOST: "127.0.0.1",
                          THIRTEEN_FOOTLADDER_PORT: "18156"
    log_path var/"log/thirteen-footladder.log"
    error_log_path var/"log/thirteen-footladder.log"
  end

  test do
    assert_predicate bin/"thirteen-footladder", :executable?
    assert_match "thirteen-footladder #{version}",
                 shell_output("#{bin}/thirteen-footladder --version")
    help_out = shell_output("#{bin}/thirteen-footladder --help")
    assert_match(/Usage: thirteen-footladder/, help_out)
    assert_match(/18156/, help_out)

    assert_predicate libexec/"app/portable.py", :file?
    assert_predicate libexec/"app/locales/en.json", :file?
    assert_predicate libexec/"logo.png", :file?
    assert_predicate libexec/"site-packages/flask/__init__.py", :file?
    assert_path_exists pkgshare/"build-manifest.json"
    assert_includes (pkgshare/"build-manifest.json").read, version.to_s

    # Offline smoke: the staged app imports with the packaged wheel
    # closure and renders its main page without network access.
    smoke = "import sys; " \
            "sys.path.insert(0, '#{libexec}/site-packages'); " \
            "sys.path.insert(0, '#{libexec}/app'); " \
            "import portable; " \
            "client = portable.app.test_client(); " \
            "assert client.get('/').status_code == 200; " \
            "assert b'13ft Ladder' in client.get('/').data"
    system python_bin.to_s, "-c", smoke
  end
end
