class Sillytavern < Formula
  desc "Web UI and server for LLM roleplay and chat (SillyTavern)"
  homepage "https://github.com/SillyTavern/SillyTavern"
  url "https://github.com/SillyTavern/SillyTavern/archive/refs/tags/1.19.1.tar.gz"
  sha256 "ea6f8a324055f787eeb6f9dfb5e7b012489ebb6905fb70f9dbf6e5cdfb0e04e4"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream distributes SillyTavern as a Node.js application (the
  # Dockerfile is node:lts-alpine3.23 running npm ci --omit=dev
  # --ignore-scripts, then node ./docker/build-lib.js, then server.js).
  # This formula mirrors that build from the pinned 1.19.1 source
  # tarball with the Homebrew node@24 runtime. The package.json engines
  # field requires Node >= 20 and the dependency tree is pure JS/WASM
  # (no native .node addons), but Node 24 is pinned so builds and
  # runtime match, and the launcher enforces major 24. Linux only: the
  # tap packages this server for Linux kegs and ProxmoxVE LXCs.
  #
  # No database or external service is required: chats, characters,
  # worlds, presets, secrets and settings live as files under the
  # external data root (var/sillytavern/data by default), and writable
  # backups/global extensions live beside it under SILLYTAVERN_VAR.
  # The upstream app resolves those three directories relative to its
  # own versioned app tree, so the install below patches constants.js
  # and users.js to honour SILLYTAVERN_VAR (the launcher exports it)
  # and keep writable state out of the keg. LLM backends (OpenRouter,
  # Ollama, OpenAI, Anthropic, ...) and their API keys are external and
  # configured in the web UI, never bundled here.
  #
  # On first run the launcher seeds var/sillytavern/config.yaml (mode
  # 600) from the packaged seed template: listen: true with
  # listenAddress.ipv4 127.0.0.1 (upstream's listen: true is what enables
  # its basic-auth middleware), port 18134 (the tap registry port;
  # upstream Docker default is 8000), basicAuthMode: true and a
  # generated 64-hex basic-auth password for user "admin". Existing
  # configs are never overwritten. Upstream's Docker default binds all
  # interfaces with basicAuthMode false; this build keeps the loopback
  # bind and requires basic auth, and fronting it with a TLS reverse
  # proxy for LAN/public use is still the operator's job (no TLS
  # listener is enabled).
  depends_on :linux
  depends_on "node@24"

  def install
    ENV["NODE_ENV"] = "production"
    # node@24 is keg-only and ships the npm used for the upstream
    # lockfile install; prepend its bin so pnpm/npm lifecycle lookups
    # see the pinned runtime.
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname

    # Mirror upstream Dockerfile package install and frontend library
    # precompile exactly (npm ci uses the committed package-lock.json;
    # --ignore-scripts matches upstream, the dependency tree has no
    # native build steps). Fetch hardening flags are the tap standard.
    system "npm", "ci",
           "--no-audit", "--no-fund", "--loglevel=error", "--no-progress",
           "--omit=dev", "--ignore-scripts",
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"
    system "node", "./docker/build-lib.js"

    app_dir = libexec/"sillytavern-app"
    app_dir.mkpath
    %w[src public default plugins].each do |entry|
      cp_r buildpath/entry, app_dir/entry
    end
    %w[
      server.js plugins.js webpack.config.js package.json package-lock.json
      LICENSE README.md index.d.ts jsconfig.json
    ].each do |entry|
      app_dir.install entry
    end
    cp_r buildpath/"node_modules", app_dir/"node_modules"
    cp_r buildpath/"dist", app_dir/"dist" if (buildpath/"dist").exist?

    # Keep writable backups and global extensions outside the versioned
    # app tree (Homebrew upgrades and tap standalone swaps replace it).
    # The launcher exports SILLYTAVERN_VAR; upstream behaviour without
    # that variable is unchanged.
    #
    # Homebrew's WriteMkpathExtension makes Pathname#write refuse to
    # overwrite existing files; the staged src trees already exist after
    # cp_r, so both patches below use atomic_write and keep the anchor
    # checks.
    constants = app_dir/"src/constants.js"
    constants_text = constants.read
    patched = constants_text.sub(
      "export const PUBLIC_DIRECTORIES = {",
      "import path from 'node:path';\n\n" \
      "// Keep writable state under the launcher state root ($SILLYTAVERN_VAR)\n" \
      "// instead of the versioned app tree, which is replaced on upgrades.\n" \
      "const sillyTavernStateRoot = process.env.SILLYTAVERN_VAR;\n\n" \
      "export const PUBLIC_DIRECTORIES = {",
    )
    odie "sillytavern: src/constants.js PUBLIC_DIRECTORIES block not found" if patched == constants_text
    {
      "backups: 'backups/'," =>
        "backups: sillyTavernStateRoot ? path.join(sillyTavernStateRoot, 'backups') : 'backups/',",
      "globalExtensions: 'public/scripts/extensions/third-party'," =>
        "globalExtensions: sillyTavernStateRoot ? " \
        "path.join(sillyTavernStateRoot, 'extensions/third-party') : " \
        "'public/scripts/extensions/third-party',",
    }.each do |from, to|
      odie "sillytavern: src/constants.js missing #{from}" unless patched.include?(from)

      patched = patched.sub(from, to)
    end
    constants.atomic_write patched

    users_js = app_dir/"src/users.js"
    users_text = users_js.read
    backup_line = "const backupDirectory = path.join(process.cwd(), " \
                  "PUBLIC_DIRECTORIES.backups, '_migration', currentDate);"
    odie "sillytavern: src/users.js backup path line not found" unless users_text.include?(backup_line)

    users_js.atomic_write users_text.sub(
      backup_line,
      "const backupDirectory = path.resolve(PUBLIC_DIRECTORIES.backups, '_migration', currentDate);",
    )

    # Pristine upstream default config stays available as the reference
    # sample; the seed template below carries placeholders that the
    # launcher substitutes with the loopback bind, tap port and a
    # freshly generated basic-auth password on first run.
    pkgshare.mkpath
    (pkgshare/"default-config.yaml").write (buildpath/"default/config.yaml").read
    seed = (buildpath/"default/config.yaml").read
    replacements = {
      /^listen: false$/                          => "listen: true",
      /^  ipv4: 0\.0\.0\.0$/                     => "  ipv4: __SILLYTAVERN_BIND__",
      /^port: 8000$/                             => "port: __SILLYTAVERN_PORT__",
      /^  enabled: true\n(?=  # Browser to use)/ => "  enabled: false\n",
      /^basicAuthMode: false$/                   => "basicAuthMode: true",
      /^  username: "user"$/                     => '  username: "admin"',
      /^  password: "password"$/                 => '  password: "__SILLYTAVERN_PASSWORD__"',
    }
    replacements.each do |pattern, value|
      unless seed.match?(pattern)
        odie "sillytavern: upstream default/config.yaml " \
             "no longer matches #{pattern.inspect}"
      end

      seed = seed.sub(pattern, value)
    end
    ["__SILLYTAVERN_BIND__", "__SILLYTAVERN_PORT__", "__SILLYTAVERN_PASSWORD__"].each do |marker|
      odie "sillytavern: seed template must contain #{marker} exactly once" if seed.scan(marker).length != 1
    end
    (pkgshare/"config.yaml").write seed

    (libexec/"sillytavern").write <<~'EOS'
      #!/bin/bash
      # Generated by the sillytavern Homebrew formula. Do not edit.
      set -euo pipefail

      SILLYTAVERN_VERSION="__VERSION__"
      SILLYTAVERN_NODE="__NODE__"
      SILLYTAVERN_NODE_MAJOR="24"
      SILLYTAVERN_APP="__APP__"
      SILLYTAVERN_SAMPLE="__SAMPLE__"
      SILLYTAVERN_VAR_DEFAULT="__VAR__"

      sillytavern_usage() {
        cat <<'USAGE'
      Usage: sillytavern [--help|--version] [server.js options]

      Runs the SillyTavern LLM web UI server (upstream
      SillyTavern/SillyTavern). On first run the launcher seeds an editable
      config from the packaged seed template at:
        SILLYTAVERN_CONFIG (default: SILLYTAVERN_VAR/config.yaml)
      with loopback listen (listen: true, listenAddress.ipv4: 127.0.0.1),
      port 18134, basicAuthMode: true and a generated basic-auth password
      (mode 600, username admin). Existing config files are never overwritten,
      so operator edits and the generated password persist across upgrades.
      Data lives under SILLYTAVERN_DATA (default: SILLYTAVERN_VAR/data);
      writable backups and global extensions live under SILLYTAVERN_VAR.

      Environment:
        SILLYTAVERN_VAR     state root (default: the keg var/sillytavern path;
                            standalone packages default to <package>/var/sillytavern)
        SILLYTAVERN_CONFIG  editable config file (default: SILLYTAVERN_VAR/config.yaml)
        SILLYTAVERN_DATA    data root passed as --dataRoot (default: SILLYTAVERN_VAR/data)
        NODE_ENV            runtime environment (default: production)

      Requires Node 24.x (keep in sync with depends_on "node@24"); the
      launcher refuses any other major. LLM backends (OpenRouter, Ollama,
      OpenAI, Anthropic, ...) and API keys are configured in the web UI and
      are never bundled. The server speaks plain HTTP; front public or LAN
      deployments with your own TLS reverse proxy.
      USAGE
      }

      if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        sillytavern_usage
        exit 0
      fi
      if [[ "${1:-}" == "--version" ]]; then
        printf 'sillytavern %s (upstream SillyTavern/SillyTavern %s)\n' \
          "$SILLYTAVERN_VERSION" "$SILLYTAVERN_VERSION"
        exit 0
      fi

      SILLYTAVERN_VAR="${SILLYTAVERN_VAR:-$SILLYTAVERN_VAR_DEFAULT}"
      case "$SILLYTAVERN_VAR" in
        /*) ;;
        *) SILLYTAVERN_VAR="$(realpath -m -- "$PWD/$SILLYTAVERN_VAR")" ;;
      esac
      SILLYTAVERN_CONFIG="${SILLYTAVERN_CONFIG:-$SILLYTAVERN_VAR/config.yaml}"
      SILLYTAVERN_DATA="${SILLYTAVERN_DATA:-$SILLYTAVERN_VAR/data}"
      export SILLYTAVERN_VAR

      # Refuse other Node majors up front (upstream package.json requires
      # Node >= 20; this build is tested and pinned on Node 24).
      SILLYTAVERN_NODE_VERSION="$("$SILLYTAVERN_NODE" --version 2>/dev/null || true)"
      if [[ "$SILLYTAVERN_NODE_VERSION" != v"$SILLYTAVERN_NODE_MAJOR".* ]]; then
        printf 'sillytavern: error: requires Node %s.x (keep in sync with depends_on "node@24"); found %s (%s).\n' \
          "$SILLYTAVERN_NODE_MAJOR" "${SILLYTAVERN_NODE_VERSION:-none}" "$SILLYTAVERN_NODE" >&2
        exit 1
      fi

      if [[ ! -f "$SILLYTAVERN_APP/server.js" ]]; then
        printf 'sillytavern: error: upstream app tree missing at %s\n' "$SILLYTAVERN_APP" >&2
        exit 1
      fi

      # Seed the editable config on first run only. Atomic-ish (tempfile +
      # mv -n on the same filesystem): a concurrent first launch that lands
      # first wins and this copy is dropped. Existing files are preserved
      # verbatim, including the generated basic-auth password and any
      # operator edits.
      if [[ ! -e "$SILLYTAVERN_CONFIG" && ! -L "$SILLYTAVERN_CONFIG" ]]; then
        if [[ ! -f "$SILLYTAVERN_SAMPLE" ]]; then
          printf 'sillytavern: error: config seed template not found at %s\n' "$SILLYTAVERN_SAMPLE" >&2
          exit 1
        fi
        umask 077
        mkdir -p -- "$(dirname -- "$SILLYTAVERN_CONFIG")"
        SILLYTAVERN_SEED_TMP="$(mktemp "${SILLYTAVERN_CONFIG}.tmp.XXXXXX")"
        cp -- "$SILLYTAVERN_SAMPLE" "$SILLYTAVERN_SEED_TMP"
        SILLYTAVERN_PASSWORD="$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')"
        if [[ ${#SILLYTAVERN_PASSWORD} -ne 64 ]]; then
          rm -f -- "$SILLYTAVERN_SEED_TMP"
          printf 'sillytavern: error: could not generate a basic-auth password\n' >&2
          exit 1
        fi
        if ! sed -i \
          -e 's|__SILLYTAVERN_BIND__|127.0.0.1|g' \
          -e 's|__SILLYTAVERN_PORT__|18134|g' \
          -e "s|__SILLYTAVERN_PASSWORD__|${SILLYTAVERN_PASSWORD}|g" \
          "$SILLYTAVERN_SEED_TMP"; then
          rm -f -- "$SILLYTAVERN_SEED_TMP"
          printf 'sillytavern: error: failed to render the seed template\n' >&2
          exit 1
        fi
        unset SILLYTAVERN_PASSWORD
        if grep -q '__SILLYTAVERN_' "$SILLYTAVERN_SEED_TMP"; then
          rm -f -- "$SILLYTAVERN_SEED_TMP"
          printf 'sillytavern: error: seed template placeholder survived substitution\n' >&2
          exit 1
        fi
        chmod 600 "$SILLYTAVERN_SEED_TMP"
        mv -n -- "$SILLYTAVERN_SEED_TMP" "$SILLYTAVERN_CONFIG"
        if [[ -e "$SILLYTAVERN_SEED_TMP" || -L "$SILLYTAVERN_SEED_TMP" ]]; then
          rm -f -- "$SILLYTAVERN_SEED_TMP"
        else
          printf 'sillytavern: seeded %s (mode 600, generated basic-auth password; read it from the config)\n' \
            "$SILLYTAVERN_CONFIG" >&2
        fi
      fi
      if [[ ! -f "$SILLYTAVERN_CONFIG" ]]; then
        printf 'sillytavern: error: config file is missing or not a regular file: %s\n' "$SILLYTAVERN_CONFIG" >&2
        exit 1
      fi

      mkdir -p -- "$SILLYTAVERN_VAR" "$SILLYTAVERN_DATA" \
        "$SILLYTAVERN_VAR/backups" "$SILLYTAVERN_VAR/extensions/third-party"
      chmod 700 "$SILLYTAVERN_VAR" "$SILLYTAVERN_DATA" \
        "$SILLYTAVERN_VAR/backups" "$SILLYTAVERN_VAR/extensions" \
        "$SILLYTAVERN_VAR/extensions/third-party" 2>/dev/null || true

      export NODE_ENV="${NODE_ENV:-production}"
      cd "$SILLYTAVERN_APP"
      exec "$SILLYTAVERN_NODE" server.js \
        --configPath "$SILLYTAVERN_CONFIG" \
        --dataRoot "$SILLYTAVERN_DATA" \
        "$@"
    EOS
    (libexec/"sillytavern").chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__NODE__"    => (formula_opt_bin("node@24")/"node").to_s,
      "__APP__"     => (libexec/"sillytavern-app").to_s,
      "__SAMPLE__"  => (pkgshare/"config.yaml").to_s,
      "__VAR__"     => (var/"sillytavern").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"sillytavern", placeholder, escaped
    end

    bin.install_symlink libexec/"sillytavern"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node@24",
    )
  end

  # Writable runtime state lives under var/sillytavern (outside the
  # versioned app tree): the launcher creates the config/data trees on
  # first start, and these empty directories are created here so a fresh
  # keg has private state homes before first start.
  post_install_steps do
    mkdir_p "sillytavern/backups", base: :var
    mkdir_p "sillytavern/extensions/third-party", base: :var
    set_permissions %w[
      sillytavern sillytavern/backups sillytavern/extensions
      sillytavern/extensions/third-party
    ], "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      SillyTavern #{version} is a Node.js web UI and server for LLM
      roleplay and chat. It does not need a database or an external
      service: all chats, characters, worlds, presets, settings and
      secrets are files under the data root, with writable backups and
      global extensions beside it. LLM backends (OpenRouter, Ollama,
      OpenAI, Anthropic, Google, ...) and their API keys are external;
      configure them in the web UI after first start. No model or API
      key is bundled here.

      The brew service runs `sillytavern` and logs to
        #{var}/log/sillytavern.log
      It binds 127.0.0.1:18134 (loopback plain HTTP; upstream's Docker
      default is all interfaces on port 8000). On first run the launcher
      seeds the editable config at
        #{var}/sillytavern/config.yaml
      (mode 600) from #{pkgshare}/config.yaml, leaving the pristine
      upstream default at #{pkgshare}/default-config.yaml. The seeded
      config sets listen: true with listenAddress.ipv4 127.0.0.1
      (upstream's listen: true is what enables basic auth),
      basicAuthMode: true, a generated 64-hex basic-auth password for
      username "admin", and browserLaunch.enabled: false. Read the
      password from the config file; it is never printed by the launcher
      and is preserved across upgrades. Existing configs are never
      overwritten, so edit #{var}/sillytavern/config.yaml and restart
      the service (brew services restart sillytavern) to change the
      port, bind address, credentials, whitelist/host whitelist, or
      backend settings. Deleting the config seeds a new password on the
      next start.

      Data lives under #{var}/sillytavern/data (override with
      SILLYTAVERN_DATA or SILLYTAVERN_VAR); writable backups and global
      extensions also live under #{var}/sillytavern. These are outside
      the versioned app tree, so brew upgrades and standalone package
      swaps do not orphan them. The keg's src/constants.js and
      src/users.js are patched to honour SILLYTAVERN_VAR for those two
      writable directories; upstream defaults are unchanged when it is
      unset.

      The service speaks plain HTTP and has no TLS listener enabled
      (ssl.enabled stays false). Do not expose port 18134 raw to the
      internet: front it with your own TLS reverse proxy on your public
      hostname and adjust the whitelist/hostWhitelist/proxy settings in
      the config as needed. If you change listenAddress.ipv4 away from
      127.0.0.1, keep basicAuthMode enabled (or enable user accounts)
      and restrict access at the host firewall/proxy as well; upstream's
      Docker default disables basic auth, which is unsafe on a public
      bind. Optional model downloads for extensions (Hugging Face, ONNX)
      require outbound HTTPS and can be disabled in config if offline.

      Licence: AGPL-3.0-only. SillyTavern is network-facing AGPL
      software: if you serve it to others, comply with the AGPL source
      availability obligations for your modified version.

      Standalone package note (pkg/packages.json): the same launcher and
      app tree (with Node/paths relocated) is shipped for ProxmoxVE LXCs
      as sillytavern-<version>-linux-x86_64.tar.zst. The target host
      must provide Node 24.x on PATH (the launcher enforces major 24);
      the standalone var default is <package>/var/sillytavern, and
      SILLYTAVERN_VAR/SILLYTAVERN_CONFIG/SILLYTAVERN_DATA still override
      it. There is no Homebrew post_install on a standalone host, but the
      launcher creates the config/data/backups/extensions tree itself on
      first start.
    EOS
  end

  service do
    run [opt_bin/"sillytavern"]
    keep_alive true
    working_dir var/"sillytavern"
    environment_variables PATH:     std_service_path_env,
                          NODE_ENV: "production"
    log_path var/"log/sillytavern.log"
    error_log_path var/"log/sillytavern.log"
  end

  test do
    help = shell_output("#{bin}/sillytavern --help")
    assert_match "Usage: sillytavern", help
    assert_match "SILLYTAVERN_CONFIG", help
    assert_match "basicAuthMode", help

    version_out = shell_output("#{bin}/sillytavern --version")
    assert_match "sillytavern #{version} (upstream SillyTavern/SillyTavern #{version})", version_out

    # Staged upstream tree, production node_modules, patched state
    # paths and the seed/pristine config samples.
    assert_path_exists libexec/"sillytavern-app/server.js"
    assert_path_exists libexec/"sillytavern-app/src/constants.js"
    assert_path_exists libexec/"sillytavern-app/src/users.js"
    assert_path_exists libexec/"sillytavern-app/node_modules/express/package.json"
    assert_path_exists pkgshare/"config.yaml"
    assert_path_exists pkgshare/"default-config.yaml"
    assert_includes (libexec/"sillytavern-app/src/constants.js").read, "sillyTavernStateRoot"
    assert_includes (libexec/"sillytavern-app/src/users.js").read, "path.resolve(PUBLIC_DIRECTORIES.backups"

    seed_template = (pkgshare/"config.yaml").read
    assert_includes seed_template, "__SILLYTAVERN_BIND__"
    assert_includes seed_template, "__SILLYTAVERN_PORT__"
    assert_includes seed_template, "__SILLYTAVERN_PASSWORD__"
    assert_includes seed_template, "basicAuthMode: true"
    refute_match(/^  password: "password"$/, seed_template)

    # First-run seeding: mode 600, markers substituted, generated
    # 64-hex basic-auth password, loopback bind and tap port 18134,
    # browser launch disabled. The spawned process is killed as soon as
    # the config appears (seeding happens before Node starts).
    seed_root = testpath/"seed"
    seeded_config = seed_root/"config.yaml"
    seed_log = testpath/"seed.log"
    seed_pid = spawn(
      {
        "SILLYTAVERN_VAR"    => seed_root.to_s,
        "SILLYTAVERN_CONFIG" => seeded_config.to_s,
      },
      bin/"sillytavern",
      out: [seed_log.to_s, "w"], err: [seed_log.to_s, "w"],
    )
    begin
      100.times do
        break if seeded_config.exist?

        sleep 0.1
      end
      assert_path_exists seeded_config
    ensure
      begin
        Process.kill("TERM", seed_pid)
      rescue Errno::ESRCH
        nil
      end
      dead = false
      50.times do
        begin
          dead = !Process.waitpid2(seed_pid, Process::WNOHANG).nil?
        rescue Errno::ECHILD
          dead = true
        end
        break if dead

        sleep 0.1
      end
      begin
        Process.kill("KILL", seed_pid) unless dead
      rescue Errno::ESRCH
        nil
      end
      begin
        Process.wait(seed_pid)
      rescue Errno::ECHILD
        nil
      end
    end
    assert_equal 0600, seeded_config.stat.mode & 0777
    seeded_text = seeded_config.read
    refute_includes seeded_text, "__SILLYTAVERN_"
    assert_includes seeded_text, "listen: true\n"
    assert_match(/^  ipv4: 127\.0\.0\.1$/, seeded_text)
    assert_match(/^port: 18134$/, seeded_text)
    assert_includes seeded_text, "basicAuthMode: true\n"
    assert_match(/^  enabled: false$/, seeded_text)
    assert_match(/^  username: "admin"$/, seeded_text)
    password = seeded_text[/^  password: "([0-9a-f]{64})"$/, 1]
    assert password, "seeded basicAuthUser password is not a generated 64-hex secret"
    assert_includes (testpath/"seed.log").read, "seeded"
    assert_match(/18134/, help)

    # Live smoke test on a free loopback port using a pre-seeded test
    # config in the test sandbox: unauth requests get 401 (basic auth
    # active because listen: true), authenticated /version answers, and
    # writable state lands under SILLYTAVERN_VAR rather than the keg.
    port = free_port
    live_root = testpath/"live"
    live_config = live_root/"config.yaml"
    live_root.mkpath
    live_text = seed_template
                .gsub("__SILLYTAVERN_BIND__", "127.0.0.1")
                .gsub("__SILLYTAVERN_PORT__", port.to_s)
                .gsub("__SILLYTAVERN_PASSWORD__", "testpass123")
    live_config.write live_text
    live_config.chmod 0600
    live_log = testpath/"live.log"
    pid = spawn(
      {
        "SILLYTAVERN_VAR"    => live_root.to_s,
        "SILLYTAVERN_CONFIG" => live_config.to_s,
      },
      bin/"sillytavern",
      out: [live_log.to_s, "w"], err: [live_log.to_s, "w"],
    )
    begin
      version_url = "http://127.0.0.1:#{port}/version"
      headers_cmd = "curl -sS -D - -o /dev/null --max-time 5 #{version_url}"
      ready = false
      unauth_headers = ""
      480.times do |attempt|
        begin
          unauth_headers = shell_output(headers_cmd)
          ready = unauth_headers.include?("HTTP/1.1")
          break if ready

          sleep 0.25
        rescue Minitest::Assertion
          # Server not listening yet; keep polling until ready.
          sleep 0.25
        end
        assert false, "sillytavern did not start within 120s (attempt #{attempt})" if attempt == 479
      end
      assert ready, "sillytavern did not start on loopback #{port}"
      assert_match(%r{^HTTP/1\.1 401}, unauth_headers)
      auth_out = shell_output(
        "printf 'user = \"admin:testpass123\"\\n' | " \
        "curl -fsS --max-time 10 -K - #{version_url}",
      )
      assert_includes auth_out, '"pkgVersion":"' + version.to_s + '"'
      assert_includes auth_out, '"agent":"SillyTavern:'
      assert_path_exists live_root/"data"
      assert_path_exists live_root/"backups"
      assert_path_exists live_root/"extensions/third-party"
    ensure
      begin
        Process.kill("TERM", pid)
      rescue Errno::ESRCH
        nil
      end
      reaped = false
      100.times do
        begin
          reaped = !Process.waitpid2(pid, Process::WNOHANG).nil?
        rescue Errno::ECHILD
          reaped = true
        end
        break if reaped

        sleep 0.1
      end
      begin
        Process.kill("KILL", pid) unless reaped
      rescue Errno::ESRCH
        nil
      end
      begin
        Process.wait(pid)
      rescue Errno::ECHILD
        nil
      end
    end

    # Caveats keep the generated-password, loopback/TLS and licence
    # requirements visible to operators.
    assert_match "127\\.0\\.0\\.1:18134", caveats
    assert_match "basicAuthMode", caveats
    assert_match "generated 64-hex", caveats
    assert_match "TLS reverse proxy", caveats
    assert_match "AGPL-3.0-only", caveats
    assert_match "Node 24", caveats

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "node@24", manifest["runtime"]
  end
end
