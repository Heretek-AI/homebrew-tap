class InboxZero < Formula
  desc "AI email assistant for Gmail and Outlook (Inbox Zero)"
  homepage "https://github.com/elie222/inbox-zero"
  url "https://github.com/elie222/inbox-zero/archive/refs/tags/desktop-v0.1.32.tar.gz"
  sha256 "60b2b9d541fcce51c5cdd86854492444bbbf696cb56728244c7e97d6091327d1"
  license all_of: ["AGPL-3.0-only", :cannot_represent]

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned v2.30.0 tarball:
  # buildable from source, not Docker-only. Upstream's canonical
  # distribution is the Docker image (docker/Dockerfile.prod) whose
  # builder stage runs `pnpm install --no-frozen-lockfile
  # --prefer-offline --shamefully-hoist` in the pnpm workspace
  # (engines node 24.x, packageManager pnpm@11.0.9), runs
  # `npx prisma generate --schema=apps/web/prisma/schema.prisma`,
  # then `pnpm exec next build` in apps/web with DOCKER_BUILD=true
  # (next.config.ts only emits standalone output then) and dummy
  # build env values. This formula mirrors that builder stage in
  # the Homebrew builddir instead of repacking the container image.
  # The runner stage copies the standalone tree plus .next/static,
  # public/ and prisma/, installs prisma@7.3.0 globally for the
  # `migrate deploy` in docker/scripts/migrate.sh, and starts the
  # server through docker/scripts/start.sh, which first swaps the
  # NEXT_PUBLIC_* build placeholders for runtime values
  # (replace-next-public-placeholders.sh). The launcher below
  # performs that same placeholder swap; no other runner script is
  # bundled. The BullMQ worker (apps/worker, compose `worker`
  # profile) and the compose `cron` curl loops are NOT bundled:
  # the default queue backend is `internal` (web self-dispatch over
  # INTERNAL_API_URL, no worker needed) and the cron endpoints are
  # documented in caveats for an operator scheduler. The pinned
  # lockfile is unchanged by the upstream --no-frozen-lockfile
  # install, so --frozen-lockfile is used for reproducibility.
  #
  # PostgreSQL is external and not bundled: DATABASE_URL (and
  # DIRECT_URL, defaulted to it) must point at an operator
  # database, and an external Redis is optional (see caveats).
  # Prisma 7's client is the TypeScript generator (@prisma/adapter-pg,
  # pure-JS `pg` driver), so no database engine binary is traced
  # into the standalone tree; the only ELFs it carries are sharp's
  # prebuilt .node addon and libvips, which link only system
  # libraries and resolve libvips through their baked $ORIGIN
  # RPATHs. Migrations are applied with a keg-local Prisma CLI
  # staged under libexec/prisma-cli (npm install of the version
  # pinned in apps/web/package.json, mirroring the runner stage's
  # global install), whose schema-engine needs libssl.so.3 --
  # declared as openssl@3 and pointed at it below, cal-com style.
  #
  # License: the root LICENSE is AGPLv3 plus additional terms
  # (commercial monetisation of the software itself needs upstream
  # permission; organisations with five or more business users need
  # an enterprise licence; personal/educational/research and
  # small-organisation use is exempted), and apps/web/ee/ (billing
  # routes the web app imports) sits under a separate Commercial
  # License requiring a subscription for production use. That mix
  # has no SPDX expression, hence :cannot_represent alongside
  # AGPL-3.0-only above (same posture as cal-com). Read the
  # upstream terms before business/commercial use; the caveats
  # summarise them honestly.
  depends_on "patchelf" => :build
  depends_on "pnpm" => :build
  depends_on "node"
  depends_on "openssl@3"

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # pnpm store must stay sandbox-local (same pattern as
    # mermaid-live-editor/openregex).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # Lifecycle/postinstall scripts resolve `node` from PATH, so
    # put the brewed node's bin first (harmless while it is linked
    # into the prefix).
    ENV.prepend_path "PATH", (formula_opt_bin("node")/"node").dirname

    # pnpm must never prompt to purge modules in the non-TTY build
    # (upstream's Dockerfile sets the same CI=true for this).
    ENV["CI"] = "true"

    system "pnpm", "install", "--frozen-lockfile",
           "--prefer-offline", "--shamefully-hoist"

    # Build-time environment exactly as the Dockerfile builder
    # stage sets it (dummy values; the Next build does not connect
    # to any service). NEXT_PUBLIC_* values are build placeholders
    # that the launcher rewrites to runtime values on first start,
    # mirroring docker/scripts/replace-next-public-placeholders.sh.
    ENV["NODE_ENV"] = "production"
    ENV["NODE_OPTIONS"] = "--max_old_space_size=4096"
    ENV["DOCKER_BUILD"] = "true"
    ENV["NEXT_TELEMETRY_DISABLED"] = "1"
    ENV["NEXT_PUBLIC_BASE_URL"] = "http://NEXT_PUBLIC_BASE_URL_PLACEHOLDER"
    %w[
      BYPASS_PREMIUM_CHECKS
      EMAIL_SEND_ENABLED
      SELF_HOSTED_LOGIN_FOOTER_TEXT
      CLEANER_ENABLED
      AUTO_DRAFT_DISABLED
      MEETING_BRIEFS_ENABLED
      INTEGRATIONS_ENABLED
      DIGEST_ENABLED
      WEBHOOK_ACTION_ENABLED
      AI_MODEL_SETTINGS_DISABLED
    ].each do |suffix|
      ENV["NEXT_PUBLIC_#{suffix}"] = "NEXT_PUBLIC_#{suffix}_PLACEHOLDER"
    end
    ENV["DATABASE_URL"] = "postgresql://dummy:dummy@dummy:5432/dummy?schema=public"
    ENV["DIRECT_URL"] = "postgresql://dummy:dummy@dummy:5432/dummy?schema=public"
    ENV["AUTH_SECRET"] = "dummy_secret_for_build_only_32chars!"
    ENV["BETTER_AUTH_SECRET"] = "dummy_secret_for_build_only_32chars!"
    ENV["GOOGLE_CLIENT_ID"] = "dummy_id_for_build_only"
    ENV["GOOGLE_CLIENT_SECRET"] = "dummy_secret_for_build_only"
    ENV["EMAIL_ENCRYPT_SECRET"] = "dummy_encrypt_secret_for_build_only"
    ENV["EMAIL_ENCRYPT_SALT"] = "dummy_encrypt_salt_for_build_only"
    ENV["GOOGLE_PUBSUB_TOPIC_NAME"] = "dummy_topic_for_build_only"
    ENV["GOOGLE_PUBSUB_VERIFICATION_TOKEN"] = "dummy_pubsub_token_for_build"
    ENV["DEFAULT_LLM_PROVIDER"] = "anthropic"
    ENV["INTERNAL_API_KEY"] = "dummy_apikey_for_build_only"
    ENV["API_KEY_SALT"] = "dummy_salt_for_build_only"
    ENV["UPSTASH_REDIS_URL"] = "http://dummy-redis-for-build:6379"
    ENV["UPSTASH_REDIS_TOKEN"] = "dummy_redis_token_for_build"
    ENV["REDIS_URL"] = "redis://dummy:dummy@dummy:6379"
    ENV["QSTASH_TOKEN"] = "dummy_qstash_token_for_build"
    ENV["QSTASH_CURRENT_SIGNING_KEY"] = "dummy_qstash_curr_key_for_build"
    ENV["QSTASH_NEXT_SIGNING_KEY"] = "dummy_qstash_next_key_for_build"

    system "node", buildpath/"node_modules/prisma/build/index.js",
           "generate", "--schema=apps/web/prisma/schema.prisma"
    # Invoke the workspace-hoisted next binary directly from
    # apps/web (the Dockerfile's `pnpm exec next build`): a bare
    # `next` resolved through PATH can hit an unrelated formula's
    # binary of the same name.
    Dir.chdir buildpath/"apps/web" do
      system buildpath/"node_modules/.bin/next", "build"
    end

    # Stage Next's standalone output exactly as the Dockerfile
    # runner stage copies it: the standalone tree, .next/static,
    # public/ and prisma/. Locate server.js instead of assuming
    # the tree root (Turbopack mirrors the workspace root into the
    # output path). Symlinks are preserved like the Docker COPY:
    # the traced tree's links are relative and resolve inside the
    # staged layout.
    server_js = Dir[buildpath/"apps/web/.next/standalone/**/apps/web/server.js"]
                .min_by(&:length)
    odie "Next standalone server.js not found under apps/web/.next/standalone" if server_js.nil?
    standalone_root = Pathname(server_js).dirname.parent.parent

    app = libexec/"app"
    app.mkpath
    cp_preserving_links(standalone_root, app)
    cp_preserving_links(buildpath/"apps/web/.next/static", app/"apps/web/.next/static")
    cp_preserving_links(buildpath/"apps/web/public", app/"apps/web/public")
    cp_preserving_links(buildpath/"apps/web/prisma", app/"apps/web/prisma")
    rm_r(app/"apps/web/.next/cache") if (app/"apps/web/.next/cache").exist?

    # The traced tree carries a handful of dangling .pnpm symlinks
    # (express-era deps whose targets were not traced; the upstream
    # image ships them broken too and the server never loads them).
    # Drop dangling links so no staged link can dangle in the keg
    # or escape it.
    Dir[app/"**/*"].each do |path|
      rm(path) if File.symlink?(path) && !File.exist?(path)
    end

    # Keg-local Prisma CLI for the one-time `migrate deploy`
    # documented in caveats, mirroring the runner stage's global
    # prisma install but pinned to the version in
    # apps/web/package.json (the version that matches the pinned
    # schema) and staged with its full dependency tree so the
    # command needs no network fetch at runtime.
    prisma_version = JSON.parse((buildpath/"apps/web/package.json").read)
                         .dig("dependencies", "prisma")
    odie "pinned prisma version missing from apps/web/package.json" if prisma_version.nil?

    # Local-style install (std_npm_args with a custom prefix would
    # pack this formula's own monorepo instead of the prisma
    # package). ignore_scripts: false -- the prisma package's
    # postinstall downloads the schema-engine binary the migrate
    # command needs.
    (libexec/"prisma-cli").mkpath
    Dir.chdir libexec/"prisma-cli" do
      system "npm", "install",
             *std_npm_args(prefix: false, ignore_scripts: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000",
             "prisma@#{prisma_version}", "--no-audit", "--no-fund"
    end

    # The staged schema-engine is an upstream *-openssl-3.0.x
    # prebuild that NEEDs libssl.so.3/libcrypto.so.3 but carries no
    # RPATH, so it would resolve against host system libraries
    # (where `brew linkage --test` flags them as unwanted). Point
    # it at the brewed openssl@3, preserving any existing RPATH
    # (cal-com pattern).
    openssl_lib = formula_opt_lib("openssl@3").to_s
    Dir[libexec/"prisma-cli/**/*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read("patchelf", "--print-needed", path)
      next unless needed.match?(/^lib(?:ssl|crypto)\.so\.3$/)

      system "patchelf", "--add-rpath", openssl_lib, path
    end

    # Pinned Prisma schema + migrations and a relocation-safe
    # migrate config for the documented one-time command, plus
    # upstream's .env.example as the operator reference for the
    # full env surface. The config resolves its schema/migrations
    # relative to its own location, so the same file works in the
    # keg (share/inbox-zero/) and in a standalone package.
    cp_preserving_links(buildpath/"apps/web/prisma", pkgshare/"prisma")
    cp_r buildpath/"apps/web/.env.example", pkgshare/".env.example"
    (pkgshare/"prisma.config.ts").write <<~TS
      import path from "node:path";
      import { fileURLToPath } from "node:url";
      import { defineConfig } from "prisma/config";

      const here = path.dirname(fileURLToPath(import.meta.url));
      const migrationUrl =
        process.env.PREVIEW_DATABASE_URL_UNPOOLED ||
        process.env.DIRECT_URL ||
        process.env.DATABASE_URL;

      export default defineConfig({
        schema: path.join(here, "prisma/schema.prisma"),
        datasource: { url: migrationUrl },
        migrations: { path: path.join(here, "prisma/migrations") },
      });
    TS

    (libexec/"inbox-zero").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the inbox-zero Homebrew formula. Do not edit.
      set -euo pipefail

      INBOX_ZERO_VERSION="__VERSION__"
      INBOX_ZERO_NODE="__NODE__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: inbox-zero

      Runs Inbox Zero (upstream elie222/inbox-zero) from the Next.js
      standalone build staged in this keg. PostgreSQL is external
      and not bundled; Redis/QStash are optional (see caveats).
      Required variables (see the formula caveats -- for the brew
      service they come from the inbox-zero.env service env file):
        DATABASE_URL             postgresql://user:pass@host:5432/inboxzero
        GOOGLE_CLIENT_ID         Google OAuth client id (Gmail sign-in)
        GOOGLE_PUBSUB_TOPIC_NAME projects/<id>/topics/<topic>
        EMAIL_ENCRYPT_SECRET     openssl rand -hex 32
        EMAIL_ENCRYPT_SALT       openssl rand -hex 16
        DEFAULT_LLM_PROVIDER     anthropic|openai|openrouter|ollama|...
        INTERNAL_API_KEY         openssl rand -hex 32
        AUTH_SECRET or NEXTAUTH_SECRET (either one)
                             openssl rand -hex 32 (sign-in sessions)
      Defaults applied here when unset: DIRECT_URL=$DATABASE_URL,
      NEXT_PUBLIC_BASE_URL=http://127.0.0.1:18057, HOSTNAME=127.0.0.1,
      PORT=18057, NODE_ENV=production,
      NEXT_PUBLIC_BYPASS_PREMIUM_CHECKS=true,
      NEXT_PUBLIC_EMAIL_SEND_ENABLED=true,
      INTERNAL_API_URL=http://127.0.0.1:$PORT, and QUEUE_BACKEND=internal
      when neither QUEUE_BACKEND nor QSTASH_TOKEN is set. Apply the
      database migrations once before first use (command in caveats).
      USAGE
          exit 0
          ;;
        --version)
          printf 'inbox-zero %s (upstream elie222/inbox-zero %s)\n' \
            "$INBOX_ZERO_VERSION" "$INBOX_ZERO_VERSION"
          exit 0
          ;;
      esac

      missing=0
      for var in DATABASE_URL GOOGLE_CLIENT_ID GOOGLE_PUBSUB_TOPIC_NAME \
                 EMAIL_ENCRYPT_SECRET EMAIL_ENCRYPT_SALT \
                 DEFAULT_LLM_PROVIDER INTERNAL_API_KEY; do
        if [[ -z "${!var:-}" ]]; then
          printf 'inbox-zero: %s is not set (see formula caveats)\n' "$var" >&2
          missing=1
        fi
      done
      # Upstream widens Better Auth's secret to AUTH_SECRET ||
      # NEXTAUTH_SECRET (see apps/web/utils/auth.ts); either one
      # satisfies sign-in sessions, so require at least one of them
      # instead of a fixed name. The build-time dummy secrets stay
      # build-only and are never exported here.
      if [[ -z "${AUTH_SECRET:-}" && -z "${NEXTAUTH_SECRET:-}" ]]; then
        printf 'inbox-zero: AUTH_SECRET or NEXTAUTH_SECRET is not set (see formula caveats)\n' >&2
        missing=1
      fi
      if (( missing )); then
        exit 1
      fi

      export DIRECT_URL="${DIRECT_URL:-$DATABASE_URL}"
      export NEXT_PUBLIC_BASE_URL="${NEXT_PUBLIC_BASE_URL:-http://127.0.0.1:18057}"
      export HOSTNAME="${HOSTNAME:-127.0.0.1}"
      export PORT="${PORT:-18057}"
      export NODE_ENV="${NODE_ENV:-production}"
      # Self-host defaults mirroring upstream docker-compose.yml: the
      # premium/billing gates in the ee code stay bypassed and mail
      # sending stays enabled unless the operator opts out.
      export NEXT_PUBLIC_BYPASS_PREMIUM_CHECKS="${NEXT_PUBLIC_BYPASS_PREMIUM_CHECKS:-true}"
      export NEXT_PUBLIC_EMAIL_SEND_ENABLED="${NEXT_PUBLIC_EMAIL_SEND_ENABLED:-true}"
      export INTERNAL_API_URL="${INTERNAL_API_URL:-http://127.0.0.1:$PORT}"
      if [[ -z "${QUEUE_BACKEND:-}" && -z "${QSTASH_TOKEN:-}" ]]; then
        export QUEUE_BACKEND=internal
      fi

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from a relocated package: resolve this
      # script's real directory and serve the app next to it.
      INBOX_ZERO_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      INBOX_ZERO_APP="$INBOX_ZERO_LIBEXEC/app"

      # Mirror upstream docker/scripts/
      # replace-next-public-placeholders.sh: the static chunks were
      # built with NEXT_PUBLIC_*_PLACEHOLDER values; rewrite each
      # placeholder found in the staged .next/public trees to the
      # runtime env value of the same name (empty when unset, as
      # upstream does). One-shot by design (the placeholder text is
      # gone after the first start), so set NEXT_PUBLIC_* correctly
      # before the first start. Longest placeholder first, so the
      # http://NEXT_PUBLIC_BASE_URL_PLACEHOLDER form is consumed
      # before the bare NEXT_PUBLIC_BASE_URL_PLACEHOLDER inside it.
      # Deduplicate complete tokens first: `sort -u` on the lengths
      # would keep one line per length and drop equal-length
      # placeholders (MEETING_BRIEFS_ENABLED and
      # WEBHOOK_ACTION_ENABLED are both 46 chars; the http://
      # BASE_URL form and CLEANER_ENABLED are both 39), leaving
      # placeholder text in the client assets after the first start.
      # Upstream sorts `sort -u` for the same reason.
      placeholder_pattern='http://NEXT_PUBLIC_[A-Z0-9_]+_PLACEHOLDER|NEXT_PUBLIC_[A-Z0-9_]+_PLACEHOLDER'
      placeholders="$(
        grep -rhoE -- "$placeholder_pattern" \
          "$INBOX_ZERO_APP/apps/web/.next" \
          "$INBOX_ZERO_APP/apps/web/public" 2>/dev/null \
          | sort -u \
          | awk '{ print length($0), $0 }' | sort -rn \
          | cut -d' ' -f2- || true
      )"
      if [[ -n "$placeholders" ]]; then
        while IFS= read -r placeholder; do
          env_name="${placeholder#http://}"
          env_name="${env_name%_PLACEHOLDER}"
          value="${!env_name:-}"
          # sed replacement: escape backslash, &, and the | delimiter.
          sed_replacement="${value//\\/\\\\}"
          sed_replacement="${sed_replacement//&/\\&}"
          sed_replacement="${sed_replacement//|/\\|}"
          # Portable rewrite: macOS/BSD grep has no -Z and BSD sed
          # needs an explicit -i suffix, so list files
          # newline-delimited instead (placeholder tokens never
          # contain whitespace) and remove the backup copies. The
          # silenced `|| true` on the old grep -rlZ pipeline hid
          # this on macOS: no file was ever rewritten there, which
          # is the macOS bottle `brew test` failure on this PR.
          while IFS= read -r file; do
            sed -i.bak -e "s|$placeholder|$sed_replacement|g" "$file"
            rm -f "$file.bak"
          done < <(grep -rlF -- "$placeholder" \
                   "$INBOX_ZERO_APP/apps/web/.next" \
                   "$INBOX_ZERO_APP/apps/web/public" 2>/dev/null || true)
        done <<< "$placeholders"
      fi

      cd "$INBOX_ZERO_APP/apps/web"
      exec "$INBOX_ZERO_NODE" server.js "$@"
    EOS
    (libexec/"inbox-zero").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node")/"node").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"inbox-zero", placeholder, escaped
    end

    bin.install_symlink libexec/"inbox-zero"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node",
    )
  end

  # Recursively copy `src` to `dst`, merging into existing trees
  # and preserving symlinks verbatim (the Dockerfile runner COPY
  # semantics): the traced standalone tree's links are relative
  # and resolve inside the staged layout, and static/public may
  # already exist there from the standalone output, so a plain
  # cp_r would nest them (static/static) instead of merging.
  def cp_preserving_links(src, dst)
    src = Pathname.new(src)
    dst = Pathname.new(dst)
    if src.symlink?
      dst.dirname.mkpath
      rm dst if dst.symlink? || dst.exist?
      dst.make_symlink(src.readlink)
    elsif src.directory?
      dst.mkpath
      src.children.each do |child|
        cp_preserving_links(child, dst/child.basename)
      end
    elsif src.file?
      dst.dirname.mkpath
      cp src, dst
    else
      odie "unsupported special file while staging: #{src}"
    end
  end

  def caveats
    <<~EOS
      Inbox Zero keeps its data in PostgreSQL and its queue/rate-limit
      state in Redis-compatible services; neither is bundled.
      Provision PostgreSQL yourself (upstream's docker-compose uses
      postgres:16), create a database and user, and apply the pinned
      schema once before first use:
        export DATABASE_URL='postgresql://user:pass@host:5432/inboxzero?schema=public'
        export DIRECT_URL='postgresql://user:pass@host:5432/inboxzero?schema=public'
        NODE_PATH=#{libexec}/prisma-cli/node_modules node #{libexec}/prisma-cli/node_modules/prisma/build/index.js migrate deploy --config #{pkgshare}/prisma.config.ts
      The command is idempotent; re-run it after upgrading this
      formula. Upstream's Docker start.sh auto-runs the same
      `prisma migrate deploy` on every boot; this build deliberately
      does not mutate your database on service start. DIRECT_URL may
      equal DATABASE_URL unless you use a connection pooler (then it
      must bypass the pooler for migrations).

      Seven environment variables are required before the service can
      start (upstream apps/web/env.ts rejects boot without them;
      Google sign-in additionally needs GOOGLE_CLIENT_SECRET):
        DATABASE_URL             postgresql://user:pass@host:5432/inboxzero?schema=public
        GOOGLE_CLIENT_ID         Google OAuth client id
        GOOGLE_PUBSUB_TOPIC_NAME projects/<id>/topics/<topic>
        EMAIL_ENCRYPT_SECRET     openssl rand -hex 32
        EMAIL_ENCRYPT_SALT       openssl rand -hex 16
        DEFAULT_LLM_PROVIDER     anthropic|openai|openrouter|google|ollama|...
        INTERNAL_API_KEY         openssl rand -hex 32
      Plus one auth secret: AUTH_SECRET or NEXTAUTH_SECRET (either
      one; upstream Better Auth reads AUTH_SECRET first, then
      NEXTAUTH_SECRET). Generate it once with `openssl rand -hex 32`
      and never reuse or commit it. The build-time dummy secrets are
      build-only placeholders, not usable at runtime.
      Plus the provider key for your DEFAULT_LLM_PROVIDER (LLM_API_KEY
      or OPENAI_API_KEY / ANTHROPIC_API_KEY / GOOGLE_API_KEY /
      OPENROUTER_API_KEY, ...; ollama needs OLLAMA_BASE_URL instead).
      GOOGLE_CLIENT_SECRET is required for Gmail sign-in. Generate
      the secrets once and never reuse or commit them.

      For the brew-managed service, supply the variables through the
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
        env_file="$config_home/services/inbox-zero.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), then restart
      the (non-sudo) user service:
        brew services restart inbox-zero
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. On Homebrew < 6.0.15 the env file
      is ignored: upgrade Homebrew, or run `inbox-zero` directly with
      all variables set in your shell instead of via the service.

      The brew service binds 127.0.0.1:18057 (tap registry port;
      upstream's Docker default is 3000). Set NEXT_PUBLIC_BASE_URL in
      the service env file to your public URL (e.g.
      https://inbox.example.com) BEFORE the first start: the launcher
      rewrites the NEXT_PUBLIC_* build placeholders in the staged
      static chunks on first start only (mirroring upstream's
      replace-next-public-placeholders.sh), so changing those values
      later requires reinstalling. Front the loopback port with your
      own TLS reverse proxy for public deployments. Gmail/Outlook
      webhooks and Pub/Sub push need that public HTTPS endpoint plus
      the operator's Google/Microsoft OAuth clients registered with
      redirect URIs under NEXT_PUBLIC_BASE_URL.

      Redis is optional and external, in two distinct flavours:
      UPSTASH_REDIS_URL/UPSTASH_REDIS_TOKEN name an Upstash-compatible
      REST endpoint used for rate limiting and caches (upstream's
      compose bridges a plain Redis to that API with the
      serverless-redis-http sidecar, or use Upstash cloud); when unset
      those features fail open (rate limits disabled, caches skipped).
      REDIS_URL with QUEUE_BACKEND=bullmq additionally needs the
      BullMQ worker (apps/worker upstream; compose `worker` profile),
      which is NOT bundled here -- the default internal queue backend
      needs no worker. QSTASH_TOKEN selects upstream's QStash backend
      instead. Pick one queue backend deliberately; do not set
      QUEUE_BACKEND=bullmq without running the worker.

      Scheduled jobs do not run inside the web process. Upstream's
      compose `cron` container curls these endpoints forever; run the
      equivalent from your own scheduler (with CRON_SECRET set in the
      env file, or cron is disabled): /api/cron/scheduled-actions and
      /api/cron/automation-jobs every 15 min, /api/resend/digest/all
      and /api/meeting-briefs every 15-30 min, /api/follow-up-reminders
      hourly, /api/watch/all every 6 h -- each as
      `curl -H "Authorization: Bearer $CRON_SECRET" <public-or-loopback base><path>`.
      Without a scheduler, scheduled actions, digests, reminders,
      meeting briefs and Gmail/Outlook watch renewals silently stop.

      Optional upstream variables (Microsoft OAuth, Slack/Teams/
      Telegram adapters, Tinybird, Stripe/Apple billing, Sentry,
      economy/chat LLM fallbacks, and the rest of the surface) are
      documented in the pristine upstream sample installed at
      #{pkgshare}/.env.example.

      Licence summary (see the formula's license line and upstream
      LICENSE): AGPLv3 with additional terms -- monetising the
      software itself commercially needs upstream permission, and
      organisations with five or more business users need an
      enterprise licence (personal/small use is exempted); the ee/
      billing code upstream ships under a separate Commercial
      Licence. This build sets NEXT_PUBLIC_BYPASS_PREMIUM_CHECKS=true
      by default for self-hosting, like upstream's compose; obtain
      any upstream licence your use requires before business use.
    EOS
  end

  service do
    run [opt_bin/"inbox-zero"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # service needs if it shells out (e.g. sendmail transports).
    environment_variables PATH:                 std_service_path_env,
                          HOSTNAME:             "127.0.0.1",
                          PORT:                 "18057",
                          NEXT_PUBLIC_BASE_URL: "http://127.0.0.1:18057",
                          INTERNAL_API_URL:     "http://127.0.0.1:18057",
                          NODE_ENV:             "production"
    log_path var/"log/inbox-zero.log"
    error_log_path var/"log/inbox-zero.log"
  end

  test do
    help = shell_output("#{bin}/inbox-zero --help")
    assert_match "Usage: inbox-zero", help
    assert_match "AUTH_SECRET or NEXTAUTH_SECRET", help

    version_out = shell_output("#{bin}/inbox-zero --version")
    assert_match "inbox-zero #{version} (upstream elie222/inbox-zero #{version})", version_out

    # The keg stages the standalone server, its static/public trees,
    # the pinned prisma schema/migrations, the migrate config, and
    # the keg-local Prisma CLI.
    assert_path_exists libexec/"app/apps/web/server.js"
    assert_predicate libexec/"app/apps/web/.next/static", :directory?
    assert_predicate libexec/"app/apps/web/prisma/migrations", :directory?
    assert_path_exists libexec/"prisma-cli/node_modules/prisma/build/index.js"
    assert_path_exists pkgshare/"prisma/schema.prisma"
    assert_predicate pkgshare/"prisma/migrations", :directory?
    refute_empty Dir[pkgshare/"prisma/migrations/*/migration.sql"]
    assert_path_exists pkgshare/"prisma.config.ts"
    assert_path_exists pkgshare/".env.example"

    # Staged symlinks (preserved from the traced tree, minus the
    # dangling ones dropped at install) must resolve inside the
    # staged app and never dangle in the installed keg.
    staged_app = (libexec/"app").realpath
    Dir[libexec/"app/**/*"].each do |path|
      next unless File.symlink?(path)

      assert_path_exists path
      resolved = Pathname.new(path).realpath
      assert resolved.to_s.start_with?("#{staged_app}/"),
             "symlink escapes staged app: #{path} -> #{resolved}"
    end

    # Regression (linkage): the bundled Prisma schema-engine is an
    # *-openssl-3.0.x prebuild whose libssl.so.3/libcrypto.so.3 must
    # resolve from the brewed openssl@3, not the host system
    # libraries (where `brew linkage --test` flags them as unwanted).
    if OS.linux?
      schema_engine = Dir[libexec/"prisma-cli/node_modules/@prisma/engines/schema-engine-*"].first
      refute_nil schema_engine, "prisma schema-engine missing from prisma-cli tree"
      ldd_output = shell_output("ldd #{schema_engine} 2>&1")
      assert_match(%r{libssl\.so\.3 => \S*openssl@3/lib/libssl\.so\.3}, ldd_output)
      assert_match(%r{libcrypto\.so\.3 => \S*openssl@3/lib/libcrypto\.so\.3}, ldd_output)

      # sharp's addon must resolve its bundled libvips inside the keg.
      sharp_node = Dir[libexec/"app/**/@img/sharp-*/lib/sharp-*.node"].first
      refute_nil sharp_node, "sharp addon missing from staged app"
      ldd_output = shell_output("ldd #{sharp_node} 2>&1")
      refute_match(/not found/, ldd_output)
    end

    # Service credentials are supplied via the `brew services` env file
    # documented in caveats, never via environment_variables; the
    # external-service requirements stay documented.
    assert_match "inbox-zero.env", caveats
    assert_match "chmod 600", caveats
    assert_match "migrate deploy", caveats
    assert_match "AUTH_SECRET", caveats
    assert_match "NEXTAUTH_SECRET", caveats
    assert_match "18057", caveats
    assert_match "CRON_SECRET", caveats
    assert_match "NOT bundled", caveats

    # Without the required secrets the launcher exits 1 naming the
    # first missing variable, and never reaches the server.
    output = shell_output(
      "env -u DATABASE_URL -u GOOGLE_CLIENT_ID " \
      "-u GOOGLE_PUBSUB_TOPIC_NAME -u EMAIL_ENCRYPT_SECRET " \
      "-u EMAIL_ENCRYPT_SALT -u DEFAULT_LLM_PROVIDER " \
      "-u INTERNAL_API_KEY -u AUTH_SECRET -u NEXTAUTH_SECRET " \
      "#{bin}/inbox-zero 2>&1",
      1,
    )
    assert_match "DATABASE_URL is not set", output

    # Without either supported auth secret the launcher exits 1 even
    # when every other variable is set; either name satisfies it
    # (upstream Better Auth reads AUTH_SECRET first, then
    # NEXTAUTH_SECRET).
    output = shell_output(
      "env DATABASE_URL=postgresql://user:pass@host/db " \
      "GOOGLE_CLIENT_ID=id GOOGLE_PUBSUB_TOPIC_NAME=topic " \
      "EMAIL_ENCRYPT_SECRET=secret EMAIL_ENCRYPT_SALT=salt " \
      "DEFAULT_LLM_PROVIDER=anthropic INTERNAL_API_KEY=key " \
      "#{bin}/inbox-zero 2>&1",
      1,
    )
    assert_match "AUTH_SECRET or NEXTAUTH_SECRET is not set", output

    # Regression (placeholder rewrite): a stub keg proves the
    # launcher swaps NEXT_PUBLIC_* build placeholders for runtime
    # values (longest http:// form first, so BASE_URL is not
    # double-prefixed) and self-dispatches on the loopback port
    # before handing off to server.js. Exercise it against the stub
    # so the real staged tree is never rewritten by the test. The
    # meeting/webhook pair is an equal-length regression case for the
    # length-ordered rewrite (both 46 chars; the old `sort -u` on the
    # lengths dropped one of them and it survived as placeholder
    # text after the first start).
    stub_root = testpath/"stub-keg"
    (stub_root/"libexec/app/apps/web/.next/static").mkpath
    (stub_root/"libexec/app/apps/web/public").mkpath
    cp libexec/"inbox-zero", stub_root/"libexec/inbox-zero"
    (stub_root/"libexec/inbox-zero").chmod 0755
    chunk = stub_root/"libexec/app/apps/web/.next/static/chunk.js"
    chunk.write "base=http://NEXT_PUBLIC_BASE_URL_PLACEHOLDER " \
                "bare=NEXT_PUBLIC_BASE_URL_PLACEHOLDER " \
                "bypass=NEXT_PUBLIC_BYPASS_PREMIUM_CHECKS_PLACEHOLDER " \
                "meeting=NEXT_PUBLIC_MEETING_BRIEFS_ENABLED_PLACEHOLDER " \
                "webhook=NEXT_PUBLIC_WEBHOOK_ACTION_ENABLED_PLACEHOLDER\n"
    (stub_root/"libexec/app/apps/web/server.js").write \
      'console.log(require("fs").readFileSync(__dirname + "/.next/static/chunk.js", "utf8"));' \
      'console.log("internal=" + process.env.INTERNAL_API_URL);' \
      'console.log("queue=" + process.env.QUEUE_BACKEND);'
    output = shell_output(
      "env DATABASE_URL=postgresql://user:pass@host/db " \
      "GOOGLE_CLIENT_ID=id GOOGLE_PUBSUB_TOPIC_NAME=topic " \
      "EMAIL_ENCRYPT_SECRET=secret EMAIL_ENCRYPT_SALT=salt " \
      "DEFAULT_LLM_PROVIDER=anthropic INTERNAL_API_KEY=key " \
      "AUTH_SECRET=authsecret " \
      "NEXT_PUBLIC_BASE_URL=http://127.0.0.1:18057 " \
      "NEXT_PUBLIC_MEETING_BRIEFS_ENABLED=true " \
      "NEXT_PUBLIC_WEBHOOK_ACTION_ENABLED=false " \
      "#{stub_root}/libexec/inbox-zero 2>&1",
    )
    assert_match "base=http://127.0.0.1:18057", output
    assert_match "bare=http://127.0.0.1:18057", output
    assert_match "bypass=true", output
    assert_match "meeting=true", output
    assert_match "webhook=false", output
    refute_match "PLACEHOLDER", output
    refute_match(/\.bak/, Dir[stub_root/"libexec/app/**/*"].join("\n"))
    assert_match "internal=http://127.0.0.1:18057", output
    assert_match "queue=internal", output

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
