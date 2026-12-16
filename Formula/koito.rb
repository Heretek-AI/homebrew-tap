class Koito < Formula
  desc "Self-hosted, themeable ListenBrainz-compatible music scrobbler"
  homepage "https://koito.io/"
  url "https://github.com/gabehf/Koito/archive/refs/tags/v0.3.2.tar.gz"
  sha256 "9f6eaf521f875629cf0cb5021a5665d242d63243100cd92b5320a1d710be9f11"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream (gabehf/Koito) publishes no binary release assets (only the
  # gabehf/koito Docker image and the source tag), so this formula builds
  # the pinned v0.3.2 source tarball mirroring the upstream Dockerfile:
  # the client React Router SPA is built with Yarn 4.14.1 (the
  # packageManager pin in client/package.json) and static-gzipped, then the
  # Go API server is built with CGO_ENABLED=1 against libvips (bimg, image
  # caching/processing) with main.Version stamped via ldflags. bimg v1.1.9
  # expects the vips7compat header/legacy macro that Homebrew's libvips
  # 8.19 omits (deprecated=false), so the build patches the downloaded
  # module copy to drop the compat include and call vips_object_print_all
  # directly. The server
  # serves client/build/client and client/public relative to its working
  # directory, so the launcher runs it from the staged libexec/koito-app
  # tree and the same launcher and assets serve the Homebrew keg and the
  # standalone tarball.
  #
  # Koito v0.3.x is SQLite-only: PostgreSQL was removed after the v0.2.1
  # migration, the SQLite driver is modernc.org/sqlite (pure Go, no CGO),
  # migrations are embedded in the binary and run at startup, and setting
  # the old KOITO_DATABASE_URL makes the server refuse to start. All state
  # (koito.db, import/, image cache) lives under KOITO_CONFIG_DIR, which
  # the launcher defaults to var/koito/config (mode 0700, umask 077) so it
  # persists across Homebrew upgrades; no external database is required.
  #
  # Upstream defaults are 0.0.0.0:4110 and admin:changeme, and its
  # first-start log prints the created admin password; the build patches
  # that engine/engine.go message so the password is never logged. The
  # launcher binds loopback 127.0.0.1:18117 (tap port registry) and requires
  # KOITO_DEFAULT_PASSWORD (at least 8 characters, upstream's validation
  # minimum) so no shipped default credential is ever used; the service
  # env file carries the secret, never this formula's environment_variables.
  depends_on "go" => :build
  depends_on "node" => :build
  depends_on "pkgconf" => :build
  depends_on :linux
  # bimg links libvips (libvips.so.42) at runtime and compiles against its
  # headers/pkg-config metadata at build time (upstream Dockerfile installs
  # libvips-dev in the backend stage and libvips42 in the final image).
  depends_on "vips"

  def install
    # Keep npm/yarn caches and home state inside the sandboxed builddir.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["YARN_ENABLE_TELEMETRY"] = "0"
    ENV["CI"] = "true"
    ENV["NODE_OPTIONS"] = "--max-old-space-size=4096"
    # Drop the generic build dependencies' bin dirs onto PATH so the Yarn
    # CLI and node resolve from this formula's declared node dependency.
    ENV.prepend_path "PATH", (formula_opt_bin("node")/"node").dirname

    # Upstream's Dockerfile runs corepack (yarn@4 via packageManager in
    # client/package.json); brew corepack conflicts with the pnpm formula,
    # so stage the exact same Yarn 4.14.1 CLI from npm instead. npm fetch
    # hardening (tap standard, see CONTRIBUTING.md): serialize tarball
    # fetches and retry with backoff (fider/dasharr/pgbackweb precedent).
    yarn_cli = buildpath/".yarn-cli"
    yarn_cli.mkpath
    Dir.chdir yarn_cli do
      system "npm", "install", *std_npm_args(prefix: false),
             "--no-save", "--no-audit", "--no-fund",
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000",
             "@yarnpkg/cli-dist@4.14.1"
    end
    yarn = yarn_cli/"node_modules/@yarnpkg/cli-dist/bin/yarn.js"
    odie "pinned Yarn 4.14.1 CLI missing after npm install: #{yarn}" unless yarn.exist?

    # --- Frontend (Dockerfile frontend stage + Makefile client.build) ---
    # BUILD_TARGET=docker is the Dockerfile build arg that switches the
    # client Vite alias to react-dom/server.node (client/vite.config.ts).
    ENV["BUILD_TARGET"] = "docker"
    Dir.chdir buildpath/"client" do
      system "node", yarn.to_s, "install", "--immutable"
      system "node", yarn.to_s, "run", "build"
    end
    # Pre-compress the static assets as upstream's Dockerfile and Makefile
    # do (client/build/client is gzip -k -9 for js/css/html/svg); the Go
    # file server serves .gz to clients advertising gzip.
    Dir.chdir buildpath/"client/build/client" do
      system "find", ".", "-type", "f", "(", "-name", "*.js", "-o",
             "-name", "*.css", "-o", "-name", "*.html", "-o",
             "-name", "*.svg", ")", "-exec", "gzip", "-k", "-9", "{}", "+"
    end

    # --- Backend (Dockerfile backend stage: CGO + libvips + version stamp) ---
    # bimg v1.1.9 (pinned in upstream go.mod) includes the removed
    # <vips/vips7compat.h> header and calls its legacy im__print_all
    # macro. Homebrew's libvips 8.19 is built with meson's default
    # deprecated=false (no vips7compat.h, no deprecated wrappers; see
    # libvips v8.19.0 libvips/include/vips/meson.build), so patch the
    # downloaded module (photoview go-face/libheif precedent): drop the
    # unused compat include and call vips_object_print_all directly (the
    # only symbol bimg took from the compat header; bimg master made the
    # same change). Patch a writable buildpath copy and point go.mod at
    # it instead of mutating the shared module cache.
    system "go", "mod", "download"
    bimg_dir = Pathname(Utils.safe_popen_read(
      "go", "list", "-m", "-f", "{{.Dir}}", "github.com/h2non/bimg"
    ).strip)
    odie "bimg module directory not found: #{bimg_dir}" if bimg_dir.blank? || !bimg_dir.directory?
    bimg_local = buildpath/"bimg-src"
    cp_r bimg_dir, bimg_local
    chmod_R "u+w", bimg_local
    # The v1.1.9 module zip has no go.mod; the replace target needs one.
    (bimg_local/"go.mod").atomic_write "module github.com/h2non/bimg\n" unless (bimg_local/"go.mod").exist?
    inreplace bimg_local/"vips.h", "#include <vips/vips7compat.h>\n", ""
    inreplace bimg_local/"vips.go", "C.im__print_all()", "C.vips_object_print_all()"
    system "go", "mod", "edit", "-replace", "github.com/h2non/bimg=#{bimg_local}"

    # Upstream's first-start message prints the admin password in clear text
    # ("Engine: Default user created. Login: <user> : <password>"), which the
    # brew service would persist in var/log/koito.log. Keep the creation
    # notice but drop the password; reset-password keeps its intentional
    # interactive output.
    inreplace buildpath/"engine/engine.go",
              "l.Info().Msgf(\"Engine: Default user created. Login: %s : %s\", " \
              "cfg.DefaultUsername(), cfg.DefaultPassword())",
              "l.Info().Msgf(\"Engine: Default user created. Login: %s\", " \
              "cfg.DefaultUsername())"

    ENV["CGO_ENABLED"] = "1"
    ENV.prepend_path "PKG_CONFIG_PATH", formula_opt_lib("vips")/"pkgconfig"
    vips_lib = formula_opt_lib("vips").to_s
    # Link against vips and its pkg-config closure. pkg-config's normal
    # Libs only names vips + glib/gio/gobject (Requires), while GNU ld
    # also needs the private link dirs of the transitive image-format
    # libraries to resolve libvips.so's own DT_NEEDED entries at link
    # time; --libs-only-L --static supplies those -L dirs (not the libs
    # themselves, so koito-server keeps its narrow direct DT_NEEDED set).
    # Record the brewed vips lib dir in RUNPATH so the keg binary resolves
    # libvips.so.42 without a host LD_LIBRARY_PATH. The standalone builder
    # replaces this with its $ORIGIN-relative lib entry and the LXC host
    # supplies libvips42 from the distribution (see caveats/packages.json).
    vips_ldflags = Utils.safe_popen_read("pkg-config", "--libs", "vips").strip
    vips_link_dirs = Utils.safe_popen_read(
      "pkg-config", "--libs-only-L", "--static", "vips"
    ).split.map { |flag| flag.delete_prefix("-L") }
    ENV.append "CGO_LDFLAGS", vips_ldflags
    ENV.append "CGO_LDFLAGS", vips_link_dirs.map { |dir| "-L#{dir}" }.join(" ")
    ENV.append "CGO_LDFLAGS", vips_link_dirs.map { |dir| "-Wl,-rpath-link,#{dir}" }.join(" ")
    ENV.append "CGO_LDFLAGS", "-Wl,-rpath,#{vips_lib}"
    ldflags = "-s -w -X main.Version=#{version}"
    system "go", "build", *std_go_args(ldflags: ldflags, output: libexec/"koito-server"),
           "./cmd/api"

    # Stage the runtime tree the Go server reads from its working
    # directory (engine/routes.go: client/build/client and client/public;
    # assets/ carries the upstream fonts/static files Docker copies).
    app_dir = libexec/"koito-app"
    (app_dir/"client").mkpath
    cp_r buildpath/"client/build", app_dir/"client/build"
    cp_r buildpath/"client/public", app_dir/"client/public"
    cp_r buildpath/"assets", app_dir/"assets"

    # Self-locating launcher: libexec is derived from the script's own
    # real path, so the same file works from the keg (bin/ symlink) and
    # from the standalone package. Only the version and var default are
    # baked; relocate_koito rewrites the latter for standalone hosts.
    (libexec/"koito").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the koito Homebrew formula. Do not edit.
      set -euo pipefail

      KOITO_VERSION="__VERSION__"
      KOITO_VAR_DEFAULT="__VAR__"

      koito_usage() {
        cat <<'USAGE'
      Usage: koito [command]

        (no command)  run the Koito music scrobbler server (foreground)
        reset-password
                      reset the admin password to a random value and print it once
        -h, --help    show this help
        --version     print the packaged Koito version

      Koito is configured only through environment variables (there is no
      config file). Required to start the server: KOITO_DEFAULT_PASSWORD (at
      least 8 characters; used only when the database has no users yet).
      The launcher defaults the loopback bind to 127.0.0.1:18117
      (KOITO_BIND_ADDR/KOITO_LISTEN_PORT), stores state (SQLite database,
      imports, image cache) under KOITO_CONFIG_DIR (default:
      $KOITO_VAR/config, where KOITO_VAR defaults to the packaged var/koito),
      and validates the bind/port before exec. The server reads its web assets
      from the packaged koito-app tree next to this launcher.
      USAGE
      }

      # Mirror upstream cmd/api readEnvOrFile: a non-empty direct variable wins
      # over its NAME_FILE variant, whose content is trimmed (strings.TrimSpace).
      # Resolve the variables the launcher validates, defaults, or turns into
      # state paths so a *_FILE value is never masked by a launcher default.
      koito_env_or_file() {
        local name="$1"
        local direct="${!name:-}"
        local file_var="${name}_FILE"
        local file_path="${!file_var:-}"
        local content
        if [[ -n "$direct" ]]; then
          printf '%s\n' "$direct"
          return 0
        fi
        if [[ -z "$file_path" ]]; then
          return 0
        fi
        if [[ ! -f "$file_path" || ! -r "$file_path" ]]; then
          printf 'koito: cannot read %s: %s\n' "$file_var" "$file_path" >&2
          return 1
        fi
        content="$(<"$file_path")" || {
          printf 'koito: cannot read %s: %s\n' "$file_var" "$file_path" >&2
          return 1
        }
        content="${content#"${content%%[![:space:]]*}"}"
        content="${content%"${content##*[![:space:]]}"}"
        printf '%s\n' "$content"
      }

      # Anchor a relative state path to the caller's cwd before cd into
      # koito-app: upstream would otherwise resolve a relative config dir
      # against its changed working directory. Absolute overrides are kept
      # verbatim.
      koito_abs_path() {
        local path="$1"
        if [[ "$path" = /* ]]; then
          printf '%s\n' "$path"
        else
          printf '%s/%s\n' "$PWD" "$path"
        fi
      }

      # Anchor a relative KOITO_DEFAULT_PASSWORD_FILE before command dispatch
      # and cd into koito-app: both server startup and reset-password would
      # otherwise resolve it from the app directory. Export only the path,
      # never the password contents; direct KOITO_DEFAULT_PASSWORD still wins.
      if [[ -n "${KOITO_DEFAULT_PASSWORD_FILE:-}" ]]; then
        KOITO_DEFAULT_PASSWORD_FILE="$(koito_abs_path "$KOITO_DEFAULT_PASSWORD_FILE")"
        export KOITO_DEFAULT_PASSWORD_FILE
      fi

      case "${1:-}" in
        -h|--help)
          koito_usage
          exit 0
          ;;
        --version)
          printf 'koito %s (upstream gabehf/Koito %s)\n' "$KOITO_VERSION" "$KOITO_VERSION"
          exit 0
          ;;
        reset-password)
          KOITO_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
          KOITO_VAR="${KOITO_VAR:-$KOITO_VAR_DEFAULT}"
          KOITO_VAR="$(koito_abs_path "$KOITO_VAR")"
          KOITO_CONFIG_DIR="$(koito_env_or_file KOITO_CONFIG_DIR)" || exit 1
          KOITO_CONFIG_DIR="${KOITO_CONFIG_DIR:-$KOITO_VAR/config}"
          KOITO_CONFIG_DIR="$(koito_abs_path "$KOITO_CONFIG_DIR")"
          export KOITO_CONFIG_DIR
          # Upstream ResetPassword reports the generated password only through
          # an Info event; force a level that prints it even if the instance
          # env sets warn/error/fatal (or a *_FILE log level) for the server.
          case "${KOITO_LOG_LEVEL:-}" in
            debug|info) ;;
            *) export KOITO_LOG_LEVEL=info ;;
          esac
          cd "$KOITO_LIBEXEC/koito-app"
          exec "$KOITO_LIBEXEC/koito-server" reset-password
          ;;
        "")
          ;;
        *)
          printf 'koito: unknown command: %s (see --help)\n' "$1" >&2
          exit 2
          ;;
      esac

      KOITO_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      KOITO_VAR="${KOITO_VAR:-$KOITO_VAR_DEFAULT}"
      KOITO_VAR="$(koito_abs_path "$KOITO_VAR")"

      koito_default_password="$(koito_env_or_file KOITO_DEFAULT_PASSWORD)" || exit 1
      if [[ -z "$koito_default_password" ]]; then
        printf 'koito: KOITO_DEFAULT_PASSWORD is not set; set a unique admin password (at least 8 characters) in the service env file (see formula caveats)\n' >&2
        exit 1
      fi
      if (( ${#koito_default_password} < 8 )); then
        printf 'koito: KOITO_DEFAULT_PASSWORD must be at least 8 characters (upstream user creation minimum)\n' >&2
        exit 1
      fi
      # A file-sourced secret is validated here without exporting its
      # contents: only the absolute KOITO_DEFAULT_PASSWORD_FILE path is
      # exported and upstream reads the file itself. A direct
      # KOITO_DEFAULT_PASSWORD stays as supplied.

      KOITO_BIND_ADDR="$(koito_env_or_file KOITO_BIND_ADDR)" || exit 1
      KOITO_BIND_ADDR="${KOITO_BIND_ADDR:-127.0.0.1}"
      KOITO_LISTEN_PORT="$(koito_env_or_file KOITO_LISTEN_PORT)" || exit 1
      KOITO_LISTEN_PORT="${KOITO_LISTEN_PORT:-18117}"
      if [[ ! "$KOITO_LISTEN_PORT" =~ ^[1-9][0-9]{0,4}$ ]] \
        || (( KOITO_LISTEN_PORT > 65535 )); then
        printf 'koito: invalid KOITO_LISTEN_PORT: %s (expected 1-65535)\n' "$KOITO_LISTEN_PORT" >&2
        exit 1
      fi
      if [[ ! "$KOITO_BIND_ADDR" =~ ^[A-Za-z0-9.-]+$ ]]; then
        printf 'koito: invalid KOITO_BIND_ADDR: %s (use an IPv4 address or hostname such as 127.0.0.1)\n' "$KOITO_BIND_ADDR" >&2
        exit 1
      fi
      export KOITO_BIND_ADDR KOITO_LISTEN_PORT

      KOITO_CONFIG_DIR="$(koito_env_or_file KOITO_CONFIG_DIR)" || exit 1
      KOITO_CONFIG_DIR="${KOITO_CONFIG_DIR:-$KOITO_VAR/config}"
      KOITO_CONFIG_DIR="$(koito_abs_path "$KOITO_CONFIG_DIR")"
      export KOITO_CONFIG_DIR
      umask 077
      mkdir -p "$KOITO_CONFIG_DIR"
      chmod 700 "$KOITO_CONFIG_DIR"

      # The server resolves client/build/client and client/public relative
      # to its working directory; run from the staged app tree.
      cd "$KOITO_LIBEXEC/koito-app"
      exec "$KOITO_LIBEXEC/koito-server" "$@"
    EOS
    (libexec/"koito").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__VAR__"     => (var/"koito").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"koito", placeholder, escaped
    end

    bin.install_symlink libexec/"koito"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:  "cpu",
      version:  version.to_s,
      arch:     Hardware::CPU.arch.to_s,
      runtime:  "go",
      frontend: "yarn 4.14.1 static SPA build (staged under libexec/koito-app)",
      database: "sqlite embedded (modernc.org/sqlite, migrations embedded)",
    )
  end

  # State directory for the standalone/keg default config dir
  # (var/koito/config created by the launcher on first start).
  post_install_steps do
    mkdir_p "koito", base: :var
  end

  def caveats
    <<~EOS
      Koito (#{version}) is a self-hosted, themeable ListenBrainz-compatible
      music scrobbler (upstream gabehf/Koito). Upstream publishes no binary
      release assets (only the Docker image and source tags), so this formula
      builds the pinned v#{version} source tarball: the client SPA is built
      with the pinned Yarn 4.14.1 and served as static files by the Go API
      server built with CGO against brewed libvips. Node is not needed at
      runtime. The launcher binds loopback 127.0.0.1:18117
      (KOITO_BIND_ADDR/KOITO_LISTEN_PORT; upstream defaults to 0.0.0.0:4110)
      and stores its state under #{var}/koito/config (override with
      KOITO_CONFIG_DIR; created mode 0700 with umask 077; relative state
      paths are anchored to the caller's working directory).

      Database: Koito v0.3.x is SQLite-only. The database file
      #{var}/koito/config/koito.db, its WAL files, the import/ directory and
      the image cache all live in KOITO_CONFIG_DIR, and embedded goose
      migrations run automatically at startup. No external PostgreSQL is
      required or supported: PostgreSQL was removed after the v0.2.1
      migration, and setting the old KOITO_DATABASE_URL makes v0.3.2 refuse
      to start. If you are upgrading from v0.1.x on PostgreSQL you must run
      v0.2.1 first to migrate to SQLite. Back up the whole config directory
      (database, uploaded images, cache) before upgrades.

      Required secret: KOITO_DEFAULT_PASSWORD (at least 8 characters) must be
      set before the service starts; the launcher refuses to start without
      it. It is used only when the database has no users yet, together with
      KOITO_DEFAULT_USERNAME (default admin). The packaged launcher never
      falls back to upstream's changeme default. Upstream's first-start
      credentials log line is patched in this build to omit the password, so
      neither stdout nor #{var}/log/koito.log contains it; the log still
      shows "Engine: Default user created. Login: <user>". Change the admin
      password in the UI after signing in. If you forget the password, run
      the packaged recovery command, which sets a random password and prints
      it once:
        koito reset-password
      Changing KOITO_DEFAULT_PASSWORD later does not change an existing
      user's password.

      For the brew-managed service, supply KOITO_DEFAULT_PASSWORD (plus any
      optional variables below) through the per-service environment file that
      `brew services` reads on every (re)start (Homebrew 6.0.15+; it persists
      across upgrades). Never commit them to this formula's
      `environment_variables`. Resolve the config home the way brew does
      (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/koito.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        KOITO_DEFAULT_PASSWORD=<openssl rand -hex 32>
        # optional: KOITO_DEFAULT_USERNAME=admin
        # optional: KOITO_LOGIN_GATE=true
      Then restart the (non-sudo) user service:
        brew services restart koito
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or run `koito` directly with the variables
      set in your shell instead of via the service.
      WARNING (Linux): that mode 600 is only the condition for Homebrew to
      accept the file; it does not keep the value confidential under
      `brew services`. Homebrew merges the env file's values into the
      generated systemd user unit and installs that unit mode 0644, so any
      local user who can traverse your home directory can read
      KOITO_DEFAULT_PASSWORD from the unit. On a multi-user host, do not use
      the brew service with a real secret; run `koito` directly with the
      variables set in a mode-600 file sourced by your own shell instead.

      TLS: the packaged server is plain HTTP only (there is no TLS listener
      or config option). The loopback default 127.0.0.1:18117 is for local
      use and reverse proxies. For LAN or public access, set
      KOITO_BIND_ADDR/KOITO_LISTEN_PORT in the service env file and put your
      own TLS reverse proxy in front; do not expose the plain-HTTP bind raw
      to the internet. For scrobbling from other devices or Navidrome/etc.,
      point their ListenBrainz-compatible URL at the proxy with your API key.

      Optional upstream configuration (all environment variables, full
      reference at https://koito.io/reference/configuration/):
        KOITO_LOGIN_GATE=true        hide stats unless signed in
        KOITO_DEFAULT_THEME=<name>   client default theme (yuu upstream)
        KOITO_ENABLE_LBZ_RELAY=true with KOITO_LBZ_RELAY_URL and
        KOITO_LBZ_RELAY_TOKEN        relay ListenBrainz submits onwards
        KOITO_DISABLE_MUSICBRAINZ / KOITO_DISABLE_DEEZER /
        KOITO_DISABLE_COVER_ART_ARCHIVE
                                     disable outbound metadata/image lookups
        KOITO_LASTFM_API_KEY         optional Last.fm image fallback
        KOITO_SUBSONIC_URL and KOITO_SUBSONIC_PARAMS
                                     Subsonic/Navidrome cover art (validated at
                                     startup; wrong credentials abort startup)
        KOITO_SKIP_IMPORT, KOITO_IMPORT_BEFORE_UNIX,
        KOITO_IMPORT_AFTER_UNIX, KOITO_FETCH_IMAGES_DURING_IMPORT,
        KOITO_THROTTLE_IMPORTS_MS    startup import queue behaviour
        KOITO_FORCE_TZ, KOITO_LOG_LEVEL,
        KOITO_ENABLE_STRUCTURED_LOGGING,
        KOITO_CORS_ALLOWED_ORIGINS, KOITO_DISABLE_RATE_LIMIT
      Any variable also accepts a KEY_FILE path variant (whitespace is
      trimmed and a non-empty direct variable wins, matching upstream).
      The launcher resolves KOITO_DEFAULT_PASSWORD_FILE,
      KOITO_BIND_ADDR_FILE, KOITO_LISTEN_PORT_FILE and
      KOITO_CONFIG_DIR_FILE before applying defaults or validating; a
      relative KOITO_DEFAULT_PASSWORD_FILE is anchored to the caller's
      working directory and only that absolute path is exported, never the
      password contents. `koito reset-password` forces an Info-visible
      KOITO_LOG_LEVEL so the
      generated password is printed even when the instance sets
      warn/error/fatal for the server. By default outbound HTTPS requests go
      to musicbrainz.org, coverartarchive.org and Deezer for metadata and
      images; none of those services receives your listens except the
      optional relay configured by you.

      Verify a running instance with:
        curl http://127.0.0.1:18117/apis/web/v1/health
      Service logs are at #{var}/log/koito.log. Licence: MIT (upstream
      LICENSE, Copyright (c) 2025 Gabe Farrell).

      The standalone package (pkg/packages.json) ships bin/koito (the same
      launcher, relocated to <package>/var/koito) plus libexec/koito-server
      and the staged client/assets tree. The host must provide
      libvips.so.42 (Debian libvips42 on bookworm or libvips42t64 on trixie);
      SQLite is embedded and
      the static client needs no Node runtime. Set KOITO_CONFIG_DIR to a
      persistent path outside the extracted package (e.g. /opt/koito/var/koito/config)
      so data survives updates, and supply KOITO_DEFAULT_PASSWORD as above.
    EOS
  end

  service do
    run [opt_bin/"koito"]
    keep_alive true
    working_dir var
    environment_variables PATH:              std_service_path_env,
                          KOITO_BIND_ADDR:   "127.0.0.1",
                          KOITO_LISTEN_PORT: "18117"
    log_path var/"log/koito.log"
    error_log_path var/"log/koito.log"
  end

  test do
    assert_predicate bin/"koito", :executable?
    shell_output("bash -n #{libexec}/koito")

    help = shell_output("#{bin}/koito --help")
    assert_match "Usage: koito", help
    assert_match "reset-password", help
    assert_match "KOITO_DEFAULT_PASSWORD", help

    version_out = shell_output("#{bin}/koito --version")
    assert_match "koito #{version} (upstream gabehf/Koito #{version})", version_out

    # Launcher fail-closed validation: no server or state is started
    # when the required password or bind/port values are invalid.
    output = shell_output("env -u KOITO_DEFAULT_PASSWORD #{bin}/koito 2>&1", 1)
    assert_match "KOITO_DEFAULT_PASSWORD is not set", output

    output = shell_output("env KOITO_DEFAULT_PASSWORD=short #{bin}/koito 2>&1", 1)
    assert_match "at least 8 characters", output

    output = shell_output(
      "env KOITO_DEFAULT_PASSWORD=secret123 KOITO_LISTEN_PORT=99999 #{bin}/koito 2>&1", 1
    )
    assert_match "invalid KOITO_LISTEN_PORT", output

    output = shell_output(
      "env KOITO_DEFAULT_PASSWORD=secret123 KOITO_BIND_ADDR='bad host' #{bin}/koito 2>&1", 1
    )
    assert_match "invalid KOITO_BIND_ADDR", output

    # The keg stages the compiled server plus the static SPA tree and
    # its pre-gzipped assets (upstream Dockerfile/Makefile layout).
    assert_path_exists libexec/"koito-server"
    assert_path_exists libexec/"koito-app/client/build/client/index.html"
    refute_empty Dir[libexec/"koito-app/client/build/client/**/*.js.gz"]
    assert_predicate libexec/"koito-app/client/public", :directory?
    assert_path_exists libexec/"koito-app/assets"

    # Dynamic linker audit (Linux-only formula): the CGO binary links
    # libvips and must not have unresolved libraries.
    if OS.linux?
      ldd_out = shell_output("ldd #{libexec}/koito-server 2>&1")
      refute_match(/not found/, ldd_out)
      assert_match(/libvips/, ldd_out)
    end

    # Caveats keep the SQLite-only DB, required secret, loopback bind,
    # patched first-start log and reset command documented.
    assert_match "SQLite-only", caveats
    assert_match "KOITO_DATABASE_URL", caveats
    assert_match "KOITO_DEFAULT_PASSWORD", caveats
    assert_match "koito.env", caveats
    assert_match "chmod 600", caveats
    assert_match "127.0.0.1:18117", caveats
    assert_match "Default user created", caveats
    refute_match "Login: <user> : <password>", caveats
    assert_match "koito reset-password", caveats
    assert_match "libvips.so.42", caveats
    assert_match "MIT", caveats

    # The patched first-start log must not contain the upstream password
    # format string in the compiled server.
    refute_match "Login: %s : %s", (libexec/"koito-server").binread

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
