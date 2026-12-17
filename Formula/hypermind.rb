class Hypermind < Formula
  desc "Decentralized P2P deployment counter and ephemeral chat dashboard"
  homepage "https://github.com/lklynet/hypermind"
  url "https://github.com/lklynet/hypermind/archive/refs/tags/v1.0.1.tar.gz"
  sha256 "c8539306a37c4ccef1356506c764561b98ac1ee996b8d624fe2918ec39fea5c0"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on :linux
  depends_on "node@24"

  # Honest assessment, verified against the pinned v1.0.1 tarball:
  # Hypermind (lklynet/hypermind, https://hypermind.lkly.net) is a
  # deliberately pointless P2P experiment: a stateless Node.js/Express
  # dashboard whose only job is to count how many other nodes are
  # running the same swarm and to relay ephemeral chat messages over
  # the Hyperswarm DHT. There is no database, no central server, no
  # account system, no configuration file, and no secret to supply;
  # the node identity is generated in memory at every start and the
  # active/total counts reset when the process restarts. Upstream
  # publishes no release binaries or source tarball assets (only
  # Docker image ghcr.io/lklynet/hypermind and tagged GitHub source),
  # so this formula builds from the pinned v1.0.1 source tarball,
  # mirroring the upstream Dockerfile (npm ci --omit=dev, production
  # env, node server.js) on the brewed node@24 runtime. The npm
  # install brings two prebuilt native addons in its dependency
  # closure (sodium-native and udx-native); the formula prunes every
  # non-linux-x64 platform prebuild and the Bare-runtime .bare copies,
  # keeping only node_modules/*/prebuilds/linux-x64/*.node, and the
  # launcher enforces Node 24.x.
  #
  # Upstream binds its Express listener with app.listen(PORT) (all
  # interfaces) and has no host knob. A minimal one-line packaging
  # patch makes src/web/server.js honour the documented HOST variable,
  # defaulting to 127.0.0.1 so the brew service and the ProxmoxVE LXC
  # installer bind loopback on the tap port 18137 (upstream default
  # 3000) unless the operator explicitly overrides HOST/PORT. The P2P
  # swarm sockets are managed by Hyperswarm itself and are unaffected.
  # Front the HTTP dashboard with a TLS reverse proxy for anything
  # beyond loopback.
  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and the
    # npm cache must stay sandbox-local (phanpy/openregex pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""

    # node@24 is keg-only; npm resolves node from PATH for lifecycle
    # steps and the launcher bakes this opt-bin path explicitly.
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname
    ENV["NODE_ENV"] = "production"

    # Mirror the upstream Dockerfile production install
    # (`npm ci --omit=dev`) with the tap npm fetch-hardening standard
    # (cache + retry + serialized sockets, see CONTRIBUTING.md).
    system "npm", "ci", "--omit=dev", *std_npm_args(prefix: false),
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"

    app = libexec/"app"
    app.mkpath
    %w[
      package.json
      package-lock.json
      server.js
      LICENSE
      src
      public
      node_modules
    ].each do |entry|
      cp_r buildpath/entry, app
    end

    # The npm packages ship addon prebuilds for every platform/runtime
    # (Android ones NEED bionic libc++/libdl and cannot resolve on
    # Linux hosts). Keep only the host's linux-<arch> set so no foreign
    # ELF lands in the keg (rybbit pattern; brew audit rejects them),
    # then drop the Bare-runtime .bare copies so only the Node addons
    # require-addon loads at runtime (sodium-native.node and
    # udx-native.node) remain.
    native_prebuild = Hardware::CPU.intel? ? "linux-x64" : "linux-arm64"
    Dir.glob(app/"**/prebuilds", File::FNM_DOTMATCH).each do |prebuilds|
      Dir["#{prebuilds}/*"].each do |entry|
        rm_r entry if File.basename(entry) != native_prebuild
      end
    end
    Dir.glob(app/"**/prebuilds/#{native_prebuild}/*.bare", File::FNM_DOTMATCH).each do |bare|
      rm bare
    end

    # Packaging patch: let the Express listener honour HOST (default
    # loopback) instead of always binding all interfaces. Fail loudly
    # if upstream changes the listen call so a blind rebuild cannot
    # silently lose the loopback default.
    server_js = app/"src/web/server.js"
    expected_listen = "app.listen(PORT, () => {"
    unless server_js.read.include?(expected_listen)
      odie "unexpected upstream src/web/server.js (app.listen(PORT) call missing)"
    end
    inreplace server_js, expected_listen,
              'app.listen(PORT, process.env.HOST || "127.0.0.1", () => {'

    (libexec/"hypermind").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the hypermind Homebrew formula. Do not edit.
      set -euo pipefail

      HYPERMIND_VERSION="__VERSION__"
      HYPERMIND_NODE="__NODE__"
      HYPERMIND_NODE_MAJOR="24"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: hypermind

      Runs Hypermind (upstream lklynet/hypermind), a stateless
      decentralized P2P deployment counter and ephemeral chat dashboard.
      No database, account system or secrets are required. Defaults applied
      here when unset: HOST=127.0.0.1 (the packaging patch; upstream binds
      all interfaces), PORT=18137 (tap registry port; upstream default 3000),
      NODE_ENV=production. Optional upstream knobs include ENABLE_CHAT,
      ENABLE_MAP, ENABLE_THEMES, VISUAL_LIMIT, MAX_PEERS, MAX_CONNECTIONS,
      MAX_RELAY_HOPS, PEER_TIMEOUT, HEARTBEAT_INTERVAL,
      CONNECTION_ROTATION_INTERVAL, MAX_MESSAGE_SIZE, CHAT_RATE_LIMIT and
      TOPIC_NAME. Requires Node 24.x (matching the packaged native prebuilds).
      USAGE
          exit 0
          ;;
        --version)
          printf 'hypermind %s (upstream lklynet/hypermind %s)\n' \
            "$HYPERMIND_VERSION" "$HYPERMIND_VERSION"
          exit 0
          ;;
      esac

      export HOST="${HOST:-127.0.0.1}"
      export PORT="${PORT:-18137}"
      export NODE_ENV="${NODE_ENV:-production}"

      if [[ ! "$PORT" =~ ^[0-9]+$ ]] || ((PORT < 1 || PORT > 65535)); then
        printf 'hypermind: invalid PORT value: %s (expected 1-65535)\n' "$PORT" >&2
        exit 1
      fi
      if [[ ! "$HOST" =~ ^[A-Za-z0-9._:-]+$ ]]; then
        printf 'hypermind: invalid HOST value: %s\n' "$HOST" >&2
        exit 1
      fi

      HYPERMIND_NODE_VERSION="$("$HYPERMIND_NODE" --version 2>/dev/null || true)"
      if [[ "$HYPERMIND_NODE_VERSION" != v"$HYPERMIND_NODE_MAJOR".* ]]; then
        printf 'hypermind: error: requires Node %s.x (the packaged native prebuilds target it); found %s (%s).\n' \
          "$HYPERMIND_NODE_MAJOR" "${HYPERMIND_NODE_VERSION:-none}" "$HYPERMIND_NODE" >&2
        exit 1
      fi

      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package: resolve this
      # script's real directory and serve the app next to it.
      HYPERMIND_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      HYPERMIND_APP="$HYPERMIND_LIBEXEC/app"
      cd "$HYPERMIND_APP"
      exec "$HYPERMIND_NODE" server.js "$@"
    EOS
    (libexec/"hypermind").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node@24")/"node").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"hypermind", placeholder, escaped
    end

    bin.install_symlink libexec/"hypermind"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node",
    )
  end

  def caveats
    <<~EOS
      Hypermind (#{version}; upstream lklynet/hypermind) is a joke
      P2P experiment: a stateless Node.js dashboard that counts active
      deployments of itself and optionally relays ephemeral chat over
      the Hyperswarm DHT. It needs no database, no account setup and no
      operator-supplied secrets; the node identity is generated fresh
      in memory at every start and all counts reset on restart. There
      is no upstream release binary; this formula builds from the
      pinned v#{version} source tarball (npm ci --omit=dev, mirroring
      the Dockerfile) on brewed Node 24.

      The brew service binds 127.0.0.1:18137 by default
      (HOST/PORT in the service environment; upstream's default is
      0.0.0.0:3000, tap port 18137). The loopback default comes from a
      one-line packaging patch to src/web/server.js so the listener
      honours HOST (default 127.0.0.1); the P2P swarm traffic is
      managed by Hyperswarm itself and is unaffected. The HTTP
      dashboard serves plain HTTP with no TLS listener configured:
      front it with your own TLS reverse proxy before exposing it
      beyond loopback, and do not publish the plain-HTTP port raw to
      the internet.

      Optional non-secret settings can be supplied through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades and
      holds no secrets). Resolve the config home the way brew does
      (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/hypermind.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        HOST=127.0.0.1
        PORT=18137
        # ENABLE_CHAT=true          (upstream default false)
        # ENABLE_MAP=true           (upstream default false)
        # ENABLE_THEMES=false       (upstream default true)
        # VISUAL_LIMIT=500
        # MAX_PEERS=50000
        # MAX_CONNECTIONS=15
        # MAX_RELAY_HOPS=5
        # PEER_TIMEOUT=45000
        # HEARTBEAT_INTERVAL=30000
        # CONNECTION_ROTATION_INTERVAL=300000
        # MAX_MESSAGE_SIZE=2048
        # CHAT_RATE_LIMIT=5000
        # TOPIC_NAME=hypermind-lklynet-v1
      Then restart the (non-sudo) user service:
        brew services restart hypermind
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `hypermind` directly with the variables set in your shell
      instead of via the service.

      The node is an active Hyperswarm peer: on start it opens outbound
      UDP/TCP connections to the public DHT and exchanges heartbeats
      and chat with other deployments of the same TOPIC_NAME. That
      requires outbound network access and, for best connectivity,
      UDP that is not blocked by the host firewall; upstream's Docker
      notes recommend host networking for this reason. Upstream's
      separate Hypermind-Swarm social fork is NOT bundled here.

      Verify a running instance with:
        curl http://127.0.0.1:18137/api/stats
        curl http://127.0.0.1:18137/
      /api/stats returns JSON with count, totalUnique and diagnostics;
      the page at / is the live dashboard (Server-Sent Events).
      Service logs are at #{var}/log/hypermind.log.

      The standalone package (pkg/packages.json) ships the same keg
      with the launcher's node path relocated to Node 24.x on PATH
      (the standalone host must provide Node 24) and every packaged
      ELF given a package-relative $ORIGIN RPATH. Run
      bin/hypermind --help for usage.
    EOS
  end

  service do
    run [opt_bin/"hypermind"]
    keep_alive true
    working_dir var
    environment_variables PATH:     std_service_path_env,
                          HOST:     "127.0.0.1",
                          PORT:     "18137",
                          NODE_ENV: "production"
    log_path var/"log/hypermind.log"
    error_log_path var/"log/hypermind.log"
  end

  test do
    # 1. CLI behaviour: --help and --version are read-only and need no
    # network, port, or state.
    assert_predicate bin/"hypermind", :executable?
    shell_output("bash -n #{libexec}/hypermind")
    help = shell_output("#{bin}/hypermind --help")
    assert_match "Usage: hypermind", help
    assert_match "18137", help
    version_out = shell_output("#{bin}/hypermind --version")
    assert_match "hypermind #{version} (upstream lklynet/hypermind #{version})", version_out

    # Invalid binds are rejected before Node is started or the app runs.
    output = shell_output("PORT=abc #{bin}/hypermind 2>&1", 1)
    assert_match "invalid PORT", output
    output = shell_output("PORT=70000 #{bin}/hypermind 2>&1", 1)
    assert_match "invalid PORT", output
    output = shell_output("HOST='bad host' #{bin}/hypermind 2>&1", 1)
    assert_match "invalid HOST", output

    # 2. Packaging layout and the loopback-bind patch.
    assert_path_exists libexec/"app/server.js"
    assert_path_exists libexec/"app/package.json"
    assert_path_exists libexec/"app/node_modules/express/package.json"
    assert_path_exists libexec/"app/node_modules/hyperswarm/package.json"
    native_prebuild = Hardware::CPU.intel? ? "linux-x64" : "linux-arm64"
    assert_path_exists libexec/"app/node_modules/sodium-native/prebuilds/#{native_prebuild}/sodium-native.node"
    assert_path_exists libexec/"app/node_modules/udx-native/prebuilds/#{native_prebuild}/udx-native.node"
    refute_path_exists libexec/"app/node_modules/sodium-native/prebuilds/android-arm64"
    refute_path_exists libexec/"app/node_modules/sodium-native/prebuilds/#{native_prebuild}/sodium-native.bare"
    refute_path_exists libexec/"app/node_modules/udx-native/prebuilds/darwin-arm64"
    assert_path_exists libexec/"app/src/web/server.js"
    server_js = (libexec/"app/src/web/server.js").read
    assert_match 'app.listen(PORT, process.env.HOST || "127.0.0.1", () => {', server_js
    launcher = (libexec/"hypermind").read
    assert_match 'HYPERMIND_NODE_MAJOR="24"', launcher

    # 3. Build metadata and caveats.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "node", manifest["runtime"]
    assert_match "127.0.0.1:18137", caveats
    assert_match "hypermind.env", caveats
    assert_match "chmod 600", caveats
    assert_match "TLS reverse proxy", caveats
  end
end
