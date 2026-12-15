class CalCom < Formula
  desc "Scheduling and booking platform for self-hosting (Cal.com)"
  homepage "https://github.com/calcom/cal.com"
  url "https://github.com/calcom/cal.com/archive/refs/tags/v6.2.0.tar.gz"
  sha256 "ca7a7a1ed94312973cf2568e025675669c63ed1a5be0c04e95ec70e763d44d49"
  license all_of: ["AGPL-3.0-only", :cannot_represent]

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned v6.2.0 tarball:
  # buildable from source, not Docker-only. Upstream's canonical
  # distribution is the Docker image whose builder stage copies a
  # fixed file set (root manifests, .yarn, apps/web, apps/api/v2,
  # packages), runs yarn install (Yarn 4.12.0, the pinned
  # .yarn/releases bundle), builds @calcom/trpc and @calcom/embed-core,
  # copies app-store statics, then runs the @calcom/web Next.js build
  # with BUILD_STANDALONE=true. This formula mirrors that builder
  # stage in the Homebrew builddir -- including dropping the
  # example-apps/ and apps/api/v1 workspaces the Docker COPY set
  # excludes -- instead of repacking the container image. Upstream's
  # `turbo prune --docker` step is dead weight in their Dockerfile
  # (they never copy its output) and the pruned tree does not build:
  # at v6.2.0 it drops @calcom/emails and packages/embeds/vite.config,
  # which fail the trpc and embed-core builds, so no prune is used.
  # License: upstream LICENSE is AGPLv3 for the core source plus a
  # commercial license (no SPDX identifier) for the ee/ directories
  # it names, hence :cannot_represent alongside AGPL-3.0-only above.
  #
  # The keg stages Next's standalone output (apps/web/.next/
  # standalone, dereferenced: Turbopack emits symlinks escaping the
  # standalone root in this monorepo) plus .next/static and public/,
  # the pinned prisma CLI merged into the traced node_modules, and
  # the Prisma schema+migrations under pkgshare. The brew node
  # runtime runs the standalone server (PORT/HOSTNAME env honored).
  #
  # PostgreSQL is external and not bundled: DATABASE_URL (and
  # DATABASE_DIRECT_URL, defaulted to it) must point at an operator
  # database. Upstream's Docker start.sh auto-runs
  # `prisma migrate deploy` and a deprecated E2E-only app-store seed
  # on every boot; this formula instead documents the one-time
  # migrate command in caveats (idempotent; re-run after upgrades)
  # and does not bundle the deprecated seed. The required
  # DATABASE_URL / NEXTAUTH_SECRET / CALENDSO_ENCRYPTION_KEY values
  # are supplied via the per-service `brew services` env file
  # documented in caveats, never committed here and never seeded.
  depends_on "patchelf" => :build
  depends_on :linux
  depends_on "node"
  depends_on "openssl@3"

  def install
    yarn_release = buildpath/".yarn/releases/yarn-4.12.0.cjs"
    odie "pinned Yarn release missing from source tarball: #{yarn_release}" unless yarn_release.exist?

    # Mirror the upstream Dockerfile builder COPY set: the root
    # workspaces glob would otherwise also install example-apps/*,
    # apps/api (root) and apps/api/v1, which the canonical container
    # build deliberately excludes.
    rm_r(buildpath/"example-apps") if (buildpath/"example-apps").exist?
    rm_r(buildpath/"apps/api/v1") if (buildpath/"apps/api/v1").exist?
    rm(buildpath/"apps/api/package.json") if (buildpath/"apps/api/package.json").exist?
    rm(buildpath/"apps/api/index.js") if (buildpath/"apps/api/index.js").exist?

    # Build-time environment exactly as the Dockerfile builder stage
    # sets it. DATABASE_URL/NEXTAUTH_SECRET/CALENDSO_ENCRYPTION_KEY
    # are throwaway build placeholders (the Next build does not
    # connect to the database); NEXT_PUBLIC_WEBAPP_URL is baked as a
    # placeholder that the launcher rewrites to the runtime URL on
    # first start, mirroring scripts/replace-placeholder.sh.
    ENV["NEXT_PUBLIC_WEBAPP_URL"] = "http://NEXT_PUBLIC_WEBAPP_URL_PLACEHOLDER"
    ENV["DATABASE_URL"] = "postgresql://postgres:postgres@localhost:5432/calendso"
    ENV["DATABASE_DIRECT_URL"] = "postgresql://postgres:postgres@localhost:5432/calendso"
    ENV["NEXTAUTH_SECRET"] = "secret"
    ENV["CALENDSO_ENCRYPTION_KEY"] = "secret"
    ENV["BUILD_STANDALONE"] = "true"
    ENV["NODE_OPTIONS"] = "--max-old-space-size=6144"
    ENV["CALCOM_TELEMETRY_DISABLED"] = "1"
    ENV["NEXT_TELEMETRY_DISABLED"] = "1"
    ENV["TURBO_TELEMETRY_DISABLED"] = "1"

    system "node", yarn_release, "config", "set", "httpTimeout", "1200000"
    # --no-immutable: deleting example-apps/ and apps/api/v1 above
    # diverges from the pinned yarn.lock (their packages drop out),
    # so the lockfile must be rewritten in this throwaway builddir --
    # exactly what upstream's non-CI Docker `yarn install` does.
    # Yarn 4 defaults installs to immutable on CI (YN0028 "lockfile
    # would have been modified") and enables hardened mode on public
    # PRs, which only passed locally because local installs are
    # mutable by default.
    system "node", yarn_release, "install", "--no-immutable"

    # The embed-core build shells out to unpinned `npx rimraf` /
    # `npx shx` (fresh network fetch on every build; rimraf is not
    # even on the yarn-run PATH for this workspace). The rimraf step
    # is a plain dist cleanup and the shx step is a plain recursive
    # copy, so rewrite both to the local equivalents and keep the
    # build reproducible and network-free past install.
    embed_pkg = buildpath/"packages/embeds/embed-core/package.json"
    inreplace embed_pkg, "npx rimraf dist", "rm -rf dist"
    inreplace embed_pkg,
              "npx shx cp -r ../../../apps/web/public/embed ./dist/",
              "cp -r ../../../apps/web/public/embed ./dist/"

    system "node", yarn_release, "workspace", "@calcom/trpc", "run", "build"
    system "node", yarn_release, "--cwd", "packages/embeds/embed-core",
           "workspace", "@calcom/embed-core", "run", "build"
    system "node", yarn_release, "--cwd", "apps/web",
           "workspace", "@calcom/web", "run", "copy-app-store-static"

    # Pin the Turbopack workspace root to this builddir. Next's
    # find-root walks lockfiles upward to the OUTERMOST lockfile
    # directory: a stray ~/package-lock.json (or any ancestor
    # lockfile above the sandbox) makes Turbopack infer $HOME as
    # the workspace root, which fails under the Homebrew build
    # sandbox ("reading dir $HOME: Permission denied") and
    # otherwise mirrors host paths into the standalone output.
    # `turbopack.root` is the fix Next's own warning prescribes.
    inreplace buildpath/"apps/web/next.config.ts",
              "turbopack: {},",
              "turbopack: { root: #{JSON.generate(buildpath.to_s)} },"

    system "node", yarn_release, "--cwd", "apps/web",
           "workspace", "@calcom/web", "run", "build"

    # Stage Next's standalone output. Locate server.js instead of
    # assuming .next/standalone/apps/web: Turbopack mirrors the
    # detected workspace root into the output path, so the tree root
    # is wherever apps/web/server.js landed. Stage with
    # cp_dereferenced, which dereferences every symlink: Ruby's cp_r
    # only dereferences the root, so its nested copies of the
    # escaping links Turbopack emits for hoisted deps would dangle
    # in the installed keg once the build directory is removed.
    server_js = Dir[buildpath/"apps/web/.next/standalone/**/apps/web/server.js"]
                .min_by(&:length)
    odie "Next standalone server.js not found under apps/web/.next/standalone" if server_js.nil?
    standalone_root = Pathname(server_js).dirname.parent.parent

    app = libexec/"app"
    app.mkpath
    cp_dereferenced standalone_root, app
    cp_dereferenced buildpath/"apps/web/.next/static", app/"apps/web/.next/static"
    cp_dereferenced buildpath/"apps/web/public", app/"apps/web/public"
    rm_r(app/"apps/web/.next/cache") if (app/"apps/web/.next/cache").exist?

    # Merge the pinned prisma CLI (6.16.1, matching the schema) into
    # the traced node_modules: the standalone trace ships the client
    # runtime but not the CLI package, while effect/c12/jiti etc.
    # that the CLI needs are already traced. This gives operators a
    # keg-local `migrate deploy` with no network fetch (see caveats).
    # Dereferenced like the app tree above, so no staged link can
    # resolve outside the keg.
    cp_dereferenced buildpath/"node_modules/prisma", app/"node_modules/prisma"
    (app/"node_modules/@prisma").mkpath
    Dir[buildpath/"node_modules/@prisma/*"].each do |entry|
      name = File.basename(entry)
      next if %w[client adapter-pg extension-accelerate].include?(name)

      cp_dereferenced entry, app/"node_modules/@prisma/#{name}"
    end

    # deasync ships prebuilds for every Node major version (its
    # bin/ dirs are named linux-<node-arch>-node-<major> using
    # Node's process.arch names -- linux-x64 / linux-arm64 -- not
    # Homebrew's Hardware::CPU.arch names x86_64/arm64); keep only
    # the build/runtime node's dir so the keg carries one .node
    # per copy, as upstream's own containers effectively do
    # (whishper does the same for better-sqlite3).
    node_major = Utils.safe_popen_read(
      "node", "-p", "process.versions.node.split('.')[0]"
    ).strip
    node_arch = Hardware::CPU.intel? ? "x64" : Hardware::CPU.arch.to_s
    host_abi_dir = "linux-#{node_arch}-node-#{node_major}"
    Dir[app/"**/deasync/bin/*"].each do |entry|
      rm_r(entry) if File.basename(entry) != host_abi_dir
    end
    if Dir[app/"**/deasync/bin/#{host_abi_dir}/*.node"].empty?
      odie "deasync prebuild missing for build node major version #{node_major}"
    end

    # Prisma's engines are upstream *-openssl-3.0.x prebuilds: the
    # libquery_engine .so.node and schema-engine binaries staged above
    # (top-level @prisma/engines, the copy nested under the prisma CLI,
    # and any copy the standalone trace ships) NEED libssl.so.3 and
    # libcrypto.so.3 but carry no RPATH, so they resolve against the
    # host's system OpenSSL. `brew linkage --test` flags every
    # non-allowlisted system library, and Homebrew's node carries
    # openssl@4 (libssl.so.4), not 3 -- so declare openssl@3 above and
    # point each offending ELF at it, preserving any existing RPATH.
    openssl_lib = formula_opt_lib("openssl@3").to_s
    Dir[app/"**/*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read("patchelf", "--print-needed", path)
      next unless needed.match?(/^lib(?:ssl|crypto)\.so\.3$/)

      system "patchelf", "--add-rpath", openssl_lib, path
    end

    # Pinned Prisma schema + migrations for the one-time
    # `migrate deploy` documented in caveats, plus upstream's
    # .env.example as the operator reference for the env surface.
    (pkgshare/"prisma").mkpath
    cp_r buildpath/"packages/prisma/schema.prisma", pkgshare/"prisma/schema.prisma"
    cp_dereferenced buildpath/"packages/prisma/migrations", pkgshare/"prisma/migrations"
    cp_r buildpath/".env.example", pkgshare/".env.example"

    (libexec/"cal-com").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the cal-com Homebrew formula. Do not edit.
      set -euo pipefail

      CAL_COM_VERSION="__VERSION__"
      CAL_COM_NODE="__NODE__"
      BUILT_WEBAPP_URL="http://NEXT_PUBLIC_WEBAPP_URL_PLACEHOLDER"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: cal-com

      Runs Cal.com (upstream calcom/cal.com) from the Next.js
      standalone build staged in this keg. PostgreSQL is external
      and not bundled. Three variables are required (see the
      formula caveats — for the brew service they come from the
      cal-com.env service env file):
        DATABASE_URL             postgresql://user:pass@host:5432/calendso
        NEXTAUTH_SECRET          openssl rand -base64 32
        CALENDSO_ENCRYPTION_KEY  openssl rand -base64 24
      Defaults applied here when unset: DATABASE_DIRECT_URL=
      $DATABASE_URL, NEXT_PUBLIC_WEBAPP_URL=http://127.0.0.1:18020,
      NEXTAUTH_URL=$NEXT_PUBLIC_WEBAPP_URL, HOSTNAME=127.0.0.1,
      PORT=18020, NODE_ENV=production. Apply the database
      migrations once before first use (command in caveats).
      USAGE
          exit 0
          ;;
        --version)
          printf 'cal-com %s (upstream calcom/cal.com %s)\n' \
            "$CAL_COM_VERSION" "$CAL_COM_VERSION"
          exit 0
          ;;
      esac

      missing=0
      for var in DATABASE_URL NEXTAUTH_SECRET CALENDSO_ENCRYPTION_KEY; do
        if [[ -z "${!var:-}" ]]; then
          printf 'cal-com: %s is not set (see formula caveats)\n' "$var" >&2
          missing=1
        fi
      done
      if (( missing )); then
        exit 1
      fi

      # Upstream (packages/lib/crypto.ts) feeds this value through
      # Buffer.from(key, "latin1") as the raw 32-byte AES-256 key, so
      # anything but exactly 32 Latin-1 bytes fails later, mid-request,
      # when encrypting a credential. The documented
      # `openssl rand -base64 24` output is exactly 32 characters.
      # Ask Node itself rather than counting with Bash ${#...}: under
      # LC_ALL=C Bash counts UTF-8 bytes (32x"é" is 64 there) while
      # Node decodes the env value and Buffer.from(..., "latin1")
      # yields 32 bytes, so a Bash count would falsely reject keys
      # upstream accepts.
      if ! CALENDSO_ENCRYPTION_KEY="$CALENDSO_ENCRYPTION_KEY" \
           "$CAL_COM_NODE" -e \
           'process.exit(Buffer.from(process.env.CALENDSO_ENCRYPTION_KEY || "", "latin1").length === 32 ? 0 : 1)'; then
        printf 'cal-com: CALENDSO_ENCRYPTION_KEY must be exactly 32 bytes long as Latin-1 (openssl rand -base64 24)\n' >&2
        exit 1
      fi

      export DATABASE_DIRECT_URL="${DATABASE_DIRECT_URL:-$DATABASE_URL}"
      export NEXT_PUBLIC_WEBAPP_URL="${NEXT_PUBLIC_WEBAPP_URL:-http://127.0.0.1:18020}"
      export NEXTAUTH_URL="${NEXTAUTH_URL:-$NEXT_PUBLIC_WEBAPP_URL}"
      export HOSTNAME="${HOSTNAME:-127.0.0.1}"
      export PORT="${PORT:-18020}"
      export NODE_ENV="${NODE_ENV:-production}"

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from a relocated package: resolve this
      # script's real directory and serve the app next to it.
      CAL_COM_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      CAL_COM_APP="$CAL_COM_LIBEXEC/app"

      # Mirror upstream scripts/replace-placeholder.sh: the static
      # chunks were built with a placeholder webapp URL; rewrite the
      # placeholder to the runtime URL in the staged .next/public
      # tree. One-shot by design (the placeholder is gone after the
      # first start), exactly like upstream's start.sh, so set
      # NEXT_PUBLIC_WEBAPP_URL correctly before the first start.
      if [[ "$NEXT_PUBLIC_WEBAPP_URL" != "$BUILT_WEBAPP_URL" ]]; then
        sed_replacement="${NEXT_PUBLIC_WEBAPP_URL//&/\\&}"
        while IFS= read -r -d '' file; do
          sed -i -e "s|$BUILT_WEBAPP_URL|$sed_replacement|g" "$file"
        done < <(grep -rlZ -F -- "$BUILT_WEBAPP_URL" \
                 "$CAL_COM_APP/apps/web/.next" \
                 "$CAL_COM_APP/apps/web/public" 2>/dev/null || true)
      fi

      cd "$CAL_COM_APP/apps/web"
      exec "$CAL_COM_NODE" server.js "$@"
    EOS
    (libexec/"cal-com").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node")/"node").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"cal-com", placeholder, escaped
    end

    bin.install_symlink libexec/"cal-com"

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

  def caveats
    <<~EOS
      Cal.com keeps all of its data in PostgreSQL; no database is
      bundled. Provision PostgreSQL yourself (upstream's Docker
      compose uses postgres:16), create a database and user, and
      apply the pinned schema once before first use:
        export DATABASE_URL='postgresql://user:pass@host:5432/calendso'
        export DATABASE_DIRECT_URL='postgresql://user:pass@host:5432/calendso'
        node #{libexec}/app/node_modules/prisma/build/index.js migrate deploy --schema #{pkgshare}/prisma/schema.prisma
      DATABASE_DIRECT_URL may equal DATABASE_URL unless you use a
      connection pooler (then it must bypass the pooler for
      migrations). The command is idempotent; re-run it after
      upgrading this formula. Upstream's Docker start.sh runs this
      automatically on every boot; this build deliberately does not
      mutate your database on service start. (Upstream also seeds
      the app-store catalogue from a script its own header marks
      deprecated/E2E-only; that seed is not bundled or run here.)

      Three environment variables are required before the service
      can start. Generate the two secrets once and never reuse or
      commit them:
        DATABASE_URL             postgresql://user:pass@host:5432/calendso
        NEXTAUTH_SECRET          openssl rand -base64 32
        CALENDSO_ENCRYPTION_KEY  openssl rand -base64 24

      For the brew-managed service, supply all three through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades). Never
      commit them to this formula's `environment_variables`. Resolve
      the config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/cal-com.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DATABASE_URL=postgresql://user:pass@host:5432/calendso
        NEXTAUTH_SECRET=<base64 secret>
        CALENDSO_ENCRYPTION_KEY=<base64 key>
      Then restart the (non-sudo) user service:
        brew services restart cal-com
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. On Homebrew < 6.0.15 the env file
      is ignored: upgrade Homebrew, or run `cal-com` directly with
      all three variables set in your shell instead of via the service.

      The brew service binds 127.0.0.1:18020 (tap registry port;
      upstream's Docker default is 3000). Set NEXT_PUBLIC_WEBAPP_URL
      in the service env file to your public URL (e.g.
      https://cal.example.com) BEFORE the first start: the launcher
      rewrites the build placeholder to that URL in the staged
      static chunks on first start only (mirroring upstream's
      replace-placeholder.sh), so changing it later requires
      reinstalling. Front the loopback port with your own TLS
      reverse proxy for public deployments. On first launch the app
      redirects to /auth/setup to create the first admin account.

      Optional upstream variables (SMTP mail via EMAIL_SERVER_*,
      calendar OAuth clients, DATABASE_DIRECT_URL, and the rest of
      the surface) are documented in the pristine upstream sample
      installed at #{pkgshare}/.env.example.
    EOS
  end

  service do
    run [opt_bin/"cal-com"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # service needs if it shells out (e.g. sendmail transports).
    environment_variables PATH:                   std_service_path_env,
                          HOSTNAME:               "127.0.0.1",
                          PORT:                   "18020",
                          NEXT_PUBLIC_WEBAPP_URL: "http://127.0.0.1:18020"
    log_path var/"log/cal-com.log"
    error_log_path var/"log/cal-com.log"
  end

  test do
    help = shell_output("#{bin}/cal-com --help")
    assert_match "Usage: cal-com", help

    version_out = shell_output("#{bin}/cal-com --version")
    assert_match "cal-com #{version} (upstream calcom/cal.com #{version})", version_out

    # The keg stages the standalone server, its static/public trees,
    # the bundled prisma CLI, and the pinned schema/migrations.
    assert_path_exists libexec/"app/apps/web/server.js"
    assert_predicate libexec/"app/apps/web/.next/static", :directory?
    assert_path_exists libexec/"app/apps/web/public/embed/embed.js"
    assert_path_exists libexec/"app/node_modules/prisma/build/index.js"
    assert_path_exists pkgshare/"prisma/schema.prisma"
    assert_predicate pkgshare/"prisma/migrations", :directory?
    refute_empty Dir[pkgshare/"prisma/migrations/*/migration.sql"]
    assert_path_exists pkgshare/".env.example"

    # The staged app is dereferenced while staging
    # (cp_dereferenced), so no symlink in it may resolve outside
    # the staged tree or dangle in the installed keg.
    staged_app = (libexec/"app").realpath
    Dir[libexec/"app/**/*"].each do |path|
      next unless File.symlink?(path)

      resolved = Pathname.new(path).realpath
      assert resolved.to_s.start_with?("#{staged_app}/"),
             "symlink escapes staged app: #{path} -> #{resolved}"
    end

    # Only the host architecture's deasync prebuild is kept, named
    # with Node's process.arch (linux-x64 / linux-arm64), not
    # Homebrew's Hardware::CPU.arch (x86_64 / arm64).
    node_arch = Hardware::CPU.intel? ? "x64" : Hardware::CPU.arch.to_s
    assert_path_exists Dir[libexec/"app/node_modules/deasync/bin/linux-#{node_arch}-node-*/*.node"].first

    # Regression (linkage): the staged Prisma engines are
    # *-openssl-3.0.x prebuilds whose libssl.so.3/libcrypto.so.3 must
    # resolve from the brewed openssl@3, not the host system libraries
    # (where `brew linkage --test` flags them as unwanted). Covers
    # both engine kinds in the top-level @prisma/engines copy and the
    # copy nested under the bundled prisma CLI.
    if OS.linux?
      prisma_engines = Dir[
        libexec/"app/node_modules/@prisma/engines/libquery_engine-*",
        libexec/"app/node_modules/@prisma/engines/schema-engine-*",
        libexec/"app/node_modules/prisma/node_modules/@prisma/engines/libquery_engine-*",
        libexec/"app/node_modules/prisma/node_modules/@prisma/engines/schema-engine-*",
      ]
      refute_empty prisma_engines
      prisma_engines.each do |engine|
        ldd_output = shell_output("ldd #{engine} 2>&1")
        assert_match(%r{libssl\.so\.3 => \S*openssl@3/lib/libssl\.so\.3}, ldd_output)
        assert_match(%r{libcrypto\.so\.3 => \S*openssl@3/lib/libcrypto\.so\.3}, ldd_output)
      end
    end

    # Service credentials are supplied via the `brew services` env file
    # documented in caveats, never via environment_variables.
    assert_match "cal-com.env", caveats
    assert_match "chmod 600", caveats
    assert_match "DATABASE_DIRECT_URL", caveats
    assert_match "migrate deploy", caveats
    assert_match "openssl rand -base64 32", caveats
    assert_match "18020", caveats

    # Without the required secrets the launcher exits 1 naming the
    # first missing variable, and never reaches the server.
    output = shell_output(
      "env -u DATABASE_URL -u NEXTAUTH_SECRET -u CALENDSO_ENCRYPTION_KEY " \
      "#{bin}/cal-com 2>&1",
      1,
    )
    assert_match "DATABASE_URL is not set", output

    # A too-short encryption key is rejected up front: upstream uses
    # the value as a raw 32-byte Latin-1 AES-256 key, so anything but
    # exactly 32 bytes (openssl rand -base64 24) fails later on use.
    output = shell_output(
      "env DATABASE_URL=postgresql://user:pass@host/db NEXTAUTH_SECRET=secret " \
      "CALENDSO_ENCRYPTION_KEY=abc #{bin}/cal-com 2>&1",
      1,
    )
    assert_match "CALENDSO_ENCRYPTION_KEY must be exactly 32", output

    # Regression: a key of 32xU+00E9 is a valid upstream key --
    # Buffer.from(key, "latin1") is 32 bytes -- but Bash ${#...}
    # under LC_ALL=C counts its 64 UTF-8 bytes, so a Bash length
    # guard falsely rejected it. The launcher must ask Node for the
    # Latin-1 length. Exercise it against a stub server.js next to
    # a copy of the launcher so passing the guard is observable
    # (and the real staged tree / server are never touched).
    stub_root = testpath/"stub-keg"
    (stub_root/"app/apps/web").mkpath
    cp libexec/"cal-com", stub_root/"cal-com"
    (stub_root/"cal-com").chmod 0755
    (stub_root/"app/apps/web/server.js").write \
      'console.log("stub-server-started");'
    latin1_key = "\u00e9" * 32
    output = shell_output(
      "env LC_ALL=C DATABASE_URL=postgresql://user:pass@host/db " \
      "NEXTAUTH_SECRET=secret CALENDSO_ENCRYPTION_KEY=#{latin1_key} " \
      "NEXT_PUBLIC_WEBAPP_URL=http://NEXT_PUBLIC_WEBAPP_URL_PLACEHOLDER " \
      "#{stub_root}/cal-com 2>&1",
    )
    assert_match "stub-server-started", output
    refute_match "must be exactly 32", output

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
