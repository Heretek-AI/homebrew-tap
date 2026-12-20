class Mcaptcha < Formula
  desc "Proof-of-work based, privacy respecting CAPTCHA system"
  homepage "https://mcaptcha.org"
  url "https://github.com/mCaptcha/mCaptcha/archive/b215a411ed3e53e3c5d77465f73b40d35986ec93.tar.gz"
  version "0.1.0.20251007083441-gitb215a41"
  sha256 "aacf7b1958191ba89dae882fd8a8400bd3b8e6e99b0fe2a3459728a3bde4b697"
  license "AGPL-3.0-or-later"
  revision 1

  livecheck do
    skip "Tracks upstream master commit"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "node" => :build
  depends_on "perl" => :build
  depends_on "rustup" => :build
  depends_on "yarn" => :build
  depends_on arch: :x86_64
  depends_on :linux

  # Upstream publishes no binary release assets (the last GitHub release is
  # v0.1.0 from 2024-03 with no assets; the Docker image and the demo servers
  # track master), so the server is built from the pinned master source
  # tarball. The frontend is part of the build, exactly as in upstream's
  # Dockerfile (node:22 frontend stage) and Makefile `frontend` target:
  # yarn 1.x installs the locked npm dependencies, webpack bundles the
  # templates (the proof-of-work WASM module ships prebuilt inside the
  # `@mcaptcha/pow-wasm` npm package; upstream's WasmPackPlugin is commented
  # out in webpack.config.js, so no wasm-pack/Rust WASM build is involved),
  # sass compiles the stylesheets, the LibreJS/cachebust scripts stamp the
  # bundles, and the docs/openapi bundle produces the OpenAPI spec that
  # src/docs.rs include_str!s. The `utils/cache-bust` helper then hashes the
  # assets under static/cache into assets/ plus src/libcachebust_data.json,
  # which the server embeds via rust-embed. All of that must happen before
  # cargo sees the crate.
  #
  # The pinned Cargo.lock does not compile with current rustc: redis 0.23.3
  # and libmcaptcha 0.2.4 (the only published version) rely on the old
  # type-inference fallback for unannotated `Cmd::query` results and fail
  # with E0277 ("the trait bound `!: FromRedisValue` is not satisfied")
  # since rust-lang/rust#148922. There is no fixed libmcaptcha release to
  # bump to, so the crate is built --locked with the contemporary stable
  # toolchain (1.90.0, the stable of the pinned commit's era) installed via
  # rustup into the build directory. The vendored OpenSSL (openssl crate
  # `vendored` feature) needs perl and make from the host at build time.
  #
  # Runtime: the binary needs a reachable PostgreSQL (or MariaDB/MySQL)
  # database; it runs its embedded sqlx migrations on startup
  # (src/db.rs), so no separate migration step exists. Redis is optional:
  # when [redis] is configured the server uses the Redis-backed cache,
  # otherwise the embedded in-process cache (see caveats for the shipped
  # single-instance configuration). Secrets (database URL, cookie secret,
  # PoW salt) are supplied through the per-service `brew services`
  # environment file documented in caveats, never committed here.

  # Pinned contemporary Rust toolchain for the locked dependency graph.
  RUST_TOOLCHAIN = "1.90.0".freeze

  # yarn 1.x flag that skips home rc-file detection (see install).
  YARN_NO_DEFAULT_RC = "--no-default-rc".freeze

  # Shipped sample config basename (pkgshare). The editable copy under
  # etc is <etc>/mcaptcha/<CONFIG_FILE>; the post_install_steps block
  # spells that path out as a literal because the
  # FormulaAudit/InstallSteps cop only recognises literal step paths.
  CONFIG_FILE = "config.toml".freeze

  def install
    # Homebrew's build sandbox denies reads of credential files such as
    # ~/.npmrc and ~/.yarnrc, and yarn 1.x treats the resulting EACCES
    # reading ~/.npmrc as fatal (the sandbox also resets HOME for
    # sandboxed commands, so env-pointing yarn at another userconfig is
    # unreliable). Every yarn invocation below therefore passes
    # --no-default-rc, which skips home rc-file detection entirely; the
    # locked yarn.lock v1 files carry the resolved URLs and no registry
    # credentials are needed. HOME is additionally isolated inside the
    # build directory so caches and the cargo home stay sandbox-local
    # (RUSTUP_HOME is set explicitly below).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["YARN_CACHE_FOLDER"] = (buildpath/".yarn-cache").to_s

    # --- Frontend (upstream Makefile `frontend` target) -----------------
    system "yarn", YARN_NO_DEFAULT_RC, "install", "--frozen-lockfile"
    (buildpath/"docs/openapi").cd do
      system "yarn", YARN_NO_DEFAULT_RC, "install", "--frozen-lockfile"
      system "yarn", YARN_NO_DEFAULT_RC, "build"
    end

    rm_r "static/cache/bundle", force: true
    (buildpath/"static/cache/bundle").mkpath
    system "yarn", YARN_NO_DEFAULT_RC, "build"
    system "yarn", YARN_NO_DEFAULT_RC, "run", "sass", "-s", "compressed",
           "templates/main.scss", "static/cache/bundle/css/main.css"
    system "yarn", YARN_NO_DEFAULT_RC, "run", "sass", "-s", "compressed",
           "templates/mobile.scss", "static/cache/bundle/css/mobile.css"
    system "yarn", YARN_NO_DEFAULT_RC, "run", "sass", "-s", "compressed",
           "templates/widget/main.scss", "static/cache/bundle/css/widget.css"
    # Upstream shell steps stamp LibreJS license headers and cache-bust
    # the bench bundle reference; they use GNU coreutils (sha256sum,
    # rev), which matches the Linux-only declaration above.
    system "./scripts/librejs.sh"
    system "./scripts/cachebust.sh"

    # --- Pinned Rust toolchain via rustup -------------------------------
    # rustup is keg-only in Homebrew, so invoke it by its opt_bin path and
    # keep the downloaded toolchain inside the build directory (it is
    # build machinery only and never enters the keg).
    ENV["RUSTUP_HOME"] = (buildpath/".rustup").to_s
    rustup = formula_opt_bin("rustup")/"rustup"
    system rustup, "toolchain", "install", RUST_TOOLCHAIN,
           "--profile", "minimal", "--no-self-update"
    toolchain_bin = buildpath/".rustup/toolchains/#{RUST_TOOLCHAIN}-x86_64-unknown-linux-gnu/bin"
    cargo = toolchain_bin/"cargo"

    # Brew's build environment points RUSTC at its rustc_wrapper shim,
    # which resolves rustup's *default* toolchain (not this pinned one)
    # and can therefore invoke an ancient rustc that rejects flags the
    # 1.90 cargo passes (e.g. --check-cfg). Pin RUSTC/RUSTDOC (and
    # RUSTUP_TOOLCHAIN for any shimmed invocations) to the installed
    # toolchain binaries. Brew also exports OPENSSL_NO_VENDOR=1, which
    # would make openssl-sys reject upstream's vendored OpenSSL build
    # (the `vendored` feature in Cargo.toml); remove it.
    ENV["RUSTC"] = (toolchain_bin/"rustc").to_s
    ENV["RUSTDOC"] = (toolchain_bin/"rustdoc").to_s
    ENV["RUSTUP_TOOLCHAIN"] = RUST_TOOLCHAIN
    ENV.delete("OPENSSL_NO_VENDOR")

    # Cache-bust helper (upstream `make cache-bust`): hashes static/cache
    # into assets/ and writes src/libcachebust_data.json for rust-embed.
    (buildpath/"utils/cache-bust").cd do
      system cargo, "run"
    end

    system cargo, "build", "--release", "--locked"
    bin.install "target/release/mcaptcha"

    # --- Configuration ---------------------------------------------------
    # Adapted from upstream config/default.toml: loopback bind on an
    # unprivileged tap port, demo user disabled (it would otherwise spawn
    # a well-known demo account on every start), placeholder secrets that
    # the service environment overrides (see caveats), and no [redis]
    # section so the embedded single-instance cache is used. The
    # immutable sample stays in the keg (pkgshare); the editable Homebrew
    # config lives under etc and is seeded on first install only.
    config_toml = <<~TOML
      debug = false
      source_code = "https://github.com/mCaptcha/mCaptcha"
      commercial = false
      allow_demo = false
      allow_registration = true

      [server]
      # CHANGE_ME values below are placeholders only. Set real secrets via
      # the brew services environment file (see the formula caveats)
      # before starting the service; they override this file.
      cookie_secret = "CHANGE_ME_set_MCAPTCHA__server_COOKIE_SECRET_in_the_service_env_file"
      port = 18018
      ip = "127.0.0.1"
      # Enter your public hostname, eg: example.com. Authentication does
      # not work unless this matches the domain the service is served under.
      domain = "localhost"
      proxy_has_tls = false

      [captcha]
      salt = "CHANGE_ME_set_MCAPTCHA_captcha_SALT_in_the_service_env_file"
      gc = 30
      runners = 4
      queue_length = 2000
      enable_stats = true

      [captcha.default_difficulty_strategy]
      avg_traffic_difficulty = 50000
      avg_traffic_time = 1
      peak_sustainable_traffic_difficulty = 3000000
      peak_sustainable_traffic_time = 3
      broke_my_site_traffic_difficulty = 5000000
      broke_my_site_traffic_time = 5
      duration = 30

      [database]
      # Overridden by DATABASE_URL in the service environment. The
      # database type is inferred from the URL scheme (postgres/mysql).
      url = "postgres://mcaptcha:CHANGE_ME@127.0.0.1:5432/mcaptcha"
      pool = 4

      # No [redis] section on purpose: without it the server uses the
      # embedded in-process cache/master (single instance only). For a
      # multi-instance deployment add a complete [redis] section with
      # url and pool (or set both MCAPTCHA_redis_URL and
      # MCAPTCHA_redis_POOL), pointing at a Redis server with the
      # mCaptcha Redis module loaded (upstream's mcaptcha/cache
      # deployment) — a plain Redis server is not sufficient.

      [smtp]
      from = "admin@localhost"
      reply = "admin@localhost"
      url = "127.0.0.1"
      port = 10025
      username = "admin"
      password = "password"
    TOML
    (pkgshare/CONFIG_FILE).write config_toml
    (etc/"mcaptcha").mkpath
    etc_config = etc/"mcaptcha"/CONFIG_FILE
    etc_config.write config_toml unless etc_config.exist?
    (var/"mcaptcha").mkpath

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:  "cpu",
      version:  version.to_s,
      arch:     Hardware::CPU.arch.to_s,
      builder:  "yarn 1.x frontend (webpack/sass/openapi) + cache-bust, then " \
                "cargo build --release --locked with rustup toolchain #{RUST_TOOLCHAIN}",
      config:   "etc/mcaptcha/config.toml (loopback 127.0.0.1:18018, embedded cache)",
      postgres: "external PostgreSQL/MariaDB via DATABASE_URL (embedded sqlx migrations run on startup)",
    )
  end

  # Seed the editable config under etc on first install only; upgrades
  # must never overwrite a user's edited domain/database settings. The
  # packaged sample in pkgshare is the pristine reference for resets.
  # The step paths below stay literals: the FormulaAudit/InstallSteps
  # cop only recognises literal step arguments.
  post_install_steps do
    mkdir_p "mcaptcha", base: :var
    unless_path_exists "mcaptcha/config.toml", base: :etc do
      mkdir_p "mcaptcha", base: :etc
      copy "share/mcaptcha/config.toml", "mcaptcha/config.toml", source_base: :prefix, target_base: :etc
    end
  end

  service do
    run [opt_bin/"mcaptcha"]
    keep_alive true
    working_dir var
    # MCAPTCHA_CONFIG is how upstream locates a non-default config file
    # (src/settings.rs); without it the server would look for
    # ./config/default.toml under the working directory and then
    # /etc/mcaptcha/config.toml. PATH follows the pgbackweb pattern so
    # the generated unit can resolve Homebrew tools by name.
    environment_variables PATH:            std_service_path_env,
                          MCAPTCHA_CONFIG: (etc/"mcaptcha"/CONFIG_FILE).to_s
    log_path var/"log/mcaptcha.log"
    error_log_path var/"log/mcaptcha.log"
  end

  def caveats
    <<~EOS
      mCaptcha is a Rust/actix-web proof-of-work CAPTCHA server. This tap
      builds the `mcaptcha` binary from the pinned upstream master source
      tarball (upstream publishes no binary release assets): the embedded
      web frontend and OpenAPI spec are built with yarn/webpack during the
      install, and the crate is compiled --locked with a pinned
      contemporary Rust toolchain (see the formula for why current rustc
      cannot compile the locked redis/libmcaptcha versions).

      The server needs an external PostgreSQL (or MariaDB/MySQL) database.
      It runs its embedded sqlx migrations automatically on startup, so
      there is no separate migration step; you only create the role and
      database once:
        psql -c "CREATE USER mcaptcha WITH PASSWORD '<strong password>';"
        createdb -O mcaptcha mcaptcha
      (or the MariaDB equivalents; the database type is inferred from the
      DATABASE_URL scheme.)

      Three secrets are required before the service can start. Supply them
      through the per-service environment file that `brew services` reads
      on every (re)start (Homebrew 6.0.15+; it persists across upgrades
      and is kept out of this formula's `environment_variables`). Resolve
      the config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/mcaptcha.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DATABASE_URL=postgres://mcaptcha:<password>@127.0.0.1:5432/mcaptcha
        MCAPTCHA__server_COOKIE_SECRET=<long random string>
        MCAPTCHA_captcha_SALT=<long random string>
      Then restart the (non-sudo) user service:
        brew services restart mcaptcha
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or run the binary directly with
      MCAPTCHA_CONFIG plus the three variables set in your shell.
      Environment variables override the config file values, including
      the CHANGE_ME placeholders shipped in #{etc}/mcaptcha/config.toml;
      the server is not safe to expose with those placeholders in effect
      (they are also the values a direct manual run without the
      variables would use).

      The editable configuration lives at #{etc}/mcaptcha/config.toml and
      persists across upgrades (the pristine packaged sample is kept at
      #{pkgshare}/config.toml). It binds 127.0.0.1:18018 (upstream
      defaults to 0.0.0.0:7000). Set server.domain to the public hostname
      the service is served under: authentication does not work unless it
      matches. Set server.proxy_has_tls = true when a TLS-terminating
      reverse proxy fronts the service. Registration is enabled and the
      demo user is disabled in the shipped configuration; flip
      allow_demo/allow_registration in the config file if you need them.
      Email verification is not available in this revision: the pinned
      upstream verification() SMTP helper is private and is called
      only by its own test, never from account registration, so
      configuring the shipped [smtp] section (placeholder localhost
      values) cannot enable it.

      Redis is optional. The shipped config has no [redis] section, so
      the server uses its embedded in-process cache/master, which is
      correct for a single instance. For multiple instances sharing
      CAPTCHA state, add a complete [redis] section with url and pool,
      or set both MCAPTCHA_redis_URL and MCAPTCHA_redis_POOL. The
      backend requires a Redis server with the mCaptcha Redis module
      loaded — use upstream's mcaptcha/cache deployment, not a plain
      Redis server, which the server rejects at startup.

      The service logs to #{var}/log/mcaptcha.log. The standalone package
      (pkg/packages.json) ships the same binary with a $ORIGIN/../lib
      RPATH for root consumption inside LXCs; it does not run Homebrew's
      post_install step, so it does not create etc/mcaptcha/config.toml,
      and the server does not search share/mcaptcha/config.toml. Copy
      that sample to a writable location that does not depend on
      Homebrew, edit server.domain in the copy, point MCAPTCHA_CONFIG
      at the copy, and supply the external database and the secrets
      above through the environment (DATABASE_URL,
      MCAPTCHA__server_COOKIE_SECRET, MCAPTCHA_captcha_SALT).
    EOS
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula).
    if OS.linux?
      out = shell_output("ldd #{bin}/mcaptcha 2>&1")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: upstream has no --help/--version flags (the binary
    #    is a server). With MCAPTCHA_CONFIG pointing at a missing file it
    #    exits non-zero before binding anything (settings.rs canonicalizes
    #    the path and unwraps).
    assert_predicate bin/"mcaptcha", :executable?
    # Rust panic exit code is 101.
    output = shell_output("MCAPTCHA_CONFIG=#{testpath}/nonexistent.toml #{bin}/mcaptcha 2>&1", 101)
    assert_match(/No such file/, output)

    # 3. Shipped configuration: the packaged sample keeps the strict
    #    shipped defaults (loopback bind on the registered port, no
    #    [redis] section / embedded cache). The editable copy under
    #    etc is operator-owned and deliberately preserved across
    #    installs, so only its existence is checked here — never
    #    reset user settings to make this test pass.
    assert_path_exists pkgshare/CONFIG_FILE
    sample = (pkgshare/CONFIG_FILE).read
    assert_includes sample, "port = 18018"
    assert_includes sample, 'ip = "127.0.0.1"'
    refute_match(/^\[redis\]/, sample)
    assert_path_exists etc/"mcaptcha"/CONFIG_FILE

    # 4. Secrets are supplied via the brew-services env file documented in
    #    caveats, never via environment_variables.
    assert_match "mcaptcha.env", caveats
    assert_match "chmod 600", caveats
    assert_match "DATABASE_URL=", caveats
    assert_match "MCAPTCHA__server_COOKIE_SECRET=", caveats
    assert_match "MCAPTCHA_captcha_SALT=", caveats
    assert_match "MCAPTCHA_redis_POOL", caveats
    assert_match "mCaptcha Redis module", caveats
    assert_match "Email verification is not available in this revision", caveats
    refute_match(/point it at a real SMTP/, caveats)

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
