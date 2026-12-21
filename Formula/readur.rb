class Readur < Formula
  desc "Document management and OCR platform with full-text search"
  homepage "https://github.com/readur/readur"
  url "https://github.com/readur/readur/archive/refs/tags/v3.1.7.tar.gz"
  sha256 "3951abacc2c659fddeff0a931628998cd4a5dbc49cd3ba4746d8e0bae6f2b714"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    rebuild 1
    manifest_sha256 "c4d01dba003a37dfb1e5dd4985c201bae9034808d2d5be81a366e55730bbe586"
    sha256 cellar: :any, x86_64_linux: "f53e608ff88e3bcd862c751bfa14aa5bb5a1d64a40b99be50cfcfae3a5245464"
  end

  # Honest assessment, verified against the pinned v3.1.6 tarball:
  # upstream publishes no binary release assets, only the Docker image
  # (ghcr.io/readur/readur) and Helm chart. The Dockerfile has two
  # build stages: node:26-bookworm runs `npm install` and
  # `npm run build` in frontend/ (Vite/React, output frontend/dist),
  # and rust:1.100-bookworm runs `cargo build --release` at the repo
  # root (default features ocr+s3; `readur` binary; SQLx migrations are
  # embedded with sqlx::migrate!("./migrations")). This formula mirrors
  # both stages from the pinned source tarball: `npm ci` + build in
  # frontend/ (build-only node 26, matching .mise) and `cargo install
  # --bin readur` (build-only Rust 1.100.1, matching .mise and the
  # Dockerfile). The runtime image additionally installs tesseract-ocr,
  # ocrmypdf, poppler-utils, ghostscript, unpaper, pngquant, antiword
  # and catdoc; declared runtime deps cover tesseract, leptonica,
  # poppler and ocrmypdf (which pulls ghostscript/unpaper/pngquant).
  # antiword/catdoc are not Homebrew formulae: legacy .doc extraction
  # stays optional and the caveats document the distro packages.
  #
  # PostgreSQL is external and not bundled: Readur needs DATABASE_URL
  # (or POSTGRES_HOST/PORT/DB/USER/PASSWORD) and runs its embedded
  # migrations automatically on every server start. The launcher
  # refuses to start without a database setting instead of falling back
  # to upstream's readur:readur@localhost:5432/readur default.
  # JWT_SECRET is optional upstream (a generated key is stored in the
  # database on first start); ADMIN_PASSWORD is optional too (when
  # unset, upstream generates a random password into
  # <UPLOAD_PATH>/.readur/initial-admin-password mode 0600).
  #
  # OpenSSL: native-tls/openssl-sys links OpenSSL dynamically. This
  # build explicitly points OPENSSL_DIR at the keg-only openssl@3
  # formula so the binary links libssl.so.3/libcrypto.so.3, the sonames
  # present on Debian 13 and Ubuntu runners; the default brewed
  # openssl@4 (libssl.so.4) is not shipped by those distros. The
  # `tesseract` crate links libtesseract and leptonica directly via
  # pkg-config, so both runtime deps are declared.
  depends_on "cmake" => :build
  depends_on "llvm" => :build
  depends_on "nasm" => :build
  depends_on "node" => :build
  depends_on "pkgconf" => :build
  depends_on "rust" => :build
  depends_on "leptonica"
  depends_on :linux
  depends_on "ocrmypdf"
  depends_on "openssl@3"
  depends_on "poppler"
  depends_on "tesseract"

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # npm/cargo caches must stay sandbox-local.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # Lifecycle scripts resolve `node` from PATH (harmless while it is
    # linked into the prefix).
    ENV.prepend_path "PATH", (formula_opt_bin("node")/"node").dirname.to_s
    ENV["CI"] = "true"

    # Build toolchain wiring: bindgen (tesseract-sys/leptonica-sys)
    # finds libclang only through LIBCLANG_PATH (llvm is keg-only);
    # openssl-sys uses OPENSSL_DIR to link the OpenSSL 3 keg; pkg-config
    # probes the tesseract/leptonica/openssl@3 kegs.
    ENV["LIBCLANG_PATH"] = formula_opt_lib("llvm").to_s
    ENV["OPENSSL_DIR"] = formula_opt_prefix("openssl@3").to_s
    ENV.prepend_path "PKG_CONFIG_PATH", formula_opt_lib("openssl@3")/"pkgconfig"
    ENV.prepend_path "PKG_CONFIG_PATH", formula_opt_lib("tesseract")/"pkgconfig"
    ENV.prepend_path "PKG_CONFIG_PATH", formula_opt_lib("leptonica")/"pkgconfig"

    # --- Frontend (upstream Dockerfile frontend-builder stage) --------
    # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
    # tarball fetches and retry with backoff.
    Dir.chdir buildpath/"frontend" do
      system "npm", "ci", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "npm", "run", "build"
    end
    odie "frontend build did not produce index.html" unless (buildpath/"frontend/dist/index.html").exist?

    frontend_dist = libexec/"frontend/dist"
    frontend_dist.mkpath
    cp_r buildpath/"frontend/dist/.", frontend_dist

    # --- Backend (upstream Dockerfile backend-builder stage) ----------
    # Only the server binary is packaged; the auxiliary src/bin tools
    # (batch_ingest, migrate_to_s3, ...) stay upstream source-build only,
    # matching the Docker image.
    system "cargo", "install", *std_cargo_args(root: libexec), "--bin", "readur"
    (libexec/"bin/readur").rename(libexec/"readur-bin")
    rm_r libexec/"bin"
    rm libexec/".crates.toml"
    rm libexec/".crates2.json"

    # Pristine upstream environment reference for operators; never used
    # as a runtime config (credentials must be supplied by the operator).
    # pkgshare.install creates pkgshare on a clean keg and keeps the
    # .env.example basename.
    pkgshare.install buildpath/".env.example"

    # Self-locating launcher: resolves its real libexec directory through
    # the bin/readur symlink and cds there so the Rust binary finds the
    # staged frontend/dist (via current_dir/frontend/dist in main.rs).
    # The only baked absolute keg path is the default var directory; the
    # standalone builder relocates it to <package>/var/readur.
    (libexec/"readur").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the readur Homebrew formula. Do not edit.
      set -euo pipefail

      READUR_VERSION="__VERSION__"
      READUR_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: readur [serve|reset-admin-password|rotate-jwt-secret]

        (no command) or `serve`
            start the Readur web server and OCR worker on
            SERVER_ADDRESS (default 127.0.0.1:18133)
        reset-admin-password
            reset the ADMIN_USERNAME account to ADMIN_PASSWORD, or to
            a new random password printed to the terminal
        rotate-jwt-secret
            replace the JWT signing key stored in the database (signs
            out every session)
        -h, --help
            show this help
        --version
            print the packaged version

      Readur requires an external PostgreSQL database: set DATABASE_URL
      (postgresql://user:pass@host:5432/readur) or the POSTGRES_*
      variables in the environment; see `brew info readur` caveats for
      the brew services env file that supplies them. Embedded SQLx
      migrations run on server start. UPLOAD_PATH (default
      $READUR_VAR/uploads), WATCH_FOLDER (default $READUR_VAR/watch)
      and TEMP_DIR (default $READUR_VAR/tmp) hold persistent state
      under READUR_VAR (default __VAR__ in the Homebrew keg, or
      <package>/var/readur in the standalone tarball).
      USAGE
          exit 0
          ;;
        --version)
          printf 'readur %s (upstream readur/readur %s)\n' \
            "$READUR_VERSION" "$READUR_VERSION"
          exit 0
          ;;
      esac

      READUR_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      READUR_BIN="$READUR_LIBEXEC/readur-bin"
      if [[ ! -x "$READUR_BIN" ]]; then
        printf 'readur: error: packaged server binary not found at %s\n' "$READUR_BIN" >&2
        exit 1
      fi

      if [[ -z "${DATABASE_URL:-}" && -z "${POSTGRES_HOST:-}" && -z "${POSTGRES_PORT:-}" && -z "${POSTGRES_DB:-}" && -z "${POSTGRES_USER:-}" && -z "${POSTGRES_PASSWORD:-}" ]]; then
        printf 'readur: error: DATABASE_URL is not set (or set POSTGRES_HOST/PORT/DB/USER/PASSWORD); create the external PostgreSQL database and supply it in the brew services env file (see brew info readur caveats), then retry.\n' >&2
        exit 1
      fi

      READUR_VAR_ROOT="${READUR_VAR:-$READUR_VAR_DEFAULT}"
      if [[ "$READUR_VAR_ROOT" != /* ]]; then
        printf 'readur: error: READUR_VAR must be an absolute path; got %s\n' "$READUR_VAR_ROOT" >&2
        exit 1
      fi
      if [[ -z "${SERVER_ADDRESS:-}" ]]; then
        export SERVER_HOST="${SERVER_HOST:-127.0.0.1}"
        export SERVER_PORT="${SERVER_PORT:-18133}"
      fi
      export UPLOAD_PATH="${UPLOAD_PATH:-$READUR_VAR_ROOT/uploads}"
      export WATCH_FOLDER="${WATCH_FOLDER:-$READUR_VAR_ROOT/watch}"
      export USER_WATCH_BASE_DIR="${USER_WATCH_BASE_DIR:-$READUR_VAR_ROOT/user_watch}"
      export TEMP_DIR="${TEMP_DIR:-$READUR_VAR_ROOT/tmp}"

      install -d -m 700 -- "$READUR_VAR_ROOT"
      for readur_dir in "$UPLOAD_PATH" "$WATCH_FOLDER" "$USER_WATCH_BASE_DIR" "$TEMP_DIR"; do
        case "$readur_dir" in
          "$READUR_VAR_ROOT"/*)
            install -d -m 700 -- "$readur_dir"
            ;;
          *)
            # Operator-supplied custom path: keep it as configured.
            ;;
        esac
      done

      cd "$READUR_LIBEXEC"
      exec "$READUR_BIN" "$@"
    EOS
    (libexec/"readur").chmod 0755
    inreplace libexec/"readur", "__VERSION__", version.to_s
    inreplace libexec/"readur", "__VAR__", (var/"readur").to_s

    bin.install_symlink libexec/"readur"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "rust",
    )
  end

  # Create the state tree on install (including bottle pours). The
  # launcher also creates it on first use; it holds uploaded documents,
  # watched files and temporary OCR output, so keep it owner-only.
  post_install_steps do
    mkdir_p "readur", base: :var
    set_permissions "readur", "0700", base: :var, recursive: false
  end

  def caveats
    <<~EOS
      Readur (#{version}) is a document management and OCR platform
      (Rust/Axum backend plus React frontend, MIT). Upstream publishes
      no binary release assets (only the Docker image and Helm chart),
      so this formula builds the pinned v#{version} source tarball: the
      frontend with npm/Vite and the server with cargo (default
      features ocr+s3). SQLx migrations are embedded in the binary and
      run automatically on server start.

      PostgreSQL is required and external (not bundled). Create a
      database and user first, then supply DATABASE_URL (or
      POSTGRES_HOST/PORT/DB/USER/PASSWORD) through the per-service
      environment file that `brew services` reads on every (re)start
      (Homebrew 6.0.15+; it persists across upgrades). Never commit
      credentials to this formula's `environment_variables`. Resolve the
      config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/readur.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DATABASE_URL=postgresql://readur:password@127.0.0.1:5432/readur
      Then start the (non-sudo) user service:
        brew services start readur
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services. On
      Linux, Homebrew merges the file's values into the generated
      systemd user unit and installs that unit mode 0644, so any local
      user who can traverse your home directory can read the database
      password and secrets from it. On a multi-user host run `readur`
      directly with the variables set in a mode-600 file sourced by
      your own shell instead of via the service.

      Authentication defaults: JWT_SECRET is optional. When unset,
      Readur generates a signing key on first start and stores it in the
      database; set JWT_SECRET to at least 32 bytes (openssl rand -hex
      32) to manage it yourself, and note that rotating it (or running
      `readur rotate-jwt-secret`) signs every session out. ADMIN_USERNAME
      defaults to admin; ADMIN_EMAIL defaults to <username>@localhost.
      When ADMIN_PASSWORD is unset, Readur generates a 24-character
      password on first start and writes it to
      <UPLOAD_PATH>/.readur/initial-admin-password (mode 0600; the log
      shows only the path). Sign in, change the password, then delete the
      file. Reset later with `readur reset-admin-password` (with
      ADMIN_PASSWORD set) or let it print a new random password.

      OCR runtime: the formula depends on tesseract, leptonica, poppler
      (pdftotext/pdftoppm) and ocrmypdf (which pulls ghostscript, unpaper
      and pngquant). Tesseract's English language pack is included;
      install additional language packs and set OCR_LANGUAGE (for
      example eng+deu) or per-user languages in Settings > OCR. Legacy
      .doc extraction additionally shells out to antiword, catdoc or
      wvText, none of which has a Homebrew formula: install the distro
      packages (for example antiword/catdoc) on Linux if you need
      binary DOC support; DOCX/XLSX/PDF/images work without them. S3
      storage sources and OIDC sign-in are optional upstream features;
      supply their variables from #{pkgshare}/.env.example in the same
      service env file, and set PUBLIC_URL to the public origin when
      using OIDC or shared links.

      The brew service binds 127.0.0.1:18133 (tap registry port;
      upstream's default is 0.0.0.0:8000). Override SERVER_ADDRESS (or
      SERVER_HOST/SERVER_PORT) in the service env file to change it. The
      server speaks plain HTTP with no TLS listener: front the loopback
      port with your own TLS reverse proxy before exposing it beyond
      loopback. Persistent state (UPLOAD_PATH, WATCH_FOLDER,
      USER_WATCH_BASE_DIR, TEMP_DIR) lives under #{var}/readur by
      default, is created owner-only (0700), and is NOT deleted when the
      formula is uninstalled; back it up together with your PostgreSQL
      database. The upstream container's /app paths are replaced by
      these env defaults and the launcher's working directory.

      The standalone package registered in pkg/packages.json ships the
      same server binary, launcher and built frontend with a
      $ORIGIN/../lib RPATH for root consumption inside LXCs; its
      relocation rewrites the default state root to
      <package>/var/readur. The host must provide the OpenSSL 3
      libraries (libssl.so.3/libcrypto.so.3), Tesseract/Leptonica
      libraries (libtesseract.so.5/libleptonica.so.6), and the OCR
      tools (tesseract, pdftotext/pdftoppm, ocrmypdf, ghostscript, plus
      optional antiword/catdoc) on PATH and the loader path.
    EOS
  end

  service do
    run [opt_bin/"readur"]
    keep_alive true
    working_dir var
    environment_variables PATH:                std_service_path_env,
                          SERVER_ADDRESS:      "127.0.0.1:18133",
                          UPLOAD_PATH:         var/"readur/uploads",
                          WATCH_FOLDER:        var/"readur/watch",
                          USER_WATCH_BASE_DIR: var/"readur/user_watch",
                          TEMP_DIR:            var/"readur/tmp"
    log_path var/"log/readur.log"
    error_log_path var/"log/readur.log"
  end

  test do
    # 1. Launcher CLI: --help/--version work without a database and
    #    create no state under the default var root.
    phantom = testpath/"must-not-be-created"
    help = shell_output("READUR_VAR=#{phantom} #{bin}/readur --help")
    assert_match "Usage: readur", help
    assert_match "reset-admin-password", help
    assert_match "rotate-jwt-secret", help
    version_out = shell_output("READUR_VAR=#{phantom} #{bin}/readur --version")
    assert_match "readur #{version} (upstream readur/readur #{version})", version_out
    refute_path_exists phantom

    # 2. Missing database configuration fails closed with an actionable
    #    message before creating state.
    output = shell_output(
      "env -u DATABASE_URL -u POSTGRES_HOST -u POSTGRES_PORT -u POSTGRES_DB " \
      "-u POSTGRES_USER -u POSTGRES_PASSWORD READUR_VAR=#{phantom} " \
      "#{bin}/readur 2>&1",
      1,
    )
    assert_match "DATABASE_URL is not set", output
    refute_path_exists phantom

    # 3. Staged runtime layout: launcher symlink, real server binary,
    #    built frontend tree (served from libexec/frontend/dist) and the
    #    pristine upstream env sample.
    assert_predicate bin/"readur", :symlink?
    assert_predicate libexec/"readur-bin", :executable?
    assert_path_exists libexec/"frontend/dist/index.html"
    assert_path_exists pkgshare/".env.example"
    assert_match "DATABASE_URL", (pkgshare/".env.example").read

    # 4. Dynamic linker audit (Linux): the Rust server links OpenSSL 3,
    #    tesseract and leptonica; every needed library must resolve.
    if OS.linux?
      ldd_output = shell_output("ldd #{libexec}/readur-bin 2>&1")
      refute_match(/not found/, ldd_output)
      assert_match(/libssl\.so\.3 =>/, ldd_output)
      assert_match(/libcrypto\.so\.3 =>/, ldd_output)
      assert_match(/libtesseract\.so/, ldd_output)
      assert_match(/libleptonica\.so/, ldd_output)
    end

    # 5. Service wiring and caveats keep the external-database and
    #    loopback/TLS contract visible; secrets are not in the unit.
    generated = OS.mac? ? service.to_plist : service.to_systemd_unit
    assert_match "127.0.0.1:18133", generated
    assert_match "upload", generated
    refute_match(/DATABASE_URL|JWT_SECRET|ADMIN_PASSWORD/, generated)
    assert_match "PostgreSQL is required and external", caveats
    assert_match "DATABASE_URL", caveats
    assert_match "readur.env", caveats
    assert_match "chmod 600", caveats
    assert_match "127.0.0.1:18133", caveats
    assert_match "initial-admin-password", caveats
    assert_match "antiword", caveats
    assert_match "OpenSSL 3", caveats
    assert_match "standalone", caveats

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
