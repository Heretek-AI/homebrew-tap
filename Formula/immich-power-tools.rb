class ImmichPowerTools < Formula
  desc "Power tools for organizing your Immich library"
  homepage "https://github.com/immich-power-tools/immich-power-tools"
  url "https://github.com/immich-power-tools/immich-power-tools/archive/refs/tags/v0.26.0.tar.gz"
  sha256 "471162bef9773e4b27aed9cb11ce419e1a73b27fc4ddcec7ef8726a981a939e8"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "bun" => :build
  depends_on :linux
  depends_on "node"

  # Honest assessment, verified against the pinned v0.26.0 tarball:
  # buildable from source, not Docker-only. Upstream publishes tag
  # releases with no binary assets (canonical distribution is the
  # ghcr.io/immich-power-tools/immich-power-tools Docker image), so
  # this formula mirrors upstream's Dockerfile in the Homebrew
  # builddir: the deps stage installs with bun
  # (`bun install --frozen-lockfile`), the builder runs
  # `npm run build`, and the runner stages Next.js standalone
  # output plus .next/static, public/, src/db/migrations, and the
  # @libsql/libsql native modules that Next's file tracing misses
  # (upstream Dockerfile comment), then serves `node server.js`.
  # bun is required, not optional: `npm install` against the pinned
  # tree fails immediately with EOVERRIDE, because upstream's
  # package.json `overrides.postcss` (^8.5.26) conflicts with the
  # direct postcss devDependency (^8.5.32); bun, upstream's
  # documented installer, accepts the tree as-is. The staged
  # musl-native variants (@img/sharp-linuxmusl-*,
  # @libsql/linux-*-musl, @rspack/binding-*-musl) are dropped: the
  # Linux bottle is glibc-only, so a musl ELF could never load and
  # would only fail linkage. The formula is Linux-only for the
  # same reason: only the Linux native prebuilds are staged and
  # pruned here (use upstream's Docker image on macOS).
  #
  # Two things are external and never bundled:
  #   * An Immich server reached over HTTP (IMMICH_URL, plus a
  #     per-user API key at login or IMMICH_API_KEY). Upstream
  #     v0.22.0+ requires Immich 3.0 or newer.
  #   * Direct read/write access to the Immich PostgreSQL database
  #     (DATABASE_URL, or the DB_* quintuple). Most features query
  #     Immich's own tables directly; there is no SQLite/Postgres
  #     fallback for that data. This formula never migrates or
  #     modifies the Immich database schema.
  # Power Tools' own small state (settings, API keys, workflows,
  # import jobs) lives in a SQLite app database that upstream
  # auto-migrates on every boot (src/instrumentation.ts ->
  # src/db/index.ts runMigrations, idempotent). The launcher
  # points APP_DB_PATH at var/immich-power-tools/app.db so the
  # state survives keg upgrades; nothing here runs the migration
  # by hand. The required IMMICH_URL / JWT_SECRET / database
  # variables are supplied via the per-service `brew services`
  # env file documented in caveats, never committed here and
  # never seeded: JWT_SECRET in particular has an insecure
  # upstream fallback ("jwt-secret", src/config/app.config.ts),
  # so the launcher refuses to start without an operator value.
  def install
    ENV["NEXT_TELEMETRY_DISABLED"] = "1"
    ENV["BUN_INSTALL_CACHE_DIR"] = buildpath/".bun-cache"
    ENV["VERSION"] = version.to_s

    # Pin Next's file-tracing root to this builddir. Without it,
    # Next walks lockfiles upward to the OUTERMOST one and mirrors
    # everything below that root into .next/standalone: a stray
    # ~/package-lock.json on the build host makes the standalone
    # tree land under a $HOME-relative path instead of at the
    # standalone root (verified locally; the cal-com formula hits
    # the same trap via Turbopack). The pinned builddir root
    # keeps server.js at the standalone root on every host.
    inreplace buildpath/"next.config.mjs",
              "output: 'standalone',",
              "output: 'standalone',\n  outputFileTracingRoot: #{JSON.generate(buildpath.to_s)},"

    system "bun", "install", "--frozen-lockfile"
    system "npm", "run", "build"

    app = libexec/"app"
    app.mkpath
    cp_dereferenced buildpath/".next/standalone", app
    cp_dereferenced buildpath/".next/static", app/".next/static"
    rm_r(app/".next/cache") if (app/".next/cache").exist?
    cp_dereferenced buildpath/"public", app/"public"

    # Mirror the Dockerfile runner's explicit native-module copy:
    # Next's tracing misses the dynamically required @libsql /
    # libsql native modules, so upstream copies both packages
    # into the image wholesale. Overlay the pinned builddir
    # copies the same way (dereferenced, so no staged link can
    # resolve back into the builddir or the bun store).
    cp_dereferenced buildpath/"node_modules/@libsql", app/"node_modules/@libsql"
    cp_dereferenced buildpath/"node_modules/libsql", app/"node_modules/libsql"

    # The SQLite migrator resolves migrationsFolder relative to
    # the server working directory (src/db/migrations), which is
    # why the Dockerfile copies the folder explicitly; do the
    # same so the copy is complete even if tracing drops files.
    cp_dereferenced buildpath/"src/db/migrations", app/"src/db/migrations"

    # Drop every musl native variant (see the assessment above):
    # bun installs glibc and musl optional packages side by side,
    # and only the glibc set can load on the Linux bottle host.
    Dir[app/"**/*musl*"].sort_by(&:length).each do |entry|
      rm_r(entry) if File.directory?(entry)
    end
    musl_remnants = Dir[app/"**/*musl*"]
    unless musl_remnants.empty?
      odie "musl native variants remain in staged app: " + musl_remnants.join(" ")
    end

    server_js = app/"server.js"
    odie "Next standalone server.js missing from staged app: #{server_js}" unless server_js.exist?

    # Pristine upstream env sample (operator reference for the
    # full variable surface) ships in the keg; the working copy
    # with real secrets lives in the `brew services` env file.
    pkgshare.mkpath
    cp buildpath/".env.sample", pkgshare/".env.sample"

    (libexec/"immich-power-tools").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the immich-power-tools Homebrew formula. Do not edit.
      set -euo pipefail

      IMMICH_POWER_TOOLS_VERSION="__VERSION__"
      IMMICH_POWER_TOOLS_NODE="__NODE__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: immich-power-tools

      Runs Immich Power Tools (upstream immich-power-tools/
      immich-power-tools) from the Next.js standalone build staged
      in this keg. An external Immich server and direct access to
      its PostgreSQL database are required (see the formula
      caveats; for the brew service the variables come from the
      immich-power-tools.env service env file):
        IMMICH_URL        base URL of your Immich instance
        JWT_SECRET        long random secret (openssl rand -base64 32)
        DATABASE_URL      postgresql://user:pass@host:5432/immich
                        (or DB_USERNAME, DB_PASSWORD, DB_HOST,
                         DB_PORT and DB_DATABASE_NAME instead)
      Defaults applied here when unset: loopback bind (override
      with IMMICH_POWER_TOOLS_HOSTNAME; a bare HOSTNAME is never
      honored because bash auto-sets it to the machine hostname),
      PORT=18058, NODE_ENV=production, APP_DB_PATH under
      var/immich-power-tools (override the var root with
      IMMICH_POWER_TOOLS_VAR). Power Tools' own SQLite state is
      auto-migrated on boot; the Immich database is only read
      and written by the application itself, never migrated here.
      USAGE
          exit 0
          ;;
        --version)
          printf 'immich-power-tools %s (upstream immich-power-tools/immich-power-tools %s)\n' \
            "$IMMICH_POWER_TOOLS_VERSION" "$IMMICH_POWER_TOOLS_VERSION"
          exit 0
          ;;
      esac

      missing=0
      for var in IMMICH_URL JWT_SECRET; do
        if [[ -z "${!var:-}" ]]; then
          printf 'immich-power-tools: %s is not set (see formula caveats)\n' "$var" >&2
          missing=1
        fi
      done
      # Upstream's Immich database access (src/config/db.ts) uses
      # DATABASE_URL when set and otherwise requires the whole
      # DB_* set; naming the missing pieces here fails fast
      # instead of surfacing as a per-request database error.
      if [[ -z "${DATABASE_URL:-}" ]]; then
        for var in DB_USERNAME DB_PASSWORD DB_HOST DB_PORT DB_DATABASE_NAME; do
          if [[ -z "${!var:-}" ]]; then
            printf 'immich-power-tools: %s is not set (and DATABASE_URL is not set; see formula caveats)\n' "$var" >&2
            missing=1
          fi
        done
      fi
      if (( missing )); then
        exit 1
      fi

      # Next's standalone server reads its bind address from
      # HOSTNAME, but bash auto-sets an unexported HOSTNAME shell
      # variable to the machine hostname at startup: a plain
      # ${HOSTNAME:-127.0.0.1} default would therefore silently
      # bind the machine hostname (a LAN address) on direct runs.
      # Derive HOSTNAME from the dedicated override instead (the
      # brew service sets it to loopback); a bare HOSTNAME from
      # the login environment is never honored.
      export HOSTNAME="${IMMICH_POWER_TOOLS_HOSTNAME:-127.0.0.1}"
      export PORT="${PORT:-18058}"
      export NODE_ENV="${NODE_ENV:-production}"
      export VERSION="${VERSION:-$IMMICH_POWER_TOOLS_VERSION}"

      # Self-locating so the var default survives bottle
      # relocation to any HOMEBREW_PREFIX: this script lives at
      # <prefix>/Cellar/immich-power-tools/<version>/libexec/, so
      # four directories up is the prefix root. IMMICH_POWER_TOOLS_VAR
      # overrides it (the formula test uses a throwaway var tree;
      # the read-only keg must never be written to).
      IMMICH_POWER_TOOLS_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      IMMICH_POWER_TOOLS_APP="$IMMICH_POWER_TOOLS_LIBEXEC/app"
      IMMICH_POWER_TOOLS_VAR="${IMMICH_POWER_TOOLS_VAR:-$(dirname -- "$(dirname -- "$(dirname -- "$(dirname -- "$IMMICH_POWER_TOOLS_LIBEXEC")")")")/var/immich-power-tools}"
      export APP_DB_PATH="${APP_DB_PATH:-$IMMICH_POWER_TOOLS_VAR/app.db}"
      mkdir -p -- "$(dirname -- "$APP_DB_PATH")"

      # The standalone server resolves its SQLite migrations as
      # <cwd>/src/db/migrations and serves static assets relative
      # to the app root, exactly as upstream's Docker runner does
      # with WORKDIR /app, so run it from there.
      cd "$IMMICH_POWER_TOOLS_APP"
      exec "$IMMICH_POWER_TOOLS_NODE" server.js "$@"
    EOS
    (libexec/"immich-power-tools").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node")/"node").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"immich-power-tools", placeholder, escaped
    end

    bin.install_symlink libexec/"immich-power-tools"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node",
    )
  end

  # Recursively copy `src` to `dst` dereferencing every symlink, so
  # a staged tree never contains a link that resolves outside `dst`
  # (Ruby's cp_r only dereferences the root). Dangling links and
  # symlink loops fail the build instead of staging a link that
  # would dangle in the installed keg.
  def cp_dereferenced(src, dst, ancestors = [])
    src = Pathname.new(src)
    dst = Pathname.new(dst)
    real_src = begin
      src.realpath
    rescue SystemCallError => e
      odie "cannot dereference #{src}: #{e.message}"
    end
    odie "symlink loop while staging #{src} -> #{real_src}" if ancestors.include?(real_src.to_s)

    if real_src.directory?
      dst.mkpath
      real_src.children.each do |child|
        cp_dereferenced(child, dst/child.basename, ancestors + [real_src.to_s])
      end
    elsif real_src.file?
      cp real_src, dst
    else
      odie "unsupported special file while staging: #{src}"
    end
  end

  # Power Tools' own SQLite state (APP_DB_PATH defaults to
  # var/immich-power-tools/app.db in the launcher) lives here so
  # it persists across keg upgrades. The directory is created on
  # install; the database file itself is created and migrated by
  # upstream on first boot.
  post_install_steps do
    mkdir_p "immich-power-tools", base: :var
  end

  def caveats
    <<~EOS
      Immich Power Tools is a companion web UI for an existing
      Immich instance; neither Immich nor its database is bundled
      here. Upstream v0.22.0 and newer (including this #{version})
      require Immich 3.0 or newer. Provision or reach:
        * your Immich server over HTTP (IMMICH_URL), and
        * its PostgreSQL database directly (DATABASE_URL, or the
          DB_* variables below): Power Tools reads and writes
          Immich's own tables for people/albums/assets features,
          so DB_HOST must be a host this machine can reach (the
          Immich Postgres container name only works when both run
          on the same Docker network; on a bare-metal/LXC install
          use that host's IP or hostname).
      When creating an Immich API key for the login screen (and
      for the optional IMMICH_API_KEY below), select all
      permissions, as upstream's README requires.

      Three kinds of variables are required before the service
      can start. Generate the JWT secret once and never reuse or
      commit it:
        IMMICH_URL       http://your-immich-host:2283
        JWT_SECRET       openssl rand -base64 32
        DATABASE_URL     postgresql://user:pass@host:5432/immich
                         (or DB_USERNAME / DB_PASSWORD / DB_HOST /
                          DB_PORT / DB_DATABASE_NAME instead)

      For the brew-managed service, supply them through the
      per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+; it persists across
      upgrades). Never commit them to this formula's
      `environment_variables`. Resolve the config home the way
      brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/immich-power-tools.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        IMMICH_URL=http://your-immich-host:2283
        JWT_SECRET=<base64 secret>
        DATABASE_URL=postgresql://user:pass@host:5432/immich
      Then restart the (non-sudo) user service:
        brew services restart immich-power-tools
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew
      < 6.0.15 the env file is ignored: upgrade Homebrew, or run
      `immich-power-tools` directly with the variables set in
      your shell instead of via the service.

      The brew service binds 127.0.0.1:18058 (tap registry port;
      upstream's Docker default is 0.0.0.0:3000). Front the
      loopback port with your own TLS reverse proxy for public
      deployments; set POWER_TOOLS_ENDPOINT_URL and
      EXTERNAL_IMMICH_URL in the service env file if you serve
      share links through a different public URL. Optional
      variables (IMMICH_API_KEY for the default account,
      SECURE_COOKIE=true behind HTTPS, and the AI_* OpenAI-
      compatible settings for Smart Search) are documented in
      the pristine upstream sample at #{pkgshare}/.env.sample.

      Power Tools' own state (login sessions, settings, saved
      API keys, workflows, import jobs) is a small SQLite database
      auto-migrated by upstream on every boot at
      #{var}/immich-power-tools/app.db (override with APP_DB_PATH
      or IMMICH_POWER_TOOLS_VAR). Back up that file together with
      your Immich database; no manual migration step exists or
      is needed for either database.
    EOS
  end

  service do
    run [opt_bin/"immich-power-tools"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix.
    environment_variables PATH:                        std_service_path_env,
                          IMMICH_POWER_TOOLS_HOSTNAME: "127.0.0.1",
                          PORT:                        "18058"
    log_path var/"log/immich-power-tools.log"
    error_log_path var/"log/immich-power-tools.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only and must not
    #    need credentials or create the var tree (the launcher
    #    exits before any mkdir on those paths).
    assert_predicate bin/"immich-power-tools", :executable?
    shell_output("bash -n #{libexec}/immich-power-tools")
    help = shell_output("IMMICH_POWER_TOOLS_VAR=#{testpath}/var-help #{bin}/immich-power-tools --help")
    assert_match "Usage: immich-power-tools", help
    assert_match "IMMICH_URL", help
    version_out = shell_output("#{bin}/immich-power-tools --version")
    assert_match "immich-power-tools #{version} (upstream immich-power-tools/immich-power-tools #{version})",
                 version_out
    refute_path_exists testpath/"var-help"

    # 2. Keg layout: standalone server, static/public trees, the
    #    SQLite migrations the boot migrator reads, the libsql
    #    native module upstream copies explicitly, and the
    #    pristine env sample.
    assert_path_exists libexec/"app/server.js"
    assert_predicate libexec/"app/.next/static", :directory?
    assert_predicate libexec/"app/public", :directory?
    refute_empty Dir[libexec/"app/src/db/migrations/*.sql"]
    libsql_nodes = Dir[libexec/"app/node_modules/@libsql/linux-*/index.node"]
    refute_empty libsql_nodes
    assert_path_exists pkgshare/".env.sample"
    assert_match "IMMICH_URL", (pkgshare/".env.sample").read

    # The glibc staging must not ship musl native variants.
    assert_empty Dir[libexec/"app/**/*musl*"]

    # The staged tree is dereferenced while staging
    # (cp_dereferenced), so no symlink in it may resolve outside
    # the staged tree or dangle in the installed keg.
    staged_app = (libexec/"app").realpath
    Dir[libexec/"app/**/*"].each do |path|
      next unless File.symlink?(path)

      resolved = Pathname.new(path).realpath
      assert resolved.to_s.start_with?("#{staged_app}/"),
             "symlink escapes staged app: #{path} -> #{resolved}"
    end

    # 3. Dynamic linker audit on the vendored native modules.
    if OS.linux?
      ldd_out = shell_output("ldd #{libsql_nodes.first} 2>&1")
      refute_match(/not found/, ldd_out)
      sharp_nodes = Dir[libexec/"app/node_modules/@img/sharp-linux*/lib/*.node"]
      sharp_nodes.each do |node_file|
        sharp_out = shell_output("ldd #{node_file} 2>&1")
        refute_match(/not found/, sharp_out)
      end
    end

    # 4. Service credentials are supplied via the `brew services`
    #    env file documented in caveats, never via
    #    environment_variables, and the loopback tap bind is the
    #    registered port.
    assert_match "immich-power-tools.env", caveats
    assert_match "chmod 600", caveats
    assert_match "18058", caveats
    assert_match "JWT_SECRET", caveats
    assert_match "openssl rand -base64 32", caveats

    if OS.linux?
      generated = service.to_systemd_unit
      assert_match "127.0.0.1", generated
      assert_match "18058", generated
      refute_match(/JWT_SECRET=\S+/, generated)
      refute_match(/DATABASE_URL=\S+/, generated)
    end

    # 5. Without the required variables the launcher exits 1
    #    naming every missing piece (the full DB_* set when
    #    DATABASE_URL is unset), and never reaches the server.
    output = shell_output(
      "env -u IMMICH_URL -u JWT_SECRET -u DATABASE_URL -u DB_USERNAME " \
      "-u DB_PASSWORD -u DB_HOST -u DB_PORT -u DB_DATABASE_NAME " \
      "IMMICH_POWER_TOOLS_VAR=#{testpath}/var-missing " \
      "#{bin}/immich-power-tools 2>&1",
      1,
    )
    assert_match "IMMICH_URL is not set", output
    assert_match "JWT_SECRET is not set", output
    assert_match "DB_USERNAME is not set", output
    assert_match "DB_HOST is not set", output
    assert_match "DB_DATABASE_NAME is not set", output

    # DATABASE_URL alone satisfies the database requirement: with
    # it and IMMICH_URL set, only the missing JWT_SECRET is named.
    output = shell_output(
      "env -u JWT_SECRET -u DB_USERNAME -u DB_PASSWORD -u DB_HOST " \
      "-u DB_PORT -u DB_DATABASE_NAME " \
      "IMMICH_URL=http://127.0.0.1:1 " \
      "DATABASE_URL=postgresql://user:pass@127.0.0.1:1/immich " \
      "IMMICH_POWER_TOOLS_VAR=#{testpath}/var-missing2 " \
      "#{bin}/immich-power-tools 2>&1",
      1,
    )
    assert_match "JWT_SECRET is not set", output
    refute_match "DB_USERNAME is not set", output

    # Regression (loopback bind): bash auto-sets an unexported
    # HOSTNAME to the machine hostname, so the launcher must
    # derive the Next bind from IMMICH_POWER_TOOLS_HOSTNAME and
    # never honor a bare HOSTNAME. Exercise the real launcher
    # against a stub server.js in a stub keg layout with
    # HOSTNAME removed from the environment (bash re-creates it
    # as the machine hostname on startup): the stub must still
    # observe the loopback bind, and the dedicated override must
    # still be honored when set.
    stub_root = testpath/"stub-keg"
    (stub_root/"libexec/app").mkpath
    cp libexec/"immich-power-tools", stub_root/"libexec/immich-power-tools"
    (stub_root/"libexec/immich-power-tools").chmod 0755
    (stub_root/"libexec/app/server.js").write \
      'console.log("stub-hostname=" + (process.env.HOSTNAME || ""));'
    stub_env = "IMMICH_URL=http://127.0.0.1:2283 JWT_SECRET=stub-secret " \
               "DATABASE_URL=postgresql://user:pass@127.0.0.1:5432/immich " \
               "IMMICH_POWER_TOOLS_VAR=#{testpath}/stub-var"
    output = shell_output(
      "env -u HOSTNAME -u IMMICH_POWER_TOOLS_HOSTNAME #{stub_env} " \
      "#{stub_root}/libexec/immich-power-tools 2>&1",
    )
    assert_match "stub-hostname=127.0.0.1", output
    output = shell_output(
      "env -u HOSTNAME IMMICH_POWER_TOOLS_HOSTNAME=0.0.0.0 #{stub_env} " \
      "#{stub_root}/libexec/immich-power-tools 2>&1",
    )
    assert_match "stub-hostname=0.0.0.0", output

    # 6. Cold start: boot the real standalone server against a
    #    throwaway var tree (real var/ is never touched) on an
    #    ephemeral loopback port and require upstream's health
    #    endpoint to answer. DATABASE_URL points at a closed
    #    port on purpose: the pool connects lazily and /api/health
    #    does not query it, while the SQLite app database must be
    #    created and migrated by the boot itself.
    require "net/http"
    require "socket"
    require "uri"

    probe = TCPServer.new("127.0.0.1", 0)
    port = probe.addr[1]
    probe.close

    test_var = testpath/"var"
    env = {
      "DATABASE_URL"                => "postgresql://user:pass@127.0.0.1:1/immich",
      "IMMICH_POWER_TOOLS_HOSTNAME" => "127.0.0.1",
      "IMMICH_POWER_TOOLS_VAR"      => test_var.to_s,
      "IMMICH_URL"                  => "http://127.0.0.1:1",
      "JWT_SECRET"                  => "brew-test-secret-not-a-real-secret",
      "PORT"                        => port.to_s,
    }
    log = testpath/"immich-power-tools-test.log"
    pid = spawn(env, bin/"immich-power-tools", [:out, :err] => log.to_s)
    begin
      body = nil
      30.times do
        begin
          response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/api/health"))
          body = response.body if response.is_a?(Net::HTTPSuccess)
          break if body
        rescue
          # Server not listening yet; keep polling until the deadline.
        end
        sleep 1
      end
      assert_match "healthy", body.to_s,
                   "immich-power-tools did not become healthy; log: #{log.read}"
    ensure
      Process.kill("TERM", pid)
      Process.wait(pid)
    end
    assert_path_exists test_var/"app.db"

    # 7. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
