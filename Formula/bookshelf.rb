class Bookshelf < Formula
  desc "Ebook and audiobook collection manager (Readarr revival)"
  homepage "https://github.com/pennydreadful/bookshelf"
  url "https://github.com/pennydreadful/bookshelf/archive/3ac41f7e31427684a37138e8e539b7e6c7b73869.tar.gz"
  version "0.4.21.20260911032746-git3ac41f7"
  sha256 "fb37d035fac0ada710904c99f2c36d5c0128a2f393ff9d463aac37dd49ca378f"
  license "GPL-3.0-only"

  livecheck do
    skip "Tracks pinned upstream commit; upstream publishes no tags or releases"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "dotnet@8" => :build
  depends_on "node@24" => :build
  depends_on "yarn" => :build
  depends_on arch: :x86_64
  depends_on "icu4c@79"
  depends_on :linux
  depends_on "sqlite"

  # Upstream is pennydreadful/bookshelf, a revival of Readarr: a .NET 6
  # Servarr application (Kestrel web UI/API, SQLite by default) with a
  # React/webpack frontend. Upstream publishes only Docker images
  # (ghcr.io/pennydreadful/bookshelf, hardcover and softcover tags) and
  # no GitHub releases or tags, so this formula builds the pinned
  # develop commit from source, mirroring upstream's own build
  # (.github/workflows/build.yml runs ./build.sh --backend --frontend
  # with the mise-pinned dotnet 6.0.428 / node 20.19.4, then packages
  # the linux-musl-x64 publish output into the Docker image). The
  # version prefix is upstream's READARR_VERSION (0.4.21) at this
  # commit, suffixed with the commit timestamp and short id.
  #
  # Build adaptations, verified against the pinned tree:
  # * dotnet@6 is no longer published by homebrew-core (the formula was
  #   removed after .NET 6 went end-of-life), so the build uses the
  #   dotnet@8 SDK, which still targets net6.0 (the EOL-framework
  #   warning is expected; the publish bundles the .NET 6 runtime via
  #   NuGet targeting packs, so no .NET 6 runtime dependency remains).
  #   Restore passes NuGetAudit=false: SDK 8 audit turns currently
  #   advised vulnerabilities in upstream's pinned MailKit/ImageSharp
  #   versions into NU190x errors under upstream's
  #   TreatWarningsAsErrors, which would block every build; the flag
  #   only skips the restore-time advisory check and does not change
  #   the pinned dependency set.
  # * node@20 is disabled in homebrew-core, so the frontend builds
  #   with node@24 and yarn 1.x (the lockfile is Yarn v1); webpack
  #   5.95 builds cleanly on Node 24.
  # * The publish is RID-specific (linux-x64, PublishAllRids exactly
  #   as build.sh does) and assembled like upstream's PackageLinux:
  #   publish tree plus Readarr.Update, the UI bundle copied next to
  #   the binary, Windows/ServiceInstall helpers removed, and the
  #   Mono helpers duplicated into Readarr.Update.
  #
  # Runtime wiring (all upstream knobs, no source patches):
  # * Bind/port: Bootstrap builds its Kestrel URL from the
  #   Readarr:Server configuration section, and GetConfiguration
  #   layers environment variables over config.xml, so
  #   Readarr__Server__BindAddress / Readarr__Server__Port env vars
  #   give a genuine loopback bind. The launcher defaults them to
  #   127.0.0.1 and the tap port; upstream defaults are * and the
  #   historical Servarr port (written in caveats, not here).
  # * Data directory: the -data=<dir> startup argument (Docker's
  #   s6 service uses -data=/config). The launcher passes
  #   ${BOOKSHELF_DATA_DIR:-var/bookshelf} and cd's to libexec/bin
  #   first, because upstream resolves the UI folder and content
  #   root relative to the working directory exactly as in Docker.
  # * Database: with no Postgres host configured the app uses
  #   embedded SQLite (three .db files in the data directory). On
  #   Linux the SQLite native library is loaded by name
  #   (libsqlite3.so.0, see AssemblyLoader.LoadSqliteNativeLib), so
  #   the sqlite formula is a hard runtime dependency and the
  #   launcher prepends its lib dir (and icu4c's, best-effort for
  #   .NET globalization) to LD_LIBRARY_PATH.
  # * Metadata: the hardcover Docker variant is the default
  #   (METADATA_URL=https://hardcover.bookinfo.pro, HARDCOVER=true,
  #   both read from the environment upstream); the softcover
  #   Goodreads variant is one env-file change away (see caveats).
  # * Self-update is disabled the upstream Docker way: a
  #   package_info file beside the bin directory with
  #   UpdateMethod=External. DeploymentInfoProvider only reads it
  #   when the startup folder is named "bin", hence libexec/bin
  #   plus libexec/package_info; updates arrive via brew upgrade.

  # yarn 1.x flag that skips home rc-file detection (see install).
  YARN_NO_DEFAULT_RC = "--no-default-rc".freeze

  def install
    # Homebrew's build sandbox denies reads of credential files such
    # as ~/.npmrc and ~/.yarnrc, and yarn 1.x treats the resulting
    # EACCES as fatal (the sandbox also resets HOME for sandboxed
    # commands, so env-pointing yarn at another userconfig is
    # unreliable). Follow the mcaptcha precedent: isolate HOME in
    # the build directory and pass --no-default-rc to every yarn
    # invocation; the locked yarn.lock v1 carries the resolved URLs
    # and no registry credentials are needed. The isolated HOME
    # also keeps the dotnet first-run/NuGet caches sandbox-local.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["YARN_CACHE_FOLDER"] = (buildpath/".yarn-cache").to_s

    # .NET 8.0.32+ resolves OS named-mutex backing files under
    # XDG_RUNTIME_DIR when set, otherwise the passwd home directory
    # (dotnet/runtime#135726). Homebrew's sandbox replaces HOME with the
    # build-local isolated_home, and the publish runner's passwd home is
    # unavailable inside the sandbox, so dotnet's first-run
    # "NuGet-Migrations" mutex fails with IOException unless a writable
    # non-symlink runtime dir is provided explicitly.
    runtime_dir = buildpath/".runtime"
    runtime_dir.mkpath
    runtime_dir.chmod 0700
    ENV["XDG_RUNTIME_DIR"] = runtime_dir.to_s

    # node@24 is keg-only; yarn/webpack must resolve this node.
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname

    # Frontend (upstream build.sh --frontend): yarn 1.x install of
    # the locked dependencies, then the production webpack build
    # into _output/UI.
    system "yarn", YARN_NO_DEFAULT_RC, "install", "--frozen-lockfile",
           "--network-timeout", "120000"
    system "yarn", YARN_NO_DEFAULT_RC, "run", "build", "--env", "production"
    odie "frontend UI bundle missing from webpack output" unless (buildpath/"_output/UI/index.html").exist?

    # Embed the upstream release version (build.sh
    # UpdateVersionNumber rewrites AssemblyVersion from
    # READARRVERSION; the source tarball ships 10.0.0.*).
    inreplace "src/Directory.Build.props" do |s|
      s.gsub!(%r{<AssemblyVersion>[^<]+</AssemblyVersion>},
              "<AssemblyVersion>0.4.21.0</AssemblyVersion>")
    end

    # Backend (upstream build.sh --backend): PublishAllRids for the
    # single linux-x64 RID. dotnet@8 is keg-only, so invoke it by
    # its opt path with DOTNET_ROOT set (see header comment for the
    # NuGetAudit=false rationale).
    dotnet = formula_opt_bin("dotnet@8")/"dotnet"
    ENV["DOTNET_ROOT"] = (formula_opt_prefix("dotnet@8")/"libexec").to_s
    ENV["DOTNET_CLI_HOME"] = isolated_home.to_s
    ENV["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
    ENV["DOTNET_NOLOGO"] = "1"
    ENV["NUGET_PACKAGES"] = (buildpath/".nuget/packages").to_s
    ENV["NUGET_HTTP_CACHE_PATH"] = (buildpath/".nuget/http-cache").to_s
    system dotnet, "msbuild", "-restore", "src/Readarr.sln",
           "-p:Configuration=Release",
           "-p:Platform=Posix",
           "-p:RuntimeIdentifiers=linux-x64",
           "-p:NuGetAudit=false",
           "-t:PublishAllRids"

    publish = buildpath/"_output/net6.0/linux-x64/publish"
    update_publish = buildpath/"_output/Readarr.Update/net6.0/linux-x64/publish"
    odie "backend publish output missing: #{publish}" unless publish.directory?
    odie "update publish output missing: #{update_publish}" unless update_publish.directory?

    # Assemble the keg like upstream's PackageLinux, under
    # libexec/bin (the folder name matters: DeploymentInfoProvider
    # reads libexec/package_info only for a startup folder named
    # "bin"; see the header comment).
    pkg_bin = libexec/"bin"
    pkg_bin.mkpath
    cp_r publish/".", pkg_bin
    update_dir = pkg_bin/"Readarr.Update"
    update_dir.mkpath
    cp_r update_publish/".", update_dir
    ui_dir = pkg_bin/"UI"
    ui_dir.mkpath
    cp_r (buildpath/"_output/UI/."), ui_dir
    cp_r buildpath/"LICENSE.md", pkg_bin/"LICENSE.md"

    # Drop the Windows service helpers and the Windows build of the
    # Mono layer, as PackageLinux does (including the extensionless
    # apphost files upstream's suffix globs leave behind), and
    # duplicate the Mono helpers into Readarr.Update.
    ["ServiceInstall", "ServiceUninstall", "Readarr.Windows"].each do |stem|
      Dir["#{pkg_bin}/#{stem}*"].each { |path| rm_r path, force: true }
    end
    # libcoreclrtraceptprovider.so is the optional LTTng EventPipe trace
    # provider and links liblttng-ust.so.0, which neither the package nor
    # the standalone host contract provides (publish validator run
    # 49921674854 failed on this missing soname). Normal Readarr
    # execution never loads it; drop the provider from both publish
    # trees so the .NET runtime stays self-contained without LTTng.
    Dir["#{pkg_bin}/**/libcoreclrtraceptprovider.so"].each do |path|
      rm_r path, force: true
    end
    Dir["#{pkg_bin}/Readarr.Mono.*"].each do |path|
      cp_r path, update_dir/File.basename(path)
    end
    mono_helper = pkg_bin/"libMonoPosixHelper.so"
    cp_r mono_helper, update_dir/"libMonoPosixHelper.so" if mono_helper.exist?
    Dir["#{pkg_bin}/Mono.Posix.NETStandard.*"].each do |path|
      cp_r path, update_dir/File.basename(path)
    end

    # package_info: external update mechanism (see header comment).
    (libexec/"package_info").write <<~EOS
      UpdateMethod=External
      UpdateMethodMessage=please use brew upgrade bookshelf to install updates
      Branch=develop
      PackageVersion=#{version}
      PackageAuthor=heretek-ai
    EOS

    # Launcher: loopback tap-port defaults, hardcover metadata
    # defaults, keg library path for sqlite/ICU, working directory
    # at the publish tree (UI/content root), data directory under
    # var (BOOKSHELF_DATA_DIR overrides; must be absolute). Placeholders
    # are substituted with shell-escaped values below, following the
    # mermaid-live-editor pattern, so a prefix containing spaces or
    # shell metacharacters cannot break out of its quoted token.
    (libexec/"bookshelf").write <<~EOS
      #!/bin/bash
      # Generated by the bookshelf Homebrew formula. Do not edit.
      set -euo pipefail
      umask 077
      export LD_LIBRARY_PATH="__SQLITE_LIB__:__ICU_LIB__${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      export Readarr__Server__BindAddress="${Readarr__Server__BindAddress:-127.0.0.1}"
      export Readarr__Server__Port="${Readarr__Server__Port:-18153}"
      export METADATA_URL="${METADATA_URL:-https://hardcover.bookinfo.pro}"
      export HARDCOVER="${HARDCOVER:-true}"
      cd -- "__LIBEXEC_BIN__"
      BOOKSHELF_DATA_DIR="${BOOKSHELF_DATA_DIR:-__VAR_BOOKSHELF__}"
      case "$BOOKSHELF_DATA_DIR" in
        /*) ;;
        *)
          printf 'bookshelf: error: BOOKSHELF_DATA_DIR must be an absolute path: %s\n' "$BOOKSHELF_DATA_DIR" >&2
          exit 1
          ;;
      esac
      # State holds config.xml (with the generated API key), the SQLite
      # databases and logs, so keep the launcher and the app it execs
      # owner-only: umask 077 (above) plus create/repair the actual
      # state root (default or operator-overridden BOOKSHELF_DATA_DIR)
      # 0700 before the app writes to it, including under a 022 caller.
      mkdir -p -- "$BOOKSHELF_DATA_DIR"
      chmod 0700 "$BOOKSHELF_DATA_DIR"
      exec "__LIBEXEC_BIN__/Readarr" -nobrowser -data="$BOOKSHELF_DATA_DIR" "$@"
    EOS
    (libexec/"bookshelf").chmod 0755
    {
      "__SQLITE_LIB__"    => (formula_opt_prefix("sqlite")/"lib").to_s,
      "__ICU_LIB__"       => (formula_opt_prefix("icu4c@79")/"lib").to_s,
      "__LIBEXEC_BIN__"   => (libexec/"bin").to_s,
      "__VAR_BOOKSHELF__" => (var/"bookshelf").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"bookshelf", placeholder, escaped
    end

    bin.install_symlink libexec/"bookshelf" => "bookshelf"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "dotnet",
      builder: "yarn 1.x + webpack frontend, dotnet@8 PublishAllRids linux-x64 (net6.0)",
    )
  end

  # var/bookshelf holds config.xml (with the generated API key),
  # the three SQLite databases and logs; keep it owner-only
  # regardless of umask (stump precedent). The app also creates
  # the directory on first start, but brew services needs the
  # working directory to exist at install time.
  post_install_steps do
    mkdir_p "bookshelf", base: :var
    set_permissions "bookshelf", "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      Bookshelf (#{version}) is a revival of Readarr: an ebook and
      audiobook collection manager for Usenet and BitTorrent users.
      This formula builds the pinned develop commit with the .NET 8
      SDK (upstream pins .NET 6; the publish bundles the .NET 6
      runtime, so no .NET 6 runtime install is needed) and serves
      the hardcover metadata variant by default.

      The brew service binds 127.0.0.1:18153. Upstream defaults to
      binding * on port 8787; the launcher and the service set
      Readarr__Server__BindAddress=127.0.0.1 and
      Readarr__Server__Port=18153 in the environment, and
      environment values override config.xml, so change the bind or
      port through the per-service brew-services environment file
      (Readarr__Server__BindAddress / Readarr__Server__Port) and
      restart, not by editing config.xml alone. Put a TLS reverse
      proxy in front of 127.0.0.1:18153 for non-loopback use, and
      complete the first-run setup in the web UI immediately. A
      fresh install has no authentication method and accepts
      anonymous requests until one is set; enable authentication in
      the web UI before any non-loopback exposure.

      Data and configuration live under #{var}/bookshelf
      (config.xml with the generated API key, readarr.db, logs.db,
      cache.db and logs/; BOOKSHELF_DATA_DIR must be an absolute
      path if you override it). With no Postgres host configured
      the embedded SQLite databases above are used. To use
      PostgreSQL instead, create the three databases beforehand
      (defaults: readarr-main, readarr-log, readarr-cache) and set
      Readarr__Postgres__Host, Readarr__Postgres__User,
      Readarr__Postgres__Password (and optionally
      Readarr__Postgres__Port / Readarr__Postgres__MainDb /
      Readarr__Postgres__LogDb / Readarr__Postgres__CacheDb). Keep
      the password out of config.xml and this formula. Homebrew
      copies the brew-services env file's values into the generated
      systemd user unit as Environment= lines and installs that unit
      mode 0644, so the env file's mode 600 does not protect the
      password from other local users. On multi-user hosts do not
      set Readarr__Postgres__Password through brew services; instead
      run the launcher directly from a shell that sourced a mode-600
      env file (the bluesky-pds pattern):
        umask 077
        env_file="$HOME/.config/bookshelf/manual.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
        # One quoted KEY="value" line per variable, then launch
        # directly instead of through brew services:
        set -a; . "$env_file"; set +a
        bookshelf
      For non-secret settings, resolve the config home the way brew
      does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/bookshelf.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), then restart
      the (non-sudo) user service with brew services restart
      bookshelf. Download clients, indexers and
      root folders are configured in the web UI; root folders must
      exist and be writable by the service user.

      Metadata defaults to Hardcover (METADATA_URL =
      https://hardcover.bookinfo.pro, HARDCOVER=true). For the
      Goodreads-based softcover variant, set METADATA_URL =
      https://api.bookinfo.pro and HARDCOVER=false in the service
      environment and restart. Note the standard metadata profile
      is created on first start (its popularity threshold follows
      HARDCOVER at that moment), and hardcover metadata is not
      backward-compatible with existing Readarr databases.

      The app loads the system SQLite library by soname and .NET
      globalization libraries best-effort, so the sqlite and
      icu4c@79 formulae are runtime dependencies and the launcher
      prepends their lib directories to LD_LIBRARY_PATH. The
      built-in self-updater is disabled (external update
      mechanism); update with:
        brew upgrade bookshelf
      This formula is Linux x86_64 only (the linux-x64 publish);
      on other platforms use the upstream Docker image
      ghcr.io/pennydreadful/bookshelf:hardcover.

      Manage the service with:
        brew services start heretek-ai/tap/bookshelf
      The service logs to #{var}/log/bookshelf.log; application
      logs also live under #{var}/bookshelf/logs.
    EOS
  end

  service do
    run [opt_bin/"bookshelf"]
    keep_alive true
    working_dir var
    environment_variables PATH:                         std_service_path_env,
                          Readarr__Server__BindAddress: "127.0.0.1",
                          Readarr__Server__Port:        "18153",
                          METADATA_URL:                 "https://hardcover.bookinfo.pro",
                          HARDCOVER:                    "true"
    log_path var/"log/bookshelf.log"
    error_log_path var/"log/bookshelf.log"
  end

  test do
    # 1. Dynamic linker audit: the self-contained apphost and the
    # bundled native libraries must not have unresolved libraries.
    if OS.linux?
      out = shell_output("ldd #{libexec}/bin/Readarr 2>&1")
      refute_match(/not found/, out)
    end

    # 2. Keg layout: launcher, publish tree, UI bundle, update
    # folder and the external-update package_info marker.
    assert_predicate bin/"bookshelf", :executable?
    assert_predicate libexec/"bookshelf", :executable?
    assert_predicate libexec/"bin/Readarr", :executable?
    assert_predicate libexec/"bin/UI/index.html", :file?
    assert_predicate libexec/"bin/Readarr.Update", :directory?
    assert_match "UpdateMethod=External", (libexec/"package_info").read

    # 3. Caveats must keep the loopback env mechanism, the
    # hardcover default and the Postgres switch visible.
    assert_match(/127\.0\.0\.1:18153/, caveats)
    assert_match "Readarr__Server__Port", caveats
    assert_match "hardcover.bookinfo.pro", caveats
    assert_match "Readarr__Postgres__Host", caveats
    assert_match "bookshelf.env", caveats
    assert_match "chmod 600", caveats
    assert_match "brew upgrade bookshelf", caveats

    # 4. Live server smoke: spawn the packaged launcher on an
    # ephemeral loopback port with a throwaway data directory;
    # the UI must answer and first-run state (config.xml, the
    # SQLite databases) must land in the data directory, which
    # also proves the keg sqlite library resolves without any
    # host library path help.
    require "net/http"
    require "socket"
    port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
    data_dir = testpath/"data"
    env = {
      "BOOKSHELF_DATA_DIR"           => data_dir.to_s,
      "Readarr__Server__BindAddress" => "127.0.0.1",
      "Readarr__Server__Port"        => port.to_s,
    }
    log_file = testpath/"bookshelf.log"
    pid = spawn(env, bin/"bookshelf", chdir: testpath, out: log_file.to_s, err: log_file.to_s)
    begin
      uri = URI("http://127.0.0.1:#{port}/")
      body = nil
      60.times do
        begin
          response = Net::HTTP.get_response(uri)
          if response.is_a?(Net::HTTPSuccess)
            body = response.body
            break
          end
        rescue Errno::ECONNREFUSED, IOError
          # Server not listening yet.
        end
        sleep 1
      end
      assert body, "bookshelf did not answer HTTP; log:\n#{log_file.read}"
      assert_match "window.Readarr", body
      assert_path_exists data_dir/"config.xml"
      assert_path_exists data_dir/"readarr.db"
    ensure
      begin
        Process.kill("TERM", pid)
        Process.wait(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
