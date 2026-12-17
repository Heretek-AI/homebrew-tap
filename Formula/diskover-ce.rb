class DiskoverCe < Formula
  desc "File indexer, search and analytics platform powered by Elasticsearch"
  homepage "https://github.com/diskoverdata/diskover-community"
  url "https://github.com/diskoverdata/diskover-community/archive/refs/tags/v2.3.5.tar.gz"
  sha256 "198c7f57f2e5e04a0c12a46762344b56428a4f63b6d11da3061056e3423a3b02"
  license "Apache-2.0"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "uv" => :build
  depends_on :linux
  depends_on "php"
  depends_on "python@3.12"

  # Honest assessment, verified against the pinned v2.3.5 tarball:
  # Diskover Community Edition is a two-part application, not a single
  # binary. The indexer is a Python 3 CLI (`diskover/diskover.py`; it
  # crawls a directory tree and bulk-uploads file metadata to
  # Elasticsearch). The web UI (`diskover-web/`) is a PHP 8 application
  # with its Composer dependency tree (elasticsearch/elasticsearch
  # 7.13.1 and transitive packages) already vendored in the release
  # tarball under diskover-web/vendor. Upstream publishes no release
  # binaries (the GitHub release has no assets; distribution is the
  # source tarball plus the linuxserver/diskover container image), so
  # this formula installs both source trees from the pinned tarball:
  #   * Python wheels: the v2.3.5 requirements.txt pins
  #     elasticsearch==7.13.4, confuse==1.6.0, requests==2.27.1 and
  #     setuptools==75.6.0. They are installed as wheels only with
  #     `uv pip install --target` into libexec/site-packages (the
  #     openregex/taggarr pattern) with the transitive closure pinned
  #     in PYTHON_DEPS below. Python 3.12 removed the stdlib distutils
  #     module that diskover_db.py/diskover_elasticsearch.py import
  #     for strtobool; setuptools ships a vendored copy but its .pth
  #     bootstrap only runs for a real site directory, not PYTHONPATH,
  #     so install applies a small source fallback (try distutils,
  #     else a local strtobool) to keep the CLI working on python@3.12.
  #   * PHP web UI: PHP 8 is a brewed runtime dependency. Upstream's
  #     INSTALL.md serves diskover-web through nginx + PHP-FPM; that
  #     multi-daemon deployment is not reproduced here. For a compact
  #     single-user/LXC footprint the launcher instead runs PHP's
  #     built-in HTTP server (`php -S`) in the foreground on the
  #     loopback tap port, with the document root at
  #     libexec/diskover-web/public and the working directory there so
  #     upstream's relative `require '../vendor/autoload.php'` and
  #     `../src/diskover/...` includes resolve unchanged. This is an
  #     honest simplification (single-process, no php-fpm pool/opcache)
  #     documented in the caveats; front it with a TLS reverse proxy for
  #     any non-loopback use.
  #
  # Elasticsearch 8.x is required and not bundled: both the Python
  # indexer and the PHP web UI talk to an external Elasticsearch
  # cluster (upstream INSTALL.md requires 8.x; defaults localhost:9200).
  # The launcher and upstream code honor ES_HOST/ES_PORT/ES_USER/
  # ES_PASS/ES_HTTPS/ES_SSLVERIFICATION environment overrides; ES host/
  # user/pass can also be edited in the web UI Settings and persisted
  # in the SQLite config table. Upstream stores web users, settings,
  # and the configdiskover table in one SQLite database
  # (config_defaults_web.php / config_defaults_diskover.php both use
  # DATABASE, defaulting to paths under /var/www). The launcher defaults
  # DATABASE to var/diskover-ce/db/diskoverdb.sqlite3 and creates the
  # file owner-only (0600) because it contains the hashed web login
  # password and any ES credentials saved through Settings.
  #
  # Upstream seeds the web login `diskover` / `darkdata` on first
  # request (UserDatabase.php); it is not a generated secret and cannot
  # be changed via an environment variable. Change it immediately after
  # first login in Settings -> Profile -> Change Password. No other
  # application secret is required by Diskover CE.
  #
  # Launcher: one self-locating script, bin/diskover-ce -> libexec/
  # diskover-ce. `serve` (default) runs the PHP web UI; `scan` runs the
  # Python indexer (`diskover-ce scan [diskover.py args...]`, e.g.
  # `diskover-ce scan -i diskover-test /path/to/crawl`). Upstream scans
  # are one-shot CLI jobs, not a daemon: schedule them with cron or an
  # operator timer. The launcher sets PYTHONPATH for the indexer and
  # exports the shared DATABASE path so the web UI and CLI read the same
  # configdiskover settings.
  #
  # Standalone package: the keg is text plus pure-Python wheels except
  # PyYAML's optional compiled accelerator (`yaml/_yaml.cpython-312-*.so`);
  # standalone relocation rewrites the baked PHP/Python paths to `php`
  # and `python3` from PATH, and the var default to <package>/var/
  # diskover-ce. The standalone host must provide PHP 8 CLI with the
  # sqlite3 and curl extensions (and mbstring/xml for compatibility),
  # plus Python 3.8-3.13 for the scan command (confuse 1.6.0 calls
  # pkgutil.get_loader, removed in 3.14; Debian 13 ships python3.13,
  # and PyYAML falls back to its pure-Python loader when the cp312
  # accelerator is not importable).
  PYTHON_DEPS = %w[
    certifi==2026.11.20
    charset-normalizer==2.0.12
    confuse==1.6.0
    elasticsearch==7.13.4
    idna==3.22
    pyyaml==6.0.5
    requests==2.27.1
    setuptools==75.6.0
    urllib3==1.26.20
  ].freeze

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def install
    # Isolate HOME and the uv cache inside the build directory: the
    # build sandbox denies reads of user credential files (openregex/
    # taggarr pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # Wheels only, pinned to the v2.3.5 requirements closure: a missing
    # wheel for this platform must fail loudly instead of falling back
    # to a source build.
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           *PYTHON_DEPS

    # Python 3.12 removed stdlib distutils. Upstream's requirements
    # pin setuptools (which vendors distutils), but the vendored
    # distutils-precedence.pth is only executed for a site directory,
    # not for our PYTHONPATH-based libexec/site-packages. Patch the
    # top-level import in diskover_db.py to fall back to a local
    # bool-parser and have the lazy import in diskover_elasticsearch.py
    # reuse it. Behaviour matches distutils.util.strtobool.
    strtobool_fallback = <<~PY
      try:
          from distutils.util import strtobool
      except ImportError:
          def strtobool(val):
              val = str(val).strip().lower()
              if val in ('y', 'yes', 't', 'true', 'on', '1'):
                  return 1
              if val in ('n', 'no', 'f', 'false', 'off', '0'):
                  return 0
              raise ValueError('invalid truth value {!r}'.format(val))
    PY
    inreplace buildpath/"diskover/diskover_db.py",
              "from distutils.util import strtobool\n",
              strtobool_fallback
    inreplace buildpath/"diskover/diskover_elasticsearch.py",
              "    from distutils.util import strtobool\n",
              "    from diskover_db import strtobool\n"

    libexec.mkpath
    cp_r buildpath/"diskover", libexec
    cp_r buildpath/"diskover-web", libexec

    # One self-locating launcher: libexec is derived from the script's
    # own real path, so the same script works from the keg (bin/
    # symlink) and from the standalone package. Only the PHP/Python
    # tool paths and the var default are baked below; standalone
    # relocation rewrites exactly those three lines.
    (libexec/"diskover-ce").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the diskover-ce Homebrew formula. Do not edit.
      set -euo pipefail

      DISKOVER_CE_VERSION="__VERSION__"
      DISKOVER_CE_PHP="__PHP__"
      DISKOVER_CE_PYTHON="__PYTHON__"
      DISKOVER_CE_VAR_DEFAULT="__VAR__"

      diskover_ce_usage() {
        cat <<'USAGE'
      Usage: diskover-ce [serve|scan [diskover.py args...]]

        serve (default)  run the diskover-web PHP UI with PHP's built-in
                         HTTP server in the foreground. Binds
                         DISKOVER_CE_HOST/DISKOVER_CE_PORT (defaults
                         127.0.0.1/18140; upstream's nginx config uses
                         port 8000). Elasticsearch 8.x is external and
                         must be reachable at ES_HOST:ES_PORT (default
                         127.0.0.1:9200) for the UI to list indices.
        scan [args...]   run the Diskover Python indexer (diskover.py)
                         with the given arguments, e.g.
                         diskover-ce scan -i diskover-test /path/to/crawl.
                         Scans are one-shot CLI jobs, not a daemon.

      State lives under DISKOVER_CE_VAR (default var/diskover-ce; the
      SQLite config database at $DISKOVER_CE_VAR/db/diskoverdb.sqlite3,
      overridable with DATABASE). The web UI seeds the login
      diskover/darkdata on first request; change that password in
      Settings immediately.
      USAGE
      }

      DISKOVER_CE_MODE=serve
      case "${1:-}" in
        -h|--help)
          diskover_ce_usage
          exit 0
          ;;
        --version)
          printf 'diskover-ce %s (upstream diskover-community %s)\n' \
            "$DISKOVER_CE_VERSION" "$DISKOVER_CE_VERSION"
          exit 0
          ;;
        "")
          ;;
        serve)
          shift
          DISKOVER_CE_MODE=serve
          ;;
        scan)
          shift
          DISKOVER_CE_MODE=scan
          ;;
        *)
          printf 'diskover-ce: unknown command: %s\n' "$1" >&2
          exit 2
          ;;
      esac

      if [[ "$DISKOVER_CE_MODE" == "serve" && $# -gt 0 ]]; then
        printf 'diskover-ce: serve takes no extra arguments: %s\n' "$*" >&2
        exit 2
      fi

      DISKOVER_CE_HOST="${DISKOVER_CE_HOST:-127.0.0.1}"
      DISKOVER_CE_PORT="${DISKOVER_CE_PORT:-18140}"
      if [[ "$DISKOVER_CE_MODE" == "serve" ]]; then
        # Host/port are passed to php -S; reject anything that is not a
        # plain host/IPv4 token or an integer port in range before
        # touching state.
        if [[ ! "$DISKOVER_CE_PORT" =~ ^[0-9]+$ ]] \
          || ((10#$DISKOVER_CE_PORT < 1 || 10#$DISKOVER_CE_PORT > 65535)) \
          || [[ ! "$DISKOVER_CE_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
          printf 'diskover-ce: error: invalid DISKOVER_CE_HOST/DISKOVER_CE_PORT\n' >&2
          exit 1
        fi
      fi

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      DISKOVER_CE_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      DISKOVER_CE_VAR="${DISKOVER_CE_VAR:-$DISKOVER_CE_VAR_DEFAULT}"
      # Shared SQLite database (web users + diskover config settings)
      # lives outside the versioned keg under the var root, owner-only
      # because it stores the hashed web login and any saved ES
      # credentials.
      if [[ -z "${DATABASE:-}" ]]; then
        DATABASE="$DISKOVER_CE_VAR/db/diskoverdb.sqlite3"
      fi
      db_dir="$(dirname -- "$DATABASE")"
      mkdir -p "$db_dir"
      if [[ ! -e "$DATABASE" ]]; then
        (
          umask 077
          : >"$DATABASE"
        )
      fi
      chmod 600 "$DATABASE" 2>/dev/null || true
      export DATABASE

      if [[ "$DISKOVER_CE_MODE" == "scan" ]]; then
        export PYTHONPATH="$DISKOVER_CE_LIBEXEC/site-packages:$DISKOVER_CE_LIBEXEC/diskover${PYTHONPATH:+:$PYTHONPATH}"
        exec "$DISKOVER_CE_PYTHON" "$DISKOVER_CE_LIBEXEC/diskover/diskover.py" "$@"
      fi

      run_dir="$DISKOVER_CE_VAR/run/php"
      mkdir -p "$run_dir/sessions"
      chmod 700 "$run_dir" "$run_dir/sessions" 2>/dev/null || true
      cd "$DISKOVER_CE_LIBEXEC/diskover-web/public"
      exec "$DISKOVER_CE_PHP" \
        -d "session.save_path=$run_dir/sessions" \
        -d "date.timezone=${TZ:-UTC}" \
        -S "${DISKOVER_CE_HOST}:${DISKOVER_CE_PORT}" \
        -t "$DISKOVER_CE_LIBEXEC/diskover-web/public"
    EOS
    (libexec/"diskover-ce").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PHP__"     => (formula_opt_bin("php")/"php").to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__VAR__"     => (var/"diskover-ce").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"diskover-ce", placeholder, escaped
    end

    bin.install_symlink libexec/"diskover-ce"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python+php",
    )
  end

  # The launcher creates the SQLite/run directories on demand; create
  # the var root at install time so first start needs no privileged
  # paths under the keg.
  post_install_steps do
    mkdir_p "diskover-ce/db", base: :var
    mkdir_p "diskover-ce/run/php/sessions", base: :var
  end

  def caveats
    <<~EOS
      Diskover CE (#{version}) is installed as both halves of upstream:

        diskover-ce serve        PHP web UI (diskover-web) on the PHP
                                 built-in HTTP server, foreground
        diskover-ce scan ...     Python indexer CLI (diskover.py), e.g.
                                 diskover-ce scan -i diskover-test /path

      The brew service runs `diskover-ce serve` bound to loopback
      127.0.0.1:18140 (tap port registry; upstream's nginx example
      listens on port 8000). The launcher runs PHP's built-in server
      rather than upstream INSTALL.md's nginx + PHP-FPM pair, which is
      an honest packaging simplification for a small single-user/LXC
      deployment; front the loopback port with your own TLS reverse
      proxy for LAN or public use and do not expose the plain-HTTP bind
      raw to the internet.

      Elasticsearch 8.x is required and is NOT bundled by this formula.
      Upstream's install guide requires an Elasticsearch 8.x cluster
      and the Python/PHP clients here target that API (defaults
      localhost:9200). Run Elasticsearch on the same host or point the
      app at an external cluster. The Python indexer and PHP web UI both
      honor ES_HOST, ES_PORT, ES_USER, ES_PASS, ES_HTTPS and
      ES_SSLVERIFICATION environment overrides; the web UI Settings page
      also edits Elasticsearch settings and stores them in the SQLite
      configdiskover table. For a non-loopback or shared cluster enable
      Elasticsearch TLS/authentication and supply the credentials rather
      than relying on upstream's security-disabled sample config.

      Runtime dependencies: the brewed php formula (PHP 8 CLI with its
      sqlite3 and curl extensions) and python@3.12 (for `scan`). The
      keg carries only upstream's Python and PHP source and wheels;
      nginx, php-fpm, Redis and Elasticsearch are not installed.

      Web login: upstream seeds the default account diskover with the
      password darkdata in the SQLite database on first request
      (diskover-web/src/diskover/UserDatabase.php). This is a fixed
      upstream default, not a generated secret; change it immediately
      after the first login under Settings -> Profile -> Change
      Password. Diskover CE needs no other environment secret.

      State: the shared SQLite database lives at
      #{var}/diskover-ce/db/diskoverdb.sqlite3 by default (override
      with DATABASE or DISKOVER_CE_VAR). It stores the hashed web login
      and the configweb/configdiskover settings, so the launcher
      creates it owner-only (0600). On upgrade the SQLite schema is
      upstream-managed and survives; back the file up before upgrades.
      The brew service logs to #{var}/log/diskover-ce.log.

      Non-secret bind overrides go through the per-service process
      environment (DISKOVER_CE_HOST, DISKOVER_CE_PORT). To supply them
      to the brew service, use the mode-600 env file that Homebrew
      6.0.15+ reads on every (re)start; never put ES secrets in that
      file on a multi-user host because Homebrew merges its values into
      the generated systemd unit (mode 0644) -- prefer editing
      Elasticsearch credentials in the web UI Settings or running
      `diskover-ce serve` directly with a shell-sourced private file:
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/diskover-ce.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DISKOVER_CE_HOST=127.0.0.1
        DISKOVER_CE_PORT=18140
      Then restart the (non-sudo) user service:
        brew services restart heretek-ai/tap/diskover-ce
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service.

      Scan jobs are one-shot CLI invocations, not a service: upstream
      installs no scheduler daemon, so schedule `diskover-ce scan`
      with cron or a systemd timer yourself. The standalone package
      (pkg/packages.json) ships the same launcher, source trees and
      wheels as a text keg; its relocation rewrites the baked PHP and
      Python paths to `php` and `python3` from PATH and defaults the var
      tree to <package>/var/diskover-ce. The standalone host must
      provide PHP 8 CLI with the sqlite3 and curl extensions, Python
      3.8-3.13 for `scan` (confuse 1.6.0 needs pkgutil.get_loader,
      removed in 3.14; Debian 13 ships python3.13), and a reachable
      Elasticsearch 8.x cluster.
    EOS
  end

  service do
    run [opt_bin/"diskover-ce", "serve"]
    keep_alive true
    working_dir var
    environment_variables PATH:             std_service_path_env,
                          DISKOVER_CE_HOST: "127.0.0.1",
                          DISKOVER_CE_PORT: "18140"
    log_path var/"log/diskover-ce.log"
    error_log_path var/"log/diskover-ce.log"
  end

  test do
    # 1. Launcher CLI behaviour is read-only: help/version/unknown
    # command/invalid bind validation need no PHP server or ES.
    assert_predicate bin/"diskover-ce", :executable?
    shell_output("bash -n #{libexec}/diskover-ce")
    help = shell_output("#{bin}/diskover-ce --help")
    assert_match "Usage: diskover-ce", help
    assert_match "18140", help
    version_out = shell_output("#{bin}/diskover-ce --version")
    assert_match "diskover-ce #{version} (upstream diskover-community #{version})", version_out
    output = shell_output("#{bin}/diskover-ce bogus 2>&1", 2)
    assert_match "unknown command: bogus", output
    output = shell_output("DISKOVER_CE_PORT=abc #{bin}/diskover-ce 2>&1", 1)
    assert_match "invalid DISKOVER_CE_HOST/DISKOVER_CE_PORT", output

    # Unknown serve arguments are refused before any PHP work.
    output = shell_output("#{bin}/diskover-ce serve --bogus 2>&1", 2)
    assert_match "serve takes no extra arguments", output

    # 2. Keg layout: upstream Python indexer, vendored PHP web UI and
    # pinned Python dependency closure all staged from the tarball.
    assert_path_exists libexec/"diskover/diskover.py"
    assert_path_exists libexec/"diskover/diskover_db.py"
    assert_path_exists libexec/"diskover-web/public/login.php"
    assert_path_exists libexec/"diskover-web/vendor/autoload.php"
    assert_path_exists libexec/"site-packages/elasticsearch/__init__.py"
    assert_path_exists libexec/"site-packages/confuse/__init__.py"
    assert_path_exists libexec/"site-packages/requests/__init__.py"
    assert_includes (libexec/"diskover/diskover_db.py").read, "def strtobool"
    assert_includes (libexec/"diskover/diskover_elasticsearch.py").read, "from diskover_db import strtobool"
    refute_empty Dir[libexec/"diskover-web/vendor/elasticsearch/elasticsearch/src/Elasticsearch/**/*.php"]

    # 3. The Python indexer answers --version from the patched sources
    # against the test-local SQLite database (no Elasticsearch needed
    # for --version and no user config read).
    assert_path_exists formula_opt_bin("python@3.12")/"python3.12"
    scan_out = shell_output(
      "HOME=#{testpath} DISKOVER_CE_VAR=#{testpath}/var #{bin}/diskover-ce scan --version 2>&1",
    )
    assert_match "diskover v#{version} community edition (ce)", scan_out
    assert_path_exists testpath/"var/db/diskoverdb.sqlite3"

    # 4. The PHP web UI passes a syntax check with the brewed PHP.
    php_bin = formula_opt_bin("php")/"php"
    assert_path_exists php_bin
    php_lint = shell_output("#{php_bin} -l #{libexec}/diskover-web/public/login.php")
    assert_match "No syntax errors detected", php_lint

    # 5. Caveats must keep the external Elasticsearch requirement, the
    # default-login change step, the loopback bind and the standalone
    # runtime prerequisites visible.
    assert_match "Elasticsearch 8.x", caveats
    assert_match "password darkdata", caveats
    assert_match "darkdata", caveats
    assert_match "127.0.0.1:18140", caveats
    assert_match "DISKOVER_CE_PORT", caveats
    assert_match "standalone", caveats
    assert_match "sqlite3 and curl", caveats
  end
end
