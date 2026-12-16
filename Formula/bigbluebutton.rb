class Bigbluebutton < Formula
  desc "Open-source virtual classroom for online teaching and learning (Docker stack)"
  homepage "https://github.com/bigbluebutton/docker"
  url "https://github.com/bigbluebutton/docker/archive/94534da7abf67bd47835d21e154e45ad56be60a8.tar.gz"
  version "4.0.3.20261121141321-git94534da"
  sha256 "ca9a737cab42ce810deb9bfe594322eca9fc0e8330aa6870924010609e2cd0b5"
  license "LGPL-3.0-only"

  livecheck do
    skip "Tracks pinned bigbluebutton/docker commit; upstream publishes no tags or releases"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on :linux

  # Honest assessment, verified against the pinned commit 94534da
  # (bigbluebutton/docker branch bbb-4.0.3, 2026-11-21):
  # BigBlueButton upstream (bigbluebutton/bigbluebutton v4.0.8) is not a
  # single binary or Homebrew-buildable package. Its canonical deployment
  # is the Ubuntu-only bbb-install.sh host stack: bbb-web, Akka apps,
  # FreeSWITCH, LiveKit, bbb-webrtc-sfu, bbb-graphql-server/actions/
  # middleware, bbb-shared-notes-server, export-annotations, nginx,
  # PostgreSQL, Redis, Hasura/GraphQL, LibreOffice/Collabora, coturn and
  # Greenlight, distributed as apt packages. That stack cannot be staged
  # as a portable relocatable keg on a generic Debian/Homebrew host.
  #
  # This formula therefore implements the issue as a text-keg/script-only
  # wrapper around the community-maintained bigbluebutton/docker project
  # (the same stack upstream docs point container users at). It mirrors the
  # pinned Docker Compose assets (sample.env, docker-compose.tmpl.yml,
  # conf/, mod/, repos/tags, scripts/generate-compose) and does NOT bundle
  # any ELF binary, JVM/Python runtime, or container image. The keg holds
  # only text plus upstream's default.pdf plus a self-locating launcher.
  #
  # Behaviour of the launcher:
  #   * `bigbluebutton render` seeds <var>/.env (mode 0600) from the
  #     packaged sample.env on first run, generating random SHARED_SECRET,
  #     RAILS_SECRET, POSTGRESQL_SECRET, LIVEKIT_SECRET, TURN_SECRET and
  #     PAGE_TOKEN_SECRET values once; reruns and upgrades preserve the
  #     existing .env and any conf/ edits, never regenerating secrets.
  #     Fresh seeds default DOMAIN=localhost, EXTERNAL_IPv4=127.0.0.1 and
  #     disable upstream's automatic HTTPS proxy and coturn
  #     (ENABLE_HTTPS_PROXY=false, ENABLE_COTURN=false) so the tap can
  #     bind loopback without privileged ports or Let's Encrypt.
  #   * It seeds conf/bbb-html5.yml and conf/bbb-web.properties from the
  #     same content upstream scripts/functions.sh normally creates, and
  #     copies missing mod/ and repos/ assets from the keg.
  #   * It renders upstream docker-compose.tmpl.yml with a small awk
  #     renderer that mirrors scripts/generate-compose (Go-template
  #     if/else/end + .Env substitutions; tags come from packaged
  #     repos/tags and BBB_BUILD_TAG from scripts/generate-compose), so it
  #     does not pull jwilder/dockerize merely to render YAML. The rendered
  #     YAML adds one host port mapping <BIGBLUEBUTTON_HOST>:<BIGBLUEBUTTON_PORT>:48087
  #     next to upstream's 127.0.0.1:48087:48087 nginx entry, giving the
  #     tap's loopback 127.0.0.1:18112 endpoint (upstream 48087 is its
  #     documented external-reverse-proxy port).
  #   * `bigbluebutton up` requires Docker Engine >= 23 with the Compose v2
  #     plugin on PATH (not bundled) and runs `docker compose up -d --no-build`
  #     in the runtime tree; `up --foreground` is what the brew service
  #     runs. The stack pulls upstream Docker Hub images
  #     (alangecker/bbb-docker-*, redis:8.10-alpine, postgres:16-alpine,
  #     bigbluebutton/greenlight:v3.9.0.1, coturn/coturn:4.18.0-alpine,
  #     collabora/code:latest, caddy:2.11), uses host networking for
  #     FreeSWITCH/LiveKit/coturn and NET_ADMIN/SYS_NICE/SYS_RESOURCE
  #     capabilities, and its data lives under <var>/data plus PostgreSQL
  #     and Redis state under <var>. No containers or images are staged in
  #     the bottle or standalone tarball.
  #
  # Honest scope limits: this is not a turnkey production replacement for
  # upstream's Ubuntu bbb-install.sh on a dedicated host. Upstream's
  # Docker README says NAT is unsupported, requires a public IPv4, host
  # networking, firewall allowance for its 10.7.7.0/24 bridge and public
  # media ports; a fresh loopback seed is suitable for local evaluation
  # and behind an operator TLS reverse proxy, not direct internet serving.
  # Real meetings need public media/UDP reachability (LiveKit
  # 16384-32768, coturn 32769-65535 and FreeSWITCH ports), public DNS and
  # HTTPS (enable ENABLE_HTTPS_PROXY=true with a real DOMAIN/EXTERNAL_IPv4
  # and open 80/443, or front the stack with your own reverse proxy).
  # Version pinning note: bigbluebutton/docker branch bbb-4.0.3 reports
  # stack version 4.0.3 while its repos/tags maps bigbluebutton to v4.0.2
  # (upstream BigBlueButton latest at pin time is v4.0.8). The formula
  # pins the docker-bundle commit as installed; it does not claim to ship
  # v4.0.8. Licence: LGPL-3.0-only for the packaged docker assets;
  # upstream images carry their own licenses.
  def install
    upstream = pkgshare/"upstream"
    upstream.mkpath
    %w[
      CHANGELOG.md
      LICENSE
      README.md
      conf
      dev.env
      docker-compose.tmpl.yml
      docs
      mod
      repos
      sample.env
      scripts
    ].each do |path|
      if (buildpath/path).directory?
        cp_r buildpath/path, upstream/path
      else
        cp buildpath/path, upstream/path
      end
    end

    (libexec/"bigbluebutton").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the bigbluebutton Homebrew formula. Do not edit.
      set -euo pipefail

      BIGBLUEBUTTON_VERSION="__VERSION__"
      BIGBLUEBUTTON_UPSTREAM_VERSION="4.0.3"
      BIGBLUEBUTTON_UPSTREAM_COMMIT="94534da7abf67bd47835d21e154e45ad56be60a8"
      BIGBLUEBUTTON_VAR_DEFAULT="__VAR__"
      BIGBLUEBUTTON_HOST_DEFAULT="127.0.0.1"
      BIGBLUEBUTTON_PORT_DEFAULT="18112"

      _bigbluebutton_launcher_path="$(readlink -f -- "${BASH_SOURCE[0]}")"
      BIGBLUEBUTTON_PACKAGE_ROOT="$(cd "$(dirname -- "$_bigbluebutton_launcher_path")/.." && pwd -P)"
      BIGBLUEBUTTON_SHARE_DIR="$BIGBLUEBUTTON_PACKAGE_ROOT/share/bigbluebutton/upstream"
      BIGBLUEBUTTON_VAR="${BIGBLUEBUTTON_VAR:-$BIGBLUEBUTTON_VAR_DEFAULT}"
      BIGBLUEBUTTON_ENV_FILE="$BIGBLUEBUTTON_VAR/.env"
      BIGBLUEBUTTON_COMPOSE_FILE="$BIGBLUEBUTTON_VAR/docker-compose.yml"

      bigbluebutton_usage() {
        cat <<'USAGE'
      Usage: bigbluebutton [command]

        (no command) / up   start the Docker Compose stack (detached; `up --foreground` attaches)
        up --foreground     run `docker compose up --no-build` in the foreground (brew service)
        down                stop and remove the stack containers (data/.env are kept)
        ps | status         show stack containers
        logs [service...]   show logs (docker compose logs arguments)
        render              seed config if needed and render docker-compose.yml; print its path
        config              render, then print `docker compose config`
        version | --version print version and upstream pin
        help | --help       print this help

      The wrapper mirrors the community-maintained bigbluebutton/docker stack
      (pinned commit 94534da, branch bbb-4.0.3) as a text-keg; no container images
      or binaries are bundled. Docker Engine >= 23 with the Compose v2 plugin must
      be on PATH. On first run the launcher seeds <var>/.env (mode 0600) from the
      packaged sample.env with generated random secrets and renders upstream
      docker-compose.tmpl.yml; existing .env and conf edits are preserved across
      runs and upgrades. The default tap bind is 127.0.0.1:18112 (nginx container
      port 48087), plain HTTP; upstream's automatic HTTPS proxy and coturn are
      disabled in the fresh seed. For public use edit .env (DOMAIN, EXTERNAL_IPv4,
      ENABLE_HTTPS_PROXY, ENABLE_COTURN), set BIGBLUEBUTTON_HOST/PORT or
      BIGBLUEBUTTON_VAR, and front the service with TLS.

      Environment:
        BIGBLUEBUTTON_VAR     runtime tree (default: the formula var or <package>/var/bigbluebutton)
        BIGBLUEBUTTON_HOST    host bind for the added nginx port mapping (default 127.0.0.1)
        BIGBLUEBUTTON_PORT    host port for the added nginx port mapping (default 18112)
        BIGBLUEBUTTON_DOMAIN  first-seed DOMAIN value (default localhost)
        BIGBLUEBUTTON_EXTERNAL_IPV4 first-seed EXTERNAL_IPv4 value (default 127.0.0.1)
      USAGE
      }

      bigbluebutton_env_get() {
        local file="$1" key="$2"
        [[ -r "$file" ]] || return 0
        sed -n "s/^${key}=//p" "$file" 2>/dev/null | tail -n 1
      }

      bigbluebutton_is_true() {
        case "${1:-}" in
        true | TRUE | True | 1 | yes | YES | Yes | on | ON | On) return 0 ;;
        *) return 1 ;;
        esac
      }

      bigbluebutton_host_valid() {
        local host="$1" o1 o2 o3 o4 octet
        case "$host" in
        0.0.0.0 | localhost) return 0 ;;
        *) ;;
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

      bigbluebutton_port_valid() {
        local port="$1"
        case "$port" in
        '' | *[!0-9]*) return 1 ;;
        *) ;;
        esac
        if ((port < 1 || port > 65535)); then
          return 1
        fi
        return 0
      }

      bigbluebutton_domain_valid() {
        local domain="$1"
        [[ -n "$domain" && ${#domain} -le 253 ]] || return 1
        [[ "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$ ]]
      }

      bigbluebutton_ipv4_valid() {
        local ip="$1" o1 o2 o3 o4 octet
        if [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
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

      bigbluebutton_random_hex() {
        local bytes="$1"
        od -An -N "$bytes" -tx1 /dev/urandom | tr -d ' \n'
      }

      bigbluebutton_set_env_line() {
        local file="$1" key="$2" value="$3"
        if grep -q "^${key}=" "$file"; then
          sed -i "s|^${key}=.*|${key}=${value}|" "$file"
        else
          printf '%s=%s\n' "$key" "$value" >>"$file"
        fi
      }

      bigbluebutton_load_host_port() {
        local env_host env_port
        env_host="$(bigbluebutton_env_get "$BIGBLUEBUTTON_ENV_FILE" BIGBLUEBUTTON_HOST || true)"
        env_port="$(bigbluebutton_env_get "$BIGBLUEBUTTON_ENV_FILE" BIGBLUEBUTTON_PORT || true)"
        BIGBLUEBUTTON_HOST="${BIGBLUEBUTTON_HOST:-${env_host:-$BIGBLUEBUTTON_HOST_DEFAULT}}"
        BIGBLUEBUTTON_PORT="${BIGBLUEBUTTON_PORT:-${env_port:-$BIGBLUEBUTTON_PORT_DEFAULT}}"
      }

      bigbluebutton_seed_env() {
        local sample="$1" dest="$2" domain="$3" ipv4="$4" host="$5" port="$6"
        local shared rails pg livekit turn page tmp
        shared="$(bigbluebutton_random_hex 20)"
        rails="$(bigbluebutton_random_hex 64)"
        pg="$(bigbluebutton_random_hex 20)"
        livekit="$(bigbluebutton_random_hex 20)"
        turn="$(bigbluebutton_random_hex 16)"
        page="$(bigbluebutton_random_hex 20)"
        tmp="$dest.seed.$$"
        (
          umask 077
          trap 'rm -f -- "$tmp"' EXIT
          cp -- "$sample" "$tmp"
          bigbluebutton_set_env_line "$tmp" SHARED_SECRET "$shared"
          bigbluebutton_set_env_line "$tmp" RAILS_SECRET "$rails"
          bigbluebutton_set_env_line "$tmp" POSTGRESQL_SECRET "$pg"
          bigbluebutton_set_env_line "$tmp" LIVEKIT_SECRET "$livekit"
          bigbluebutton_set_env_line "$tmp" TURN_SECRET "$turn"
          bigbluebutton_set_env_line "$tmp" PAGE_TOKEN_SECRET "$page"
          bigbluebutton_set_env_line "$tmp" DOMAIN "$domain"
          bigbluebutton_set_env_line "$tmp" EXTERNAL_IPv4 "$ipv4"
          bigbluebutton_set_env_line "$tmp" ENABLE_HTTPS_PROXY false
          bigbluebutton_set_env_line "$tmp" ENABLE_COTURN false
          bigbluebutton_set_env_line "$tmp" BIGBLUEBUTTON_HOST "$host"
          bigbluebutton_set_env_line "$tmp" BIGBLUEBUTTON_PORT "$port"
          mv -f -- "$tmp" "$dest"
          chmod 600 "$dest"
        )
      }

      bigbluebutton_install_tree() {
        local src="$1" dest="$2" path rel
        [[ -d "$src" ]] || return 0
        mkdir -p "$dest"
        while IFS= read -r -d '' path; do
          rel="${path#"$src"/}"
          if [[ -d "$path" ]]; then
            mkdir -p "$dest/$rel"
          else
            mkdir -p "$(dirname -- "$dest/$rel")"
            if [[ ! -e "$dest/$rel" ]]; then
              cp -a -- "$path" "$dest/$rel"
            fi
          fi
        done < <(find "$src" -mindepth 1 -print0)
      }

      bigbluebutton_prepare_runtime() {
        local share="$BIGBLUEBUTTON_SHARE_DIR" var="$BIGBLUEBUTTON_VAR"
        if ! bigbluebutton_host_valid "$BIGBLUEBUTTON_HOST"; then
          printf 'bigbluebutton: invalid BIGBLUEBUTTON_HOST: %s (expected 127.0.0.1, 0.0.0.0, localhost, or an IPv4 address)\n' "$BIGBLUEBUTTON_HOST" >&2
          return 1
        fi
        if ! bigbluebutton_port_valid "$BIGBLUEBUTTON_PORT"; then
          printf 'bigbluebutton: invalid BIGBLUEBUTTON_PORT: %s (expected 1-65535)\n' "$BIGBLUEBUTTON_PORT" >&2
          return 1
        fi
        if [[ -z "$var" ]]; then
          printf 'bigbluebutton: BIGBLUEBUTTON_VAR must not be empty\n' >&2
          return 1
        fi
        if [[ ! -f "$share/docker-compose.tmpl.yml" || ! -f "$share/sample.env" ]]; then
          printf 'bigbluebutton: packaged upstream assets missing under %s\n' "$share" >&2
          return 1
        fi
        local domain="" ipv4=""
        if [[ ! -e "$BIGBLUEBUTTON_ENV_FILE" ]]; then
          domain="${BIGBLUEBUTTON_DOMAIN:-localhost}"
          ipv4="${BIGBLUEBUTTON_EXTERNAL_IPV4:-127.0.0.1}"
          if ! bigbluebutton_domain_valid "$domain"; then
            printf 'bigbluebutton: invalid BIGBLUEBUTTON_DOMAIN: %s\n' "$domain" >&2
            return 1
          fi
          if ! bigbluebutton_ipv4_valid "$ipv4"; then
            printf 'bigbluebutton: invalid BIGBLUEBUTTON_EXTERNAL_IPV4: %s\n' "$ipv4" >&2
            return 1
          fi
        fi
        mkdir -p "$var"
        if [[ ! -e "$BIGBLUEBUTTON_ENV_FILE" ]]; then
          bigbluebutton_seed_env "$share/sample.env" "$BIGBLUEBUTTON_ENV_FILE" \
            "$domain" "$ipv4" "$BIGBLUEBUTTON_HOST" "$BIGBLUEBUTTON_PORT"
          printf 'bigbluebutton: seeded %s (mode 0600, generated secrets); review DOMAIN/EXTERNAL_IPv4 before public use\n' "$BIGBLUEBUTTON_ENV_FILE" >&2
        fi
        chmod 600 "$BIGBLUEBUTTON_ENV_FILE"
        bigbluebutton_install_tree "$share/mod" "$var/mod"
        bigbluebutton_install_tree "$share/repos" "$var/repos"
        mkdir -p "$var/conf/sip_profiles" "$var/conf/plugins" "$var/data"
        if [[ ! -e "$var/conf/bbb-html5.yml" ]]; then
          cat >"$var/conf/bbb-html5.yml" <<'HTML5CONF'
      # this file equals the /etc/bigbluebutton/bbb-html5.yml file referenced in the docs
      public:
        app:
          appName: BigBlueButton HTML5 Client (docker)
      HTML5CONF
        fi
        if [[ ! -e "$var/conf/bbb-web.properties" ]]; then
          cat >"$var/conf/bbb-web.properties" <<'WEBCONF'
      # this file equals the /etc/bigbluebutton/bbb-web.properties file referenced in the docs

      #pluginManifests=[{"url": "http://<your-URL>/manifest.json"}]
      WEBCONF
        fi
        if [[ ! -e "$var/conf/sip_profiles/example.xml" && -f "$share/conf/sip_profiles/example.xml" ]]; then
          cp -a -- "$share/conf/sip_profiles/example.xml" "$var/conf/sip_profiles/example.xml"
        fi
        mkdir -p "$var/.cache/go" "$var/.cache/go-build" "$var/.cache/meteor" "$var/.cache/npm"
      }

      bigbluebutton_render_compose() {
        local template="$BIGBLUEBUTTON_SHARE_DIR/docker-compose.tmpl.yml"
        local tags_file="$BIGBLUEBUTTON_SHARE_DIR/repos/tags"
        local generate_compose="$BIGBLUEBUTTON_SHARE_DIR/scripts/generate-compose"
        local env_file="$BIGBLUEBUTTON_ENV_FILE" output="$BIGBLUEBUTTON_COMPOSE_FILE"
        local tag_bbb tag_webhooks tag_playback tag_webrtc_sfu tag_webrtc_recorder bbb_build_tag
        local ignore_tls="false" key val tmp
        if [[ ! -f "$template" || ! -f "$tags_file" || ! -f "$generate_compose" ]]; then
          printf 'bigbluebutton: packaged compose template or tag records missing under %s\n' "$BIGBLUEBUTTON_SHARE_DIR" >&2
          return 1
        fi
        tag_bbb="$(awk '$1 == "repos/bigbluebutton" { print $2; exit }' "$tags_file")"
        tag_webhooks="$(awk '$1 == "repos/bbb-webhooks" { print $2; exit }' "$tags_file")"
        tag_playback="$(awk '$1 == "repos/bbb-playback" { print $2; exit }' "$tags_file")"
        tag_webrtc_sfu="$(awk '$1 == "repos/bbb-webrtc-sfu" { print $2; exit }' "$tags_file")"
        tag_webrtc_recorder="$(awk '$1 == "repos/bbb-webrtc-recorder" { print $2; exit }' "$tags_file")"
        bbb_build_tag="$(sed -n 's/^BBB_BUILD_TAG=//p' "$generate_compose" | tail -n 1)"
        for val in "$tag_bbb" "$tag_webhooks" "$tag_playback" "$tag_webrtc_sfu" "$tag_webrtc_recorder" "$bbb_build_tag"; do
          if [[ -z "$val" ]]; then
            printf 'bigbluebutton: could not resolve upstream image tags from packaged records\n' >&2
            return 1
          fi
        done
        for key in DOMAIN EXTERNAL_IPv4 LIVEKIT_SECRET; do
          val="$(bigbluebutton_env_get "$env_file" "$key" || true)"
          if [[ -z "$val" ]]; then
            printf 'bigbluebutton: %s is empty in %s; fix the env file before starting\n' "$key" "$env_file" >&2
            return 1
          fi
        done
        if [[ "$(bigbluebutton_env_get "$env_file" SHARED_SECRET || true)" == "SuperSecret" ||
          "$(bigbluebutton_env_get "$env_file" POSTGRESQL_SECRET || true)" == "SuperPostgresSecret" ||
          "$(bigbluebutton_env_get "$env_file" LIVEKIT_SECRET || true)" == "SuperLivekitSecret" ]]; then
          printf 'bigbluebutton: refusing upstream sample placeholder secrets in %s; regenerate the secrets or delete the file to reseed\n' "$env_file" >&2
          return 1
        fi
        for key in DEV_MODE IGNORE_TLS_CERT_ERRORS ENABLE_SIP_DIALIN ENABLE_COLLABORA ENABLE_RECORDING ENABLE_WEBHOOKS ENABLE_HTTPS_PROXY ENABLE_COTURN ENABLE_GREENLIGHT ENABLE_PROMETHEUS_EXPORTER ENABLE_PROMETHEUS_EXPORTER_OPTIMIZATION; do
          val="$(bigbluebutton_env_get "$env_file" "$key" || true)"
          if bigbluebutton_is_true "$val"; then val=true; else val=false; fi
          export "$key=$val"
        done
        if [[ "$DEV_MODE" == true || "$IGNORE_TLS_CERT_ERRORS" == true ]]; then
          ignore_tls="true"
        fi
        export TAG_BBB="$tag_bbb" TAG_WEBHOOKS="$tag_webhooks" TAG_PLAYBACK="$tag_playback"
        export TAG_WEBRTC_SFU="$tag_webrtc_sfu" TAG_WEBRTC_RECORDER="$tag_webrtc_recorder"
        export BBB_BUILD_TAG="$bbb_build_tag"
        tmp="$output.tmp.$$"
        if ! awk -v host="$BIGBLUEBUTTON_HOST" -v port="$BIGBLUEBUTTON_PORT" \
          -v ignore_tls="$ignore_tls" '
          function env_true(name,   v) {
            v = tolower(ENVIRON[name])
            return (v == "true" || v == "1" || v == "yes" || v == "on")
          }
          function active_now(   i) {
            for (i = 1; i <= depth; i++) {
              if (in_else[i] ? cond[i] : !cond[i]) return 0
            }
            return 1
          }
          BEGIN { depth = 0; port_added = 0 }
          {
            line = $0
            sub(/\{\{\/\*.*\*\/\}\}/, "", line)
            trimmed = line
            sub(/^[ \t]+/, "", trimmed)
            sub(/[ \t]+$/, "", trimmed)
            if (trimmed == "") { next }
            if (trimmed ~ /^\{\{\/\*/) { next }
            if (trimmed ~ /^\{\{[ \t]*\$ignore_tls_cert_errors[ \t]*:=/) { next }
            if (trimmed ~ /^\{\{[ \t]*if[ \t]+isTrue[ \t]+\.Env\./) {
              key = trimmed
              sub(/^\{\{[ \t]*if[ \t]+isTrue[ \t]+\.Env\./, "", key)
              sub(/[ \t]*\}\}$/, "", key)
              depth++
              cond[depth] = env_true(key)
              in_else[depth] = 0
              next
            }
            if (trimmed ~ /^\{\{[ \t]*if[ \t]+\$ignore_tls_cert_errors[ \t]*\}\}$/) {
              depth++
              cond[depth] = (tolower(ignore_tls) == "true")
              in_else[depth] = 0
              next
            }
            if (trimmed ~ /^\{\{[ \t]*else[ \t]*\}\}$/) {
              if (depth > 0) in_else[depth] = 1
              next
            }
            if (trimmed ~ /^\{\{[ \t]*end[ \t]*\}\}$/) {
              if (depth > 0) depth--
              next
            }
            if (!active_now()) { next }
            while (match(line, /\{\{[ \t]*\$ignore_tls_cert_errors[ \t]*\}\}/)) {
              line = substr(line, 1, RSTART - 1) ignore_tls substr(line, RSTART + RLENGTH)
            }
            while (match(line, /\{\{[ \t]*\.Env\.[A-Za-z0-9_]+[ \t]*\}\}/)) {
              tok = substr(line, RSTART, RLENGTH)
              key = tok
              sub(/^\{\{[ \t]*\.Env\./, "", key)
              sub(/[ \t]*\}\}$/, "", key)
              line = substr(line, 1, RSTART - 1) ENVIRON[key] substr(line, RSTART + RLENGTH)
            }
            if (line ~ /^[ \t]*- "127\.0\.0\.1:48087:48087"[ \t]*$/) {
              indent = line
              sub(/-.*$/, "", indent)
              print line
              print indent "- \"" host ":" port ":48087\""
              port_added++
              next
            }
            print line
          }
          END {
            if (port_added != 1) {
              print "bigbluebutton: expected exactly one upstream nginx 48087 port line; rendered " port_added > "/dev/stderr"
              exit 2
            }
          }
        ' "$template" >"$tmp"; then
          rm -f -- "$tmp"
          return 1
        fi
        mv -f -- "$tmp" "$output"
        chmod 644 "$output"
      }

      bigbluebutton_require_docker() {
        if ! command -v docker >/dev/null 2>&1; then
          printf 'bigbluebutton: docker is required on PATH (Docker Engine >= 23 with the Compose v2 plugin)\n' >&2
          return 1
        fi
        if ! docker compose version >/dev/null 2>&1; then
          printf 'bigbluebutton: docker compose v2 plugin is required (docker compose version failed)\n' >&2
          return 1
        fi
      }

      bigbluebutton_compose() {
        (
          cd "$BIGBLUEBUTTON_VAR"
          BIGBLUEBUTTON_HOST="$BIGBLUEBUTTON_HOST" BIGBLUEBUTTON_PORT="$BIGBLUEBUTTON_PORT" \
            docker compose --env-file "$BIGBLUEBUTTON_ENV_FILE" \
            -f "$BIGBLUEBUTTON_COMPOSE_FILE" "$@"
        )
      }

      bigbluebutton_prepare_and_render() {
        bigbluebutton_load_host_port
        bigbluebutton_prepare_runtime
        bigbluebutton_render_compose
      }

      command_name="${1:-up}"
      if (($# > 0)); then
        shift
      fi

      case "$command_name" in
      -h | --help | help)
        bigbluebutton_usage
        ;;
      --version | version)
        printf 'bigbluebutton %s (upstream bigbluebutton/docker %s stack, commit %s)\n' \
          "$BIGBLUEBUTTON_VERSION" "$BIGBLUEBUTTON_UPSTREAM_VERSION" "$BIGBLUEBUTTON_UPSTREAM_COMMIT"
        ;;
      render | generate-compose)
        bigbluebutton_prepare_and_render
        printf '%s\n' "$BIGBLUEBUTTON_COMPOSE_FILE"
        ;;
      up)
        foreground=0
        while (($#)); do
          case "$1" in
          --foreground | -f) foreground=1 ;;
          --detach | -d) foreground=0 ;;
          -h | --help)
            bigbluebutton_usage
            exit 0
            ;;
          *)
            printf 'bigbluebutton: unknown up argument: %s\n' "$1" >&2
            exit 2
            ;;
          esac
          shift
        done
        bigbluebutton_load_host_port
        bigbluebutton_require_docker
        bigbluebutton_prepare_runtime
        bigbluebutton_render_compose
        if ((foreground)); then
          bigbluebutton_compose up --no-build
        else
          bigbluebutton_compose up -d --no-build
        fi
        ;;
      down)
        if [[ ! -f "$BIGBLUEBUTTON_COMPOSE_FILE" ]]; then
          printf 'bigbluebutton: no rendered stack at %s; nothing to stop\n' "$BIGBLUEBUTTON_COMPOSE_FILE" >&2
          exit 0
        fi
        bigbluebutton_load_host_port
        bigbluebutton_require_docker
        bigbluebutton_compose down --remove-orphans
        ;;
      ps | status)
        bigbluebutton_load_host_port
        bigbluebutton_require_docker
        bigbluebutton_compose ps "$@"
        ;;
      logs)
        bigbluebutton_load_host_port
        bigbluebutton_require_docker
        bigbluebutton_compose logs "$@"
        ;;
      config)
        bigbluebutton_load_host_port
        bigbluebutton_prepare_runtime
        bigbluebutton_render_compose
        bigbluebutton_require_docker
        bigbluebutton_compose config "$@"
        ;;
      *)
        printf 'bigbluebutton: unknown command: %s (try --help)\n' "$command_name" >&2
        exit 2
        ;;
      esac
    EOS
    (libexec/"bigbluebutton").chmod 0755

    {
      "__VERSION__" => version.to_s,
      "__VAR__"     => (var/"bigbluebutton").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"bigbluebutton", placeholder, escaped
    end

    bin.install_symlink libexec/"bigbluebutton"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:         "cpu",
      version:         version.to_s,
      upstream_commit: "94534da7abf67bd47835d21e154e45ad56be60a8",
      upstream_stack:  "bigbluebutton/docker bbb-4.0.3 (README 4.0.3; repos/tags bigbluebutton v4.0.2)",
      runtime:         "docker-compose (external Docker Engine >= 23 + Compose v2 plugin)",
      config:          "var/bigbluebutton/.env seeded by the launcher on first run (mode 0600, generated secrets)",
    )
  end

  def caveats
    <<~EOS
      This formula packages the community-maintained bigbluebutton/docker
      stack as a text-keg wrapper: it installs the pinned upstream compose
      template, sample.env, conf/mod/repo assets and a launcher, and bundles
      NO binaries, runtime or container images. BigBlueButton upstream's
      canonical install is the Ubuntu-only bbb-install.sh host stack of apt
      packages; this wrapper mirrors the container deployment instead.

      Hard requirement: a working Docker Engine >= 23 with the Compose v2
      plugin on PATH is not bundled (`docker run hello-world` must succeed).
      The stack uses host networking and NET_ADMIN/SYS_NICE/SYS_RESOURCE
      capabilities for FreeSWITCH/LiveKit/coturn and pulls upstream images
      from Docker Hub on first start. Unprivileged LXCs must permit nested
      Docker (the ProxmoxVE installer provisions Docker via setup_docker).

      The brew service runs `bigbluebutton up --foreground` and binds the
      added nginx mapping on 127.0.0.1:18112 (tap port registry port;
      upstream's documented external-reverse-proxy port is 48087, which
      remains loopback-mapped as well). The stack's other host listeners
      (48081/48082 loopback, 10.7.7.1 bridge addresses, host-network
      LiveKit/FreeSWITCH ports, and 80/443 only when the HTTPS proxy is
      enabled) come from upstream's compose template. Plain HTTP on
      127.0.0.1:18112 has no TLS; front it with your own TLS reverse proxy
      for LAN/public access.

      On first run the launcher seeds the editable runtime env file at
        #{var}/bigbluebutton/.env
      (mode 0600) from the packaged sample.env with fresh generated values
      for SHARED_SECRET, RAILS_SECRET, POSTGRESQL_SECRET, LIVEKIT_SECRET,
      TURN_SECRET and PAGE_TOKEN_SECRET. It never prints those secrets,
      never regenerates them over an existing file, and preserves your
      edits across restarts and upgrades. The seed defaults DOMAIN=localhost,
      EXTERNAL_IPv4=127.0.0.1, ENABLE_HTTPS_PROXY=false and
      ENABLE_COTURN=false so nothing binds privileged ports or fetches
      certificates on a loopback host. For a real public classroom edit at
      least DOMAIN, EXTERNAL_IPv4 and (when using the built-in Caddy proxy)
      ENABLE_HTTPS_PROXY=true plus ENABLE_COTURN=true, open 80/443 TCP/UDP
      and the LiveKit/coturn media ports, and restart the service. Upstream
      explicitly does not support NAT: use a public IPv4 and set DNS for
      DOMAIN. COTURN's relay range (32769-65535) and LiveKit's range
      (16384-32768) are wide; plan firewall rules accordingly. Greenlight
      is included and shares the stack's bundled PostgreSQL/Redis data; no
      default application account is created — create an admin account with
        docker compose -f #{var}/bigbluebutton/docker-compose.yml exec greenlight bundle exec rake admin:create
      (run from #{var}/bigbluebutton, or via `bigbluebutton logs greenlight`
      for logs). Configure SMTP in .env for real Greenlight email.

      Runtime data persists under #{var}/bigbluebutton (data/, including
      PostgreSQL, Redis, recordings, Greenlight and Caddy state) and is not
      removed by `brew uninstall`. Back up that tree together with .env.
      From a clean slate: stop the service, remove that directory if you
      intend a factory reset. `brew services start bigbluebutton` manages
      the stack via the launcher; `bigbluebutton render` seeds and renders
      without Docker, and `down`/`ps`/`logs` wrap `docker compose`.

      The standalone package (pkg/packages.json) ships the same text keg
      with no ELF; relocation rewrites the baked var default to
      <package>/var/bigbluebutton (BIGBLUEBUTTON_VAR overrides). Host Docker
      on PATH is still required. Because <package>/var inside the versioned
      tap directory changes across updates, point BIGBLUEBUTTON_VAR at a
      stable directory (the ProxmoxVE installer uses
      /opt/bigbluebutton/var/bigbluebutton and keeps the env file at
      /opt/bigbluebutton/bigbluebutton.env, symlinked as .env) when you need
      data and secrets to survive upgrades. Upstream pin: bigbluebutton/docker
      commit 94534da (branch bbb-4.0.3; README version 4.0.3, repos/tags
      bigbluebutton v4.0.2). Licence: LGPL-3.0-only for the packaged docker
      assets; the pulled images keep their own licenses.
    EOS
  end

  service do
    run [opt_bin/"bigbluebutton", "up", "--foreground"]
    keep_alive true
    working_dir var
    environment_variables PATH:               std_service_path_env,
                          BIGBLUEBUTTON_HOST: "127.0.0.1",
                          BIGBLUEBUTTON_PORT: "18112"
    log_path var/"log/bigbluebutton.log"
    error_log_path var/"log/bigbluebutton.log"
  end

  test do
    assert_predicate bin/"bigbluebutton", :executable?
    shell_output(["bash", "-n", (libexec/"bigbluebutton").to_s].join(" "))

    version_out = shell_output("#{bin}/bigbluebutton --version")
    assert_match "bigbluebutton #{version} (upstream bigbluebutton/docker 4.0.3 stack", version_out
    help = shell_output("#{bin}/bigbluebutton --help")
    assert_match "Usage: bigbluebutton", help
    assert_match "18112", help

    assert_path_exists pkgshare/"upstream/sample.env"
    assert_path_exists pkgshare/"upstream/docker-compose.tmpl.yml"
    assert_path_exists pkgshare/"upstream/scripts/generate-compose"
    assert_path_exists pkgshare/"upstream/repos/tags"

    env = "BIGBLUEBUTTON_VAR=#{testpath}/var"
    compose = shell_output("#{env} #{bin}/bigbluebutton render").strip
    assert_equal (testpath/"var/docker-compose.yml").to_s, compose
    assert_path_exists testpath/"var/.env"
    assert_path_exists testpath/"var/docker-compose.yml"
    assert_path_exists testpath/"var/conf/bbb-html5.yml"
    assert_path_exists testpath/"var/conf/bbb-web.properties"
    assert_equal 0600, ((testpath/"var/.env").stat.mode & 0777)
    rendered = (testpath/"var/docker-compose.yml").read
    assert_includes rendered, "127.0.0.1:18112:48087"
    assert_includes rendered, "127.0.0.1:48087:48087"
    assert_includes rendered, "bigbluebutton/greenlight:v3.9.0.1"
    refute_includes rendered, "{{"
    env_text = (testpath/"var/.env").read
    assert_includes env_text, "DOMAIN=localhost"
    assert_includes env_text, "EXTERNAL_IPv4=127.0.0.1"
    assert_includes env_text, "ENABLE_HTTPS_PROXY=false"
    assert_includes env_text, "ENABLE_COTURN=false"
    refute_includes env_text, "SHARED_SECRET=SuperSecret"
    refute_includes env_text, "LIVEKIT_SECRET=SuperLivekitSecret"

    # A second render preserves the operator-edited .env byte for byte.
    (testpath/"var/.env").write env_text + "WELCOME_MESSAGE=edited\n"
    edited = (testpath/"var/.env").read
    shell_output("#{env} #{bin}/bigbluebutton render")
    assert_equal edited, (testpath/"var/.env").read

    output = shell_output(
      "BIGBLUEBUTTON_PORT=notaport #{bin}/bigbluebutton render 2>&1", 1
    )
    assert_match "invalid BIGBLUEBUTTON_PORT", output
  end
end
