class Tldraw < Formula
  desc "Self-hosted tldraw whiteboard (upstream simple-server-example)"
  homepage "https://github.com/tldraw/tldraw"
  url "https://github.com/tldraw/tldraw/archive/refs/tags/v5.7.0.tar.gz"
  sha256 "604f6c6e73fefd0d34ecb00d8be226736fdf69a0ca406f78a86d27f0dd219832"
  license all_of: ["MIT", :cannot_represent]

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned v5.7.0 tarball:
  # tldraw (tldraw/tldraw, https://tldraw.dev) is an infinite-canvas SDK.
  # Upstream publishes no self-hostable server release or Docker image for
  # an on-prem product: tldraw.com (apps/dotcom) is a multi-worker
  # Cloudflare + PostgreSQL/zero-cache stack requiring Clerk credentials,
  # and the rest of the monorepo is SDK packages plus starter templates.
  # The one self-hostable Node app upstream ships is
  # templates/simple-server-example, its documented "tldraw sync, simple
  # Node server example": a Fastify + WebSocket sync server over
  # @tldraw/sync-core with SQLite rooms (node:sqlite), filesystem asset
  # uploads and bookmark unfurl, plus a Vite/React client using the tldraw
  # SDK. This formula packages that upstream template from the pinned tag
  # as a single-service loopback whiteboard and states its limits
  # honestly in caveats: it is an example (no auth, hardcoded single room
  # "test-room", no rate limiting), and the tldraw SDK itself is licensed
  # under the non-SPDX tldraw license (free in development; production use
  # requires a licence key and technical enforcement/watermarking remains).
  #
  # Packaging patches (documented shims over the upstream template):
  #   * package.json workspace:* entries for tldraw, @tldraw/sync and
  #     @tldraw/sync-core are pinned to the matching published 5.7.0 npm
  #     packages so the template builds standalone instead of through the
  #     whole pnpm monorepo; client/build-only deps move to devDependencies
  #     so `npm prune --omit=dev` leaves only the server runtime closure.
  #   * src/server/server.ts reads TLDRAW_HOST/TLDRAW_PORT (upstream
  #     hardcodes 5858), TLDRAW_STATIC_DIR, and serves the built Vite client
  #     from that directory with an index.html SPA fallback via Fastify's
  #     not-found handler (upstream expects a separate Vite dev server).
  #   * src/server/rooms.ts reads TLDRAW_ROOMS_DIR (upstream "./.rooms").
  #   * src/server/assets.ts reads TLDRAW_ASSETS_DIR and stores/loads
  #     assets under base64url-encoded file names instead of joining the
  #     request-supplied id directly onto the directory, which would let a
  #     crafted /uploads/<id> escape the assets directory.
  #   * src/client/App.tsx uses absolute same-origin API/WebSocket URLs
  #     (WORKER_URL = window.location.origin) instead of the dev host
  #     http://localhost:5858, and the HTML title is "tldraw". The
  #     absolute origin is required because @tldraw/sync parses the sync
  #     URI with new URL(uri) and picks ws:/wss: from its scheme.
  # The template is server-rendered nowhere: the Vite build emits a static
  # index.html + assets/ bundle under src/client/dist and the Fastify
  # process serves both that bundle and /connect, /uploads, /unfurl from
  # one Node 24 process. There are no native addons: rooms use Node's
  # built-in node:sqlite, so the keg is text-only (no ELF) and the
  # standalone package uses --script-only.
  #
  # License detail: the template directory is MIT, but the built client
  # bundles the tldraw SDK under the tldraw license (non-SPDX, free in
  # development, production use requires a purchased key from
  # https://tldraw.dev/pricing; the license also forbids disabling the
  # SDK's licence enforcement and requires its notices be kept), hence
  # :cannot_represent alongside MIT above. Read LICENSE.md before any
  # production or commercial deployment.
  depends_on "node@24"

  # Self-locating launcher (mermaid-live-editor/bluesky-pds pattern):
  # libexec is derived from the script's own real path, so the same script
  # works from the Homebrew keg (bin/ symlink) and from the standalone
  # package. Only the node path and var default are baked into the launcher;
  # the standalone relocation in pkg/build-standalone.sh rewrites exactly
  # those two lines to PATH `node` and <package>/var/tldraw.
  def install
    # Isolate HOME inside the build directory: the build sandbox denies
    # reads of credential rc files such as ~/.npmrc, and the npm cache must
    # stay sandbox-local (mermaid-live-editor/openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # node@24 is keg-only (not linked into the prefix), and both the npm
    # lifecycle scripts and the runtime launcher resolve Node 24 explicitly;
    # prepend its bin so npm/vite/esbuild use the supported major.
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname

    template = buildpath/"templates/simple-server-example"
    odie "upstream simple-server-example template missing from source tarball" unless (template/"package.json").exist?

    # Pin the workspace:* SDK specs to the published packages for this exact
    # upstream tag, and move client/build-only dependencies to
    # devDependencies so production pruning keeps only the server closure.
    pkg_json = template/"package.json"
    pkg = JSON.parse(pkg_json.read)
    pkg.fetch("dependencies").each do |name, spec|
      pkg["dependencies"][name] = version.to_s if spec == "workspace:*"
    end
    %w[tldraw @tldraw/sync @tldraw/sync-core].each do |name|
      next if pkg.fetch("dependencies")[name] == version.to_s

      odie "upstream template package.json no longer pins #{name} at workspace:*"
    end
    pkg["devDependencies"] ||= {}
    %w[@tldraw/sync @vitejs/plugin-react react react-dom react-router-dom tldraw vite].each do |name|
      next unless pkg["dependencies"].key?(name)

      pkg["devDependencies"][name] = pkg["dependencies"].delete(name)
    end
    # Homebrew's WriteMkpathExtension makes Pathname#write refuse to
    # overwrite existing files; the staged template already ships
    # package.json and tsconfig.json, so replace both with atomic_write.
    pkg_json.atomic_write JSON.pretty_generate(pkg)

    # Standalone tsconfig: the template's tsconfig extends the monorepo's
    # ../../internal/config/tsconfig.base.json and references workspace
    # packages that do not exist outside the monorepo. Vite and esbuild
    # load their own settings, so keep only valid standalone compiler
    # options here to avoid missing-tsconfig warnings.
    (template/"tsconfig.json").atomic_write JSON.pretty_generate(
      compilerOptions: {
        target:           "ES2022",
        module:           "ESNext",
        moduleResolution: "Bundler",
        jsx:              "react-jsx",
        strict:           true,
        skipLibCheck:     true,
        noEmit:           true,
        types:            ["node"],
      },
      include:         ["src"],
    )

    # Packaging shims (see the header comment for the rationale):
    # server listen address + static SPA serving, state directories and
    # traversal-safe asset names, same-origin client API URL, and title.
    server_ts = template/"src/server/server.ts"
    inreplace server_ts, "const PORT = 5858", <<~'TS'
      import type { FastifyReply } from 'fastify'
      import { readFile, stat } from 'node:fs/promises'
      import { extname, resolve, sep } from 'node:path'

      // Homebrew packaging shim: upstream hardcodes PORT=5858 and expects the
      // Vite dev server to serve the client separately. Read the listen
      // address/static tree from the environment so one service binds the
      // loopback port and serves the production build next to the sync API.
      const PORT = Number(process.env.TLDRAW_PORT ?? 5858)
      const HOST = process.env.TLDRAW_HOST ?? '127.0.0.1'
      const STATIC_DIR = resolve(process.env.TLDRAW_STATIC_DIR ?? './dist')
      const MIME_TYPES: Record<string, string> = {
        '.html': 'text/html; charset=utf-8',
        '.js': 'text/javascript; charset=utf-8',
        '.mjs': 'text/javascript; charset=utf-8',
        '.css': 'text/css; charset=utf-8',
        '.json': 'application/json; charset=utf-8',
        '.svg': 'image/svg+xml',
        '.png': 'image/png',
        '.jpg': 'image/jpeg',
        '.jpeg': 'image/jpeg',
        '.gif': 'image/gif',
        '.webp': 'image/webp',
        '.ico': 'image/x-icon',
        '.woff': 'font/woff',
        '.woff2': 'font/woff2',
        '.ttf': 'font/ttf',
        '.map': 'application/json; charset=utf-8',
        '.wasm': 'application/wasm',
      }

      async function serveStaticFile(pathname: string, reply: FastifyReply) {
        let decoded: string
        try {
          decoded = decodeURIComponent(pathname)
        } catch {
          return reply.code(400).send('Bad Request')
        }
        if (decoded.includes('\0')) {
          return reply.code(400).send('Bad Request')
        }
        let target = resolve(STATIC_DIR, `.${decoded}`)
        if (target !== STATIC_DIR && !target.startsWith(`${STATIC_DIR}${sep}`)) {
          return reply.code(403).send('Forbidden')
        }
        let info = await stat(target).catch(() => null)
        if (!info || !info.isFile()) {
          target = resolve(STATIC_DIR, 'index.html')
          info = await stat(target).catch(() => null)
          if (!info || !info.isFile()) {
            return reply.code(404).send('Not Found')
          }
        }
        const data = await readFile(target)
        return reply
          .header('Content-Type', MIME_TYPES[extname(target).toLowerCase()] ?? 'application/octet-stream')
          .header('X-Content-Type-Options', 'nosniff')
          .send(data)
      }
    TS
    inreplace server_ts, "app.listen({ port: PORT }, (err) => {", <<~TS
      app.setNotFoundHandler((req, reply) => {
        if (req.method !== 'GET' && req.method !== 'HEAD') {
          return reply.code(404).send({ error: 'Not Found' })
        }
        const pathname = new URL(req.url, 'http://localhost').pathname
        return serveStaticFile(pathname, reply)
      })

      app.listen({ host: HOST, port: PORT }, (err) => {
    TS
    inreplace server_ts, "console.log(`Server started on port ${PORT}`)",
              "console.log(`Server started on http://${HOST}:${PORT}`)"

    rooms_ts = template/"src/server/rooms.ts"
    inreplace rooms_ts, "const DIR = './.rooms'",
              "const DIR = process.env.TLDRAW_ROOMS_DIR || './.rooms'"

    assets_ts = template/"src/server/assets.ts"
    inreplace assets_ts, "const DIR = resolve('./.assets')", <<~TS
      // Homebrew packaging shim: state directory from the environment and a
      // traversal-safe on-disk name (upstream joins the request-provided id
      // directly onto DIR, letting an uploaded/preview URL escape it).
      const DIR = resolve(process.env.TLDRAW_ASSETS_DIR || './.assets')
      function assetPath(id: string) {
        return join(DIR, Buffer.from(id, 'utf8').toString('base64url'))
      }
    TS
    inreplace assets_ts, "await writeFile(join(DIR, id), stream)",
              "await writeFile(assetPath(id), stream)"
    inreplace assets_ts, "return await readFile(join(DIR, id))",
              "return await readFile(assetPath(id))"

    app_tsx = template/"src/client/App.tsx"
    inreplace app_tsx, "const WORKER_URL = `http://localhost:5858`",
              "// Homebrew packaging shim: absolute same-origin API/WebSocket URLs instead of\n" \
              "// a hardcoded dev host; @tldraw/sync needs new URL(uri) to parse the sync URI.\n" \
              "const WORKER_URL = window.location.origin"

    index_html = template/"src/client/index.html"
    inreplace index_html, "<title>tldraw node server example</title>", "<title>tldraw</title>"

    # Build the template with the same toolchain as upstream (npm install
    # from the template's package.json; the monorepo lockfile is not used
    # because the workspace:* deps are resolved from the published 5.7.0
    # registry packages). npm fetch hardening is the tap standard.
    template.cd do
      system "npm", "install", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
      system "node_modules/.bin/vite", "build"
      system "node_modules/.bin/esbuild", "src/server/server.ts",
             "--bundle", "--platform=node", "--format=esm", "--packages=external",
             "--outfile=server.mjs"
      system "npm", "prune", "--omit=dev", "--no-audit", "--no-fund"
    end
    dist = template/"src/client/dist"
    odie "static site index.html missing from vite build output" unless (dist/"index.html").exist?
    odie "server bundle missing from esbuild output" unless (template/"server.mjs").exist?

    app = libexec/"app"
    (app/"dist").mkpath
    cp_r dist/".", app/"dist"
    cp template/"server.mjs", app/"server.mjs"
    cp template/"package.json", app/"package.json"
    cp_r template/"node_modules", app/"node_modules"
    # The production runtime only requires JS packages; npm's .bin shims are
    # build-time symlinks and are unnecessary in the keg.
    rm_r(app/"node_modules/.bin") if (app/"node_modules/.bin").exist?

    (libexec/"tldraw").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the tldraw Homebrew formula. Do not edit.
      set -euo pipefail

      TLDRAW_VERSION="__VERSION__"
      TLDRAW_NODE="__NODE__"
      TLDRAW_NODE_MAJOR="24"
      TLDRAW_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: tldraw

      Runs the self-hosted tldraw whiteboard (upstream
      tldraw/tldraw templates/simple-server-example): the bundled Vite
      client plus the Fastify/WebSocket sync, upload and bookmark unfurl
      API in one Node 24 process.

      Binds TLDRAW_HOST/TLDRAW_PORT (defaults 127.0.0.1/18113; upstream
      example hardcodes 5858). State lives under TLDRAW_VAR: SQLite room
      databases in $TLDRAW_VAR/rooms (TLDRAW_ROOMS_DIR) and uploaded
      assets in $TLDRAW_VAR/assets (TLDRAW_ASSETS_DIR), defaulting to
      var/tldraw. The built client is served from the keg's app/dist
      tree (TLDRAW_STATIC_DIR).

      This is upstream's example server: there is no account system or
      authentication, the room id is hardcoded to "test-room" in the
      client, and bookmark unfurl fetches operator/user-supplied URLs
      server-side. Keep the loopback bind and front it with your own
      authenticating TLS reverse proxy before exposing it. The tldraw SDK
      is under the non-SPDX tldraw license: development use is free,
      production use requires a licence key; see LICENSE.md.
      USAGE
          exit 0
          ;;
        --version)
          printf 'tldraw %s (upstream tldraw/tldraw %s simple-server-example)\n' \
            "$TLDRAW_VERSION" "$TLDRAW_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'tldraw: unknown command: %s (try --help)\n' "$1" >&2
          exit 2
          ;;
      esac

      TLDRAW_NODE_VERSION="$("$TLDRAW_NODE" --version 2>/dev/null || true)"
      if [[ "$TLDRAW_NODE_VERSION" != v"$TLDRAW_NODE_MAJOR".* ]]; then
        printf 'tldraw: error: requires Node %s.x; found %s (%s). Install Node %s and retry.\n' \
          "$TLDRAW_NODE_MAJOR" "${TLDRAW_NODE_VERSION:-none}" "$TLDRAW_NODE" "$TLDRAW_NODE_MAJOR" >&2
        exit 1
      fi

      TLDRAW_HOST="${TLDRAW_HOST:-127.0.0.1}"
      TLDRAW_PORT="${TLDRAW_PORT:-18113}"
      if [[ ! "$TLDRAW_PORT" =~ ^[0-9]+$ ]] \
        || ((TLDRAW_PORT < 1 || TLDRAW_PORT > 65535)) \
        || [[ ! "$TLDRAW_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'tldraw: error: invalid TLDRAW_HOST/TLDRAW_PORT\n' >&2
        exit 1
      fi

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package.
      TLDRAW_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      TLDRAW_VAR="${TLDRAW_VAR:-$TLDRAW_VAR_DEFAULT}"
      mkdir -p "$TLDRAW_VAR"
      TLDRAW_VAR="$(cd "$TLDRAW_VAR" && pwd -P)"
      # Boards and uploaded assets are private instance state.
      umask 077
      export TLDRAW_HOST TLDRAW_PORT
      export TLDRAW_ROOMS_DIR="${TLDRAW_ROOMS_DIR:-$TLDRAW_VAR/rooms}"
      export TLDRAW_ASSETS_DIR="${TLDRAW_ASSETS_DIR:-$TLDRAW_VAR/assets}"
      export TLDRAW_STATIC_DIR="${TLDRAW_STATIC_DIR:-$TLDRAW_LIBEXEC/app/dist}"
      mkdir -p "$TLDRAW_ROOMS_DIR" "$TLDRAW_ASSETS_DIR"
      chmod 700 "$TLDRAW_ROOMS_DIR" "$TLDRAW_ASSETS_DIR" 2>/dev/null || true
      if [[ ! -d "$TLDRAW_STATIC_DIR" ]]; then
        printf 'tldraw: error: static client directory missing: %s\n' "$TLDRAW_STATIC_DIR" >&2
        exit 1
      fi
      exec "$TLDRAW_NODE" "$TLDRAW_LIBEXEC/app/server.mjs"
    EOS
    (libexec/"tldraw").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node@24")/"node").to_s,
      "__VAR__"     => (var/"tldraw").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"tldraw", placeholder, escaped
    end

    bin.install_symlink libexec/"tldraw"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node",
    )
  end

  # The launcher keeps SQLite room databases and uploaded assets under
  # var/tldraw (rooms/ and assets/, mode 0700); create the directories at
  # install time so first start needs no privileged paths.
  post_install_steps do
    mkdir_p "tldraw/rooms", base: :var
    mkdir_p "tldraw/assets", base: :var
    set_permissions %w[tldraw tldraw/rooms tldraw/assets], "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      This formula packages upstream's templates/simple-server-example
      from tldraw/tldraw v#{version}: the self-hostable tldraw whiteboard
      and sync example (tldraw/tldraw is primarily an infinite-canvas SDK;
      tldraw.com is a separate multi-worker Cloudflare/PostgreSQL stack
      and is not packaged here). It is an example server, not a hardened
      production service:
        * There is no account system, authentication, or access control.
          Anyone who can reach the port can read and edit the board,
          upload files, and trigger bookmark unfurl.
        * The client hardcodes the room id "test-room", so every visitor
          shares one collaborative canvas; there is no room/board UI.
        * Upstream's server skips rate limiting and input validation.
        * Bookmark unfurl fetches user-supplied URLs server-side, so the
          process can make outbound requests (SSRF surface) if exposed to
          untrusted users. Keep the loopback bind and put an
          authenticating TLS reverse proxy in front of it for any
          non-local access; do not expose port 18113 raw to the internet.

      Licence (important): the example/template code is MIT, but the
      bundled client uses the tldraw SDK under the tldraw license
      (LICENSE.md in the upstream tarball), which has no SPDX identifier.
      Development and internal testing use is free; production use
      requires a purchased licence key from https://tldraw.dev/pricing,
      and the licence prohibits disabling or interfering with the SDK's
      licence-key enforcement/watermark and requires retaining its
      notices. This build does not inject a licence key; review the
      upstream license before any production or commercial deployment.

      The package builds the template with npm install from the published
      5.7.0 SDK packages (Node 24). Two upstream example quirks are
      covered by documented packaging shims in Formula/tldraw.rb: the
      server reads TLDRAW_HOST/TLDRAW_PORT and serves the built Vite
      client from one same-origin process, and asset uploads use
      base64url-encoded on-disk names instead of the raw request id.
      The original hardcoded dev URLs (http://localhost:5858) and port
      5858 are not used; the brew service binds 127.0.0.1:18113 (tap port
      registry port). There is no database server to install: rooms are
      SQLite databases created on demand under
      #{var}/tldraw/rooms and uploads under #{var}/tldraw/assets (both
      mode 0700). Back up that directory as a unit; `brew uninstall
      tldraw` does not delete it.

      Non-secret bind overrides (host/port) and state paths go through
      the per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/tldraw.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        TLDRAW_HOST=127.0.0.1
        TLDRAW_PORT=18113
        TLDRAW_VAR=#{var}/tldraw
        TLDRAW_ROOMS_DIR=#{var}/tldraw/rooms
        TLDRAW_ASSETS_DIR=#{var}/tldraw/assets
      Then restart the (non-sudo) user service:
        brew services restart tldraw
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. On Homebrew < 6.0.15 the env file is
      ignored: upgrade Homebrew, or run `tldraw` directly with the
      variables set in your shell instead of via the service.

      Verify a running instance with:
        curl http://127.0.0.1:18113/
      The brew service logs to #{var}/log/tldraw.log.

      The standalone package (pkg/packages.json) ships the same launcher,
      built client and pruned production node_modules (text-only, no ELF).
      Its relocation rewrites the baked Node path to `node` from PATH (the
      host must provide Node 24) and defaults its var tree to
      <package>/var/tldraw (TLDRAW_VAR/TLDRAW_ROOMS_DIR/TLDRAW_ASSETS_DIR
      still override), so no Homebrew prefix is needed at runtime; run
      bin/tldraw from the extracted package.
    EOS
  end

  service do
    run [opt_bin/"tldraw"]
    keep_alive true
    working_dir var
    environment_variables TLDRAW_HOST: "127.0.0.1",
                          TLDRAW_PORT: "18113"
    log_path var/"log/tldraw.log"
    error_log_path var/"log/tldraw.log"
  end

  test do
    # 1. CLI behaviour: --help/--version are read-only and need no
    # writable state, port, or server.
    assert_predicate bin/"tldraw", :executable?
    shell_output("bash -n #{libexec}/tldraw")
    help = shell_output("#{bin}/tldraw --help")
    assert_match "Usage: tldraw", help
    assert_match "18113", help
    assert_match "tldraw license", help
    version_out = shell_output("#{bin}/tldraw --version")
    assert_match "tldraw #{version} (upstream tldraw/tldraw #{version} simple-server-example)", version_out

    # Unknown subcommands are rejected before any server work.
    output = shell_output("#{bin}/tldraw bogus 2>&1", 2)
    assert_match "unknown command: bogus", output

    # Host/port values are passed to the server listen call, so anything
    # but a plain host/port is rejected up front.
    output = shell_output(
      "TLDRAW_PORT=abc #{bin}/tldraw 2>&1", 1
    )
    assert_match "invalid TLDRAW_HOST", output
    output = shell_output(
      "TLDRAW_HOST='bad host' #{bin}/tldraw 2>&1", 1
    )
    assert_match "invalid TLDRAW_HOST", output

    # 2. Keg layout: the built Vite client, bundled server and pruned
    # production node_modules (no client/build packages, no native addon).
    assert_path_exists libexec/"app/server.mjs"
    assert_path_exists libexec/"app/dist/index.html"
    assert_path_exists libexec/"app/node_modules/@tldraw/sync-core/package.json"
    assert_path_exists libexec/"app/node_modules/fastify/package.json"
    assert_path_exists pkgshare/"build-manifest.json"
    refute_empty Dir[libexec/"app/dist/assets/*.js"]
    refute_empty Dir[libexec/"app/dist/assets/*.css"]
    assert_match "tldraw", (libexec/"app/dist/index.html").read
    refute_path_exists libexec/"app/node_modules/vite"
    refute_path_exists libexec/"app/node_modules/react"
    server_bundle = (libexec/"app/server.mjs").read
    assert_match "TLDRAW_PORT", server_bundle
    assert_match "setNotFoundHandler", server_bundle

    # 3. Launcher exec/state wiring, exercised against a stub node next
    # to a copy of the launcher so no real port is bound and the real
    # site is untouched (mermaid-live-editor/bluesky-pds stub pattern).
    stub_root = testpath/"stub-libexec"
    (stub_root/"app/dist").mkpath
    (stub_root/"app/dist/index.html").write "<html>stub</html>"
    stub_node = testpath/"stub-node"
    stub_node.write <<~'STUB'
      #!/usr/bin/env bash
      if [[ "${1:-}" == "--version" ]]; then
        printf 'v24.0.0\n'
        exit 0
      fi
      printf 'args:%s\n' "$*"
      printf 'host:%s port:%s rooms:%s assets:%s static:%s\n' \
        "$TLDRAW_HOST" "$TLDRAW_PORT" "$TLDRAW_ROOMS_DIR" "$TLDRAW_ASSETS_DIR" "$TLDRAW_STATIC_DIR"
    STUB
    stub_node.chmod 0755
    stub_launcher = stub_root/"tldraw"
    stub_launcher.write(
      (libexec/"tldraw").read.gsub(
        (formula_opt_bin("node@24")/"node").to_s, stub_node.to_s
      ),
    )
    stub_launcher.chmod 0755
    stub_var = testpath/"stub-var"
    output = shell_output("TLDRAW_VAR=#{stub_var} #{stub_launcher} 2>&1")
    assert_match "args:#{stub_root}/app/server.mjs", output
    assert_match "host:127.0.0.1 port:18113", output
    assert_match "rooms:#{stub_var}/rooms", output
    assert_match "assets:#{stub_var}/assets", output
    assert_match "static:#{stub_root}/app/dist", output
    assert_path_exists stub_var/"rooms"
    assert_path_exists stub_var/"assets"

    # A non-Node-24 runtime is refused before the server starts.
    old_node = testpath/"old-node"
    old_node.write "#!/usr/bin/env bash\nprintf 'v22.0.0\\n'\n"
    old_node.chmod 0755
    old_launcher = stub_root/"tldraw-old"
    old_launcher.write(
      (libexec/"tldraw").read.gsub(
        (formula_opt_bin("node@24")/"node").to_s, old_node.to_s
      ),
    )
    old_launcher.chmod 0755
    old_output = shell_output("TLDRAW_VAR=#{testpath}/old-var #{old_launcher} 2>&1", 1)
    assert_match "requires Node 24.x", old_output

    # 4. Service wiring and honest caveat disclosures.
    assert_match "127.0.0.1:18113", caveats
    assert_match "TLDRAW_PORT=18113", caveats
    assert_match "tldraw license", caveats
    assert_match "no account system", caveats
    assert_match "test-room", caveats
    assert_match "does not delete it", caveats
    generated = service.to_systemd_unit
    assert_match "TLDRAW_HOST=127.0.0.1", generated
    assert_match "TLDRAW_PORT=18113", generated

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
