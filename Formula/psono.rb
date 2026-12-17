class Psono < Formula
  desc "Self-hosted password manager server (Psono)"
  homepage "https://www.psono.com/"
  url "https://gitlab.com/esaqa/psono/psono-server/-/archive/v7.5.16/psono-server-v7.5.16.tar.gz"
  sha256 "d94ce0b9f9fb3f69b55de84b488ee7ce8d6661c4663aede7477edc9ed4111a80"
  license "Apache-2.0"

  livecheck do
    url "https://gitlab.com/esaqa/psono/psono-server.git"
    strategy :git
    regex(/^v?(\d+(?:\.\d+)+)$/i)
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Psono (psono/psono-server) is the password-manager API server only:
  # a Django 5.2 + DRF application served over ASGI by Daphne, with
  # PostgreSQL as its required datastore. The web client
  # (psono/psono-client), admin client (psono/psono-admin-client),
  # browser extensions and mobile apps are separate upstream projects
  # and are NOT bundled; this package is the backend the clients talk
  # to. Upstream's canonical source is GitLab.com (the GitHub repo is a
  # mirror without tags/releases); upstream publishes only Docker
  # images (psono/psono-server) and this formula mirrors the pinned
  # v7.5.16 source tarball following DockerfileDebian:
  #   * requirements.txt (compiled for CPython 3.14) plus the amd64-only
  #     telemetry closure requirements-amd64.txt are installed into
  #     libexec/site-packages with uv for python@3.14. Everything resolves
  #     to wheels except scrypt==0.8.27, which upstream builds from its
  #     sdist; that build links libcrypto.so.3 and the compiled extension
  #     plus the wheels' libz.so.1 users are pointed at the brewed
  #     openssl@3 and zlib-ng-compat libs (patchelf, cal-com/nutify
  #     pattern), and every ELF in a vendored *.libs directory gets its
  #     own $ORIGIN RPATH so hashed sibling sonames resolve directly
  #     (lightrag pillow.libs pattern; required by the standalone
  #     validator's per-ELF DT_NEEDED check). psycopg[binary] bundles its
  #     own libpq closure inside psycopg_binary.libs; Pillow bundles
  #     pillow.libs; no database client or server library is otherwise
  #     required.
  #   * the upstream psono/ source tree (manage.py, asgi.py, psono
  #     settings/urls, restapi/administration/fileserver/credit apps,
  #     templates/ and static/email) is staged under libexec/psono-app.
  #   * upstream's configs/mainconfig/settings.yaml ships pristine as
  #     share/psono/settings.yaml. At runtime PSONO_HOME (default
  #     var/psono) must contain .psono_server/settings.yaml (mode 600),
  #     seeded from that sample; the launcher exports PSONO_TEMPLATES
  #     pointing at libexec/psono-app/templates so the sample's
  #     /path/to/psono-server placeholder in TEMPLATES is overridden
  #     with the real keg/standalone path (email templates render).
  #   * secrets (SECRET_KEY, ACTIVATION_LINK_SECRET, DB_SECRET,
  #     EMAIL_SECRET_SALT, PRIVATE_KEY, PUBLIC_KEY) and the PostgreSQL
  #     connection string are operator-supplied: through PSONO_* env
  #     variables (config_get override) or directly in the private
  #     settings file. Nothing is generated or persisted by this
  #     formula. Psono's admin recovery key pair is optional upstream
  #     (ADMIN_RECOVERY_PUBLIC_KEY defaults to empty); generate it with
  #     `psono manage generateserverkeys` if you use emergency codes
  #     and keep the private key offline.
  #
  # PostgreSQL is external and not bundled; recreate the pgcrypto and
  # ltree extensions in the database (upstream's manage.py presetup does
  # this and the first migration also creates them, so the database role
  # needs the rights to do so; the ProxmoxVE installer grants them via
  # the core setup_postgresql_db helper). Redis is optional
  # (CACHE_REDIS defaults to false; without it Django's local-memory
  # cache is used and throttling/caching are single-process).
  #
  # Version note: the v7.5.16 GitLab release tag's psono/VERSION.txt still
  # carries "7.5.15 (Build 09a35ca9)" because upstream's CI bumps
  # VERSION.txt during its container build; the formula version follows
  # the release tag (7.5.16) and documents the discrepancy honestly.
  #
  # License: Apache-2.0 (LICENSE.md; bundled Python dependencies keep
  # their own licenses).
  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on :linux
  depends_on "openssl@3"
  depends_on "python@3.14"
  depends_on "zlib-ng-compat"

  def python_bin
    formula_opt_bin("python@3.14")/"python3.14"
  end

  def install
    # Isolate HOME and TMPDIR inside the build directory: the build
    # sandbox denies reads of credential rc files such as ~/.npmrc and
    # keeps uv caches/source-build temp trees sandbox-local (openregex/
    # lightrag pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s
    tmp_dir = buildpath/".tmp"
    tmp_dir.mkpath
    ENV["TMPDIR"] = tmp_dir.to_s

    # scrypt==0.8.27 compiles its C extension against OpenSSL; upstream
    # DockerfileDebian installs libssl-dev/libffi-dev/libyaml-dev. Point
    # the compiler and linker at the brewed openssl@3 headers/libs so the
    # resulting extension NEEDs libcrypto.so.3 (present on Debian/Ubuntu
    # hosts and in the openssl@3 bottle) instead of an undeclared system
    # copy.
    # scrypt's setup.py hard-codes -I/usr/include and -lcrypto, so
    # CPATH/LIBRARY_PATH alone lost to the host headers; CFLAGS/LDFLAGS
    # are passed by uv's isolated build environment and put the brewed
    # headers and libs first (verified: the resulting extension NEEDs
    # libcrypto.so.3 instead of a host OpenSSL 4).
    openssl_prefix = formula_opt_prefix("openssl@3")
    ENV.prepend_path "CPATH", (openssl_prefix/"include").to_s
    ENV.prepend_path "LIBRARY_PATH", formula_opt_lib("openssl@3").to_s
    ENV.append "CFLAGS", "-I#{openssl_prefix}/include"
    ENV.append "LDFLAGS", "-L#{formula_opt_lib("openssl@3")}"

    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "-r", "requirements.txt",
           "-r", "requirements-amd64.txt"

    # Vendored-ELF linkage fixes for the bottle (cal-com/nutify/lightrag
    # pattern): patchelf is build-only, so any surviving keg reference to
    # a build-only keg would fail `brew linkage --test`. scrypt's fresh
    # extension links brewed openssl@3; Pillow/psycopg's bundled libs and
    # extensions link libz.so.1, which Homebrew flags as an unwanted
    # system library unless pointed at the declared zlib-ng-compat keg.
    # Preserve existing $ORIGIN entries (hashed wheel sonames resolve via
    # pillow.libs / psycopg_binary.libs / google_crc32c.libs).
    openssl_lib = formula_opt_lib("openssl@3").to_s
    zlib_lib = formula_opt_lib("zlib-ng-compat").to_s
    # Vendored auditwheel-style *.libs directories (psycopg_binary.libs,
    # pillow.libs, pycryptodomex.libs, google_crc32c.libs) carry hashed
    # sibling sonames. Some of those libraries ship without any RPATH
    # (relying on a transitive DT_RPATH from a sibling), which breaks
    # once the package is relocated and fails the standalone validator's
    # per-ELF DT_NEEDED check. Give every ELF in a .libs directory its own
    # $ORIGIN RPATH (lightrag pillow.libs pattern).
    Dir[site_packages/"**/*.libs/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      rpath = Utils.safe_popen_read("patchelf", "--print-rpath", path).strip
      next if rpath.split(":").include?("$ORIGIN")

      system "patchelf", "--add-rpath", "$ORIGIN", path
    end
    Dir[site_packages/"**/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read("patchelf", "--print-needed", path)
      system "patchelf", "--add-rpath", openssl_lib, path if needed.match?(/^libcrypto\.so\.3$/)
      system "patchelf", "--add-rpath", zlib_lib, path if needed.match?(/^libz\.so\.1$/)
    end

    # Upstream psono/ source tree (the Docker image's WORKDIR /root/psono):
    # manage.py, asgi.py, the settings/urls package, Django apps,
    # migrations, email templates and static email assets.
    libexec.mkpath
    cp_r buildpath/"psono", libexec/"psono-app"

    pkgshare.mkpath
    pkgshare.install "configs/mainconfig/settings.yaml" => "settings.yaml"
    pkgshare.install "LICENSE.md"

    # Launcher: one self-locating script (openregex/lightrag pattern)
    # that works from the Homebrew keg (bin/psono symlink) and from the
    # standalone package. Only __VERSION__, __PYTHON__ and __HOME__ are
    # replaced at install time; standalone relocation rewrites the
    # Python path to python3.14 from PATH and the home default to
    # <package>/var/psono.
    (libexec/"psono").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the psono Homebrew formula. Do not edit.
      set -euo pipefail

      PSONO_VERSION="__VERSION__"
      PSONO_PYTHON="__PYTHON__"
      PSONO_HOME_DEFAULT="__HOME__"

      psono_usage() {
        cat <<'USAGE'
      Usage: psono [start|migrate|manage <args...>|--help|--version]

        (no args) / start   run the Psono server (Django ASGI via Daphne)
                            on PSONO_HOST:PSONO_PORT (defaults
                            127.0.0.1:18115; upstream Docker default
                            is 0.0.0.0:80)
        migrate             run `manage.py presetup` then `manage.py migrate`
                            (idempotent; re-run after upgrades)
        manage <args...>    run `manage.py <args...>` in the packaged app
                            (e.g. `psono manage createuser admin <password>
                            admin@example.com`, `psono manage generateserverkeys`)
        --help              show this help
        --version           print version

      Psono (psono/psono-server) is the password-manager API server only.
      The web client, admin client, browser extensions and mobile apps are
      separate upstream projects and are not bundled. PostgreSQL is
      external and not bundled.

      PSONO_HOME (default: the packaged var/psono) must contain
      .psono_server/settings.yaml (mode 600), seeded from the packaged
      sample share/psono/settings.yaml. Secrets are operator-supplied via
      PSONO_* environment variables or the settings file; this launcher
      never generates, prints or stores them. See `brew info psono` (or
      the package notes) for the required SECRET_KEY,
      ACTIVATION_LINK_SECRET, DB_SECRET, EMAIL_SECRET_SALT, PRIVATE_KEY,
      PUBLIC_KEY and PSONO_DATABASE_URL values.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          psono_usage
          exit 0
          ;;
        --version)
          printf 'psono %s (upstream psono-server %s)\n' \
            "$PSONO_VERSION" "$PSONO_VERSION"
          exit 0
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      PSONO_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      PSONO_ROOT="$(dirname -- "$PSONO_LIBEXEC")"
      PSONO_APP="$PSONO_LIBEXEC/psono-app"
      if [[ ! -f "$PSONO_APP/manage.py" ]]; then
        printf 'psono: error: packaged application tree not found at %s.\n' "$PSONO_APP" >&2
        exit 1
      fi

      # Resolve the interpreter (absolute keg path or standalone PATH name).
      if [[ "$PSONO_PYTHON" == */* ]]; then
        if [[ ! -x "$PSONO_PYTHON" ]]; then
          printf 'psono: error: packaged Python interpreter not found at %s; install python@3.14 or reinstall the package.\n' "$PSONO_PYTHON" >&2
          exit 1
        fi
      else
        PSONO_PYTHON="$(command -v "$PSONO_PYTHON" || true)"
        if [[ -z "$PSONO_PYTHON" || ! -x "$PSONO_PYTHON" ]]; then
          printf 'psono: error: requires CPython 3.14 on PATH as python3.14 (the packaged packages are built for it); not found.\n' >&2
          exit 1
        fi
      fi
      PSONO_PYTHON_VERSION="$("$PSONO_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$PSONO_PYTHON_VERSION" != "3.14" ]]; then
        printf 'psono: error: requires CPython 3.14 (the packaged wheels and compiled extension are built for it); found %s (%s).\n' \
          "${PSONO_PYTHON_VERSION:-none}" "$PSONO_PYTHON" >&2
        exit 1
      fi

      PSONO_HOME="${PSONO_HOME:-$PSONO_HOME_DEFAULT}"
      if [[ "$PSONO_HOME" != /* ]]; then
        printf 'psono: error: PSONO_HOME must be an absolute path; got %s.\n' "$PSONO_HOME" >&2
        exit 1
      fi
      PSONO_SETTINGS="$PSONO_HOME/.psono_server/settings.yaml"
      if [[ ! -f "$PSONO_SETTINGS" ]]; then
        printf 'psono: error: settings file not found at %s.\n' "$PSONO_SETTINGS" >&2
        printf 'psono: copy the packaged sample %s/share/psono/settings.yaml there, chmod 600 it, edit it, and supply the required secrets (see the formula caveats or package notes).\n' "$PSONO_ROOT" >&2
        exit 1
      fi
      PSONO_SETTINGS_MODE="$(stat -c '%a' -- "$PSONO_SETTINGS" 2>/dev/null || true)"
      if [[ -z "$PSONO_SETTINGS_MODE" || "${PSONO_SETTINGS_MODE: -2}" != "00" ]]; then
        printf 'psono: error: %s must not be group/world accessible (chmod 600 %s).\n' "$PSONO_SETTINGS" "$PSONO_SETTINGS" >&2
        exit 1
      fi

      PSONO_HOST="${PSONO_HOST:-127.0.0.1}"
      PSONO_PORT="${PSONO_PORT:-18115}"
      if [[ ! "$PSONO_HOST" =~ ^[A-Za-z0-9._:-]+$ ]]; then
        printf 'psono: error: invalid PSONO_HOST value: %s\n' "$PSONO_HOST" >&2
        exit 1
      fi
      if [[ ! "$PSONO_PORT" =~ ^[0-9]+$ ]] || ((10#$PSONO_PORT < 1 || 10#$PSONO_PORT > 65535)); then
        printf 'psono: error: invalid PSONO_PORT value: %s (expected 1-65535)\n' "$PSONO_PORT" >&2
        exit 1
      fi

      export PSONO_HOME
      export PYTHONPATH="$PSONO_LIBEXEC/site-packages:$PSONO_APP${PYTHONPATH:+:$PYTHONPATH}"
      # The upstream sample carries TEMPLATES.DIRS=/path/to/psono-server/...
      # which is meaningless outside upstream's Docker layout; override it
      # at runtime with this package's template tree (config_get json-decodes
      # PSONO_* env overrides before reading settings.yaml).
      PSONO_TEMPLATES='[{"BACKEND":"django.template.backends.django.DjangoTemplates","DIRS":["'"$PSONO_APP"'/templates"],"APP_DIRS":true,"OPTIONS":{"context_processors":["django.template.context_processors.debug","django.template.context_processors.request","django.contrib.auth.context_processors.auth","django.contrib.messages.context_processors.messages"]}}]'
      export PSONO_TEMPLATES

      cd "$PSONO_APP"

      case "${1:-}" in
        ""|start)
          if [[ $# -gt 0 ]]; then
            shift
          fi
          exec "$PSONO_PYTHON" -m daphne \
            -b "$PSONO_HOST" -p "$PSONO_PORT" asgi:application "$@"
          ;;
        migrate)
          "$PSONO_PYTHON" "$PSONO_APP/manage.py" presetup
          exec "$PSONO_PYTHON" "$PSONO_APP/manage.py" migrate
          ;;
        manage)
          shift
          exec "$PSONO_PYTHON" "$PSONO_APP/manage.py" "$@"
          ;;
        *)
          printf 'psono: unknown command: %s (try --help)\n' "$1" >&2
          exit 2
          ;;
      esac
    EOS
    (libexec/"psono").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__HOME__"    => (var/"psono").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"psono", placeholder, escaped
    end

    bin.install_symlink libexec/"psono"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  post_install_steps do
    mkdir_p "psono", base: :var
  end

  def caveats
    <<~EOS
      Psono (#{version}) is the password-manager API server only
      (Django + Daphne). The web client (psono-client), admin client,
      browser extensions and mobile apps are separate upstream projects
      and are not bundled; the backend exposes the REST API those clients
      connect to (GET /info/ describes the server signature and
      GET /healthcheck/ the database/migration/clock health).
      License: Apache-2.0.

      PostgreSQL is required and external (no database server is
      bundled). Create a database and role that may create the pgcrypto
      and ltree extensions (upstream's manage.py presetup and first
      migration create both extensions). Supply the connection string as
      PSONO_DATABASE_URL in the environment or as DATABASE_URL /
      DATABASES in settings.yaml. Apply the schema once before first use
      (idempotent; re-run after every upgrade):
        psono migrate
      The launcher's default `start` path does not migrate on its own;
      upstream's Docker cmd.sh runs migrate on every boot, while this
      formula keeps schema changes explicit. Redis is optional
      (CACHE_REDIS defaults to false; without it Django's local-memory
      cache is used and throttling is per-process).

      Configuration lives at $PSONO_HOME/.psono_server/settings.yaml
      (PSONO_HOME defaults to #{var}/psono; the launcher requires the
      file to be absolute and not group/world readable, so chmod 600).
      Seed it from the packaged upstream sample and edit it:
        mkdir -p "#{var}/psono/.psono_server"
        cp "#{pkgshare}/settings.yaml" "#{var}/psono/.psono_server/settings.yaml"
        chmod 600 "#{var}/psono/.psono_server/settings.yaml"
        $EDITOR "#{var}/psono/.psono_server/settings.yaml"
      The sample ships placeholder SECRET_KEY / ACTIVATION_LINK_SECRET /
      DB_SECRET / EMAIL_SECRET_SALT / PRIVATE_KEY / PUBLIC_KEY values and
      placeholder PostgreSQL credentials; replace them before first
      start. Generate real server secrets once with:
        PSONO_HOME="#{var}/psono" psono manage generateserverkeys
      (run it only for a fresh installation: changing these values later
      breaks activation links, encrypted emails and stored server-side
      secrets; keep the offline ADMIN_RECOVERY_PRIVATE_KEY printed by
      that command out of settings.yaml and off the server). Also set
      HOST_URL (the server's reachable URL), ALLOWED_DOMAINS (the sample
      restricts registration to example.com; use ['*'] or your own
      domains), ALLOWED_HOSTS, WEB_CLIENT_URL (the web client's URL,
      required by upstream for registration/unregistration endpoints),
      EMAIL_FROM/EMAIL_HOST/EMAIL_* for outgoing mail, and
      DATABASES/DATABASE_URL. Instead of editing the values into the
      file you may supply the documented PSONO_<KEY> environment
      overrides (config_get); the formula itself bakes no secrets. The
      launcher exports PSONO_TEMPLATES pointing at the packaged email
      templates (overriding the sample's /path/to/psono-server
      placeholder), so emails render from the keg or standalone package.

      Do not put secrets in the brew-services environment file
      (services/psono.env): on Linux Homebrew merges that file into the
      generated systemd unit installed mode 0644, exposing values to
      other local users. Keep them in the mode-600 settings.yaml (or
      export PSONO_* in your own shell). The brew service sets only
      PSONO_HOME=#{var}/psono, PSONO_HOST=127.0.0.1 and
      PSONO_PORT=18115 in its unit; edit settings.yaml and restart with:
        brew services restart psono
      Homebrew still merges a services/psono.env override if one exists,
      so keep that path free of real secrets; it ignores overrides for
      root/`sudo` services, so keep the default user service.

      The brew service binds 127.0.0.1:18115 (tap port registry;
      PSONO_HOST/PSONO_PORT in the service environment; upstream's
      Docker default is 0.0.0.0:80). The server speaks plain HTTP and has
      no TLS listener: front the loopback port with your own TLS reverse
      proxy for public use (a Psono deployment exposed to the internet
      is normally served over HTTPS by that proxy, with the web client
      hosted separately). Logs go to #{var}/log/psono.log.

      The standalone package (pkg/packages.json) ships the same launcher,
      Psono sources, pinned CPython 3.14 dependency closure and pristine
      settings sample. Its relocation rewrites the launcher's Python path
      to python3.14 from PATH (the host must provide CPython 3.14) and its
      PSONO_HOME default to <package>/var/psono (PSONO_HOME still
      overrides). The host loader path must resolve libcrypto.so.3 (used
      by the compiled scrypt extension) and libz.so.1; psycopg's libpq is
      bundled in its wheel. For standalone use: create the settings file
      under <package>/var/psono/.psono_server/settings.yaml (mode 600) or
      an absolute PSONO_HOME, export the required PSONO_* secrets and
      PSONO_DATABASE_URL in the shell, run ./bin/psono migrate, then
      PSONO_HOST=127.0.0.1 PSONO_PORT=18115 ./bin/psono.
    EOS
  end

  service do
    run [opt_bin/"psono"]
    keep_alive true
    working_dir var
    environment_variables PATH:       std_service_path_env,
                          PSONO_HOME: (var/"psono").to_s,
                          PSONO_HOST: "127.0.0.1",
                          PSONO_PORT: "18115"
    log_path var/"log/psono.log"
    error_log_path var/"log/psono.log"
  end

  test do
    # 1. CLI read-only commands and layout.
    assert_predicate bin/"psono", :executable?
    shell_output("bash -n #{libexec}/psono")
    help = shell_output("#{bin}/psono --help")
    assert_match "Usage: psono", help
    assert_match "PSONO_HOME", help
    version_out = shell_output("#{bin}/psono --version")
    assert_match "psono #{version} (upstream psono-server #{version})", version_out
    assert_path_exists libexec/"psono-app/manage.py"
    assert_path_exists libexec/"psono-app/psono/settings.py"
    assert_path_exists libexec/"psono-app/templates/email"
    assert_path_exists libexec/"site-packages/django/__init__.py"
    assert_path_exists libexec/"site-packages/daphne/__init__.py"
    assert_path_exists libexec/"site-packages/psycopg/__init__.py"
    assert_path_exists pkgshare/"settings.yaml"
    assert_path_exists pkgshare/"LICENSE.md"

    # 2. Missing/mispermissioned settings fail closed before Python runs.
    missing_home = testpath/"empty-home"
    output = shell_output(
      "env PSONO_HOME=#{missing_home} #{bin}/psono 2>&1",
      1,
    )
    assert_match "settings file not found", output
    assert_match "share/psono/settings.yaml", output
    loose_home = testpath/"loose-home"
    (loose_home/".psono_server").mkpath
    cp pkgshare/"settings.yaml", loose_home/".psono_server/settings.yaml"
    chmod 0644, loose_home/".psono_server/settings.yaml"
    output = shell_output("env PSONO_HOME=#{loose_home} #{bin}/psono 2>&1", 1)
    assert_match "must not be group/world accessible", output

    # 3. Django settings load through the launcher and the template
    #    override resolves the packaged email templates (no database
    #    connection is needed for `manage.py check`).
    home = testpath/"home"
    (home/".psono_server").mkpath
    cp pkgshare/"settings.yaml", home/".psono_server/settings.yaml"
    chmod 0600, home/".psono_server/settings.yaml"
    env = "PSONO_HOME=#{home} " \
          "PSONO_SECRET_KEY=test-secret-key " \
          "PSONO_ACTIVATION_LINK_SECRET=test-activation-link-secret " \
          "PSONO_DB_SECRET=test-db-secret " \
          "PSONO_EMAIL_SECRET_SALT='$2b$12$XUG.sKxC2jmkUvWQjg53.e' " \
          "PSONO_PRIVATE_KEY=0000000000000000000000000000000000000000000000000000000000000000 " \
          "PSONO_PUBLIC_KEY=0000000000000000000000000000000000000000000000000000000000000000 " \
          "PSONO_DATABASE_URL=postgresql://psono:pass@127.0.0.1:5432/psono " \
          "PSONO_HOST_URL=http://127.0.0.1:18115 " \
          "PSONO_HEALTHCHECK_TIME_SYNC_ENABLED=false"
    check_out = shell_output("#{env} #{bin}/psono manage check 2>&1")
    assert_match "System check identified no issues (0 silenced)", check_out
    template_out = shell_output(
      "#{env} #{bin}/psono manage shell -c " \
      "'from django.template.loader import render_to_string; " \
      "print(render_to_string(\"email/registration_successful_subject.txt\", " \
      "{\"email\":\"a@b.c\",\"username\":\"test\",\"activation_code\":\"x\"," \
      "\"activation_link\":\"http://x\",\"activation_link_with_wbr\":\"http://x\"," \
      "\"host_url\":\"http://h\"}).strip())' 2>&1",
    )
    assert_match "Registration successful", template_out

    # 4. Invalid/relative home and bind values are rejected.
    output = shell_output("env PSONO_HOME=relative #{bin}/psono 2>&1", 1)
    assert_match "PSONO_HOME must be an absolute path", output
    output = shell_output("#{env} PSONO_PORT=notaport #{bin}/psono 2>&1", 1)
    assert_match "invalid PSONO_PORT", output
    output = shell_output("#{env} PSONO_HOST='bad host' #{bin}/psono 2>&1", 1)
    assert_match "invalid PSONO_HOST", output

    # 5. Caveats and service unit stay honest about scope and secrets.
    generated = service.to_systemd_unit
    assert_match "18115", generated
    assert_match "127.0.0.1", generated
    refute_match(/SECRET|PRIVATE_KEY|DATABASE_URL/, generated)
    assert_match "PostgreSQL", caveats
    assert_match "not bundled", caveats
    assert_match "mode 600", caveats
    assert_match "settings.yaml", caveats
    assert_match "TLS reverse proxy", caveats
    assert_match "Apache-2.0", caveats
    assert_match "web client", caveats
    assert_match "generateserverkeys", caveats

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
