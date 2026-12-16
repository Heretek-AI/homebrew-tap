class Surfsense < Formula
  desc "Local-first AI research assistant for your documents"
  homepage "https://www.surfsense.com/"
  url "https://github.com/MODSetter/SurfSense/archive/refs/tags/v2.4.0.tar.gz"
  sha256 "9c7945e8ce5d42ce8e860b0dd8d2369fb7ce4da82dc951a80935e838827ed3e3"
  license "Apache-2.0"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned v2.4.0 release:
  # SurfSense's canonical server distribution is the single-container
  # headless entry of the desktop stack (docker/surfsense/Dockerfile), not
  # the legacy multi-container PostgreSQL/Redis/Celery stack. The upstream
  # Linux release also publishes an Electron .deb/AppImage/rpm built from
  # the same source; the .deb carries the frozen Python backend
  # (resources/backend/surfsense-backend + _internal), the built Vite SPA
  # (resources/frontend/dist), the bundled embedding/Docling/Silero/Kokoro
  # models (resources/models), and the CPU/Vulkan llama.cpp, sd.cpp,
  # audio.cpp and opencode runtimes (resources/{llamacpp,sdcpp,audiocpp,opencode}).
  # This formula repacks those headless resources from the pinned official
  # .deb release instead of rebuilding the ~5 GB container image or shipping
  # Electron/GTK: the frozen backend, bundled models and model runtimes are
  # already the exact artifacts upstream's release job built and tested.
  # The headless Node supervisor and access service come from the pinned
  # source tarball (surfsense_local/headless + surfsense_local/sidecars) and
  # are run with node@24; one source patch selects the frozen packaged
  # backend layout instead of a development .venv. The caddy binary is the
  # declared Homebrew runtime dependency and the upstream Caddyfile templates
  # are rendered under var/surfsense on every start with the tap loopback
  # bind/port (upstream's Docker listener is fixed at :80 behind a published
  # port).
  #
  # Data is local SQLite + files under var/surfsense/data (surfsense.db,
  # huey.db, workspaces, per-install secret) -- no external database or Redis
  # is required for this release. The two runtimes that link non-system
  # libraries are pointed at their brewed providers: llama.cpp's
  # libllama-server-impl/libllama-common need libssl.so.3/libcrypto.so.3
  # (openssl@3), and both llama.cpp's and sd.cpp's Vulkan backends need
  # libvulkan.so.1 (vulkan-loader). libgomp.so.1 is a Homebrew-allowed system
  # runtime (Debian libgomp1 on standalone hosts). The optional Office pack
  # (LibreOffice) is downloaded by the app on first use; it is not bundled,
  # and its host libraries are documented in caveats. License: Apache-2.0,
  # with third-party notices shipped in share/surfsense/licenses from the
  # upstream release.
  depends_on "patchelf" => :build
  depends_on arch: :x86_64
  depends_on "caddy"
  depends_on :linux
  depends_on "node@24"
  depends_on "openssl@3"
  depends_on "vulkan-loader"

  resource "linux-release-deb" do
    url "https://github.com/MODSetter/SurfSense/releases/download/v2.4.0/SurfSense.deb"
    sha256 "afb148ef55d3e69ef3626841d06669bb895efdc3f573218f609baf2e4360c837"
  end

  def install
    # --- Headless supervisor source (pinned tarball) -------------------
    src = libexec/"surfsense-src"
    (src/"surfsense_local").mkpath
    cp_r buildpath/"surfsense_local/headless", src/"surfsense_local/headless"
    cp_r buildpath/"surfsense_local/sidecars", src/"surfsense_local/sidecars"
    cp_r buildpath/"docker/surfsense/caddy", src/"caddy"

    # The upstream headless entry defaults to a development .venv backend
    # (packaged: false). The tap repacks the official release's frozen
    # backend under this tree instead, so run the supervisor's packaged
    # sidecar path (it executes <binariesDir>/backend/surfsense-backend).
    context_env = src/"surfsense_local/headless/context-from-env.ts"
    inreplace context_env,
              "// A venv backend, not the frozen one: the image runs from source.",
              "// Tap build: uses the repacked official release's frozen backend."
    inreplace context_env, "    packaged: false,", "    packaged: true,"

    # --- Extract the official Linux release resources ------------------
    resource("linux-release-deb").fetch
    deb_file = resource("linux-release-deb").cached_download
    odie "SurfSense.deb release resource was not downloaded: #{deb_file}" unless deb_file.file?

    deb_stage = buildpath/"deb-stage"
    deb_stage.mkpath
    deb_stage.cd do
      system "ar", "x", deb_file.to_s
    end
    data_tar = deb_stage.children.find { |path| path.basename.to_s.start_with?("data.tar.") }
    odie "data.tar.* missing inside the SurfSense.deb release resource" if data_tar.nil? || !data_tar.file?

    deb_extract = buildpath/"deb-extract"
    deb_extract.mkpath
    system "tar", "-xf", data_tar.to_s, "-C", deb_extract.to_s

    resources_dir = deb_extract/"opt/SurfSense/resources"
    odie "upstream release resources directory missing: #{resources_dir}" unless resources_dir.directory?

    # Frozen Python backend goes beside the headless/sidecar source so the
    # patched packaged layout resolves <LOCAL>/backend/surfsense-backend.
    frozen_backend = resources_dir/"backend"
    frozen_binary = frozen_backend/"surfsense-backend"
    odie "frozen backend missing from release: #{frozen_binary}" unless frozen_binary.executable?
    cp_r frozen_backend, src/"surfsense_local/backend"

    # Bundled models and CPU/Vulkan sidecar runtimes stay immutable under
    # libexec/surfsense-resources; the launcher points the headless context
    # at them through its documented SURFSENSE_LOCAL_* overrides.
    res = libexec/"surfsense-resources"
    res.mkpath
    %w[frontend models llamacpp sdcpp audiocpp opencode].each do |dir|
      source_dir = resources_dir/dir
      odie "release resource missing: #{source_dir}" unless source_dir.directory?

      cp_r source_dir, res/dir
    end
    spa_index = res/"frontend/dist/index.html"
    odie "built SPA missing from release: #{spa_index}" unless spa_index.file?

    # The release's third-party notices are part of the Apache-2.0
    # distribution; keep them beside the package metadata.
    if (resources_dir/"licenses").directory?
      pkgshare.mkpath
      cp_r resources_dir/"licenses", pkgshare/"licenses"
    end

    # Point the two non-system shared-library users at the brewed provider
    # kegs (the standalone relocation drops these non-relocatable RPATH
    # entries and the target host provides libssl.so.3/libvulkan.so.1).
    openssl_lib = formula_opt_lib("openssl@3").to_s
    vulkan_lib = formula_opt_lib("vulkan-loader").to_s
    ["llamacpp/libllama-server-impl.so", "llamacpp/libllama-common.so.0.4.1"].each do |rel|
      path = res/rel
      odie "expected OpenSSL-linked release library missing: #{path}" unless path.file?

      system "patchelf", "--add-rpath", openssl_lib, path.to_s
    end
    ["llamacpp/libggml-vulkan.so", "sdcpp/libggml-vulkan.so"].each do |rel|
      path = res/rel
      odie "expected Vulkan release library missing: #{path}" unless path.file?

      system "patchelf", "--add-rpath", vulkan_lib, path.to_s
    end

    # --- Self-locating launcher ---------------------------------------
    # Baked tool/var assignments are the only absolute paths the standalone
    # relocation rewrites (relocate_surfsense in pkg/build-standalone.sh).
    (libexec/"surfsense").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the surfsense Homebrew formula. Do not edit.
      set -euo pipefail

      SURFSENSE_VERSION="__VERSION__"
      SURFSENSE_NODE="__NODE__"
      SURFSENSE_CADDY="__CADDY__"
      SURFSENSE_VAR_DEFAULT="__VAR__"

      surfsense_usage() {
        cat <<'USAGE'
      Usage: surfsense [--help|--version]

      Runs SurfSense (upstream MODSetter/SurfSense 2.4.0) with its headless
      Node supervisor, the repacked official-release frozen backend, bundled
      models, local CPU/Vulkan model runtimes and Caddy in front. Data lives
      under ${SURFSENSE_VAR}/data (SQLite + workspaces + secret).

      Defaults: SURFSENSE_HOST=127.0.0.1, SURFSENSE_PORT=18142 (loopback plain
      HTTP; upstream Docker publishes port 4929 -> 80). Front the loopback
      listener with your own TLS reverse proxy for LAN or public use.
      Optional private environment file: SURFSENSE_ENV_FILE (mode 0600), one
      KEY=value per line (SURFSENSE_LOCAL_SECRET, SURFSENSE_PASSWORD,
      SURFSENSE_ALLOWED_HOSTS, SURFSENSE_HOST/PORT). The first browser visit
      creates the application password unless SURFSENSE_PASSWORD is preset.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          surfsense_usage
          exit 0
          ;;
        --version)
          printf 'surfsense %s (upstream MODSetter/SurfSense %s, cpu)\n' \
            "$SURFSENSE_VERSION" "$SURFSENSE_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf 'surfsense: unknown argument: %s (try --help)\n' "$1" >&2
          exit 2
          ;;
      esac

      # Parse an operator-supplied private env file without sourcing or
      # eval'ing it: values such as SURFSENSE_LOCAL_SECRET or provider keys
      # must reach the headless supervisor verbatim and stay in a mode-0600
      # file outside the versioned keg (Homebrew's generated service unit is
      # mode 0644, so secrets are never placed in the service environment).
      if [[ -n "${SURFSENSE_ENV_FILE:-}" ]]; then
        if [[ ! -f "$SURFSENSE_ENV_FILE" ]]; then
          if [[ -e "$SURFSENSE_ENV_FILE" ]]; then
            printf 'surfsense: SURFSENSE_ENV_FILE is not a regular file: %s\n' "$SURFSENSE_ENV_FILE" >&2
            exit 1
          fi
        else
          env_mode="$(stat -c '%a' -- "$SURFSENSE_ENV_FILE")" || {
            printf 'surfsense: cannot stat SURFSENSE_ENV_FILE: %s\n' "$SURFSENSE_ENV_FILE" >&2
            exit 1
          }
          if [[ "${env_mode: -2}" != "00" ]]; then
            printf 'surfsense: SURFSENSE_ENV_FILE must not be group/world accessible (chmod 600 %s)\n' "$SURFSENSE_ENV_FILE" >&2
            exit 1
          fi
          while IFS= read -r env_line || [[ -n "$env_line" ]]; do
            env_line="${env_line%$'\r'}"
            [[ -z "$env_line" || "$env_line" == \#* ]] && continue
            if [[ "$env_line" != *=* ]]; then
              printf 'surfsense: invalid line in %s (expected KEY=value)\n' "$SURFSENSE_ENV_FILE" >&2
              exit 1
            fi
            env_key="${env_line%%=*}"
            env_val="${env_line#*=}"
            if [[ ! "$env_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
              printf 'surfsense: invalid variable name in %s: %s\n' "$SURFSENSE_ENV_FILE" "$env_key" >&2
              exit 1
            fi
            export "$env_key=$env_val"
          done < "$SURFSENSE_ENV_FILE"
        fi
      fi

      SURFSENSE_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      SURFSENSE_SRC="$SURFSENSE_LIBEXEC/surfsense-src"
      SURFSENSE_RES="$SURFSENSE_LIBEXEC/surfsense-resources"
      SURFSENSE_VAR="${SURFSENSE_VAR:-$SURFSENSE_VAR_DEFAULT}"
      SURFSENSE_HOST="${SURFSENSE_HOST:-127.0.0.1}"
      SURFSENSE_PORT="${SURFSENSE_PORT:-18142}"

      if [[ ! "$SURFSENSE_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf 'surfsense: invalid SURFSENSE_HOST: %s\n' "$SURFSENSE_HOST" >&2
        exit 1
      fi
      if [[ ! "$SURFSENSE_PORT" =~ ^[0-9]+$ ]] || ((10#$SURFSENSE_PORT < 1 || 10#$SURFSENSE_PORT > 65535)); then
        printf 'surfsense: invalid SURFSENSE_PORT: %s\n' "$SURFSENSE_PORT" >&2
        exit 1
      fi

      # Upstream's internal-TLS / public-domain modes bind privileged :80/:443
      # inside the Docker image. The tap service is unprivileged on a high
      # loopback port, so refuse those modes with an explicit message instead
      # of letting Caddy fail a hidden privileged bind.
      if [[ -n "${SURFSENSE_TLS:-}" || -n "${SURFSENSE_DOMAIN:-}" ]]; then
        printf 'surfsense: SURFSENSE_TLS/SURFSENSE_DOMAIN require privileged ports 80/443 and are not supported by this launch; leave them unset and put a TLS reverse proxy in front of 127.0.0.1:%s\n' "$SURFSENSE_PORT" >&2
        exit 1
      fi

      if ! command -v "$SURFSENSE_NODE" >/dev/null 2>&1; then
        printf 'surfsense: Node runtime not found: %s\n' "$SURFSENSE_NODE" >&2
        exit 1
      fi
      node_major="$("$SURFSENSE_NODE" -v 2>/dev/null | sed -n 's/^v\([0-9][0-9]*\)\..*/\1/p')"
      if [[ "$node_major" != "24" ]]; then
        printf 'surfsense: requires Node 24.x (found: %s); the packaged supervisor targets node@24\n' "${node_major:-none}" >&2
        exit 1
      fi
      if ! command -v "$SURFSENSE_CADDY" >/dev/null 2>&1; then
        printf 'surfsense: Caddy runtime not found: %s\n' "$SURFSENSE_CADDY" >&2
        exit 1
      fi
      if [[ ! -x "$SURFSENSE_SRC/surfsense_local/backend/surfsense-backend" ]]; then
        printf 'surfsense: packaged frozen backend missing: %s\n' "$SURFSENSE_SRC/surfsense_local/backend/surfsense-backend" >&2
        exit 1
      fi
      if [[ ! -s "$SURFSENSE_RES/frontend/dist/index.html" ]]; then
        printf 'surfsense: packaged frontend missing under %s\n' "$SURFSENSE_RES/frontend/dist" >&2
        exit 1
      fi

      umask 077
      SURFSENSE_DATA="${SURFSENSE_LOCAL_DATA_DIR:-$SURFSENSE_VAR/data}"
      mkdir -p -- "$SURFSENSE_VAR" "$SURFSENSE_VAR/run" "$SURFSENSE_DATA"

      SURFSENSE_CADDYFILE="${SURFSENSE_LOCAL_CADDYFILE:-}"
      if [[ -z "$SURFSENSE_CADDYFILE" ]]; then
        caddy_run="$SURFSENSE_VAR/run/caddy"
        rm -rf -- "$caddy_run"
        mkdir -p -- "$caddy_run"
        cp -R -- "$SURFSENSE_SRC/caddy/." "$caddy_run/"
        chmod -R u+w -- "$caddy_run"
        caddyfile="$caddy_run/Caddyfile"
        # Upstream's Docker Caddyfile listens on :80 (Compose maps 4929 -> 80).
        # Render the configured high-port listener into a runtime copy on
        # every start; the keg templates stay pristine. Caddy treats the host
        # in a site address as a matcher, not a bind address, so add an
        # explicit bind directive for non-wildcard hosts; otherwise Caddy
        # would listen on all interfaces despite the loopback URL.
        sed -i "s|^:80 {|http://${SURFSENSE_HOST}:${SURFSENSE_PORT} {|" "$caddyfile"
        if ! grep -qF "http://${SURFSENSE_HOST}:${SURFSENSE_PORT} {" "$caddyfile"; then
          printf 'surfsense: failed to render Caddyfile listener %s:%s from upstream template\n' "$SURFSENSE_HOST" "$SURFSENSE_PORT" >&2
          exit 1
        fi
        caddy_bind="$SURFSENSE_HOST"
        case "$caddy_bind" in
        localhost)
          caddy_bind="127.0.0.1"
          ;;
        0.0.0.0)
          # Wildcard bind is Caddy's default listener (all interfaces).
          caddy_bind=""
          ;;
        *)
          # Specific loopback/LAN IPv4 bind: add an explicit bind directive.
          ;;
        esac
        if [[ -n "$caddy_bind" ]]; then
          sed -i "/^http:\\/\\/${SURFSENSE_HOST}:${SURFSENSE_PORT} {$/a\\\tbind ${caddy_bind}" "$caddyfile"
          if ! grep -qF "bind ${caddy_bind}" "$caddyfile"; then
            printf 'surfsense: failed to render Caddyfile bind %s from upstream template\n' "$caddy_bind" >&2
            exit 1
          fi
        fi
        SURFSENSE_CADDYFILE="$caddyfile"
      else
        if [[ ! -f "$SURFSENSE_CADDYFILE" ]]; then
          printf 'surfsense: SURFSENSE_LOCAL_CADDYFILE not found: %s\n' "$SURFSENSE_CADDYFILE" >&2
          exit 1
        fi
      fi

      export SURFSENSE_LOCAL_DATA_DIR="$SURFSENSE_DATA"
      export SURFSENSE_LOCAL_MODELS_DIR="${SURFSENSE_LOCAL_MODELS_DIR:-$SURFSENSE_RES/models}"
      export SURFSENSE_LOCAL_RUNTIMES_DIR="${SURFSENSE_LOCAL_RUNTIMES_DIR:-$SURFSENSE_RES}"
      export SURFSENSE_LOCAL_FRONTEND_DIR="${SURFSENSE_LOCAL_FRONTEND_DIR:-$SURFSENSE_RES/frontend/dist}"
      export SURFSENSE_LOCAL_CADDYFILE="$SURFSENSE_CADDYFILE"
      export SURFSENSE_LOCAL_CADDY="$SURFSENSE_CADDY"
      export SURFSENSE_LOCAL_PUBLIC_PORT="$SURFSENSE_PORT"

      exec "$SURFSENSE_NODE" "$SURFSENSE_SRC/surfsense_local/headless/main.ts"
    EOS
    (libexec/"surfsense").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node@24")/"node").to_s,
      "__CADDY__"   => (formula_opt_bin("caddy")/"caddy").to_s,
      "__VAR__"     => (var/"surfsense").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"surfsense", placeholder, escaped
    end
    bin.install_symlink libexec/"surfsense"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:     "cpu",
      version:     version.to_s,
      arch:        Hardware::CPU.arch.to_s,
      runtime:     "node24+caddy+frozen-python-backend",
      release_deb: "SurfSense.deb v#{version}",
      backend:     "official release frozen PyInstaller backend (packaged layout)",
      models:      "bundled embedding, Docling parser, Silero VAD and Kokoro voice packs",
      runtimes:    "official release CPU/Vulkan llama.cpp, sd.cpp, audio.cpp and opencode",
    )
  end

  post_install_steps do
    mkdir_p "surfsense", base: :var
    set_permissions "surfsense", "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      SurfSense (#{version}) is a local-first, single-user AI research
      assistant for your own documents (Apache-2.0). Upstream v2.4.0
      replaced the legacy PostgreSQL/Redis/Celery self-host stack with the
      desktop/headless SQLite stack: state lives under
      #{var}/surfsense/data (surfsense.db, huey.db, workspaces, models
      chosen later, and the per-install secret). No PostgreSQL, Redis or
      external database is required.

      Packaging honesty: this formula repacks the headless resources from
      the pinned official v2.4.0 Linux release (SurfSense.deb): the frozen
      Python backend, built SPA, bundled embedding/Docling/Silero/Kokoro
      models and CPU/Vulkan llama.cpp, sd.cpp, audio.cpp and opencode
      runtimes. The headless Node supervisor and access service come from
      the pinned v2.4.0 source tarball and run under node@24. Electron, GTK
      and the desktop window are not included. Generation/embedding models
      beyond the bundled defaults and the optional Office (LibreOffice) pack
      download on first use, so those features need network access. The
      release is large (about 1.1 GB compressed / 2.3 GB installed).

      The brew service binds 127.0.0.1:18142 by default
      (SURFSENSE_HOST/SURFSENSE_PORT; upstream Docker publishes port 4929)
      and logs to #{var}/log/surfsense.log. It speaks plain HTTP through the
      brewed Caddy; put your own TLS reverse proxy in front for LAN or public
      use. Upstream's SURFSENSE_TLS=internal and SURFSENSE_DOMAIN let Caddy
      bind privileged ports 80/443, which the unprivileged service does not
      do: leave both unset and terminate TLS in your own proxy. Upstream
      SURFSENSE_AUTH=none disables the app password and is only safe behind
      that proxy/VPN (set SURFSENSE_ALLOWED_HOSTS as well).

      First run and credentials: there are no default credentials. The first
      browser visit creates the single application password (stored as a
      scrypt hash in #{var}/surfsense/data/access.json, mode 600). To preset
      or reset it, set SURFSENSE_PASSWORD in the private env file below.
      SURFSENSE_LOCAL_SECRET encrypts stored provider API keys; generate it
      once (openssl rand -hex 32) and keep it forever -- changing it makes
      existing stored keys unreadable. If unset, the app creates
      #{var}/surfsense/data/secret (mode 600) on first start.

      Supply secrets and operator settings through the private mode-0600
      env file that the launcher parses at every start (never put them in
      Homebrew's per-service env file: Homebrew merges that into the
      generated unit mode 0644):
        env_file="#{var}/surfsense.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add KEY=value lines (no quotes), for example:
        SURFSENSE_LOCAL_SECRET=<openssl rand -hex 32>
        SURFSENSE_PASSWORD=<your application password>
        SURFSENSE_ALLOWED_HOSTS=surfsense.example.com
        SURFSENSE_HOST=127.0.0.1
        SURFSENSE_PORT=18142
      The launcher refuses an env file that is group/world accessible. Apply
      edits with:
        brew services restart surfsense
      Provider API keys can also be added through Settings > Connections in
      the UI (encrypted with SURFSENSE_LOCAL_SECRET). Back up the whole
      #{var}/surfsense tree (including the env file) before upgrades.

      Runtime requirements: Node 24 (node@24), Caddy, OpenSSL 3
      (openssl@3) and the Vulkan loader (vulkan-loader) are formula
      dependencies; llama.cpp/sd.cpp/audio.cpp and the frozen backend also
      use the system libgomp.so.1 (for example Debian/Ubuntu libgomp1).
      Optional Office support (enabling LibreOffice conversions) needs the
      upstream Linux libraries installed by your distribution, for example
      libxinerama1, libx11-xcb1, libxext6, libsm6, libfontconfig1,
      fonts-dejavu-core, libnss3, libdbus-1-3, libcairo2, libglib2.0-0t64
      and libcups2t64 on Debian 13.

      Manage the service with:
        brew services start heretek-ai/tap/surfsense

      The standalone package (pkg/packages.json) ships the same launcher,
      frozen backend, bundled models and runtimes. Its relocation rewrites
      the baked node/caddy/var paths to PATH `node`/`caddy`,
      <package>/var/surfsense, and the launcher self-locates its resources;
      the host must provide Node 24.x, Caddy, libgomp1, libssl3/libcrypto3
      and libvulkan1. Set SURFSENSE_VAR to a stable directory outside the
      versioned package in production.
    EOS
  end

  service do
    run [opt_bin/"surfsense"]
    keep_alive true
    working_dir var
    environment_variables PATH:               std_service_path_env,
                          SURFSENSE_HOST:     "127.0.0.1",
                          SURFSENSE_PORT:     "18142",
                          SURFSENSE_VAR:      (var/"surfsense").to_s,
                          SURFSENSE_ENV_FILE: (var/"surfsense.env").to_s
    log_path var/"log/surfsense.log"
    error_log_path var/"log/surfsense.log"
  end

  test do
    # CLI answers without a runtime or services.
    assert_predicate bin/"surfsense", :executable?
    help = shell_output("#{bin}/surfsense --help")
    assert_match "Usage: surfsense", help
    version_out = shell_output("#{bin}/surfsense --version")
    assert_match "surfsense #{version} (upstream MODSetter/SurfSense #{version}, cpu)", version_out

    # Repacked official release resources are present and executable.
    assert_predicate libexec/"surfsense-src/surfsense_local/backend/surfsense-backend", :executable?
    assert_path_exists libexec/"surfsense-src/surfsense_local/headless/main.ts"
    assert_path_exists libexec/"surfsense-src/surfsense_local/sidecars/boot.ts"
    assert_path_exists libexec/"surfsense-src/caddy/Caddyfile"
    assert_path_exists libexec/"surfsense-resources/frontend/dist/index.html"
    assert_path_exists libexec/"surfsense-resources/models/bge-small-en-v1.5/model_optimized.onnx"
    assert_predicate libexec/"surfsense-resources/llamacpp/llama-server", :executable?
    assert_predicate libexec/"surfsense-resources/opencode/opencode", :executable?
    assert_path_exists pkgshare/"licenses/THIRD_PARTY_NOTICES.txt"
    # The frozen packaged layout patch is present in the installed supervisor context.
    assert_match "packaged: true", (libexec/"surfsense-src/surfsense_local/headless/context-from-env.ts").read

    # Linked libraries resolve on this host (openssl@3/vulkan-loader RPATHs).
    %w[
      libexec/surfsense-resources/llamacpp/llama-server
      libexec/surfsense-resources/sdcpp/sd-server
      libexec/surfsense-resources/audiocpp/audiocpp_server
      libexec/surfsense-resources/opencode/opencode
      libexec/surfsense-src/surfsense_local/backend/surfsense-backend
    ].each do |rel|
      audit = shell_output("ldd #{libexec}/#{rel} 2>&1")
      refute_match(/not found/, audit, rel)
    end

    # Caveats keep the operational contract visible.
    assert_match "127.0.0.1:18142", caveats
    assert_match "SURFSENSE_LOCAL_SECRET", caveats
    assert_match "SURFSENSE_PASSWORD", caveats
    assert_match "chmod 600", caveats
    assert_match "libgomp", caveats
    assert_match "libvulkan1", caveats
    assert_match "SQLite", caveats
    assert_match "Apache-2.0", caveats
    assert_match "desktop window are not included", caveats
    assert_match "plain HTTP", caveats

    # The generated unit carries only the private env-file path, never secrets.
    generated = service.to_systemd_unit
    assert_match "SURFSENSE_ENV_FILE=#{var}/surfsense.env", generated
    refute_match(/SURFSENSE_LOCAL_SECRET=|SURFSENSE_PASSWORD=/, generated)

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_match(/frozen-python-backend/, manifest["runtime"])
  end
end
