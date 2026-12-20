class M3uEditor < Formula
  desc "Self-hosted IPTV playlist and EPG editor (M3U Editor)"
  homepage "https://github.com/m3ue/m3u-editor"
  url "https://github.com/m3ue/m3u-editor/archive/refs/tags/v0.14.10.tar.gz"
  sha256 "77ef750509da556cad8dd88affd1dae79a7b943c882ae3f743e57157d1a087f7"
  license any_of: ["CC-BY-NC-SA-4.0", "MIT"]

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Text-keg Docker Compose wrapper, verified against the pinned v0.14.9
  # source tarball and m3ue/m3u-proxy v0.5.3 (2026-11-25). Upstream's only
  # supported self-hosted install is Docker: the release publishes zero
  # assets, and the image runtime is a 546-line start-container entrypoint
  # plus supervisord running eleven programs (nginx, PHP-FPM, Redis,
  # Horizon, Reverb, cron, migrations/webhook one-shots, embedded PostgreSQL
  # 17/18, and the separate Python m3u-proxy). Rebuilding that lifecycle as
  # native shell would be a second, divergent implementation of container
  # machinery; this formula therefore mirrors upstream's compose deployment
  # assets instead of shipping an invented native supervisor. No PHP, Node,
  # Python or database binary is installed by the keg, and no container
  # entrypoint is rewritten: the launcher drives Docker Compose over
  # upstream's published, pinned release images.
  #
  # The two upstream-supported compose shapes are packaged under
  # libexec/compose:
  #   * proxy.yml (default, upstream-recommended modular deployment):
  #     sparkison/m3u-editor:0.14.9 (embedded PostgreSQL 17) +
  #     sparkison/m3u-proxy:0.5.3 (hardware acceleration available) +
  #     redis:alpine3.22 on an internal network. Only the editor port is
  #     published, bound to 127.0.0.1:18154 (upstream defaults all
  #     interfaces on 36400 for LAN players).
  #   * aio.yml: one sparkison/m3u-editor:0.14.9 container with embedded
  #     PostgreSQL, Redis and m3u-proxy (upstream documents no hardware
  #     acceleration in this shape). Upstream's AIO compose derives the
  #     embedded Redis password from M3U_PROXY_TOKEN, not REDIS_PASSWORD.
  #
  # Image tags were verified live on Docker Hub at packaging time:
  #   sparkison/m3u-editor:0.14.9 manifest digest
  #     sha256:4fb35fa6cd2f4d5c76370c455980ecc0a1c187238676fc0ec036e146312716f9
  #   sparkison/m3u-proxy:0.5.3 manifest digest
  #     sha256:572b467cdb8c79fe909311f38ac3e52a49e7c46d7cb48bc12084140744226f88
  #   redis:alpine3.22 manifest digest
  #     sha256:0c0e8ac24792a847348f32f0f319315f450ce05b497cc5ca73aaaa60021e3b45
  # The proxy is a separate upstream repository/release train, so
  # M3U_PROXY_VERSION is bumped deliberately after verifying compatibility
  # (upstream's Dockerfile clones a proxy branch tip at image build time).
  #
  # License: the repository LICENSE and README state CC BY-NC-SA 4.0, while
  # the Dockerfile labels the image MIT and composer.json carries the Laravel
  # skeleton's MIT declaration. Both SPDX identifiers are listed in the
  # formula line above; review upstream terms (non-commercial) before use.
  depends_on :linux

  # m3ue/m3u-proxy release paired with m3u-editor v0.14.9 (v0.5.3, 2026-11-25).
  M3U_PROXY_VERSION = "0.5.3".freeze

  def install
    # The pinned source tarball is provenance for the adapted compose files
    # and sample below; its LICENSE and upstream README are installed for
    # audit/reference. No application code is compiled into the keg.
    pkgshare.install "LICENSE"
    pkgshare.install "README.md" => "README.upstream.md"

    (libexec/"compose").mkpath

    # Modular (recommended) deployment adapted from upstream
    # docker-compose.proxy.yml: images pinned by exact release tags, every
    # secret required (no upstream "changeme" fallback), data/storage bind
    # mounts relative to the launcher project directory (var/m3u-editor),
    # and only the editor port published, loopback by default on 18154.
    (libexec/"compose/proxy.yml").write <<~'YAML'
      services:
        m3u-editor:
          image: sparkison/m3u-editor:__EDITOR_VERSION__
          environment:
            - TZ=${TZ:-Etc/UTC}
            - APP_URL=${APP_URL:?APP_URL is required}
            - APP_PORT=${APP_PORT:?APP_PORT is required}
            - ENABLE_POSTGRES=true
            - PG_DATABASE=${PG_DATABASE:-m3ue}
            - PG_USER=${PG_USER:-m3ue}
            - PG_PASSWORD=${PG_PASSWORD:?PG_PASSWORD is required}
            - PG_PORT=5432
            - POSTGRES_VERSION=${POSTGRES_VERSION:-17}
            - POSTGRES_ROLLBACK=${POSTGRES_ROLLBACK:-false}
            - PG_CLIENT_VERSION=${PG_CLIENT_VERSION:-}
            - DB_CONNECTION=pgsql
            - DB_HOST=localhost
            - DB_PORT=5432
            - DB_DATABASE=${PG_DATABASE:-m3ue}
            - DB_USERNAME=${PG_USER:-m3ue}
            - DB_PASSWORD=${PG_PASSWORD:?PG_PASSWORD is required}
            - REDIS_ENABLED=false
            - REDIS_SERVER_PORT=${REDIS_PORT:-6379}
            - REDIS_HOST=redis
            - REDIS_PASSWORD=${REDIS_PASSWORD:?REDIS_PASSWORD is required}
            - M3U_PROXY_ENABLED=false
            - M3U_PROXY_PORT=${M3U_PROXY_PORT:-38085}
            - M3U_PROXY_HOST=m3u-proxy
            - M3U_PROXY_TOKEN=${M3U_PROXY_TOKEN:?M3U_PROXY_TOKEN is required}
          volumes:
            - ./data:/var/www/config
            - pgdata:/var/lib/postgresql/data
            - ./storage:/var/www/html/storage/app/public
          ports:
            - "${M3U_EDITOR_BIND_HOST:?M3U_EDITOR_BIND_HOST is required}:${APP_PORT:?APP_PORT is required}:${APP_PORT:?APP_PORT is required}"
          restart: unless-stopped
          networks:
            - m3u-network
          depends_on:
            m3u-proxy:
              condition: service_healthy
            redis:
              condition: service_healthy
          healthcheck:
            test: ["CMD", "curl", "-f", "http://127.0.0.1:${APP_PORT:?APP_PORT is required}/up"]
            interval: 30s
            timeout: 10s
            retries: 5
            start_period: 60s

        m3u-proxy:
          image: sparkison/m3u-proxy:__PROXY_VERSION__
          environment:
            - API_TOKEN=${M3U_PROXY_TOKEN:?M3U_PROXY_TOKEN is required}
            - PORT=${M3U_PROXY_PORT:-38085}
            - REDIS_ENABLED=true
            - REDIS_PORT=${REDIS_PORT:-6379}
            - REDIS_HOST=redis
            - REDIS_PASSWORD=${REDIS_PASSWORD:?REDIS_PASSWORD is required}
            - REDIS_DB=6
            - ENABLE_REDIS_POOLING=true
            - LOG_LEVEL=INFO
          restart: unless-stopped
          networks:
            - m3u-network
          depends_on:
            redis:
              condition: service_healthy
          healthcheck:
            test: ["CMD-SHELL", "curl -fsS \"http://127.0.0.1:${M3U_PROXY_PORT:-38085}/health?api_token=$$API_TOKEN\" >/dev/null"]
            interval: 30s
            timeout: 2s
            retries: 12
            start_period: 10s

        redis:
          image: redis:alpine3.22
          environment:
            REDISCLI_AUTH: ${REDIS_PASSWORD:?REDIS_PASSWORD is required}
          volumes:
            - redis-data:/data
          restart: unless-stopped
          command:
            - redis-server
            - --port
            - "6379"
            - --requirepass
            - "${REDIS_PASSWORD:?REDIS_PASSWORD is required}"
            - --appendonly
            - "no"
            - --save
            - ""
            - --maxmemory
            - 256mb
            - --maxmemory-policy
            - allkeys-lru
            - --loglevel
            - warning
          networks:
            - m3u-network
          healthcheck:
            test: ["CMD", "redis-cli", "-p", "6379", "ping"]
            interval: 10s
            timeout: 5s
            retries: 3
            start_period: 10s

      networks:
        m3u-network:
          driver: bridge

      volumes:
        pgdata: {}
        redis-data: {}
    YAML

    # All-in-one deployment adapted from upstream docker-compose.aio.yml:
    # single editor image with embedded PostgreSQL, Redis and m3u-proxy.
    # Upstream's AIO shape wires the embedded Redis password to
    # M3U_PROXY_TOKEN (redis-server --requirepass ${M3U_PROXY_TOKEN});
    # REDIS_PASSWORD is therefore unused in this file, matching upstream.
    (libexec/"compose/aio.yml").write <<~YAML
      services:
        m3u-editor:
          image: sparkison/m3u-editor:__EDITOR_VERSION__
          environment:
            - TZ=${TZ:-Etc/UTC}
            - APP_URL=${APP_URL:?APP_URL is required}
            - APP_PORT=${APP_PORT:?APP_PORT is required}
            - ENABLE_POSTGRES=true
            - PG_DATABASE=${PG_DATABASE:-m3ue}
            - PG_USER=${PG_USER:-m3ue}
            - PG_PASSWORD=${PG_PASSWORD:?PG_PASSWORD is required}
            - PG_PORT=5432
            - POSTGRES_VERSION=${POSTGRES_VERSION:-17}
            - POSTGRES_ROLLBACK=${POSTGRES_ROLLBACK:-false}
            - PG_CLIENT_VERSION=${PG_CLIENT_VERSION:-}
            - DB_CONNECTION=pgsql
            - DB_HOST=localhost
            - DB_PORT=5432
            - DB_DATABASE=${PG_DATABASE:-m3ue}
            - DB_USERNAME=${PG_USER:-m3ue}
            - DB_PASSWORD=${PG_PASSWORD:?PG_PASSWORD is required}
            - REDIS_ENABLED=true
            - REDIS_SERVER_PORT=36790
            - REDIS_HOST=localhost
            - REDIS_PASSWORD=${M3U_PROXY_TOKEN:?M3U_PROXY_TOKEN is required}
            - M3U_PROXY_ENABLED=true
            - M3U_PROXY_PORT=${M3U_PROXY_PORT:-38085}
            - M3U_PROXY_HOST=localhost
            - M3U_PROXY_TOKEN=${M3U_PROXY_TOKEN:?M3U_PROXY_TOKEN is required}
          volumes:
            - ./data:/var/www/config
            - pgdata:/var/lib/postgresql/data
            - ./storage:/var/www/html/storage/app/public
          ports:
            - "${M3U_EDITOR_BIND_HOST:?M3U_EDITOR_BIND_HOST is required}:${APP_PORT:?APP_PORT is required}:${APP_PORT:?APP_PORT is required}"
          restart: unless-stopped
          healthcheck:
            test: ["CMD", "curl", "-f", "http://127.0.0.1:${APP_PORT:?APP_PORT is required}/up"]
            interval: 30s
            timeout: 10s
            retries: 5
            start_period: 60s

      volumes:
        pgdata: {}
    YAML

    # Pristine, placeholder-bearing sample for the editable mode-0600
    # runtime env file. Both the brew launcher and the ProxmoxVE installer
    # seed from this file only when the runtime env file is absent and
    # never overwrite/regenerate an existing file.
    (pkgshare/"m3u-editor.env.example").write <<~ENV
      # M3U Editor runtime environment (mode 0600). Generated secrets are
      # real: never print or commit this file, and back it up with the
      # PostgreSQL volume and ./data + ./storage trees.
      # M3U_EDITOR_MODE: proxy (modular: editor + m3u-proxy + redis) or aio
      # (single container; no hardware acceleration). M3U_EDITOR_BIND_HOST
      # and APP_PORT control the published editor listener (loopback default).
      # APP_URL is the public origin used for generated links; edit it to your
      # HTTPS reverse-proxy origin before LAN/public use.
      # In aio mode the embedded Redis password is M3U_PROXY_TOKEN, matching
      # upstream docker-compose.aio.yml; REDIS_PASSWORD is then unused.
      M3U_EDITOR_MODE=__M3U_EDITOR_MODE__
      M3U_EDITOR_BIND_HOST=__M3U_EDITOR_BIND_HOST__
      APP_PORT=__APP_PORT__
      APP_URL=__APP_URL__
      TZ=Etc/UTC
      PG_DATABASE=m3ue
      PG_USER=m3ue
      PG_PASSWORD=__PG_PASSWORD__
      REDIS_PASSWORD=__REDIS_PASSWORD__
      M3U_PROXY_TOKEN=__M3U_PROXY_TOKEN__
    ENV

    (libexec/"m3u-editor").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the m3u-editor Homebrew formula. Do not edit.
      set -euo pipefail

      M3U_EDITOR_VERSION="__VERSION__"
      M3U_EDITOR_PROXY_VERSION="__PROXY_VERSION__"
      M3U_EDITOR_VAR_DEFAULT="__VAR_DEFAULT__"
      M3U_EDITOR_BIND_HOST_DEFAULT="127.0.0.1"
      M3U_EDITOR_PORT_DEFAULT="18154"
      M3U_EDITOR_MODE_DEFAULT="proxy"

      M3U_EDITOR_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      M3U_EDITOR_COMPOSE_DIR="$M3U_EDITOR_LIBEXEC/compose"
      M3U_EDITOR_SAMPLE_ENV="$M3U_EDITOR_LIBEXEC/../share/m3u-editor/m3u-editor.env.example"
      M3U_EDITOR_VAR_ROOT="${M3U_EDITOR_VAR:-$M3U_EDITOR_VAR_DEFAULT}"
      M3U_EDITOR_ENV_FILE="${M3U_EDITOR_ENV_FILE:-$M3U_EDITOR_VAR_ROOT/m3u-editor.env}"

      die() {
        printf 'm3u-editor: %s\n' "$*" >&2
        exit 1
      }

      usage() {
        cat <<USAGE
      Usage: m3u-editor [command]

      Text-keg Docker Compose launcher for M3U Editor ${M3U_EDITOR_VERSION}
      (upstream m3ue/m3u-editor; proxy ${M3U_EDITOR_PROXY_VERSION}). The keg ships
      no application binaries or rewritten entrypoint: it runs upstream's
      published images with adapted compose files under:
        ${M3U_EDITOR_COMPOSE_DIR}

      Commands:
        start        Run Docker Compose in the foreground (brew service default)
        up           Start the stack detached (docker compose up -d)
        down | stop  Stop and remove the containers (named volumes preserved)
        pull         Pull the pinned images for the selected mode
        init-env     Seed the editable env file from the packaged sample if absent
        print-compose [proxy|aio]
                     Print the selected compose file without requiring Docker
        --version    Print launcher/upstream/image versions
        --help       Show this help

      Host requirements: Docker Engine with the Compose v2 plugin (docker compose)
      on PATH, plus network access to Docker Hub to pull:
        sparkison/m3u-editor:${M3U_EDITOR_VERSION} (embedded PostgreSQL 17)
        sparkison/m3u-proxy:${M3U_EDITOR_PROXY_VERSION} and redis:alpine3.22 in proxy mode
      Mode is selected by M3U_EDITOR_MODE=proxy (default) or aio (single container,
      no hardware acceleration). The editor port is published on
      M3U_EDITOR_BIND_HOST:APP_PORT (default 127.0.0.1:18154; upstream default is
      0.0.0.0:36400 for LAN players). Runtime env file (mode 0600):
        ${M3U_EDITOR_ENV_FILE}
      The file is seeded once from ${M3U_EDITOR_SAMPLE_ENV} with generated
      M3U_PROXY_TOKEN, PG_PASSWORD and REDIS_PASSWORD values and is never
      regenerated over an existing file. Never print or commit its secrets.
      USAGE
      }

      random_hex() {
        local bytes="${1:-32}"
        if command -v openssl >/dev/null 2>&1; then
          openssl rand -hex "$bytes"
        else
          od -An -N"$bytes" -tx1 /dev/urandom | tr -d ' \n'
        fi
      }

      host_valid() {
        local host="$1" o1 o2 o3 o4 octet
        case "$host" in
        0.0.0.0 | localhost)
          return 0
          ;;
        *)
          # Anything else falls through to the dotted-quad IPv4 check below.
          ;;
        esac
        if [[ "$host" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
          o1="${BASH_REMATCH[1]}"
          o2="${BASH_REMATCH[2]}"
          o3="${BASH_REMATCH[3]}"
          o4="${BASH_REMATCH[4]}"
          for octet in "$o1" "$o2" "$o3" "$o4"; do
            if ((10#$octet > 255)); then
              return 1
            fi
          done
          return 0
        fi
        return 1
      }

      port_valid() {
        local port="$1"
        case "$port" in
        '' | *[!0-9]*)
          return 1
          ;;
        *)
          # All-digit port passes through; the range check below applies.
          ;;
        esac
        ((10#$port >= 1 && 10#$port <= 65535))
      }

      mode_valid() {
        case "$1" in
        proxy | aio)
          return 0
          ;;
        *)
          return 1
          ;;
        esac
      }

      env_value() {
        local key="$1" file="$2"
        sed -n "s/^${key}=//p" "$file" 2>/dev/null | tail -n 1
      }

      effective_setting() {
        local key="$1" default="$2" value=""
        if [[ -n "${!key:-}" ]]; then
          value="${!key}"
        elif [[ -s "$M3U_EDITOR_ENV_FILE" ]]; then
          value="$(env_value "$key" "$M3U_EDITOR_ENV_FILE")"
        fi
        printf '%s\n' "${value:-$default}"
      }

      seed_env_file() {
        local env_file="$1" host="$2" port="$3" mode="$4" app_url="$5"
        if [[ -s "$env_file" ]]; then
          chmod 600 "$env_file" 2>/dev/null || true
          return 0
        fi
        [[ -f "$M3U_EDITOR_SAMPLE_ENV" ]] || die "missing packaged env sample: $M3U_EDITOR_SAMPLE_ENV"
        local token pg_password redis_password content tmpfile
        token="$(random_hex 32)"
        pg_password="$(random_hex 32)"
        redis_password="$(random_hex 32)"
        content="$(<"$M3U_EDITOR_SAMPLE_ENV")"
        content="${content//__M3U_EDITOR_MODE__/$mode}"
        content="${content//__M3U_EDITOR_BIND_HOST__/$host}"
        content="${content//__APP_PORT__/$port}"
        content="${content//__APP_URL__/$app_url}"
        content="${content//__PG_PASSWORD__/$pg_password}"
        content="${content//__REDIS_PASSWORD__/$redis_password}"
        content="${content//__M3U_PROXY_TOKEN__/$token}"
        mkdir -p "$(dirname -- "$env_file")"
        tmpfile="$(umask 077; mktemp "$(dirname -- "$env_file")/.m3u-editor.env.XXXXXX")"
        if ! printf '%s\n' "$content" >"$tmpfile"; then
          rm -f -- "$tmpfile"
          die "could not write env file: $env_file"
        fi
        chmod 600 "$tmpfile"
        mv -f -- "$tmpfile" "$env_file"
        unset token pg_password redis_password content
      }

      load_env_file() {
        local file="$1" line key value
        [[ -s "$file" ]] || return 0
        while IFS= read -r line || [[ -n "$line" ]]; do
          [[ -z "$line" || "$line" == \#* ]] && continue
          [[ "$line" == *=* ]] || continue
          key="${line%%=*}"
          value="${line#*=}"
          [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
          if [[ -z "${!key+x}" ]]; then
            export "$key=$value"
          fi
        done <"$file"
      }

      prepare_runtime() {
        local host port mode app_url
        host="$(effective_setting M3U_EDITOR_BIND_HOST "$M3U_EDITOR_BIND_HOST_DEFAULT")"
        port="$(effective_setting APP_PORT "$M3U_EDITOR_PORT_DEFAULT")"
        mode="$(effective_setting M3U_EDITOR_MODE "$M3U_EDITOR_MODE_DEFAULT")"
        host_valid "$host" || die "invalid M3U_EDITOR_BIND_HOST: $host (expected an IPv4 address, 0.0.0.0, or localhost)"
        port_valid "$port" || die "invalid APP_PORT: $port (expected 1-65535)"
        mode_valid "$mode" || die "invalid M3U_EDITOR_MODE: $mode (expected proxy or aio)"
        app_url="$(effective_setting M3U_EDITOR_APP_URL "http://localhost:${port}")"
        seed_env_file "$M3U_EDITOR_ENV_FILE" "$host" "$port" "$mode" "$app_url"
        chmod 600 "$M3U_EDITOR_ENV_FILE"
        load_env_file "$M3U_EDITOR_ENV_FILE"
        export M3U_EDITOR_BIND_HOST="${M3U_EDITOR_BIND_HOST:-$host}"
        export APP_PORT="${APP_PORT:-$port}"
        export M3U_EDITOR_MODE="${M3U_EDITOR_MODE:-$mode}"
        mkdir -p "$M3U_EDITOR_VAR_ROOT/data" "$M3U_EDITOR_VAR_ROOT/storage"
      }

      compose_file_for_mode() {
        case "$1" in
        proxy)
          printf '%s\n' "$M3U_EDITOR_COMPOSE_DIR/proxy.yml"
          ;;
        aio)
          printf '%s\n' "$M3U_EDITOR_COMPOSE_DIR/aio.yml"
          ;;
        *)
          return 1
          ;;
        esac
      }

      print_compose() {
        local mode="${1:-}"
        if [[ -z "$mode" ]]; then
          mode="$(effective_setting M3U_EDITOR_MODE "$M3U_EDITOR_MODE_DEFAULT")"
        fi
        mode_valid "$mode" || die "invalid M3U_EDITOR_MODE: $mode (expected proxy or aio)"
        local compose_file
        compose_file="$(compose_file_for_mode "$mode")"
        [[ -f "$compose_file" ]] || die "missing compose file: $compose_file"
        cat "$compose_file"
      }

      require_docker() {
        command -v docker >/dev/null 2>&1 || die "Docker Engine is required (docker not found on PATH); install Docker with the Compose v2 plugin"
        docker compose version >/dev/null 2>&1 || die "Docker Compose v2 plugin is required (docker compose version failed)"
      }

      compose() {
        local compose_file
        compose_file="$(compose_file_for_mode "${M3U_EDITOR_MODE:-$M3U_EDITOR_MODE_DEFAULT}")"
        [[ -f "$compose_file" ]] || die "missing compose file: $compose_file"
        (
          cd "$M3U_EDITOR_VAR_ROOT"
          exec docker compose \
            --project-name m3u-editor \
            --project-directory "$M3U_EDITOR_VAR_ROOT" \
            --env-file "$M3U_EDITOR_ENV_FILE" \
            -f "$compose_file" \
            "$@"
        )
      }

      cmd="${1:-start}"
      case "$cmd" in
      -h | --help | help)
        usage
        ;;
      --version | version)
        printf 'm3u-editor %s (upstream m3ue/m3u-editor %s; images sparkison/m3u-editor:%s, sparkison/m3u-proxy:%s)\n' \
          "$M3U_EDITOR_VERSION" "$M3U_EDITOR_VERSION" "$M3U_EDITOR_VERSION" "$M3U_EDITOR_PROXY_VERSION"
        ;;
      init-env)
        prepare_runtime
        printf '%s\n' "$M3U_EDITOR_ENV_FILE"
        ;;
      print-compose)
        shift
        print_compose "${1:-}"
        ;;
      pull)
        prepare_runtime
        require_docker
        compose pull
        ;;
      up)
        prepare_runtime
        require_docker
        compose up -d --remove-orphans
        ;;
      down | stop)
        prepare_runtime
        require_docker
        compose down --remove-orphans
        ;;
      start)
        prepare_runtime
        require_docker
        compose up --remove-orphans
        ;;
      *)
        die "unknown command: $cmd (try --help)"
        ;;
      esac
    EOS
    chmod 0755, libexec/"m3u-editor"

    {
      "__VERSION__"       => version.to_s,
      "__PROXY_VERSION__" => M3U_PROXY_VERSION,
      "__VAR_DEFAULT__"   => var.to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"m3u-editor", placeholder, escaped
    end
    inreplace libexec/"compose/proxy.yml", "__EDITOR_VERSION__", version.to_s
    inreplace libexec/"compose/proxy.yml", "__PROXY_VERSION__", M3U_PROXY_VERSION
    inreplace libexec/"compose/aio.yml", "__EDITOR_VERSION__", version.to_s

    bin.install_symlink libexec/"m3u-editor"

    (var/"m3u-editor").mkpath
    (var/"log").mkpath

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "docker-compose",
      images:  [
        "sparkison/m3u-editor:#{version}",
        "sparkison/m3u-proxy:#{M3U_PROXY_VERSION}",
        "redis:alpine3.22",
      ],
      compose: "libexec/compose/{proxy,aio}.yml",
    )
  end

  def caveats
    <<~EOS
      M3U Editor is a Laravel/Filament IPTV playlist and EPG editor whose
      only upstream-supported self-hosted install is Docker Compose. This
      tap package is a text-keg Docker wrapper, not a native build: the keg
      contains the shell launcher, adapted compose files and an env sample,
      and runs upstream's published images unchanged with the image's own
      start-container/supervisord lifecycle.

      Required host runtime: Docker Engine with the Compose v2 plugin
      (docker compose) on PATH, and network access to Docker Hub to pull
      the pinned images:
        sparkison/m3u-editor:#{version}   (embedded PostgreSQL 17)
        sparkison/m3u-proxy:#{M3U_PROXY_VERSION}    (proxy mode; hardware acceleration available)
        redis:alpine3.22        (proxy mode)
      Mode is M3U_EDITOR_MODE=proxy (default, upstream-recommended modular
      deployment) or aio (single container; upstream documents no hardware
      acceleration in that shape). No PHP/Node/Python/PostgreSQL package is
      installed by this formula and no image entrypoint is reimplemented.

      The runtime env file is
        #{var}/m3u-editor/m3u-editor.env
      (mode 0600). On first use the launcher seeds it from the packaged
      sample at #{pkgshare}/m3u-editor.env.example and generates random
      M3U_PROXY_TOKEN, PG_PASSWORD and REDIS_PASSWORD values with openssl
      (or od /dev/urandom). It never overwrites or regenerates an existing
      file: keep the file and its secrets with the PostgreSQL Docker volume
      (pgdata) and the #{var}/m3u-editor/data and storage trees. In aio
      mode the embedded Redis password comes from M3U_PROXY_TOKEN, matching
      upstream docker-compose.aio.yml; REDIS_PASSWORD is then unused.

      The brew service binds 127.0.0.1:18154 (M3U_EDITOR_BIND_HOST and
      APP_PORT in the env file; upstream's Docker default publishes all
      interfaces on 36400 for LAN players). The packaged service has no TLS
      listener. Do not expose the port raw to the internet: front it with
      your own TLS reverse proxy for any LAN/public use. Edit APP_URL in the
      env file to your public HTTPS origin so generated links match.

      First login: upstream ships the default credentials admin / admin
      (v0.8.x+). Change the password immediately after the first login before
      exposing the service beyond loopback; nothing in this package changes
      it automatically. M3U Editor is designed to publish M3U/Xtream/EPG
      endpoints to LAN media players — if you change the bind beyond
      loopback, restrict the port to trusted networks or front it with TLS.

      Lifecycle:
        brew services start heretek-ai/tap/m3u-editor
        m3u-editor print-compose [proxy|aio]
        m3u-editor pull
        m3u-editor up
        m3u-editor down
      The brew service runs `m3u-editor` (foreground docker compose up);
      `m3u-editor up`/`down` are the detached equivalents used by the
      ProxmoxVE installer's oneshot unit. Logs stream to
      #{var}/log/m3u-editor.log and `docker compose -p m3u-editor logs`.

      Data persistence: /var/www/config is bind-mounted from
      #{var}/m3u-editor/data, uploaded assets from #{var}/m3u-editor/storage,
      and embedded PostgreSQL from the Docker named volume pgdata (proxy mode
      also uses the redis-data named volume). `brew uninstall m3u-editor`
      does not delete these; back them up together with the env file.

      License honesty: the upstream repository LICENSE/README declare
      CC BY-NC-SA 4.0 (non-commercial, share-alike), while the Dockerfile
      labels the image MIT and composer.json carries the Laravel skeleton's
      MIT declaration. The formula metadata lists both SPDX identifiers;
      review upstream terms before commercial or organisational use.

      The standalone package (pkg/packages.json) carries the same launcher,
      compose assets and env sample for root consumption inside LXCs; the
      host must provide Docker Engine + Compose v2. No standalone release is
      published until the tap build workflow runs for m3u-editor.
    EOS
  end

  service do
    run [opt_bin/"m3u-editor", "start"]
    keep_alive true
    working_dir var
    environment_variables PATH:                 std_service_path_env,
                          M3U_EDITOR_BIND_HOST: "127.0.0.1",
                          APP_PORT:             "18154",
                          M3U_EDITOR_MODE:      "proxy"
    log_path var/"log/m3u-editor.log"
    error_log_path var/"log/m3u-editor.log"
  end

  test do
    help = shell_output("#{bin}/m3u-editor --help")
    assert_match "Usage: m3u-editor", help
    assert_match "docker compose", help
    assert_match "18154", help

    version_out = shell_output("#{bin}/m3u-editor --version")
    assert_match "m3u-editor #{version} (upstream m3ue/m3u-editor #{version}", version_out
    assert_match "sparkison/m3u-editor:#{version}", version_out
    assert_match "sparkison/m3u-proxy:#{M3U_PROXY_VERSION}", version_out

    # Compose assets: print-compose works without Docker and shows the
    # pinned images, required-secret interpolation and loopback default.
    proxy = shell_output("#{bin}/m3u-editor print-compose proxy")
    assert_match "sparkison/m3u-editor:#{version}", proxy
    assert_match "sparkison/m3u-proxy:#{M3U_PROXY_VERSION}", proxy
    assert_match "redis:alpine3.22", proxy
    assert_match "M3U_EDITOR_BIND_HOST:?M3U_EDITOR_BIND_HOST is required", proxy
    assert_match "APP_PORT:?APP_PORT is required", proxy
    refute_match "changeme", proxy
    aio = shell_output("#{bin}/m3u-editor print-compose aio")
    assert_match "sparkison/m3u-editor:#{version}", aio
    refute_match "sparkison/m3u-proxy", aio
    refute_match "changeme", aio

    # Seeding: init-env creates a mode-0600 env file from the packaged
    # sample with generated secrets, prints only the path, and preserves
    # the file on a second run.
    env_file = testpath/"m3u-editor.env"
    seed_env = {
      "M3U_EDITOR_VAR"      => (testpath/"var").to_s,
      "M3U_EDITOR_ENV_FILE" => env_file.to_s,
    }
    prefix = seed_env.map { |k, v| "#{k}=#{v}" }.join(" ")
    out = shell_output("#{prefix} #{bin}/m3u-editor init-env")
    assert_match env_file.to_s, out
    assert_path_exists env_file
    assert_equal "600", format("%o", env_file.stat.mode & 0777)
    first = env_file.read
    assert_match(/^M3U_EDITOR_MODE=proxy$/, first)
    assert_match(/^M3U_EDITOR_BIND_HOST=127\.0\.0\.1$/, first)
    assert_match(/^APP_PORT=18154$/, first)
    assert_match(%r{^APP_URL=http://localhost:18154$}, first)
    refute_match(/__[A-Z_]+__/, first)
    assert_match(/^M3U_PROXY_TOKEN=[0-9a-f]{64}$/, first)
    assert_match(/^PG_PASSWORD=[0-9a-f]{64}$/, first)
    assert_match(/^REDIS_PASSWORD=[0-9a-f]{64}$/, first)
    refute_match(/[0-9a-f]{64}/, out)
    shell_output("#{prefix} #{bin}/m3u-editor init-env")
    assert_equal first, env_file.read

    assert_path_exists pkgshare/"m3u-editor.env.example"
    assert_path_exists libexec/"compose/proxy.yml"
    assert_path_exists libexec/"compose/aio.yml"
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "docker-compose", manifest["runtime"]
  end
end
