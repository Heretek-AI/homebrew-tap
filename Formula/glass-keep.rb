class GlassKeep < Formula
  desc "Self-hosted Google Keep alternative (Glass Keep notes server)"
  homepage "https://github.com/nikunjsingh93/react-glass-keep"
  url "https://github.com/nikunjsingh93/react-glass-keep/archive/refs/tags/v1.0.22.tar.gz"
  sha256 "38a14b45f0f61de6c2e9de2ce01daf7918ba35023e8fa70ac4cdb9efc791d5da"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned v1.0.22 tarball:
  # upstream's canonical distribution is the Docker image, whose builder
  # stage is a complete non-Docker recipe mirrored here from source:
  # `npm ci`, `npm run build` (Vite), `npm prune --omit=dev`, then
  # `node server/index.js` with NODE_ENV=production serving dist/ and the
  # /api/* Express + better-sqlite3 (SQLite) backend on one port. The
  # GitHub release assets are Tauri/PWA clients only; there is no server
  # tarball. The keg is dist/, server/, package.json and the pruned
  # production node_modules under libexec, plus a thin launcher.
  #
  # Two minimal, documented source patches are applied to server/index.js
  # at build time because the pinned release cannot satisfy the tap
  # service contract as shipped:
  #   1. Upstream hardcodes `app.listen(PORT, "0.0.0.0", ...)` with no
  #      host knob. The patch makes API_HOST (default 127.0.0.1) the bind
  #      address, so the brew service and standalone launcher bind
  #      loopback by default and an operator can opt into another bind
  #      only deliberately (the LXC installer writes API_HOST into its
  #      mode-0600 env file).
  #   2. Upstream falls back to the literal development secret
  #      "dev-secret-please-change" when JWT_SECRET is unset or empty,
  #      silently making every session token forgeable. The patch removes
  #      that fallback and throws unless JWT_SECRET is set; the launcher
  #      also preflights a strong non-default secret (the LXC installer
  #      generates one once into its env file).
  # The launcher keeps state under var/glass-keep (DB_FILE defaults to
  # var/glass-keep/notes.db, SQLite WAL/SHM sidecars and ai-models/ sit
  # beside it) and requires operator-supplied JWT_SECRET and fresh-database
  # INITIAL_ADMIN_USERNAME/INITIAL_ADMIN_PASSWORD (12+ characters, never
  # seeded here) through the per-service env file documented in caveats.
  #
  # The local-AI subsystem is NOT bundled: upstream's Dockerfile builds a
  # pinned llama.cpp commit and installs llama-server at /opt/llama, and
  # the first AI question downloads a 533 MB GGUF model (SHA-256 verified)
  # from Hugging Face into ai-models/. Ordinary note features work
  # without it; an AI question reports installation guidance until an
  # operator supplies a compatible llama-server via LLAMA_SERVER_BIN.
  depends_on :linux
  depends_on "node@24"

  def install
    var_root = var/"glass-keep"

    # Mirror the Dockerfile builder stage: full lockfile install (Vite is
    # a devDependency), production frontend build, then prune devDeps.
    # npm fetch hardening is the tap standard (CONTRIBUTING.md): serialize
    # tarball fetches and retry with backoff. node@24 is keg-only, so put
    # its bin first for lifecycle scripts (better-sqlite3/esbuild).
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname
    ENV["npm_config_cache"] = (buildpath/"npm-cache").to_s
    system "npm", "ci",
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"
    system "npm", "run", "build"
    system "npm", "prune", "--omit=dev"

    # Documented packaging patches (see header comment): loopback-by-
    # default bind with API_HOST opt-in, and fail-closed JWT_SECRET instead
    # of upstream's shipped development fallback.
    inreplace "server/index.js" do |s|
      s.gsub!(
        "const PORT = Number(process.env.API_PORT || process.env.PORT || 8080);",
        "const PORT = Number(process.env.API_PORT || process.env.PORT || 8080);\n" \
        'const HOST = process.env.API_HOST || "127.0.0.1";',
      )
      s.gsub!(
        'const JWT_SECRET = process.env.JWT_SECRET || "dev-secret-please-change";',
        <<~JS.chomp,
          const JWT_SECRET = process.env.JWT_SECRET;
          if (!JWT_SECRET || JWT_SECRET === "dev-secret-please-change") {
            throw new Error("JWT_SECRET is required and must not be the upstream development default.");
          }
        JS
      )
      s.gsub!(
        'app.listen(PORT, "0.0.0.0", () => {',
        "app.listen(PORT, HOST, () => {",
      )
      s.gsub!(
        "console.log(`API listening on http://0.0.0.0:${PORT}  (env=${NODE_ENV})`);",
        "console.log(`API listening on http://${HOST}:${PORT}  (env=${NODE_ENV})`);",
      )
    end

    # Reject a patch that emits syntactically invalid JavaScript (for
    # example literal \n escapes) before packaging the keg.
    system "node", "--check", "server/index.js"

    libexec.install "dist", "server", "package.json", "package-lock.json", "node_modules"

    # better-sqlite3 ships prebuilt addons for every platform/arch in
    # prebuilds/; its loader chooses the current platform at runtime.
    # Keep only this OS/arch glibc build so foreign-arch ELFs do not enter
    # the keg (brew audit/linkage), and drop the unused node-gyp build dir.
    arch_token = { "x86_64" => "x64", "arm64" => "arm64" }[Hardware::CPU.arch.to_s]
    odie "Unsupported architecture for better-sqlite3 prebuilds: #{Hardware::CPU.arch}" if arch_token.nil?
    prebuilds = libexec/"node_modules/better-sqlite3/prebuilds"
    if prebuilds.directory?
      Dir[prebuilds/"*.node"].each do |entry|
        name = File.basename(entry)
        keep = OS.mac? ? name.start_with?("darwin-#{arch_token}.node") : name.start_with?("linux-#{arch_token}.node")
        rm entry unless keep
      end
    end
    rm_r libexec/"node_modules/better-sqlite3/build" if (libexec/"node_modules/better-sqlite3/build").exist?

    (libexec/"glass-keep").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the glass-keep Homebrew formula. Do not edit.
      set -euo pipefail

      GLASS_KEEP_VERSION="__VERSION__"
      GLASS_KEEP_NODE="__NODE__"
      GLASS_KEEP_NODE_MAJOR="24"
      GLASS_KEEP_VAR_DEFAULT="__VAR__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: glass-keep

      Runs the Glass Keep notes server (upstream
      nikunjsingh93/react-glass-keep; Express + SQLite backend serving
      the built Vite web UI and /api/* on one port). Requires JWT_SECRET
      (at least 16 characters, never the upstream development default)
      and, on a fresh database, INITIAL_ADMIN_USERNAME plus an
      INITIAL_ADMIN_PASSWORD of 12+ characters; for the brew service they
      come from the glass-keep.env service file documented in the formula
      caveats. Defaults applied here when unset: API_HOST=127.0.0.1,
      API_PORT=18065, NODE_ENV=production, ALLOW_REGISTRATION=false, and
      DB_FILE under var/glass-keep (state, SQLite sidecars and the optional
      ai-models cache live there). Requires Node 24.x (the packaged
      better-sqlite3 addon ABI). llama-server is not bundled: all note
      features work without it, and AI questions guide installation until
      LLAMA_SERVER_BIN points at a compatible llama-server.
      USAGE
          exit 0
          ;;
        --version)
          printf 'glass-keep %s (upstream nikunjsingh93/react-glass-keep %s)\n' \
            "$GLASS_KEEP_VERSION" "$GLASS_KEEP_VERSION"
          exit 0
          ;;
      esac

      # The packaged better-sqlite3 addon and native node_modules are
      # built for Node "$GLASS_KEEP_NODE_MAJOR" (the upstream Dockerfile
      # Node 24 pin; keep in sync with depends_on "node@24" above).
      GLASS_KEEP_NODE_VERSION="$("$GLASS_KEEP_NODE" --version 2>/dev/null || true)"
      if [[ "$GLASS_KEEP_NODE_VERSION" != v"$GLASS_KEEP_NODE_MAJOR".* ]]; then
        printf 'glass-keep: error: requires Node %s.x (the packaged better-sqlite3 addon was built for it); found %s (%s). Install Node %s.x and retry.\n' \
          "$GLASS_KEEP_NODE_MAJOR" "${GLASS_KEEP_NODE_VERSION:-none}" "$GLASS_KEEP_NODE" "$GLASS_KEEP_NODE_MAJOR" >&2
        exit 1
      fi

      # Fail closed on the secret surface upstream leaves unsafe: an
      # unset or empty JWT_SECRET otherwise silently signs tokens with the
      # shipped development secret. Never seed or generate it here; the
      # operator supplies the same value across restarts (brew-services
      # env file, or generated once by the LXC installer) so sessions
      # survive restarts.
      if [[ -z "${JWT_SECRET:-}" || "${JWT_SECRET}" == "dev-secret-please-change" || ${#JWT_SECRET} -lt 16 ]]; then
        printf 'glass-keep: error: JWT_SECRET must be set to a strong secret (at least 16 characters, never the upstream development default); supply it through the glass-keep.env service file documented in the formula caveats.\n' >&2
        exit 1
      fi

      # Validate the bind/port overrides the tap source patch honors.
      export API_HOST="${API_HOST:-127.0.0.1}"
      case "$API_HOST" in
        ''|*[!A-Za-z0-9.:-]*)
          printf 'glass-keep: error: invalid API_HOST value: %s\n' "$API_HOST" >&2
          exit 1
          ;;
      esac
      GLASS_KEEP_PORT="${API_PORT:-18065}"
      case "$GLASS_KEEP_PORT" in
        ''|*[!0-9]*)
          printf 'glass-keep: error: invalid API_PORT value: %s\n' "$GLASS_KEEP_PORT" >&2
          exit 1
          ;;
      esac
      if ((GLASS_KEEP_PORT < 1 || GLASS_KEEP_PORT > 65535)); then
        printf 'glass-keep: error: API_PORT out of range (1-65535): %s\n' "$GLASS_KEEP_PORT" >&2
        exit 1
      fi
      export API_PORT="$GLASS_KEEP_PORT"

      # State (SQLite DB, WAL/SHM sidecars, optional AI model cache) is
      # private to the service user; upstream creates sidecar files beside
      # DB_FILE, so keep them under this umask.
      umask 077
      GLASS_KEEP_VAR="${GLASS_KEEP_VAR:-$GLASS_KEEP_VAR_DEFAULT}"
      mkdir -p "$GLASS_KEEP_VAR"
      chmod 700 "$GLASS_KEEP_VAR"
      export DB_FILE="${DB_FILE:-$GLASS_KEEP_VAR/notes.db}"
      export NODE_ENV="${NODE_ENV:-production}"
      export ALLOW_REGISTRATION="${ALLOW_REGISTRATION:-false}"

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package: resolve this
      # script's real directory and run the server next to it.
      GLASS_KEEP_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      cd "$GLASS_KEEP_LIBEXEC"
      exec "$GLASS_KEEP_NODE" server/index.js "$@"
    EOS
    (libexec/"glass-keep").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node@24")/"node").to_s,
      "__VAR__"     => var_root.to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"glass-keep", placeholder, escaped
    end

    bin.install_symlink libexec/"glass-keep"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node",
    )
  end

  # SQLite database, WAL/SHM sidecars and the optional AI model cache
  # live under var/glass-keep (the launcher's DB_FILE default); create
  # the tree on install with private permissions.
  post_install_steps do
    mkdir_p "glass-keep", base: :var
    set_permissions %w[glass-keep], "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      Glass Keep is a multi-user self-hosted notes server (web UI +
      /api/* on one port, embedded SQLite, MIT). The Windows/macOS/Android
      apps are Tauri clients only and are not packaged here.

      Secrets and first start: JWT_SECRET is required and must be at
      least 16 characters (generate once with `openssl rand -hex 32`);
      the launcher refuses to start with it unset, empty, or set to
      upstream's development default. On an empty database the server
      also requires INITIAL_ADMIN_USERNAME and INITIAL_ADMIN_PASSWORD
      (12+ characters, at most 72 UTF-8 bytes); there are no default
      credentials. Reuse the exact same JWT_SECRET across restarts (a new
      secret invalidates every existing session), and remove the
      INITIAL_ADMIN_PASSWORD line after the first admin account exists.

      For the brew-managed service, supply those values through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades). Never
      commit them to this formula's `environment_variables`. Resolve the
      config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/glass-keep.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        JWT_SECRET=<openssl rand -hex 32 output>
        INITIAL_ADMIN_USERNAME=<admin username>
        INITIAL_ADMIN_PASSWORD=<12+ character password, first boot only>
        ALLOW_REGISTRATION=false
      Then restart the (non-sudo) user service:
        brew services restart glass-keep
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so keep
      the default user service. WARNING (Linux): that mode 600 is only
      the condition for Homebrew to accept the file; it does not keep the
      values confidential under `brew services` (Homebrew merges the file
      into the generated systemd user unit, mode 0644). On a multi-user
      host, run `glass-keep` directly with the variables set in your own
      shell or a private mode-600 file instead. On Homebrew < 6.0.15 the
      env file is ignored: upgrade Homebrew, or run `glass-keep` directly.

      Port/bind: the brew service sets API_PORT=18065 and API_HOST=127.0.0.1
      (upstream's Docker default is 0.0.0.0:8080). The pinned release
      hardcodes `app.listen(PORT, "0.0.0.0")` and has no host knob, so this
      formula applies a minimal documented build-time source patch to make
      API_HOST (default 127.0.0.1) the listen address and to fail closed on
      a missing or default JWT_SECRET. Override API_HOST/API_PORT in the
      service env file only deliberately: the server has no TLS listener,
      so front LAN/public use with your own TLS reverse proxy and/or a
      host firewall. When the reverse proxy sends X-Forwarded-* headers set
      TRUST_PROXY to the proxy hop count (for example 1) or trusted
      addresses; upstream rejects TRUST_PROXY=true.

      Data and backups: the launcher defaults DB_FILE to
      #{var}/glass-keep/notes.db (directory mode 0700, files under umask
      077); SQLite WAL/SHM sidecars and the optional ai-models/ cache live
      beside it. Back up the whole #{var}/glass-keep directory together.

      Local AI is optional and not bundled: upstream's Docker image builds
      a pinned llama.cpp commit and ships llama-server at /opt/llama. This
      formula ships no llama-server, so ordinary note features work and
      an AI question reports installation guidance; install a llama.cpp
      server compatible with pinned upstream commit
      620d2225cc436ab0b001e3200e590e3b286ef9ab (v0.7.0) and point
      LLAMA_SERVER_BIN at it to enable AI. The first AI question downloads
      a 532,517,120-byte Qwen3.5-0.8B Q4_K_M model from Hugging Face into
      ai-models/ beside the database (revision and SHA-256 verified by
      upstream); allow ~533 MB free disk and note the worker listens only
      on an ephemeral internal loopback port with a random API key.

      Manage the service with:
        brew services start glass-keep
      The service logs to #{var}/log/glass-keep.log. Verify a running
      instance with:
        curl http://127.0.0.1:18065/api/health
    EOS
  end

  service do
    run [opt_bin/"glass-keep"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix.
    environment_variables PATH:     std_service_path_env,
                          API_HOST: "127.0.0.1",
                          API_PORT: "18065",
                          DB_FILE:  var/"glass-keep/notes.db",
                          NODE_ENV: "production"
    log_path var/"log/glass-keep.log"
    error_log_path var/"log/glass-keep.log"
  end

  test do
    help = shell_output("#{bin}/glass-keep --help")
    assert_match "Usage: glass-keep", help

    version_out = shell_output("#{bin}/glass-keep --version")
    assert_match "glass-keep #{version} (upstream nikunjsingh93/react-glass-keep #{version})", version_out

    # The keg carries the built frontend, Express API server and pruned
    # production node_modules, including the linux-x64 better-sqlite3
    # prebuilt addon.
    assert_path_exists libexec/"server/index.js"
    assert_path_exists libexec/"dist/index.html"
    assert_path_exists libexec/"package.json"
    assert_path_exists libexec/"node_modules/express/package.json"
    assert_path_exists libexec/"node_modules/better-sqlite3/prebuilds/linux-x64.node"
    refute_path_exists libexec/"node_modules/better-sqlite3/prebuilds/darwin-arm64.node"

    # Documented packaging patches: loopback-by-default API_HOST bind and
    # fail-closed JWT_SECRET (no silent development fallback).
    server_js = (libexec/"server/index.js").read
    assert_match 'const HOST = process.env.API_HOST || "127.0.0.1";', server_js
    assert_match "app.listen(PORT, HOST, () => {", server_js
    refute_match 'app.listen(PORT, "0.0.0.0"', server_js
    assert_match "JWT_SECRET is required and must not be the upstream development default.", server_js
    refute_match 'const JWT_SECRET = process.env.JWT_SECRET || "dev-secret-please-change"', server_js
    # The generated server must parse as JavaScript; this catches
    # literal \n escapes left in the patched source before runtime.
    system "#{formula_opt_bin("node@24")}/node", "--check", "#{libexec}/server/index.js"

    # Service credentials are supplied via the `brew services` env file
    # documented in caveats, never via environment_variables.
    assert_match "glass-keep.env", caveats
    assert_match "chmod 600", caveats
    assert_match "generated systemd", caveats
    assert_match "JWT_SECRET", caveats
    assert_match "INITIAL_ADMIN_PASSWORD", caveats
    assert_match "openssl rand -hex 32", caveats
    assert_match "LLAMA_SERVER_BIN", caveats

    # Without JWT_SECRET the launcher exits 1 naming the missing secret
    # before touching state or exec'ing Node; keep state in the test
    # sandbox so the real var/ tree is never touched.
    test_state = testpath/"state"
    output = shell_output(
      "env -u JWT_SECRET GLASS_KEEP_VAR=#{test_state} #{bin}/glass-keep 2>&1",
      1,
    )
    assert_match "JWT_SECRET", output
    assert_match "strong secret", output

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
