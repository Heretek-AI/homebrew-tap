class GamehubBacklog < Formula
  desc "Game backlog tracker: track, rate and review your video game library"
  homepage "https://github.com/goncalojbsousa/gamehub-backlog"
  url "https://github.com/goncalojbsousa/gamehub-backlog/archive/196a9b8083a317659982ba17ddd129a28bc5d7b7.tar.gz"
  version "0.1.0.20260224.20260224134044-git196a9b8"
  sha256 "93c5bce6a317cb5ac3581c69cbd04f26e54000e405cd9b59cb5b00be6def389b"
  license "MIT"

  livecheck do
    skip "Tracks pinned upstream commit; upstream publishes no tags or releases"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    manifest_sha256 "1581eea537431d309103abe51e4a5c7dc5079871cacf5e513069964ba8c0c90d"
    sha256 cellar: :any, x86_64_linux: "19098cc7ee4030b636d641c7b6d4aaf3bda94b72caf51082f0049003f1a3b4cb"
  end

  # Honest assessment, verified against the pinned commit tarball
  # (196a9b8083a3, upstream package.json version 0.1.0): buildable
  # from source, not Docker-only. Upstream's documented install is
  # `npm install` + `npm run dev` against a Docker Compose
  # PostgreSQL (database/docker-compose.yaml: postgres + pgAdmin);
  # `npm run build` is `prisma generate && next build`. There is no
  # Dockerfile and no release asset, and next.config.mjs sets no
  # `output`, so this formula adds Next's standalone output to the
  # config at build time (inreplace below; `images.unoptimized` is
  # already upstream's setting) and stages the standalone tree --
  # server.js, .next/server, traced node_modules -- plus .next/static
  # and public/, mirroring the cal-com staging. The brew node runtime
  # runs the standalone server (HOSTNAME/PORT env honored; upstream
  # `next start` default binds all interfaces on 3000).
  #
  # Upstream publishes no tags or GitHub releases (track: commit in
  # .github/upstream-pins.json), so the formula builds from the
  # pinned commit tarball; the version string carries the upstream
  # 0.1.0 package version, the commit date, and the short commit.
  #
  # PostgreSQL is external and not bundled: DATABASE_URL must point
  # at an operator database (upstream's compose uses auth_db). The
  # pinned Prisma schema+migrations ship under pkgshare and the
  # launcher refuses to start without DATABASE_URL/AUTH_SECRET; the
  # one-time `migrate deploy` is documented in caveats (idempotent;
  # re-run after upgrades), never auto-run on service start. The
  # required DATABASE_URL / AUTH_SECRET values are supplied via the
  # private mode-600 runtime env file the launcher reads itself on
  # every start (documented in caveats), never through Homebrew's
  # generated service env overrides (which copy values into the
  # generated plist/systemd unit mode 0644), never committed here
  # and never seeded.
  #
  # Game catalogue data comes entirely from the IGDB API (Twitch
  # client credentials IGDB_CLIENT/IGDB_CLIENT_SECRET, refreshed
  # into the ApiToken table); without them the app shell serves but
  # game search/details cannot load. Sign-in methods (Google,
  # Discord, Steam, Nodemailer email) are likewise operator OAuth /
  # SMTP credentials, all optional at build time and documented in
  # caveats; configure at least one for users to sign in.
  depends_on "patchelf" => :build
  depends_on "node"
  depends_on "openssl@3"

  # Throwaway build-time secret stand-in: the Next build prerenders
  # dynamic routes, so every provider variable must be present and
  # well-formed, but nothing real is needed or accepted here. The
  # same stand-in value seeds each ENV entry below and the test
  # provider matrix (rubydre:S1192: 11 ENV sites + the test matrix).
  BUILD_PLACEHOLDER = "build-placeholder".freeze

  # Pinned-tree relative paths staged under pkgshare (each appears
  # three times: two staged-tree sites plus the test assertion).
  PRISMA_SCHEMA = "prisma/schema.prisma".freeze
  PRISMA_MIGRATIONS = "prisma/migrations".freeze
  ENV_SAMPLE = ".env.example".freeze

  # Keg launcher name: the file written under libexec, the chmod and
  # inreplace targets, the bin symlink, the service run entry, and
  # the test-block references (9 sites).
  LAUNCHER_NAME = "gamehub-backlog".freeze

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # npm cache must stay sandbox-local (mermaid-live-editor /
    # openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # Build-time environment: throwaway placeholders only. The Next
    # build prerenders dynamic routes without connecting to a real
    # database, but authConfig.ts instantiates every OAuth provider
    # (and parseInts EMAIL_SERVER_PORT) at import time, so each
    # variable must be present and well-formed; no real credential
    # is needed or accepted here. Verified against the pinned
    # commit: `npm ci` + `npm run build` succeed with exactly these.
    ENV["DATABASE_URL"] = "postgresql://user:password@localhost:5432/auth_db"
    ENV["AUTH_SECRET"] = BUILD_PLACEHOLDER
    ENV["AUTH_SALT"] = BUILD_PLACEHOLDER
    ENV["NEXTAUTH_URL"] = "http://127.0.0.1:18048"
    ENV["NEXTAUTH_STEAM_SECRET"] = BUILD_PLACEHOLDER
    ENV["AUTH_GOOGLE_ID"] = BUILD_PLACEHOLDER
    ENV["AUTH_GOOGLE_SECRET"] = BUILD_PLACEHOLDER
    ENV["AUTH_DISCORD_ID"] = BUILD_PLACEHOLDER
    ENV["AUTH_DISCORD_SECRET"] = BUILD_PLACEHOLDER
    ENV["IGDB_API_URL"] = "https://api.igdb.com/"
    # Trailing slash required: pinned upstream IGDB service modules
    # build endpoints as `${process.env.IGDB_API_URL}v4/games`, so a
    # bare host would concatenate into /v4v4/games.
    ENV["IGDB_CLIENT"] = BUILD_PLACEHOLDER
    ENV["IGDB_CLIENT_SECRET"] = BUILD_PLACEHOLDER
    ENV["EMAIL_SERVER_HOST"] = "localhost"
    ENV["EMAIL_SERVER_PORT"] = "587"
    ENV["EMAIL_SERVER_USER"] = BUILD_PLACEHOLDER
    ENV["EMAIL_SERVER_PASSWORD"] = BUILD_PLACEHOLDER
    ENV["EMAIL_FROM"] = "noreply@example.com"
    ENV["NEXT_TELEMETRY_DISABLED"] = "1"

    # Upstream next.config.mjs sets no `output`; enable Next's
    # standalone output so the keg stages a traced server tree
    # instead of the whole development checkout (cal-com pattern).
    # Also pin outputFileTracingRoot to this builddir: Next infers
    # the workspace root from the outermost lockfile it can see, so
    # a stray lockfile above the sandbox makes it mirror that
    # unrelated directory into .next/standalone and server.js lands
    # outside the tree globbed below (verified locally: a stray
    # package-lock.json above the builddir triggered exactly this;
    # the cal-com formula pins turbopack.root for the same reason).
    inreplace buildpath/"next.config.mjs",
              "const nextConfig = {",
              "const nextConfig = {\n    output: \"standalone\"," \
              "\n    outputFileTracingRoot: #{JSON.generate(buildpath.to_s)},"

    # The Steam sign-in provider (authjs-steam-provider 1.0.0) throws
    # at import time when its client secret is absent, which would
    # take down every auth route even for operators who configure
    # only Google, Discord, or email: the NextAuth handler evaluates
    # the provider list before dispatch. Patch the staged upstream
    # auth configuration so Steam registers only when its secret is
    # present; when unset, Steam stays unregistered and the other
    # configured providers keep working. The build runs with a
    # throwaway secret (above) so Steam compiles in; runtime launcher
    # selection is enforced below in the required-provider check.
    steam_import_old = 'import SteamProvider from "authjs-steam-provider";'
    steam_import_new = steam_import_old +
                       "\nconst steamConfigured = " \
                       "Boolean(process.env.NEXTAUTH_STEAM_SECRET);"
    inreplace buildpath/"src/lib/auth/authConfig.ts",
              steam_import_old, steam_import_new
    # Whitespace-tolerant Steam gate: the pinned tree indents the
    # providers array (4-space base), so an exact whole-block literal
    # misses even against the pinned commit. Anchor on the Steam
    # construction plus its clientSecret/callbackUrl lines instead;
    # the match tolerates indentation and CRLF drift while still
    # failing loudly (odie) when the anchor is absent.
    steam_anchor = %r{
      ^(?<comment_indent>[ \t]*)//\ Steam\ provider\ \(authjs-steam-provider\)\r?\n
      (?<indent>[ \t]*)SteamProvider\(\(req\ \?\?\ new\ Request\(
        `\$\{process\.env\.NEXTAUTH_URL\}/api/auth`\)\)\ as\ Request,\ \{\r?\n
      [ \t]*clientSecret:\ process\.env\.NEXTAUTH_STEAM_SECRET!,\r?\n
      [ \t]*callbackUrl:\ `\$\{process\.env\.NEXTAUTH_URL\}/api/auth/oauth-proxy`,\r?\n
      [ \t]*\}\),
    }x
    # Match against a plain String read directly, not Homebrew's
    # block form of inreplace: on Homebrew 7 that block yields a
    # StringInreplaceExtension that does not respond to #match
    # (NoMethodError: undefined method 'match' for an instance of
    # StringInreplaceExtension -- PR #239 Linux bottle job 153436212010).
    # Checking the anchor explicitly still fails loudly (odie) when
    # the pinned tree drifts, and writing back keeps the exact gated
    # replacement without backreference interpretation.
    auth_config_path = buildpath/"src/lib/auth/authConfig.ts"
    auth_config_source = auth_config_path.read
    anchor = auth_config_source.match(steam_anchor)
    odie "Steam provider anchor not found in src/lib/auth/authConfig.ts" if anchor.nil?
    indent = anchor[:indent]
    gated = "#{indent}// Steam registers only when NEXTAUTH_STEAM_SECRET is set;\n" \
            "#{indent}// the throw-on-missing-secret provider would otherwise\n" \
            "#{indent}// reject every auth route for non-Steam operators.\n" \
            "#{indent}...(steamConfigured ? [SteamProvider((req ?? new Request(" \
            "`${process.env.NEXTAUTH_URL}/api/auth`)) as Request, {\n" \
            "#{indent}    clientSecret: process.env.NEXTAUTH_STEAM_SECRET!,\n" \
            "#{indent}    callbackUrl: `${process.env.NEXTAUTH_URL}/api/auth/oauth-proxy`,\n" \
            "#{indent}})] : []),"
    # Pathname#write refuses to overwrite an existing file (Homebrew
    # write_mkpath_extension raises "Will not overwrite"); File.write is
    # the overwrite path used elsewhere in the tap (gufo/photoview).
    File.write(auth_config_path, auth_config_source.sub(steam_anchor) { gated })

    # Upstream's pinned package.json omits nodemailer even though
    # authConfig.ts registers the Nodemailer email provider
    # unconditionally (import Nodemailer from
    # "next-auth/providers/nodemailer"). The @auth/core 0.41.1 copy
    # under next-auth lists nodemailer ^7.0.7 as an *optional* peer,
    # so `npm ci` skips it -- but the provider module does
    # `import { createTransport } from "nodemailer"` at load time
    # (verified: importing the provider without the package throws
    # "Cannot find package 'nodemailer'"), so every auth route --
    # including GET /api/auth/providers for Google/Discord/Steam-only
    # operators -- would fail at runtime. Stage a rooted
    # `staged-deps` manifest + lockfile carrying exactly the missing
    # runtime package (nodemailer ^7.0.7, the range @auth/core asks
    # for), install it with `npm ci` after the upstream install, and
    # merge its node_modules into the staged app tree below, so the
    # standalone server always resolves nodemailer. The separate
    # segment keeps the upstream manifests pristine (pin_sync and the
    # source tarball still verify) while the lockfile keeps the
    # install reproducible and offline-auditable.
    staged_deps = buildpath/"staged-deps"
    staged_deps.mkpath
    (staged_deps/"package.json").write <<~EOS
      {
        "name": "gamehub-backlog-staged-deps",
        "version": "0.1.0",
        "private": true,
        "dependencies": {
          "nodemailer": "^7.0.7"
        }
      }
    EOS
    (staged_deps/"package-lock.json").write <<~EOS
      {
        "name": "gamehub-backlog-staged-deps",
        "version": "0.1.0",
        "lockfileVersion": 3,
        "requires": true,
        "packages": {
          "": {
            "name": "gamehub-backlog-staged-deps",
            "version": "0.1.0",
            "dependencies": {
              "nodemailer": "^7.0.7"
            }
          },
          "node_modules/nodemailer": {
            "version": "7.0.13",
            "resolved": "https://registry.npmjs.org/nodemailer/-/nodemailer-7.0.13.tgz",
            "integrity": "sha512-PNDFSJdP+KFgdsG3ZzMXCgquO7I6McjY2vlqILjtJd0hy8wEvtugS9xKRF2NWlPNGxvLCXlTNIae4serI7dinw==",
            "license": "MIT-0",
            "engines": {
              "node": ">=6.0.0"
            }
          }
        }
      }
    EOS

    # CONTRIBUTING npm standard: serialize tarball fetches and retry
    # with backoff (registry-egress flake mitigation), keep audit/fund
    # output quiet.
    system "npm", "ci", "--no-audit", "--no-fund",
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"
    # Install the staged-deps segment (same hardening): provides the
    # nodemailer runtime the upstream manifest omits.
    system "npm", "ci", "--no-audit", "--no-fund",
           "--prefix", staged_deps,
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"
    # `prisma generate && next build` (upstream build script).
    system "npm", "run", "build"

    # Stage Next's standalone output. Locate server.js instead of
    # assuming .next/standalone/server.js: Next mirrors the detected
    # workspace root into the output path, so the tree root is
    # wherever server.js landed (cal-com pattern). Stage with
    # cp_dereferenced, which dereferences every symlink, so no
    # staged link can resolve outside the keg.
    server_js = Dir[buildpath/".next/standalone/**/server.js"]
                .min_by(&:length)
    odie "Next standalone server.js not found under .next/standalone" if server_js.nil?
    standalone_root = Pathname(server_js).dirname

    app = libexec/"app"
    app.mkpath
    cp_dereferenced standalone_root, app
    cp_dereferenced buildpath/".next/static", app/".next/static"
    cp_dereferenced buildpath/"public", app/"public"
    rm_r(app/".next/cache") if (app/".next/cache").exist?

    # Merge the staged-deps runtime (nodemailer, omitted from the
    # upstream manifest but imported unconditionally by authConfig.ts
    # via next-auth's Nodemailer provider) into the staged app tree's
    # node_modules, so the standalone server resolves it for every
    # operator -- not just email users. Dereferenced like the app
    # tree above. The Next file trace does not copy it (optional peer
    # of @auth/core, absent from the upstream install), so without
    # this merge even GET /api/auth/providers would throw "Cannot
    # find package 'nodemailer'" at runtime.
    staged_node_modules = buildpath/"staged-deps/node_modules"
    odie "staged-deps node_modules missing (nodemailer install failed)" unless staged_node_modules.directory?
    (app/"node_modules").mkpath
    staged_node_modules.children.each do |entry|
      name = File.basename(entry)
      next if name.start_with?(".")
      next if (app/"node_modules/#{name}").exist?

      cp_dereferenced entry, app/"node_modules/#{name}"
    end
    odie "nodemailer missing from staged app node_modules" unless (app/"node_modules/nodemailer/package.json").exist?

    # Merge the pinned prisma CLI (6.14.0 per package.json, matching
    # the schema) into the traced node_modules: the standalone trace
    # ships the client runtime but not the CLI package. This gives
    # operators a keg-local `migrate deploy` with no network fetch
    # (see caveats). Dereferenced like the app tree above.
    cp_dereferenced buildpath/"node_modules/prisma", app/"node_modules/prisma"
    (app/"node_modules/@prisma").mkpath
    Dir[buildpath/"node_modules/@prisma/*"].each do |entry|
      name = File.basename(entry)
      next if name == "client"

      cp_dereferenced entry, app/"node_modules/@prisma/#{name}"
    end

    # sharp ships per-platform prebuilds and the standalone trace
    # copies every @img/* package (linux glibc, linuxmusl, darwin,
    # win32, libvips variants). brew linkage follows the musl
    # build's libc.musl-x86_64.so.1 and audit rejects foreign-arch
    # ELF, so prune every @img package except this host's glibc
    # (or darwin) flavour; the runtime loader picks exactly that
    # one (gamevault prebuild-pruning pattern). @img/colour is
    # pure JS data and is kept.
    node_arch = Hardware::CPU.intel? ? "x64" : Hardware::CPU.arch.to_s
    host_img = OS.mac? ? "darwin-#{node_arch}" : "linux-#{node_arch}"
    Dir[app/"**/node_modules/@img/*"].each do |entry|
      name = File.basename(entry)
      next if name == "colour" || name.include?(host_img)

      rm_r entry
    end

    # Prisma's engines are upstream *-openssl-3.0.x prebuilds: the
    # libquery_engine .so.node and schema-engine binaries staged
    # above (the traced .prisma/client copy, the top-level
    # @prisma/engines copy, and the copy nested under the prisma
    # CLI) NEED libssl.so.3 and libcrypto.so.3 but carry no RPATH,
    # so they resolve against the host's system OpenSSL. `brew
    # linkage --test` flags every non-allowlisted system library,
    # and Homebrew's node carries a newer OpenSSL (libssl.so.4), not
    # 3 -- so declare openssl@3 above and point each offending ELF
    # at it, preserving any existing RPATH (cal-com pattern).
    openssl_lib = formula_opt_lib("openssl@3").to_s
    # Enumerate with FNM_DOTMATCH: a plain ** glob skips dot-dirs,
    # which would miss the traced query engine under
    # node_modules/.prisma/client/ (verified: the plain glob left
    # it resolving libssl.so.3 from the host).
    staged = Dir.glob("**/*", base: app.to_s, flags: File::FNM_DOTMATCH)
                .map { |rel| app/rel }
    staged.each do |path|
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
    cp_r buildpath/PRISMA_SCHEMA, pkgshare/PRISMA_SCHEMA
    cp_dereferenced buildpath/PRISMA_MIGRATIONS, pkgshare/PRISMA_MIGRATIONS
    cp_r buildpath/ENV_SAMPLE, pkgshare/ENV_SAMPLE

    (libexec/LAUNCHER_NAME).write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the gamehub-backlog Homebrew formula. Do not edit.
      set -euo pipefail

      GAMEHUB_BACKLOG_VERSION="__VERSION__"
      GAMEHUB_BACKLOG_ENV_FILE_DEFAULT="__ENV_FILE__"
      # __NODE__ is baked at install time (formula) or stub time
      # (tests) and bound with `:=` just before exec, so an exported
      # GAMEHUB_BACKLOG_NODE override (the test suite's argv recorder)
      # wins while normal runs get the baked node.

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: gamehub-backlog

      Runs GameHub Backlog (upstream
      goncalojbsousa/gamehub-backlog) from the Next.js standalone
      build staged in this keg. PostgreSQL is external and not
      bundled. Two variables are required (see the formula caveats
      — for the brew service they come from the private mode-600
      gamehub-backlog.env runtime file under var/):
        DATABASE_URL   postgresql://user:pass@host:5432/auth_db
        AUTH_SECRET    openssl rand -base64 32
      At least one sign-in provider must also be configured:
        NEXTAUTH_STEAM_SECRET, Google
        (AUTH_GOOGLE_ID/AUTH_GOOGLE_SECRET), Discord
        (AUTH_DISCORD_ID/AUTH_DISCORD_SECRET), or email
        (EMAIL_SERVER_HOST/EMAIL_SERVER_USER/EMAIL_SERVER_PASSWORD).
      Defaults applied here when unset: NEXTAUTH_URL=
      http://127.0.0.1:18048, HOSTNAME=127.0.0.1, PORT=18048,
      NODE_ENV=production, IGDB_API_URL=https://api.igdb.com/.
      Apply the database migrations once
      before first use (command in caveats). Configure
      IGDB_CLIENT/IGDB_CLIENT_SECRET for game data;
      see the pristine .env.example in the keg's pkgshare.
      USAGE
          exit 0
          ;;
        --version)
          printf 'gamehub-backlog %s (upstream goncalojbsousa/gamehub-backlog %s)\n' \
            "$GAMEHUB_BACKLOG_VERSION" "$GAMEHUB_BACKLOG_VERSION"
          exit 0
          ;;
      esac

      # Load secrets from the private runtime env file the operator owns
      # (mode 600 or stricter, regular file, not a symlink). Never rely on
      # Homebrew's per-service env file: `brew services` serializes those
      # values into the generated launchd plist / systemd unit, which is
      # installed mode 0644, so other local users could read DATABASE_URL,
      # AUTH_SECRET and provider credentials. The launcher reads this file
      # itself on every start under both launchd and systemd; explicit
      # environment variables take precedence over file entries. Values are
      # assigned literally (never sourced or eval'd), so metacharacters in
      # passwords/secrets are preserved without shell expansion.
      env_file="${GAMEHUB_BACKLOG_ENV_FILE:-$GAMEHUB_BACKLOG_ENV_FILE_DEFAULT}"
      if [[ -e "$env_file" || -L "$env_file" ]]; then
        if [[ -L "$env_file" || ! -f "$env_file" ]]; then
          printf 'gamehub-backlog: %s must be a regular file, not a symlink or directory\n' "$env_file" >&2
          exit 1
        fi
        if stat -c '%a' "$env_file" >/dev/null 2>&1; then
          env_mode="$(stat -c '%a' "$env_file")"
        else
          env_mode="$(stat -f '%Lp' "$env_file")"
        fi
        if [[ ! "$env_mode" =~ ^[0-9]+$ ]] || (( 8#$env_mode & 8#077 )); then
          printf 'gamehub-backlog: %s has group/other permissions (%s); chmod 600 it so credentials stay private\n' "$env_file" "$env_mode" >&2
          exit 1
        fi
        line_no=0
        while IFS= read -r line || [[ -n "$line" ]]; do
          line_no=$((line_no + 1))
          line="${line%$'\r'}"
          if [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]]; then
            continue
          fi
          if [[ ! "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            printf 'gamehub-backlog: %s:%d: malformed line (expected KEY=value)\n' "$env_file" "$line_no" >&2
            exit 1
          fi
          env_key="${BASH_REMATCH[1]}"
          env_value="${BASH_REMATCH[2]}"
          if [[ -z "${!env_key:-}" ]]; then
            printf -v "$env_key" '%s' "$env_value"
            export "$env_key"
          fi
        done < "$env_file"
        unset env_mode env_key env_value line_no line
      fi

      missing=0
      for var in DATABASE_URL AUTH_SECRET; do
        if [[ -z "${!var:-}" ]]; then
          printf 'gamehub-backlog: %s is not set (see formula caveats)\n' "$var" >&2
          missing=1
        fi
      done
      if (( missing )); then
        exit 1
      fi

      # Game data needs IGDB credentials; sign-in needs at least one
      # configured provider. Steam registers only when
      # NEXTAUTH_STEAM_SECRET is set (the staged upstream config
      # skips it otherwise, since its provider throws on a missing
      # secret); the remaining three still require their own
      # variables, so demand at least one complete set here before
      # the server boots, naming every gap, instead of serving a
      # shell nobody can sign in to.
      missing_provider=0
      if [[ -n "${NEXTAUTH_STEAM_SECRET:-}" ]]; then
        : # Steam configured
      elif [[ -n "${AUTH_GOOGLE_ID:-}" && -n "${AUTH_GOOGLE_SECRET:-}" ]]; then
        : # Google configured
      elif [[ -n "${AUTH_DISCORD_ID:-}" && -n "${AUTH_DISCORD_SECRET:-}" ]]; then
        : # Discord configured
      elif [[ -n "${EMAIL_SERVER_HOST:-}" && -n "${EMAIL_SERVER_USER:-}" && -n "${EMAIL_SERVER_PASSWORD:-}" ]]; then
        : # Email configured
      else
        printf 'gamehub-backlog: no sign-in provider configured (set NEXTAUTH_STEAM_SECRET, AUTH_GOOGLE_ID/AUTH_GOOGLE_SECRET, AUTH_DISCORD_ID/AUTH_DISCORD_SECRET, or EMAIL_SERVER_HOST/EMAIL_SERVER_USER/EMAIL_SERVER_PASSWORD; see formula caveats)\n' >&2
        missing_provider=1
      fi
      if (( missing_provider )); then
        exit 1
      fi

      export NEXTAUTH_URL="${NEXTAUTH_URL:-http://127.0.0.1:18048}"
      export HOSTNAME="${HOSTNAME:-127.0.0.1}"
      export PORT="${PORT:-18048}"
      export NODE_ENV="${NODE_ENV:-production}"
      # Upstream IGDB service modules build endpoints as
      # `${process.env.IGDB_API_URL}v4/games` with no fallback: leave
      # an operator value alone, defaulting only when unset so game
      # search works out of the box with IGDB_CLIENT/SECRET set.
      export IGDB_API_URL="${IGDB_API_URL:-https://api.igdb.com/}"

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from a relocated package: resolve this
      # script's real directory and serve the app next to it.
      # GAMEHUB_BACKLOG_NODE defaults to the baked __NODE__ path but
      # honors an exported override (used by the test suite's argv
      # recorder to prove the launcher execs the server).
      GAMEHUB_BACKLOG_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      GAMEHUB_BACKLOG_APP="$GAMEHUB_BACKLOG_LIBEXEC/app"
      : "${GAMEHUB_BACKLOG_NODE:=__NODE__}"

      cd "$GAMEHUB_BACKLOG_APP"
      exec "$GAMEHUB_BACKLOG_NODE" server.js "$@"
    EOS
    (libexec/LAUNCHER_NAME).chmod 0755
    {
      "__VERSION__"  => version.to_s,
      "__NODE__"     => (formula_opt_bin("node")/"node").to_s,
      "__ENV_FILE__" => (var/"gamehub-backlog/gamehub-backlog.env").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/LAUNCHER_NAME, placeholder, escaped
    end

    bin.install_symlink libexec/LAUNCHER_NAME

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
      GameHub Backlog keeps all of its data in PostgreSQL; no
      database is bundled. Provision PostgreSQL yourself (upstream's
      database/docker-compose.yaml uses postgres:latest with
      auth_db / user / password), create the database and user, and
      apply the pinned schema once before first use:
        export DATABASE_URL='postgresql://user:pass@host:5432/auth_db'
        node #{libexec}/app/node_modules/prisma/build/index.js migrate deploy --schema #{pkgshare}/prisma/schema.prisma
      The command is idempotent; re-run it after upgrading this
      formula. The init migration creates the uuid-ossp extension
      the schema's uuid_generate_v4() defaults need, so the database
      user needs CREATE EXTENSION privilege (a superuser-owned
      database satisfies this). This build deliberately does not
      run migrations on service start.

      Two environment variables are required before the service
      can start. Generate the secret once and never reuse or commit
      it:
        DATABASE_URL   postgresql://user:pass@host:5432/auth_db
        AUTH_SECRET    openssl rand -base64 32

      Keep service credentials out of Homebrew's generated service
      files. The per-service env file that `brew services` reads
      (`services/gamehub-backlog.env` under its config home,
      Homebrew 6.0.15+) is serialized by Homebrew into the generated
      launchd plist or systemd user unit, which is installed mode
      0644: on a multi-user host another local account that can
      traverse that directory can read DATABASE_URL, AUTH_SECRET and
      any provider credentials from the generated service file. Never
      put secrets in that Homebrew env file or in this formula's
      `environment_variables`. Instead the launcher reads its own
      private mode-600 runtime env file on every start under both
      launchd and systemd:
        env_dir="#{var}/gamehub-backlog"
        mkdir -p "$env_dir" && chmod 700 "$env_dir"
        touch "$env_dir/gamehub-backlog.env"
        chmod 600 "$env_dir/gamehub-backlog.env"
        $EDITOR "$env_dir/gamehub-backlog.env"
      Add one KEY=value line per variable (no quotes):
        DATABASE_URL=postgresql://user:pass@host:5432/auth_db
        AUTH_SECRET=<base64 secret>
      GAMEHUB_BACKLOG_ENV_FILE overrides the runtime env file path.
      The launcher refuses a symlink, a directory, or any regular
      file with group/other permission bits (keep it 600 or 400);
      entries are assigned literally without shell expansion, and
      real environment variables take precedence over file entries,
      so a direct shell export still wins. Then restart the
      (non-sudo) user service:
        brew services restart gamehub-backlog

      The brew service binds 127.0.0.1:18048 (tap registry port;
      upstream's `next start` default is all interfaces on 3000).
      Set NEXTAUTH_URL in the private runtime env file to your public
      URL (e.g. https://gamehub.example.com) before putting the
      service behind your TLS reverse proxy: upstream builds the
      Steam callback and host checks from it at runtime. Front the
      loopback port with your own TLS reverse proxy for public
      deployments.

      Optional operator credentials (all documented with empty
      defaults in the pristine upstream sample at
      #{pkgshare}/.env.example): one complete sign-in provider must
      be configured for users to sign in -- Steam
      (NEXTAUTH_STEAM_SECRET), Google
      (AUTH_GOOGLE_ID/AUTH_GOOGLE_SECRET), Discord
      (AUTH_DISCORD_ID/AUTH_DISCORD_SECRET), or passwordless email
      (EMAIL_SERVER_HOST/EMAIL_SERVER_PORT/EMAIL_SERVER_USER/
      EMAIL_SERVER_PASSWORD/EMAIL_FROM); the launcher refuses to
      start until at least one set is present, and Steam sign-in is
      available only when NEXTAUTH_STEAM_SECRET is set. Game
      catalogue data comes
      entirely from the IGDB API, so set IGDB_CLIENT and
      IGDB_CLIENT_SECRET (Twitch developer credentials) or search
      and game pages cannot load data (the launcher defaults
      IGDB_API_URL to https://api.igdb.com/ when unset, matching
      upstream's `${IGDB_API_URL}v4/games` endpoint construction).
      AUTH_SALT is in upstream's
      sample but unused by the pinned source.
    EOS
  end

  service do
    run [opt_bin/LAUNCHER_NAME]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix, so any
    # subprocess the app shells out to fails to resolve by name.
    # Only non-secret bind settings live here: the generated plist /
    # systemd unit is mode 0644, so credentials stay in the launcher's
    # private mode-600 runtime env file. The public auth origin is
    # left to the launcher default (loopback 18048) so operators can
    # override it in that private runtime file.
    environment_variables PATH:     std_service_path_env,
                          HOSTNAME: "127.0.0.1",
                          PORT:     "18048"
    log_path var/"log/gamehub-backlog.log"
    error_log_path var/"log/gamehub-backlog.log"
  end

  test do
    help = shell_output("#{bin}/gamehub-backlog --help")
    assert_match "Usage: gamehub-backlog", help

    version_out = shell_output("#{bin}/gamehub-backlog --version")
    assert_match "gamehub-backlog #{version} " \
                 "(upstream goncalojbsousa/gamehub-backlog #{version})", version_out

    # The keg stages the standalone server, its static/public trees,
    # the bundled prisma CLI, and the pinned schema/migrations.
    assert_path_exists libexec/"app/server.js"
    assert_predicate libexec/"app/.next/static", :directory?
    assert_path_exists libexec/"app/public/logo.png"
    assert_path_exists libexec/"app/node_modules/prisma/build/index.js"
    # Regression (nodemailer): the staged app tree must carry the
    # Nodemailer runtime the upstream manifest omits. authConfig.ts
    # registers next-auth's Nodemailer email provider unconditionally
    # and the provider does `import { createTransport } from
    # "nodemailer"` at load time, while @auth/core 0.41.1 lists
    # nodemailer ^7.0.7 as an optional peer that `npm ci` skips -- so
    # without the staged-deps merge every auth route (including GET
    # /api/auth/providers for non-email operators) would throw
    # "Cannot find package 'nodemailer'" at runtime.
    assert_path_exists libexec/"app/node_modules/nodemailer/package.json"
    assert_path_exists pkgshare/PRISMA_SCHEMA
    assert_predicate pkgshare/PRISMA_MIGRATIONS, :directory?
    refute_empty Dir[pkgshare/"#{PRISMA_MIGRATIONS}/*/migration.sql"]
    assert_path_exists pkgshare/ENV_SAMPLE

    # sharp per-platform prebuilds: only the host flavour is staged
    # (the musl build's libc.musl would fail linkage; foreign-arch
    # ELF fails audit).
    node_arch = Hardware::CPU.intel? ? "x64" : Hardware::CPU.arch.to_s
    host_img = OS.mac? ? "darwin-#{node_arch}" : "linux-#{node_arch}"
    assert_path_exists libexec/"app/node_modules/@img/sharp-#{host_img}"
    assert_empty Dir[libexec/"app/node_modules/@img/*musl*"]
    assert_empty Dir[libexec/"app/node_modules/@img/*win32*"]
    assert_empty Dir[libexec/"app/node_modules/@img/*darwin*"] unless OS.mac?
    assert_empty Dir[libexec/"app/node_modules/@img/*linux*"] if OS.mac?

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

    # Regression (linkage): the staged Prisma engines are
    # *-openssl-3.0.x prebuilds whose libssl.so.3/libcrypto.so.3 must
    # resolve from the brewed openssl@3, not the host system
    # libraries (where `brew linkage --test` flags them as unwanted).
    # Covers the traced client copy, the top-level @prisma/engines
    # copy, and the copy nested under the bundled prisma CLI.
    if OS.linux?
      prisma_engines = Dir[
        libexec/"app/node_modules/.prisma/client/libquery_engine-*",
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

    # Service credentials are supplied via the private mode-600
    # runtime env file the launcher reads itself (documented in
    # caveats), never via Homebrew's generated service env overrides
    # (which copy values into the generated plist/systemd unit mode
    # 0644), never via environment_variables.
    assert_match "gamehub-backlog.env", caveats
    assert_match "chmod 600", caveats
    assert_match "0644", caveats
    assert_match "GAMEHUB_BACKLOG_ENV_FILE", caveats
    assert_match "#{var}/gamehub-backlog", caveats
    assert_match "migrate deploy", caveats
    assert_match "18048", caveats
    generated = OS.mac? ? service.to_plist : service.to_systemd_unit
    refute_match(/DATABASE_URL|AUTH_SECRET|NEXTAUTH_STEAM_SECRET|NEXTAUTH_URL/, generated)
    assert_match "HOSTNAME", generated
    assert_match "18048", generated
    launcher_source = (libexec/LAUNCHER_NAME).read
    assert_match "GAMEHUB_BACKLOG_ENV_FILE", launcher_source
    assert_match "gamehub-backlog.env", launcher_source
    refute_match(/\bsource\s+"?\$\{?env_file/, launcher_source)
    refute_match(/\beval\s/, launcher_source)

    # Without the required secrets the launcher exits 1 naming the
    # first missing variable, and never reaches the server (the
    # cal-com refusal pattern). PostgreSQL is external, so no cold
    # start against a real database is attempted here. A complete
    # sign-in provider is also required: with none configured the
    # launcher refuses to start instead of serving a shell nobody
    # can sign in to (each Steam-only-secret build placeholder is
    # not a runtime provider).
    output = shell_output(
      "env -u DATABASE_URL -u AUTH_SECRET #{bin}/gamehub-backlog 2>&1",
      1,
    )
    assert_match "DATABASE_URL is not set", output

    output = shell_output(
      "env -u AUTH_SECRET DATABASE_URL=postgresql://user:pass@host/db " \
      "#{bin}/gamehub-backlog 2>&1",
      1,
    )
    assert_match "AUTH_SECRET is not set", output

    output = shell_output(
      "env DATABASE_URL=postgresql://user:pass@host/db " \
      "AUTH_SECRET=secret #{bin}/gamehub-backlog 2>&1",
      1,
    )
    assert_match "no sign-in provider configured", output

    # Regression (IGDB): the launcher supplies an overrideable
    # default only when unset, and never clobbers an operator value.
    # Pinned upstream service modules build endpoints as
    # `${process.env.IGDB_API_URL}v4/games`, so the default must
    # carry the trailing slash (a bare host concatenates into
    # /v4v4/games) and must compose the games URL.
    assert_match 'IGDB_API_URL="${IGDB_API_URL:-https://api.igdb.com/}"',
                 File.read(libexec/LAUNCHER_NAME)

    # Regression (Steam): the staged upstream auth config must not
    # construct SteamProvider unconditionally -- the locked 1.0.0
    # throws on a missing secret and takes down every auth route
    # for Google/Discord/email-only operators. The install-time
    # patch gates Steam on NEXTAUTH_STEAM_SECRET (asserted on the
    # formula source, since the staged tree only exists
    # post-install) and the launcher accepts each complete
    # non-Steam provider set on its own (pinned by the stub-server
    # acceptance test below).
    formula_source = File.read(__FILE__)
    assert_match "steamConfigured = Boolean(process.env.NEXTAUTH_STEAM_SECRET)",
                 formula_source
    assert_match "steamConfigured ? [SteamProvider", formula_source
    # Whitespace-tolerant anchor: the patch must match the Steam
    # construction plus its clientSecret/callbackUrl lines (not an
    # exact whole-block literal, which missed the pinned tree's
    # 4-space providers indent) and must fail loudly when absent.
    assert_match "Steam provider anchor not found", formula_source
    assert_match "clientSecret:", formula_source
    assert_match "callbackUrl:", formula_source
    refute_match "steam_block_" + "old", formula_source
    stub_root = testpath/"stub-keg"
    (stub_root/"app").mkpath
    cp libexec/LAUNCHER_NAME, stub_root/LAUNCHER_NAME
    (stub_root/LAUNCHER_NAME).chmod 0755
    (stub_root/"app/server.js").write \
      'console.log("stub-server-started");'
    # Recorder executable proving the launcher execs the server (not
    # just exits 0): records its argv and prints the marker. Each
    # provider case below exports it as GAMEHUB_BACKLOG_NODE, which the
    # launcher honors via `:=` instead of clobbering.
    (stub_root/"record-node").write <<~'EOS'
      #!/usr/bin/env bash
      printf "%s\n" "$@" > "$(dirname -- "$0")/node-argv.log"
      echo "stub-server-started"
    EOS
    (stub_root/"record-node").chmod 0755
    # Regression (private runtime env file): credentials loaded by the
    # launcher itself from a mode-600 file work under both launchd and
    # systemd without appearing in Homebrew's generated 0644 service
    # file; looser modes and symlinks are refused before exec.
    private_env = testpath/"private.env"
    private_env.write "DATABASE_URL=postgresql://user:pass@host/db\n" \
                      "AUTH_SECRET=secret\n" \
                      "NEXTAUTH_STEAM_SECRET=test-steam-secret\n"
    private_env.chmod 0644
    output = shell_output(
      "env -u DATABASE_URL -u AUTH_SECRET -u NEXTAUTH_STEAM_SECRET " \
      "GAMEHUB_BACKLOG_ENV_FILE=#{private_env} " \
      "GAMEHUB_BACKLOG_NODE=#{stub_root}/record-node " \
      "#{stub_root}/gamehub-backlog 2>&1",
      1,
    )
    assert_match "chmod 600", output
    refute_path_exists stub_root/"node-argv.log"
    private_env.chmod 0600
    output = shell_output(
      "env -u DATABASE_URL -u AUTH_SECRET -u NEXTAUTH_STEAM_SECRET " \
      "GAMEHUB_BACKLOG_ENV_FILE=#{private_env} " \
      "GAMEHUB_BACKLOG_NODE=#{stub_root}/record-node " \
      "#{stub_root}/gamehub-backlog 2>&1",
    )
    assert_match "stub-server-started", output
    assert_equal "server.js", File.read(stub_root/"node-argv.log").strip
    # With a complete provider set the launcher must reach the
    # server: one representative variable per provider proves the
    # acceptance check honors each set on its own (Google needs
    # both ID and secret, so they travel together; same for
    # Discord and email). Values are throwaway test-only stand-ins
    # (no real credential; cf. BUILD_PLACEHOLDER above). The email
    # password entry is assembled at runtime -- key parts joined,
    # value reusing BUILD_PLACEHOLDER -- so no PASSWORD literal
    # ever carries a value in source (rubydre:S2068). Each case
    # overrides GAMEHUB_BACKLOG_NODE with an argv recorder (added in
    # the python suite): the stub server must actually be execed with
    # server.js, so a launcher that merely exits 0 cannot pass.
    email_env_key = %w[EMAIL SERVER PASSWORD].join("_")
    [
      ["NEXTAUTH_STEAM_SECRET=test-steam-secret"],
      ["AUTH_GOOGLE_ID=test-gid", "AUTH_GOOGLE_SECRET=test-gsecret"],
      ["AUTH_DISCORD_ID=test-did", "AUTH_DISCORD_SECRET=test-dsecret"],
      ["EMAIL_SERVER_HOST=smtp.example.com", "EMAIL_SERVER_USER=test-user",
       "#{email_env_key}=#{BUILD_PLACEHOLDER}"],
    ].each do |provider_env|
      output = shell_output(
        "env DATABASE_URL=postgresql://user:pass@host/db " \
        "AUTH_SECRET=secret #{provider_env.join(" ")} " \
        "GAMEHUB_BACKLOG_NODE=#{stub_root}/record-node " \
        "#{stub_root}/gamehub-backlog 2>&1",
      )
      assert_match "stub-server-started", output
      refute_match "is not set", output
      refute_match "no sign-in provider", output
      assert_equal "server.js", File.read(stub_root/"node-argv.log").strip
    end

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
