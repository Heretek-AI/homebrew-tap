class BraveSyncServer < Formula
  desc "Self-hosted Brave Sync server v2 (brave/go-sync)"
  homepage "https://github.com/brave/go-sync"
  url "https://github.com/brave/go-sync/archive/76745a639255f81c5a4a3d5093d6a3f0fa53f50e.tar.gz"
  version "0.1.21.20261106223504-git76745a6"
  sha256 "c90fa986fd7722ef6a63c378001a4be27ed5301af8be5c14781ab4ca7ccb208d"
  license "MPL-2.0"

  livecheck do
    skip "Tracks pinned upstream master commit; latest tag v0.1.21 is from 2023 and predates active development"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "go" => :build

  # Brave Sync Server v2 (brave/go-sync) is a Go sync-protocol server for
  # Brave browsers (POST /v2/command/ Commit + GetUpdates protobuf
  # endpoints, GET /health-check, GET /metrics). Upstream publishes no
  # binary release assets (the v0.1.21 GitHub release from 2023 is
  # assets-free; distribution is the Docker image) and its latest tag is
  # years behind master, so this formula builds the pinned master commit
  # 76745a639255 (2026-11-06, go.mod Go 1.25) from source with CGO
  # disabled, mirroring the upstream Dockerfile's `go build` and -X
  # version/commit ldflags. Build time is deliberately omitted from the
  # binary so the build is reproducible.
  #
  # Upstream server/server.go hardcodes `port := ":8295"` (all interfaces,
  # no env knob). The formula patches that single line to read
  # GOSYNC_LISTEN_ADDR (defaulting to upstream's ":8295" when unset) so the
  # launcher/service can bind loopback 127.0.0.1:18110 (the tap port
  # registry port) while preserving upstream behavior for direct binary
  # invocation. Documented like the rybbit backend-listen patch; the
  # launcher composes GOSYNC_LISTEN_ADDR from BRAVE_SYNC_SERVER_HOST and
  # BRAVE_SYNC_SERVER_PORT (or an explicit GOSYNC_LISTEN_ADDR override).
  #
  # Two datastores are required and external, exactly as upstream's
  # docker-compose.yml wires them: DynamoDB (AWS_ENDPOINT/AWS_REGION/
  # AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY + TABLE_NAME, table schema in
  # schema/dynamodb/table.json with the ClientIDDataTypeMtimeIndex GSI and
  # ExpirationTime TTL; upstream's dev stack uses DynamoDB Local) and Redis
  # (REDIS_URL parsed as a comma-separated address list with ENV=local for
  # a standalone non-cluster client; the client sends no AUTH password).
  # Neither datastore is bundled in this formula; see caveats. Brave
  # clients generate and sign their own ed25519 access tokens, which the
  # server verifies on each request -- there is no admin UI, account
  # database, or server-side bootstrap credential.
  def install
    # Upstream has no host/port env knob: server.go sets `port := ":8295"`.
    # Allow GOSYNC_LISTEN_ADDR to override it (falling back to upstream's
    # ":8295" so direct invocations keep the upstream default).
    inreplace "server/server.go",
              'port := ":8295"',
              "port := os.Getenv(\"GOSYNC_LISTEN_ADDR\")\n" \
              "\tif port == \"\" {\n" \
              "\t\tport = \":8295\"\n" \
              "\t}"

    ENV["CGO_ENABLED"] = "0"
    system "go", "mod", "download"
    system "go", "build",
           *std_go_args(
             output:  libexec/"brave-sync-server.real",
             ldflags: "-X github.com/brave/go-sync/server.version=#{version} " \
                      "-X github.com/brave/go-sync/server.commit=76745a6",
           ),
           "."

    # Password-free sample environment. The launcher seeds the editable
    # copy under var/brave-sync-server/brave-sync-server.env on first
    # start only (mode 0600) and never overwrites an operator-edited
    # file; the pkgshare sample stays pristine for resets. Defaults bind
    # loopback 127.0.0.1:18110, point at loopback Redis and DynamoDB Local,
    # and carry clear placeholders for the DynamoDB endpoint credentials
    # (a real AWS account or local DynamoDB accepts operator-supplied
    # values; GOSYNC/GOSYNC is upstream's docker-compose dev-only pair).
    env_sample = <<~ENV
      # Brave Sync Server environment sample (upstream brave/go-sync).
      # The launcher copies this file to the editable location on first
      # start only; edit the copy, not this pristine sample.
      #
      # Loopback plain-HTTP bind (the tap port registry port 18110).
      # Upstream's binary defaults to all interfaces on :8295; set
      # BRAVE_SYNC_SERVER_HOST=0.0.0.0 or a LAN address only behind a TLS
      # reverse proxy. GOSYNC_LISTEN_ADDR, if set, overrides HOST:PORT.
      BRAVE_SYNC_SERVER_HOST=127.0.0.1
      BRAVE_SYNC_SERVER_PORT=18110
      #
      # Upstream requires both datastores; neither is bundled here.
      # ENV=local selects the standalone (non-cluster) Redis client.
      ENV=local
      REDIS_URL=127.0.0.1:6379
      #
      # DynamoDB (session/AWS_ENDPOINT style endpoint). Create TABLE_NAME
      # with schema/dynamodb/table.json from the pinned source tarball
      # (including the ClientIDDataTypeMtimeIndex GSI and the
      # ExpirationTime TTL) before first use. A local DynamoDB Local
      # endpoint ignores the signature but still requires non-empty
      # credentials; replace these placeholders for a real AWS table.
      AWS_REGION=us-west-2
      AWS_ENDPOINT=http://127.0.0.1:8000
      AWS_ACCESS_KEY_ID=replace-with-dynamodb-access-key
      AWS_SECRET_ACCESS_KEY=replace-with-dynamodb-secret-key
      TABLE_NAME=client-entity-dev
    ENV
    pkgshare.install "schema/dynamodb/table.json"
    (pkgshare/"brave-sync-server.env.example").write env_sample
    (var/"brave-sync-server").mkpath

    launcher = libexec/"brave-sync-server"
    launcher.write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the brave-sync-server Homebrew formula. Do not edit.
      set -euo pipefail

      BRAVE_SYNC_SERVER_VERSION="__VERSION__"
      SCRIPT_PATH="$(readlink -f -- "${BASH_SOURCE[0]}")"
      SCRIPT_DIR="$(dirname -- "$SCRIPT_PATH")"
      APP_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
      BRAVE_SYNC_SERVER_VAR_DEFAULT="__VAR__"
      REAL_BIN="$APP_ROOT/libexec/brave-sync-server.real"
      SAMPLE_ENV="$APP_ROOT/share/brave-sync-server/brave-sync-server.env.example"

      usage() {
        cat <<'USAGE'
      Usage: brave-sync-server [--help|--version]

      Brave Sync Server v2 (upstream brave/go-sync), a self-hosted sync
      endpoint for Brave browsers. The server exposes POST /v2/command/
      (Commit and GetUpdates, protobuf), GET /health-check and GET
      /metrics; Brave clients sign their own ed25519 access tokens.

      Configuration is read from environment variables, optionally loaded
      from:
        $BRAVE_SYNC_SERVER_VAR/brave-sync-server.env
      (BRAVE_SYNC_SERVER_VAR defaults to the keg var directory; the file is
      seeded on first start from share/brave-sync-server/brave-sync-server.env.example,
      mode 0600, and never overwritten on upgrade). Set
      BRAVE_SYNC_SERVER_ENV_FILE to use another path, or
      BRAVE_SYNC_SERVER_SKIP_ENV_FILE=1 when the service manager already
      exports the variables.

      Defaults:
        BRAVE_SYNC_SERVER_HOST=127.0.0.1
        BRAVE_SYNC_SERVER_PORT=18110
        GOSYNC_LISTEN_ADDR=$BRAVE_SYNC_SERVER_HOST:$BRAVE_SYNC_SERVER_PORT
        ENV=local
        REDIS_URL=127.0.0.1:6379
        AWS_REGION=us-west-2
        AWS_ENDPOINT=http://127.0.0.1:8000
        TABLE_NAME=client-entity-dev

      Upstream defaults the listener to all interfaces on :8295 and the
      Redis fallback to localhost:6397; this launcher binds loopback
      127.0.0.1:18110 (the tap port registry port). Redis (REDIS_URL) and
      DynamoDB (AWS_ENDPOINT/AWS_* + TABLE_NAME, table schema in
      share/brave-sync-server/table.json) are external and not bundled.
      Redis is addressed without AUTH by upstream's client, so keep it on
      loopback. The server speaks plain HTTP; put a TLS reverse proxy in
      front for any non-loopback use.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          usage
          exit 0
          ;;
        --version)
          printf 'brave-sync-server %s (upstream brave/go-sync)\n' "$BRAVE_SYNC_SERVER_VERSION"
          exit 0
          ;;
      esac

      VAR_DIR="${BRAVE_SYNC_SERVER_VAR:-$BRAVE_SYNC_SERVER_VAR_DEFAULT}"
      ENV_FILE="${BRAVE_SYNC_SERVER_ENV_FILE:-$VAR_DIR/brave-sync-server.env}"
      if [[ "${BRAVE_SYNC_SERVER_SKIP_ENV_FILE:-0}" != "1" ]]; then
        mkdir -p "$VAR_DIR"
        if [[ ! -s "$ENV_FILE" && -s "$SAMPLE_ENV" ]]; then
          (
            umask 077
            cp -- "$SAMPLE_ENV" "$ENV_FILE"
          )
          chmod 600 "$ENV_FILE"
        fi
        if [[ -r "$ENV_FILE" ]]; then
          set -a
          # shellcheck source=/dev/null
          source "$ENV_FILE"
          set +a
        fi
      fi

      export ENV="${ENV:-local}"
      export REDIS_URL="${REDIS_URL:-127.0.0.1:6379}"
      export AWS_REGION="${AWS_REGION:-us-west-2}"
      export AWS_ENDPOINT="${AWS_ENDPOINT:-http://127.0.0.1:8000}"
      export TABLE_NAME="${TABLE_NAME:-client-entity-dev}"
      BRAVE_SYNC_SERVER_HOST="${BRAVE_SYNC_SERVER_HOST:-127.0.0.1}"
      BRAVE_SYNC_SERVER_PORT="${BRAVE_SYNC_SERVER_PORT:-18110}"
      export GOSYNC_LISTEN_ADDR="${GOSYNC_LISTEN_ADDR:-${BRAVE_SYNC_SERVER_HOST}:${BRAVE_SYNC_SERVER_PORT}}"
      exec "$REAL_BIN" "$@"
    EOS
    inreplace launcher, "__VERSION__", version.to_s
    inreplace launcher, "__VAR__", (var/"brave-sync-server").to_s
    launcher.chmod 0755
    bin.install_symlink libexec/"brave-sync-server"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      builder: "go build (CGO_ENABLED=0, pinned master commit 76745a639255, " \
               "server listen addr patched for GOSYNC_LISTEN_ADDR)",
      config:  "var/brave-sync-server/brave-sync-server.env (loopback 127.0.0.1:18110; seeded from pkgshare sample)",
    )
  end

  post_install_steps do
    mkdir_p "brave-sync-server", base: :var
  end

  def caveats
    <<~EOS
      brave-sync-server (#{version}) is Brave's Go Sync server v2
      (brave/go-sync), built from pinned upstream master commit
      76745a639255. Upstream publishes no binary release assets and its
      latest version tag v0.1.21 is from 2023, so the formula builds the
      source tarball with Go. The single hardcoded listener line in
      server/server.go (`port := ":8295"`) is patched to honor
      GOSYNC_LISTEN_ADDR (defaulting to upstream's ":8295").

      The brew service binds loopback 127.0.0.1:18110 (the tap port
      registry port) via the launcher defaults and logs to
      #{var}/log/brave-sync-server.log. It speaks plain HTTP (upstream
      has no TLS listener); front it with your own TLS reverse proxy for
      any LAN or public use, and do not expose the loopback port raw.
      Read-only commands `brave-sync-server --help` and `--version` create
      no state.

      Configuration lives in the editable environment file:
        #{var}/brave-sync-server/brave-sync-server.env
      It is seeded on first start from the pristine password-free sample:
        #{pkgshare}/brave-sync-server.env.example
      (mode 0600; existing files are never overwritten on upgrade). Edit
      it to change BRAVE_SYNC_SERVER_HOST/BRAVE_SYNC_SERVER_PORT (or
      GOSYNC_LISTEN_ADDR, which overrides both) and then restart the
      service. The sample defaults to ENV=local, REDIS_URL=127.0.0.1:6379,
      AWS_ENDPOINT=http://127.0.0.1:8000 and TABLE_NAME=client-entity-dev.

      Two external datastores are required and NOT bundled by this
      formula:

      1. DynamoDB: the sync entity store. Upstream's docker-compose stack
         uses DynamoDB Local at AWS_ENDPOINT=http://127.0.0.1:8000 with
         AWS_REGION, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY and
         TABLE_NAME. Create TABLE_NAME using the pinned schema shipped at
         #{pkgshare}/table.json (upstream schema/dynamodb/table.json:
         ClientID/ID keys, the ClientIDDataTypeMtimeIndex GSI, and the
         ExpirationTime TTL enabled with `aws dynamodb update-time-to-live`).
         DynamoDB Local 2.x accepts non-empty placeholder credentials; use
         real IAM credentials only for a real AWS table. The sample's
         replace-with-* values must be changed (or the table pointed at a
         local DynamoDB) before sync requests work.

      2. Redis: sessions/cache/counters via REDIS_URL. upstream parses
         REDIS_URL as a comma-separated list of host:port addresses (not a
         URL with credentials) and sends no AUTH password; with ENV=local
         it uses a standalone client, otherwise a cluster client. Keep
         Redis loopback-only with protected-mode on; the server starts and
         answers /health-check even if Redis is unreachable, but sync
         operations fail. The historical fallback address localhost:6397
         in upstream cache/redis.go is not used by this launcher (it
         defaults to 127.0.0.1:6379).

      Brave Sync authentication is client-side: the browser generates an
      ed25519 key pair and signs short-lived access tokens; the server
      verifies the signature and enforces a one-day expiry (BLOCKED_CLIENT_IDS
      may be set in the env file). There is no admin UI, account database
      or default credential. Point a Brave client at
      https://<your-host>/v2 (or the loopback endpoint through your proxy)
      as its sync server, and back up both the DynamoDB table and the env
      file. Upstream's /metrics and optional PPROF_ENABLED pprof listener
      on :6061 are diagnostic surfaces; keep them off public exposure.

      Licence: MPL-2.0 (upstream brave/go-sync LICENSE).
    EOS
  end

  service do
    run [opt_bin/"brave-sync-server"]
    keep_alive true
    working_dir var
    environment_variables PATH:                   std_service_path_env,
                          BRAVE_SYNC_SERVER_HOST: "127.0.0.1",
                          BRAVE_SYNC_SERVER_PORT: "18110"
    log_path var/"log/brave-sync-server.log"
    error_log_path var/"log/brave-sync-server.log"
  end

  test do
    env = "BRAVE_SYNC_SERVER_VAR=#{testpath}/var"
    version_output = shell_output("#{env} #{bin}/brave-sync-server --version")
    assert_match "brave-sync-server #{version}", version_output
    help_output = shell_output("#{env} #{bin}/brave-sync-server --help")
    assert_match "Usage: brave-sync-server", help_output
    assert_match "127.0.0.1:18110", help_output
    assert_predicate libexec/"brave-sync-server.real", :executable?
    assert_predicate libexec/"brave-sync-server", :executable?
    assert_path_exists pkgshare/"brave-sync-server.env.example"
    assert_path_exists pkgshare/"table.json"
    # Read-only probes must not create the var tree or env file.
    refute_path_exists testpath/"var"
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
