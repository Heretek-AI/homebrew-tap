class Misp < Formula
  desc "Threat intelligence sharing platform (malware information sharing)"
  homepage "https://www.misp-project.org/"
  url "https://github.com/MISP/MISP/archive/refs/tags/v3.0.0.tar.gz"
  sha256 "d10e1418062ba657f8f0cef419106fba4a1da518b26aa128844348035ea53421"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # MISP 3.0.0 is a PHP 8.3+ (<9.0) CakePHP 2.x application. Upstream
  # publishes no binary release assets (only the PHP source tree and
  # container images), so the formula builds from the pinned v3.0.0 tag
  # tarball and runs the committed `app/composer.phar install --no-dev`
  # to vendor the production PHP dependencies (browscap/browscap-php 7.x
  # caps PHP below 8.6, hence the php@8.3 pin). The keg is plain text +
  # PHP, so the standalone pipeline packs it --script-only with no ELF
  # payloads; the host runtime is PHP CLI plus an external database.
  depends_on :linux
  depends_on "php@8.3"

  # MISP pins 18 git submodules at the v3.0.0 tag. GitHub tag tarballs
  # omit submodule contents, so each pinned commit archive is declared as
  # a resource and staged into its upstream path before composer runs
  # (CakePHP's MISP fork is required at app/Lib/cakephp; the taxonomies,
  # warninglists, galaxies, objects and Python STIX scripts are shipped
  # data/code used by the app).
  resource "pymisp" do
    url "https://github.com/MISP/PyMISP/archive/b3081cd2d47948279e04ce3361572acf3ee4e23e.tar.gz"
    sha256 "55ed50fde8b65635ae273d23c218965a29d8713a0cf132ba11b0e380e6e27785"
  end

  resource "cakephp" do
    url "https://github.com/MISP/sachertortephp/archive/aa9da1e7068a3b57bf252ab77147377b8e6b90f9.tar.gz"
    sha256 "63ffd5f6f851f05962513da9e2022e06ca69143f7563b1ed46170733f747f1c4"
  end

  resource "misp-decaying-models" do
    url "https://github.com/MISP/misp-decaying-models/archive/f1b974790f0969fab4251046f292eedc59a272ca.tar.gz"
    sha256 "a9b2d3d55b0b254c4a507efef6c355b13f9f6e27f28313b60ed13bda04e376a3"
  end

  resource "misp-event-templates" do
    url "https://github.com/MISP/misp-event-templates/archive/9ed997a05d2db71c93c2c37f832e2859eb1c5f8d.tar.gz"
    sha256 "16afee28038e8c1ab377a231e8a1aedaf194acb710449e3096d0402e76b5a56f"
  end

  resource "misp-galaxy" do
    url "https://github.com/MISP/misp-galaxy/archive/7cf7ff8390d4675c5ca91972127ec3eafa4f393a.tar.gz"
    sha256 "0649be394450b46d89a4427a094047858fc1ac7fa67607e5b23ee2da1b49a970"
  end

  resource "misp-iconify" do
    url "https://github.com/MISP/misp-iconify/archive/63d0b5dd9cb0372427b63e9c1a427d9966754557.tar.gz"
    sha256 "ca018b05f2de2f5f50f2e92c17288cb1855f7b76b6095b661e9b76f38944e3ef"
  end

  resource "misp-objects" do
    url "https://github.com/MISP/misp-objects/archive/478075d8a79fa9e0b01f79a1835a64f2461fa866.tar.gz"
    sha256 "fec269c22d05fc78f5e2b63c4480a8be830572d65c65e049299f7397f75d46b7"
  end

  resource "misp-workflow-blueprints" do
    url "https://github.com/MISP/misp-workflow-blueprints/archive/2337bdeb8c0aa7125db3a410fdb6a54ec50d6865.tar.gz"
    sha256 "dc88df8b857621a52323fd55cf653dcb0731b8b48e028ea236dda38a3491e98b"
  end

  resource "noticelists" do
    url "https://github.com/MISP/misp-noticelist/archive/028f569e26b5b47286167b7d39f81cd1791eb04e.tar.gz"
    sha256 "7141b226520770f41b73560973ed1b409bac6a99a3a769d1ce54d9a8037673a2"
  end

  resource "cti-python-stix2" do
    url "https://github.com/MISP/cti-python-stix2/archive/864b5081a556d8fa701c9df0aace991c09e9072c.tar.gz"
    sha256 "693d0c6b0d0f2c66b21cf3b977e3125ee91ca70743b25f41cc45341e977bc80d"
  end

  resource "misp-opendata" do
    url "https://github.com/MISP/misp-opendata/archive/5915245b4869aaa70e9a8d4a15cea654c6a4b30d.tar.gz"
    sha256 "2164165bc2dcefc2f20d99a1f10b951bf6d98b22b6303f1286eec9ff0e370800"
  end

  resource "misp-stix" do
    url "https://github.com/misp/misp-stix/archive/97d606edbc9600686261ce05554e61e62902b1ac.tar.gz"
    sha256 "9b4dfcdc04468cd35d9bd009b55dcd474779f0d9a65ade334f18d7a5fcfdc99e"
  end

  resource "mixbox" do
    url "https://github.com/CybOXProject/mixbox/archive/8c17cb1ca1951380d70a4a001a43a768b9e5635b.tar.gz"
    sha256 "21d45141f3f84866041d78f9e6aba4bb6993f9bd9b668ffc2731768247d05b56"
  end

  resource "python-cybox" do
    url "https://github.com/CybOXProject/python-cybox/archive/25e6e8b3a6f429f079d3fbd9ace3db9eb3d5ab71.tar.gz"
    sha256 "807b1796f69cfca4ff708f358b37e587d57d8cdd68154382a71828173c51555d"
  end

  resource "python-maec" do
    url "https://github.com/MAECProject/python-maec/archive/13e66105c9646156060d0896a4d54970ea358f44.tar.gz"
    sha256 "41e14545d4f00ad2c6e3e6ba7b65e91c5a2451052c65fb66dbf37e8de67445e7"
  end

  resource "python-stix" do
    url "https://github.com/STIXProject/python-stix/archive/5ab382b1a3c19364fb8c3e5219addab9e3b64ee9.tar.gz"
    sha256 "e5282cecd88875113ea13d4bf7bfbef49f40d7c7b7185c31342a0ce7355089e1"
  end

  resource "taxonomies" do
    url "https://github.com/MISP/misp-taxonomies/archive/bd9d844796c13a12397e645156aeb55e2f1e6192.tar.gz"
    sha256 "60973d59d4193bd5ee5af9e9057ab409f4382daa075e224db8cf14722c2fddff"
  end

  resource "warninglists" do
    url "https://github.com/MISP/misp-warninglists/archive/dad10826584678b0dd2a0cef2717f07a8137be32.tar.gz"
    sha256 "d09bf50035f70b13eb1e785fe9c6fd831853498a8e9f29c3dcddf07fc20fd0c3"
  end

  # Submodule path -> resource name mapping for the v3.0.0 tree.
  SUBMODULES = {
    "app/Lib/cakephp"                    => "cakephp",
    "PyMISP"                             => "pymisp",
    "app/files/misp-decaying-models"     => "misp-decaying-models",
    "app/files/misp-event-templates"     => "misp-event-templates",
    "app/files/misp-galaxy"              => "misp-galaxy",
    "app/files/misp-iconify"             => "misp-iconify",
    "app/files/misp-objects"             => "misp-objects",
    "app/files/misp-workflow-blueprints" => "misp-workflow-blueprints",
    "app/files/noticelists"              => "noticelists",
    "app/files/taxonomies"               => "taxonomies",
    "app/files/warninglists"             => "warninglists",
    "app/files/scripts/cti-python-stix2" => "cti-python-stix2",
    "app/files/scripts/misp-opendata"    => "misp-opendata",
    "app/files/scripts/misp-stix"        => "misp-stix",
    "app/files/scripts/mixbox"           => "mixbox",
    "app/files/scripts/python-cybox"     => "python-cybox",
    "app/files/scripts/python-maec"      => "python-maec",
    "app/files/scripts/python-stix"      => "python-stix",
  }.freeze

  # Environment contract for app/Config/database.php rendering (milestone
  # helper libexec/misp-config.php). Secrets are supplied by the operator
  # through the shell for the first setup and stored only in the mode-0600
  # database.php; never baked into this formula or the service env file.
  DB_ENV_VARS = %w[MISP_DB_DRIVER MISP_DB_HOST MISP_DB_PORT MISP_DB_NAME MISP_DB_USER MISP_DB_PASSWORD].freeze

  def install
    php = formula_opt_bin("php@8.3")/"php"
    build_id = Digest::SHA256.hexdigest(
      [version.to_s, revision.to_s, SUBMODULES.sort.flatten].join(":"),
    )

    # Composer must not read host credentials or write caches outside the
    # build sandbox; isolate HOME/COMPOSER_HOME under buildpath.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["COMPOSER_HOME"] = (buildpath/".composer-home").to_s
    ENV["COMPOSER_CACHE_DIR"] = (buildpath/".composer-cache").to_s
    ENV.prepend_path "PATH", php.dirname.to_s

    # Stage each pinned submodule archive into its upstream path. The
    # GitHub tag archive omits submodule contents, so every path would
    # otherwise be empty (CakePHP itself is the first submodule).
    SUBMODULES.each do |path, name|
      target = buildpath/path
      target.mkpath
      resource(name).stage target
    end

    # Upstream has no app/composer.lock; composer resolves the production
    # closure from the pinned app/composer.json at build time, exactly as
    # the upstream install guide does (`composer install --no-dev`).
    cd buildpath/"app" do
      system php, "composer.phar", "install",
             "--no-dev", "--no-interaction", "--prefer-dist",
             "--optimize-autoloader", "--no-progress"
    end
    odie "composer did not produce app/Vendor/autoload.php" unless (buildpath/"app/Vendor/autoload.php").exist?
    cakephp_bootstrap = buildpath/"app/Lib/cakephp/lib/Cake/bootstrap.php"
    odie "CakePHP submodule missing from app/Lib/cakephp" unless cakephp_bootstrap.exist?

    # Stage only the runtime application tree (upstream root docs/tests/
    # slides/debian are not needed to serve MISP). Drop the PHP test suite
    # and the build-time composer phar; the app itself stays pure text PHP.
    src_app = buildpath/"app"
    rm_r src_app/"Test" if (src_app/"Test").exist?
    rm(src_app/"composer.phar") if (src_app/"composer.phar").exist?

    misp_src = libexec/"misp-src"
    misp_src.mkpath
    cp_r src_app, misp_src
    cp_r buildpath/"PyMISP", misp_src if (buildpath/"PyMISP").exist?
    # MISP reads ROOT/VERSION.json (ROOT is the parent of app/), and the
    # admin tooling references ROOT/describeTypes.json and db_schema.json,
    # so copy those root metadata files next to the app tree (cp keeps
    # the originals available for the pkgshare metadata install below).
    %w[VERSION.json describeTypes.json db_schema.json].each do |meta_file|
      cp buildpath/meta_file, misp_src
    end

    # SQL baselines and helper metadata for operator/installer use.
    pkgshare.install "INSTALL/POSTGRESQL.sql", "INSTALL/MARIADB.sql", "INSTALL/MYSQL.sql"
    pkgshare.install "requirements.txt", "VERSION.json", "LICENSE"

    # Render database.php safely from the MISP_DB_* environment contract.
    (libexec/"misp-config.php").write <<~'PHP'
      <?php
      // Generated by the misp Homebrew formula. Do not edit.
      // Renders app/Config/database.php from the MISP_DB_* environment.
      $driver = strtolower(getenv('MISP_DB_DRIVER') ?: 'postgresql');
      if (in_array($driver, ['postgres', 'postgresql', 'pgsql'], true)) {
          $datasource = 'Database/PostgresObserverExtended';
          $defaultPort = 5432;
          $encoding = 'utf8';
          $extra = "        'schema' => 'public',\n";
      } elseif (in_array($driver, ['mysql', 'mariadb'], true)) {
          $datasource = 'Database/MysqlObserverExtended';
          $defaultPort = 3306;
          $encoding = 'utf8mb4 COLLATE utf8mb4_unicode_ci';
          $extra = '';
      } else {
          fwrite(STDERR, "misp: unsupported MISP_DB_DRIVER '{$driver}' (use postgresql or mariadb)\n");
          exit(1);
      }
      $host = getenv('MISP_DB_HOST') ?: '127.0.0.1';
      $portEnv = getenv('MISP_DB_PORT');
      $port = ($portEnv === false || $portEnv === '') ? (string) $defaultPort : $portEnv;
      $name = getenv('MISP_DB_NAME') ?: 'misp';
      $user = getenv('MISP_DB_USER') ?: 'misp';
      $password = getenv('MISP_DB_PASSWORD');
      if ($password === false || $password === '') {
          fwrite(STDERR, "misp: MISP_DB_PASSWORD is required to render app/Config/database.php\n");
          exit(1);
      }
      if (!ctype_digit($port) || (int) $port < 1 || (int) $port > 65535) {
          fwrite(STDERR, "misp: MISP_DB_PORT must be a port number 1-65535\n");
          exit(1);
      }
      $q = function ($value) {
          return "'" . str_replace(["\\", "'"], ["\\\\", "\\'"], (string) $value) . "'";
      };
      echo "<?php\n";
      echo "// Generated by the misp Homebrew formula from MISP_DB_*; edit via env or recreate only deliberately.\n";
      echo "class DATABASE_CONFIG\n{\n";
      echo "    public \$default = array(\n";
      echo "        'datasource' => " . $q($datasource) . ",\n";
      echo "        'persistent' => false,\n";
      echo "        'host' => " . $q($host) . ",\n";
      echo "        'login' => " . $q($user) . ",\n";
      echo "        'port' => " . (int) $port . ",\n";
      echo "        'password' => " . $q($password) . ",\n";
      echo "        'database' => " . $q($name) . ",\n";
      echo "        'prefix' => '',\n";
      echo "        'encoding' => " . $q($encoding) . ",\n";
      echo $extra;
      echo "        'flags' => array(\n";
      echo "            PDO::ATTR_STRINGIFY_FETCHES => true,\n";
      echo "        ),\n";
      echo "    );\n";
      echo "}\n";
    PHP

    # PHP built-in server router: serve real static files under app/webroot
    # and send everything else to CakePHP's front controller, mirroring the
    # shipped .htaccess rewrite rules.
    (libexec/"misp-router.php").write <<~'PHP'
      <?php
      // Generated by the misp Homebrew formula. Do not edit.
      $docroot = $_SERVER['DOCUMENT_ROOT'];
      $path = urldecode(parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH) ?: '/');
      if (strpos($path, "\0") !== false || preg_match('#(^|/)\.\.(/|$)#', $path)) {
          http_response_code(400);
          exit;
      }
      if ($path !== '/' && is_file($docroot . $path)) {
          return false;
      }
      $_SERVER['SCRIPT_FILENAME'] = $docroot . '/index.php';
      $_SERVER['SCRIPT_NAME'] = '/index.php';
      $_SERVER['PHP_SELF'] = '/index.php';
      require $docroot . '/index.php';
    PHP

    # Self-locating launcher. The standalone relocation rewrites
    # MISP_PHP to "php" on PATH and MISP_VAR_DEFAULT to the package's
    # var/misp directory; the launcher derives MISP_LIBEXEC from
    # readlink -f of its own path so the same script works from the keg
    # and from an extracted standalone tarball. MISP_HOME holds the
    # deployed app copy (app/) and is the only mutable state under var.
    (libexec/"misp").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the misp Homebrew formula. Do not edit.
      set -euo pipefail

      MISP_VERSION="__VERSION__"
      MISP_BUILD_ID="__BUILD_ID__"
      MISP_PHP="__PHP__"
      MISP_VAR_DEFAULT="__VAR__"

      MISP_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      MISP_SRC="$MISP_LIBEXEC/misp-src/app"
      MISP_CONFIG_HELPER="$MISP_LIBEXEC/misp-config.php"
      MISP_ROUTER="$MISP_LIBEXEC/misp-router.php"

      misp_usage() {
        cat <<'USAGE'
      Usage: misp [command]

          (no command) or serve
                  deploy/refresh the app and run PHP's built-in HTTP server
                  on MISP_HOST:MISP_PORT (default 127.0.0.1:18141)
          setup   deploy/refresh app under MISP_HOME and seed Config/*.php
                  from the packaged .default.php samples if absent
          migrate run `cake Admin runUpdates` after setup (schema migrations)
          cake <args...>
                  run any CakePHP console command (e.g. `misp cake User init`,
                  `misp cake Admin updateJSON`, `misp cake User change_pw ...`)
          -h, --help
                  show this help (creates no state)
          --version
                  show the packaged version (creates no state)

      Environment:
        MISP_HOME   absolute state directory (default: the packaged var/misp)
        MISP_HOST   HTTP bind address (default 127.0.0.1)
        MISP_PORT   HTTP port (default 18141)
        MISP_DB_DRIVER, MISP_DB_HOST, MISP_DB_PORT, MISP_DB_NAME,
        MISP_DB_USER, MISP_DB_PASSWORD
                    external database connection; required on first setup to
                    render app/Config/database.php. PostgreSQL 16+ and
                    MariaDB 10.11+/MySQL 8.4+ are supported by upstream.
        MISP_SETTING_* environment settings (MISP 3.0 EnvSetting), e.g.
                    MISP_SETTING_MISP__baseurl=https://misp.example.com,
                    MISP_SETTING_Security__salt=<random>.
        MISP_SETTING_MISP__background_jobs defaults to false because the
        upstream background workers/Redis/Supervisor are not bundled.
      USAGE
      }

      misp_fail() {
        printf 'misp: error: %s\n' "$*" >&2
        exit 1
      }

      misp_install_file() {
        local mode="$1"
        local src="$2"
        local dest="$3"
        if [[ -d "$dest" ]]; then
          misp_fail "cannot install $dest: destination is a directory; remove or replace it and rerun misp setup"
        fi
        if ! install -m "$mode" -T -- "$src" "$dest"; then
          misp_fail "failed to install $dest (destination may be a directory or unwritable)"
        fi
      }

      misp_require_php() {
        if [[ "$MISP_PHP" == */* ]]; then
          if [[ ! -x "$MISP_PHP" ]]; then
            MISP_PHP="$(command -v php || true)"
          fi
        else
          MISP_PHP="$(command -v "$MISP_PHP" || true)"
        fi
        if [[ -z "$MISP_PHP" || ! -x "$MISP_PHP" ]]; then
          misp_fail "PHP CLI not found (looked for the packaged php@8.3 path and php on PATH); install PHP 8.3-8.5 with the MISP extensions and retry."
        fi
        local version major minor
        version="$("$MISP_PHP" -r 'echo PHP_VERSION;' 2>/dev/null || true)"
        major="${version%%.*}"
        minor="${version#*.}"
        minor="${minor%%.*}"
        if [[ ! "$major" =~ ^[0-9]+$ || ! "$minor" =~ ^[0-9]+$ ]] || ((major != 8 || minor < 3 || minor > 5)); then
          misp_fail "PHP 8.3-8.5 is required (found ${version:-none}); install php@8.3 or provide PHP 8.3-8.5 on PATH."
        fi
      }

      misp_setup_locked() {
        local home="$1"
        local app="$home/app"
        local marker="$app/.misp-version"
        local build_marker="$MISP_VERSION $MISP_BUILD_ID"
        if [[ ! -f "$marker" || "$(cat -- "$marker")" != "$build_marker" ]]; then
          # Overlay the packaged app tree into the stable state directory.
          # Upstream updates are git-pull overlays preserving generated
          # Config/*.php and operator data under files/ and tmp/; the
          # packaged source has only *.default.php config templates, so
          # cp -R overlays code without overwriting operator configs.
          mkdir -p -- "$app"
          cp -R -- "$MISP_SRC/." "$app/"
          printf '%s\n' "$build_marker" >"$marker"
        fi
        # ROOT for the CakePHP app is the parent of app/; MISP reads
        # ROOT/VERSION.json on every request (and the admin tooling
        # references the root metadata files), so refresh those next to
        # the deployed app tree on every setup.
        local meta
        for meta in VERSION.json describeTypes.json db_schema.json; do
          if [[ -f "$MISP_LIBEXEC/misp-src/$meta" ]]; then
            misp_install_file 0644 "$MISP_LIBEXEC/misp-src/$meta" "$home/$meta"
          fi
        done
        local cfg="$app/Config"
        if [[ ! -f "$cfg/bootstrap.php" ]]; then
          misp_install_file 0644 "$cfg/bootstrap.default.php" "$cfg/bootstrap.php"
        fi
        if [[ ! -f "$cfg/core.php" ]]; then
          misp_install_file 0644 "$cfg/core.default.php" "$cfg/core.php"
        fi
        if [[ ! -f "$cfg/config.php" ]]; then
          misp_install_file 0600 "$cfg/config.default.php" "$cfg/config.php"
        fi
        if [[ ! -f "$cfg/database.php" ]]; then
          if [[ -d "$cfg/database.php" ]]; then
            misp_fail "cannot install $cfg/database.php: destination is a directory; remove or replace it and rerun misp setup"
          fi
          umask 077
          local tmp_db="$cfg/.database.php.$$"
          if ! "$MISP_PHP" "$MISP_CONFIG_HELPER" >"$tmp_db"; then
            rm -f -- "$tmp_db"
            misp_fail "database configuration failed: MISP_DB_PASSWORD is required (plus MISP_DB_HOST/PORT/NAME/USER/DRIVER); export them and rerun misp setup."
          fi
          chmod 0600 -- "$tmp_db"
          if ! mv -f -T -- "$tmp_db" "$cfg/database.php"; then
            rm -f -- "$tmp_db"
            misp_fail "failed to publish $cfg/database.php (destination may be a directory or unwritable); remove the conflicting path and rerun misp setup."
          fi
        fi
        mkdir -p -- "$app/tmp/cache/models" "$app/tmp/cache/persistent" "$app/tmp/cache/views" \
                    "$app/tmp/logs" "$app/tmp/sessions" "$app/tmp/php"
        chmod 700 -- "$app/tmp/sessions"
        chmod 600 -- "$cfg/database.php" "$cfg/config.php" 2>/dev/null || true
      }

      misp_setup() {
        misp_require_php
        local home="${MISP_HOME:-$MISP_VAR_DEFAULT}"
        if [[ "$home" != /* ]]; then
          misp_fail "MISP_HOME must be an absolute path; got $home."
        fi
        mkdir -p -- "$home"
        chmod 700 -- "$home"
        local lock_file="$home/.misp-setup.lock"
        if [[ -d "$lock_file" ]]; then
          misp_fail "cannot use setup lock $lock_file: destination is a directory"
        fi
        (
          exec 9>"$lock_file"
          flock -x 9 || misp_fail "cannot acquire setup lock $lock_file"
          misp_setup_locked "$home"
        )
      }

      misp_export_runtime_env() {
        local app="$1"
        export MISP_SETTING_MISP__osuser="${MISP_SETTING_MISP__osuser:-$(id -un)}"
        export MISP_SETTING_MISP__background_jobs="${MISP_SETTING_MISP__background_jobs:-false}"
        export MISP_SETTING_MISP__tmpdir="${MISP_SETTING_MISP__tmpdir:-$app/tmp}"
      }

      misp_exec_cake() {
        local app="$1"
        shift
        misp_export_runtime_env "$app"
        exec "$MISP_PHP" -d memory_limit=2048M -d error_reporting="E_ALL & ~E_DEPRECATED" \
          -q "$app/Console/cake.php" -working "$app" "$@"
      }

      case "${1:-}" in
        -h|--help)
          misp_usage
          exit 0
          ;;
        --version)
          printf 'misp %s (upstream MISP/MISP %s)\n' "$MISP_VERSION" "$MISP_VERSION"
          exit 0
          ;;
        setup)
          shift
          if [[ $# -gt 0 ]]; then
            misp_fail "setup takes no arguments"
          fi
          misp_setup
          printf 'misp: app deployed under %s/app\n' "${MISP_HOME:-$MISP_VAR_DEFAULT}"
          ;;
        migrate)
          shift
          misp_setup
          misp_exec_cake "${MISP_HOME:-$MISP_VAR_DEFAULT}/app" Admin runUpdates "$@"
          ;;
        cake)
          shift
          if [[ $# -eq 0 ]]; then
            misp_fail "cake requires a console command (e.g. misp cake Admin runUpdates)"
          fi
          misp_setup
          misp_exec_cake "${MISP_HOME:-$MISP_VAR_DEFAULT}/app" "$@"
          ;;
        ""|serve)
          if [[ "${1:-}" == "serve" ]]; then
            shift
          fi
          if [[ $# -gt 0 ]]; then
            misp_fail "serve takes no arguments"
          fi
          misp_setup
          app="${MISP_HOME:-$MISP_VAR_DEFAULT}/app"
          host="${MISP_HOST:-127.0.0.1}"
          port_raw="${MISP_PORT:-18141}"
          port="$port_raw"
          if [[ ! "$host" =~ ^[A-Za-z0-9.:-]+$ ]]; then
            misp_fail "invalid MISP_HOST '$host'"
          fi
          if [[ ! "$port" =~ ^0*([0-9]+)$ ]]; then
            misp_fail "invalid MISP_PORT '$port_raw' (expected 1-65535)"
          fi
          port="${BASH_REMATCH[1]}"
          if [[ ${#port} -gt 5 ]] || ((10#$port < 1 || 10#$port > 65535)); then
            misp_fail "invalid MISP_PORT '$port_raw' (expected 1-65535)"
          fi
          misp_export_runtime_env "$app"
          exec "$MISP_PHP" -d upload_max_filesize=50M -d post_max_size=50M \
            -d max_execution_time=300 -d max_input_time=300 -d memory_limit=2048M \
            -d error_reporting="E_ALL & ~E_DEPRECATED" -d display_errors=0 \
            -d log_errors=1 -d session.save_path="$app/tmp/sessions" \
            -S "${host}:${port}" -t "$app/webroot" "$MISP_ROUTER"
          ;;
        *)
          misp_usage >&2
          misp_fail "unknown command: $1"
          ;;
      esac
    EOS
    (libexec/"misp").chmod 0755
    inreplace libexec/"misp", "__VERSION__", version.to_s
    inreplace libexec/"misp", "__BUILD_ID__", build_id
    inreplace libexec/"misp", "__PHP__", (formula_opt_bin("php@8.3")/"php").to_s
    inreplace libexec/"misp", "__VAR__", (var/"misp").to_s

    bin.install_symlink libexec/"misp"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:  "cpu",
      version:  version.to_s,
      build_id: build_id,
      arch:     Hardware::CPU.arch.to_s,
      builder:  "pinned v3.0.0 tag tarball + 18 submodule archives + app/composer.phar install --no-dev",
      runtime:  "php@8.3 CLI + external PostgreSQL/MariaDB/MySQL",
      config:   "MISP_HOME/app/Config/*.php seeded from .default.php; database.php rendered from MISP_DB_*",
    )
  end

  post_install_steps do
    mkdir_p "misp", base: :var
  end

  def caveats
    <<~EOS
      MISP (#{version}) is the AGPL-3.0 threat intelligence sharing
      platform (PHP/CakePHP web application). Upstream publishes no binary
      release assets, so this formula builds the pinned v#{version} tag
      tarball, its 18 pinned submodule trees and the production composer
      closure (app/Vendor) into a keg with no database server bundled.
      The app is deployed on first run under #{var}/misp/app from the
      versioned keg and refreshed on upgrades by overlaying code while
      preserving generated Config/*.php and operator data under files/ and
      tmp/. The packaged SQL baselines live at
      #{pkgshare}/{POSTGRESQL.sql,MARIADB.sql,MYSQL.sql}.

      An external database is required: PostgreSQL 16+ (upstream's
      documented path, used by the ProxmoxVE installer) or MariaDB
      10.11+/MySQL 8.4+. Create the database and user, import the matching
      baseline once, then export the connection variables and run setup:
        createuser --pwprompt misp
        createdb --encoding=UTF8 --owner=misp misp
        psql -h 127.0.0.1 -U misp -d misp -v ON_ERROR_STOP=1 -f #{pkgshare}/POSTGRESQL.sql
        export MISP_DB_DRIVER=postgresql MISP_DB_HOST=127.0.0.1 \\
               MISP_DB_PORT=5432 MISP_DB_NAME=misp MISP_DB_USER=misp \\
               MISP_DB_PASSWORD='<database-password>'
        misp setup
        misp migrate          # cake Admin runUpdates (idempotent)
        misp cake Admin updateJSON   # optional: load bundled taxonomies/warninglists/galaxies/objects
        misp cake User init          # creates admin@admin.test with password "admin" and prints an API auth key; capture privately
        misp cake User change_pw admin@admin.test '<strong-password>'
      The generated app/Config/database.php is mode 0600 and is created
      only when absent; existing Config/bootstrap.php, core.php, config.php
      and database.php are preserved across restarts and upgrades. MISP
      auto-generates Security.salt into config.php on first web request if
      empty (or supply MISP_SETTING_Security__salt). Never commit secrets.

      Run the first `misp setup` (and migrate/cake commands) with MISP_DB_*
      exported in your shell so the database password is written only to the
      mode-0600 database.php; the brew-managed service reuses that file
      without the password in its environment. Do not put MISP_DB_PASSWORD in
      the per-service `brew services` env file `misp.env` (mode 0600,
      ${config_home}/services/misp.env, Homebrew 6.0.15+; resolve
      config_home as XDG_CONFIG_HOME/homebrew, else
      HOMEBREW_XDG_CONFIG_HOME/homebrew, else ~/.homebrew): on Linux
      `brew services` copies env-file values into the mode-0644 systemd
      unit, so any local user who can traverse the unit's directories could
      read the password. Keep only non-secret settings such as MISP_HOST,
      MISP_PORT or MISP_SETTING_MISP__baseurl in misp.env. On Homebrew
      < 6.0.15 the env file is ignored; run `misp` directly with the
      variables exported instead.

      The launcher serves MISP with PHP's built-in HTTP server on
      127.0.0.1:18141 (MISP_HOST/MISP_PORT override; upstream's install
      guides use Apache/nginx + php-fpm on 443/80, which are not bundled).
      The built-in server is single-process and intended for small/private
      instances; front the loopback bind with your own TLS reverse proxy
      for LAN or public use and do not expose plain HTTP raw to the
      network. Background workers, Redis, Supervisor, GPG key generation,
      S/MIME/email, Python STIX runtime dependencies (misp-stix/PyMISP) and
      ZeroMQ are not bundled or configured; the launcher defaults
      MISP_SETTING_MISP__background_jobs=false so operations run inline.
      The optional `misp cake Admin updateJSON` import is slow (warning-list
      ingestion) and its taxonomy cache step needs the PHP redis extension
      plus a running Redis server; provide those yourself if you use it.
      Attachments and other operator data live under
      #{var}/misp/app/files (back it up with the database).

      The standalone package (misp-3.0.0-linux-x86_64.tar.zst) carries the
      same launcher, source tree and vendored composer dependencies with
      MISP_PHP relocated to `php` on PATH and the default state root
      relocated to <package>/var/misp. The host must provide PHP 8.3-8.5
      CLI with pdo_pgsql (or pdo_mysql), mbstring, xml/dom/simplexml, curl,
      gd, intl, bcmath and zip extensions, plus external PostgreSQL 16+ or
      MariaDB 10.11+/MySQL 8.4+; export MISP_DB_* and MISP_HOME before
      first setup. The ProxmoxVE installer pins version 3.0.0 and fails
      closed until the tap's misp-latest standalone release is published.
    EOS
  end

  service do
    run [opt_bin/"misp"]
    keep_alive true
    working_dir var
    environment_variables PATH:      std_service_path_env,
                          MISP_HOST: "127.0.0.1",
                          MISP_PORT: "18141",
                          MISP_HOME: var/"misp"
    log_path var/"log/misp.log"
    error_log_path var/"log/misp.log"
  end

  test do
    # 1. Read-only CLI probes create no state.
    version_out = shell_output("#{bin}/misp --version")
    assert_match "misp #{version} (upstream MISP/MISP #{version})", version_out
    help_out = shell_output("#{bin}/misp --help")
    assert_match "Usage: misp", help_out
    assert_match "MISP_DB_PASSWORD", help_out

    # 2. Keg layout: app tree, CakePHP submodule, composer vendor,
    #    bundled JSON data, SQL baselines and launcher helpers.
    assert_path_exists libexec/"misp"
    assert_path_exists libexec/"misp-config.php"
    assert_path_exists libexec/"misp-router.php"
    assert_path_exists libexec/"misp-src/app/Vendor/autoload.php"
    assert_path_exists libexec/"misp-src/app/Lib/cakephp/lib/Cake/bootstrap.php"
    assert_predicate libexec/"misp-src/app/files/taxonomies", :directory?
    assert_predicate libexec/"misp-src/app/files/warninglists/lists", :directory?
    assert_path_exists libexec/"misp-src/VERSION.json"
    assert_path_exists libexec/"misp-src/describeTypes.json"
    assert_path_exists libexec/"misp-src/db_schema.json"
    assert_path_exists pkgshare/"POSTGRESQL.sql"
    assert_path_exists pkgshare/"MARIADB.sql"
    assert_path_exists pkgshare/"MYSQL.sql"
    refute_path_exists libexec/"misp-src/app/Test"
    refute_path_exists libexec/"misp-src/app/composer.phar"

    # 3. Setup renders Config files into a private MISP_HOME, preserves
    #    existing configs on rerun, and never overwrites database.php.
    state = testpath/"state"
    env_prefix = "MISP_HOME=#{state} MISP_DB_DRIVER=postgresql " \
                 "MISP_DB_HOST=db.example.test MISP_DB_PORT=55432 " \
                 "MISP_DB_NAME=mispdb MISP_DB_USER=mispuser " \
                 "MISP_DB_PASSWORD=test-db-secret"
    shell_output("#{env_prefix} #{bin}/misp setup")
    db = (state/"app/Config/database.php").read
    assert_match "Database/PostgresObserverExtended", db
    assert_match "'host' => 'db.example.test'", db
    assert_match "'port' => 55432", db
    assert_match "'database' => 'mispdb'", db
    assert_match "'login' => 'mispuser'", db
    assert_match "'password' => 'test-db-secret'", db
    assert_path_exists state/"app/.misp-version"
    assert_path_exists state/"VERSION.json"
    assert_path_exists state/"describeTypes.json"
    assert_path_exists state/"db_schema.json"
    assert_path_exists state/"app/Config/bootstrap.php"
    assert_path_exists state/"app/Config/core.php"
    assert_path_exists state/"app/Config/config.php"
    assert_equal "0600", (state/"app/Config/database.php").stat.mode.to_s(8)[-4, 4]

    (state/"app/Config/config.php").write "# operator-edited-config\n"
    shell_output("#{env_prefix} #{bin}/misp setup")
    assert_equal "# operator-edited-config\n", (state/"app/Config/config.php").read
    assert_equal db, (state/"app/Config/database.php").read

    # 4. MariaDB rendering selects the MySQL datasource and default port.
    state2 = testpath/"state-mysql"
    shell_output("MISP_HOME=#{state2} MISP_DB_DRIVER=mariadb " \
                 "MISP_DB_PASSWORD=mysql-secret #{bin}/misp setup")
    db2 = (state2/"app/Config/database.php").read
    assert_match "Database/MysqlObserverExtended", db2
    assert_match "'port' => 3306", db2
    assert_match "utf8mb4", db2

    # 5. Missing database password fails setup closed.
    state3 = testpath/"state-missing"
    output = shell_output(
      "env -u MISP_DB_PASSWORD MISP_HOME=#{state3} #{bin}/misp setup 2>&1",
      1,
    )
    assert_match "MISP_DB_PASSWORD is required", output
    refute_path_exists state3/"app/Config/database.php"

    # 6. Caveats keep required operator guidance visible.
    assert_match "PostgreSQL 16+", caveats
    assert_match "MariaDB", caveats
    assert_match "127.0.0.1:18141", caveats
    assert_match "misp.env", caveats
    assert_match "mode 0600", caveats
    assert_match "Do not put MISP_DB_PASSWORD", caveats
    assert_match "background_jobs=false", caveats
    assert_match "AGPL-3.0", caveats
    assert_match "standalone package", caveats
  end
end
