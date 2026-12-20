class Crawlab < Formula
  desc "Distributed web crawler management platform"
  homepage "https://github.com/crawlab-team/crawlab"
  url "https://github.com/crawlab-team/crawlab/archive/refs/tags/v0.6.4.tar.gz"
  sha256 "1cf5e6333c0bb106c77d3c96028e8833033a48351a245a9a9870d430481c9a5c"
  license "BSD-3-Clause"
  revision 1

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "go" => :build

  # Upstream ships no release binaries, only the crawlabteam/crawlab
  # container image. That image's backend build (upstream Dockerfile)
  # does not compile the pristine crawlab-core module: it downloads
  # crawlab-core v0.6.3-0.20230726071808-25ed70356f13 into a writable
  # tree, applies .private-community/v0.6.3/core.patch (the v0.6.4
  # Git-credential redaction fix), points backend/go.mod at it with a
  # replace directive, and only then runs `go build`. Reproduce those
  # steps from the pinned tarball so the bottle carries the same code
  # as the published 0.6.4 image instead of the unpatched v0.6.3 core.
  #
  # The image additionally layers nginx (web UI from /app/dist, API
  # proxy on :8080) and SeaweedFS (`weed server -filer`) around the Go
  # binary; neither is part of the Go build and neither is bundled
  # here. This formula packages the node binary only: API server,
  # gRPC node service, and task scheduler/runner (`crawlab server`).
  # MongoDB and the SeaweedFS filer remain external (see caveats).

  def install
    backend = buildpath/"backend"
    core_module = "github.com/crawlab-team/crawlab-core"
    core_version = "v0.6.3-0.20230726071808-25ed70356f13"

    Dir.chdir backend do
      system "go", "mod", "download", "#{core_module}@#{core_version}"

      modcache = Pathname(Utils.safe_popen_read("go", "env", "GOMODCACHE").strip)
      core_src = modcache/"github.com/crawlab-team/crawlab-core@#{core_version}"
      core_dir = buildpath/"crawlab-core"
      cp_r core_src, core_dir
      chmod_R "u+w", core_dir

      patch_file = buildpath/".private-community/v0.6.3/core.patch"
      system "patch", "-d", core_dir.to_s, "-p1", "--input=#{patch_file}"

      # The pinned core's task-log file driver defaults BaseDir to
      # /var/log/crawlab (task/log/file_driver.go) and neither
      # caller passes options: the task-stats writer
      # (task/stats/service.go) and the task controller reader
      # (controllers/task.go) both call GetLogDriver(DriverTypeFile,
      # nil). A normal user cannot write /var/log/crawlab, so task
      # output would be lost and the task-log API would return
      # empty. Honour log.dir first, mirroring the driver's
      # existing log.ttl viper lookup: the service sets it via
      # CRAWLAB_LOG_DIR, and config.yml can set log.dir. The driver
      # is a process-wide singleton, so writer and reader share
      # the same directory. log_path/error_log_path in the service
      # block only redirect daemon output, not task logs.
      task_log_dir_fallback = [
        'baseDir = viper.GetString("log.dir")',
        'if baseDir == "" {',
        'baseDir = "/var/log/crawlab"',
        "}",
      ].join("\n")
      inreplace core_dir/"task/log/file_driver.go",
                'baseDir = "/var/log/crawlab"', task_log_dir_fallback
      system "go", "mod", "edit", "-replace", "#{core_module}=#{core_dir}"

      system "go", "build", *std_go_args(output: bin/"crawlab"), "."
    end

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "go",
    )
  end

  # The pinned core's task/spider filesystem services read
  # fs.workspace.path and fs.repo.path (crawlab-core
  # task/fs/service.go), defaulting to ~/crawlab_workspace and
  # ~/crawlab_repo (crawlab-core fs/default.go). The
  # spider.fs/workspace/repo keys in upstream's default_config.go
  # have no reader in the pinned core, and its fs path base is the
  # remote SeaweedFS "/fs" prefix, not a local directory. Create
  # only the two local targets the core actually reads; the service
  # block points CRAWLAB_FS_WORKSPACE_PATH and
  # CRAWLAB_FS_REPO_PATH at them (see caveats). Also create the
  # task-log directory the patched file log driver writes under
  # (service CRAWLAB_LOG_DIR; see install).
  post_install_steps do
    mkdir_p "crawlab/workspace", base: :var
    mkdir_p "crawlab/repo", base: :var
    mkdir_p "crawlab/logs", base: :var
  end

  def caveats
    <<~EOS
      This formula installs the Crawlab Go node binary only
      (`crawlab server`): API server, gRPC node service, and task
      scheduler/runner. Upstream's web UI (nginx serving /app/dist)
      and its embedded SeaweedFS filer are parts of the upstream
      container image, not of the Go build, and are not bundled.

      MongoDB is required and external. All node state lives in
      MongoDB, which defaults to localhost:27017, database
      crawlab_test, no credentials (upstream crawlab-core
      config/default_config.go). The corresponding keys (CRAWLAB_
      prefix, "." mapped to "_") are:
        CRAWLAB_MONGO_HOST       default localhost
        CRAWLAB_MONGO_PORT       default 27017
        CRAWLAB_MONGO_DB         default crawlab_test
        CRAWLAB_MONGO_USERNAME   default empty
        CRAWLAB_MONGO_PASSWORD   default empty
        CRAWLAB_MONGO_AUTHSOURCE default admin
      Set the username/password keys in the private config file
      below, not in the service env file.

      Spider file sync also needs a reachable SeaweedFS filer. The
      upstream image runs `weed server -filer`; here the
      filer proxy defaults to http://localhost:8888. Run SeaweedFS
      there or set fs.filer.proxy in the private config file below
      (YAML nesting shown there), or set the equivalent environment
      variable CRAWLAB_FS_FILER_PROXY in the shell or the
      non-secret service env file. A YAML key literally named
      CRAWLAB_FS_FILER_PROXY is not read.
      The brew service sets
      CRAWLAB_FS_FILER_URL=http://127.0.0.1:18019/filer so the master
      itself (not only workers) reaches its own API endpoint instead
      of upstream's http://localhost:8000/filer default. Changing
      CRAWLAB_FS_FILER_PROXY does not change that client URL: when
      you change the API host/port (below), also set
      CRAWLAB_FS_FILER_URL to http://<host>:<port>/filer to match.
      Workers reach the filer through the master's /filer API, so
      each worker's CRAWLAB_FS_FILER_URL must point at the master's
      API endpoint.

      Do not keep the upstream default shared secrets
      ("Crawlab2021!" for both gRPC and the filer). Set strong
      grpc.authKey and fs.filer.authKey values, and use the same
      values on every worker node.

      Keep secrets out of Homebrew's generated service files.
      Homebrew merges the per-service env file (`services/crawlab.env`
      under its config home, read on every `brew services` (re)start)
      into the generated plist/systemd unit, which it installs mode
      0644. Any secret written there -- MongoDB credentials or the
      auth keys above -- becomes readable by other local accounts
      after a restart, so never put secrets in that env file or in
      this formula's `environment_variables`. Instead put MongoDB
      and auth-key values in the private config file the node itself
      reads on every start (the service's working directory is
      #{var}, where the pinned core loads ./conf/config.yml):
        mkdir -p "#{var}/conf"
        touch "#{var}/conf/config.yml" && chmod 600 "#{var}/conf/config.yml"
        $EDITOR "#{var}/conf/config.yml"
      with YAML such as:
        mongo:
          host: mongo.internal
          username: <mongo user>
          password: <mongo password>
          authSource: admin
        grpc:
          authKey: <strong random token>
        fs:
          filer:
            proxy: http://localhost:8888
            authKey: <strong random token>
      Then restart the (non-sudo) user service:
        brew services restart crawlab
      CRAWLAB_* environment variables take precedence over this file
      for keys they set, so overrides for those keys belong in the
      shell or in the service env file as non-secret values only.

      For non-secret overrides of keys the service sets (API
      host/port, filer URL, master/worker flag, workspace/repo
      paths, task-log dir), use that same per-service env file (Homebrew 6.0.15+;
      it persists across upgrades). Resolve the config home the way
      brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/crawlab.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes, non-secret
      values only), for example:
        CRAWLAB_FS_FILER_URL=http://127.0.0.1:18019/filer
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. On Homebrew < 6.0.15 the env file
      is ignored: upgrade Homebrew, or run `crawlab server` directly
      with the variables set in your shell instead of via the service.

      The brew service runs a master node bound to loopback: API on
      127.0.0.1:18019 (upstream default 0.0.0.0:8000) and gRPC on
      127.0.0.1:9666. Workers on other hosts cannot reach loopback
      listeners: override CRAWLAB_SERVER_HOST, CRAWLAB_SERVER_PORT,
      and CRAWLAB_GRPC_SERVER_ADDRESS in the env file, keeping
      CRAWLAB_FS_FILER_URL aligned with the new API endpoint as
      above, and set each worker's CRAWLAB_GRPC_ADDRESS (default
      localhost:9666) and CRAWLAB_FS_FILER_URL the same way, with
      matching auth keys in each node's private config file. To run
      this keg as a worker instead of a master, set
      CRAWLAB_NODE_MASTER=N (upstream default Y) in the env file, or
      run `crawlab server` with it set in your shell.

      The service sets CRAWLAB_FS_WORKSPACE_PATH=#{var}/crawlab/workspace
      and CRAWLAB_FS_REPO_PATH=#{var}/crawlab/repo -- the
      fs.workspace.path/fs.repo.path keys the pinned core's
      task/spider filesystem services actually read. Their upstream
      defaults are ~/crawlab_workspace and ~/crawlab_repo when the
      binary is run without this service. There is no local spiders
      directory to point at: the core's fs path base is the remote
      SeaweedFS "/fs" prefix.

      Task logs (per-task output served by the task-log API) are
      not the daemon log above: the pinned core's file log driver
      defaults to /var/log/crawlab, which a normal user cannot
      write, so task output would be lost on a clean host. This
      build patches the driver to honour log.dir (mirroring its
      existing log.ttl lookup), and the service sets
      CRAWLAB_LOG_DIR=#{var}/crawlab/logs (the env mapping for
      log.dir), with that directory created at install time. The
      task-stats writer and the task-log API reader share the one
      driver instance, so both use the same directory. To move
      task logs under the service, override CRAWLAB_LOG_DIR in
      the env file above (non-secret): the YAML log.dir key
      applies only when CRAWLAB_LOG_DIR is unset (direct runs),
      because the service sets CRAWLAB_LOG_DIR and environment
      variables take precedence over the private config file.
      Running `crawlab server` directly with neither set keeps
      the /var/log/crawlab default.

      Direct runs (`crawlab server` from a shell, including the
      standalone archive) get none of the service settings above.
      The pinned core loads ./conf/config.yml relative to its
      working directory -- the brew service works only because
      its working directory is #{var}, so #{var}/conf/config.yml
      is that ./conf/config.yml. From any other directory (your
      home directory, or a standalone archive root) the node
      looks for ./conf/config.yml there instead, and without
      that file it falls back to upstream defaults: binds on
      0.0.0.0 (API 8000, gRPC 9666) and the "Crawlab2021!" auth
      keys. Prefer the brew service. If you must run directly,
      create conf/config.yml (mode 600, with the MongoDB
      credentials and strong auth keys above) in the directory
      you launch from, cd into that directory, and export the
      non-secret loopback settings in your shell first, e.g.:
        export CRAWLAB_SERVER_HOST=127.0.0.1
        export CRAWLAB_SERVER_PORT=18019
        export CRAWLAB_GRPC_SERVER_ADDRESS=127.0.0.1:9666
        export CRAWLAB_FS_FILER_URL=http://127.0.0.1:18019/filer
        export CRAWLAB_LOG_DIR="$PWD/crawlab/logs"
      then run `crawlab server` from that directory. A standalone
      archive has no #{var}/conf/config.yml and no service env
      file, so its ./conf/config.yml and these shell variables
      are the launch path that loads your credentials and binds.
    EOS
  end

  service do
    run [opt_bin/"crawlab", "server"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix.
    environment_variables PATH:                        std_service_path_env,
                          CRAWLAB_NODE_MASTER:         "Y",
                          CRAWLAB_SERVER_HOST:         "127.0.0.1",
                          CRAWLAB_SERVER_PORT:         "18019",
                          CRAWLAB_GRPC_SERVER_ADDRESS: "127.0.0.1:9666",
                          CRAWLAB_FS_FILER_URL:        "http://127.0.0.1:18019/filer",
                          CRAWLAB_FS_WORKSPACE_PATH:   "#{var}/crawlab/workspace",
                          CRAWLAB_FS_REPO_PATH:        "#{var}/crawlab/repo",
                          CRAWLAB_LOG_DIR:             "#{var}/crawlab/logs"
    log_path var/"log/crawlab.log"
    error_log_path var/"log/crawlab.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    if OS.linux?
      out = shell_output("ldd #{bin}/crawlab 2>&1")
      refute_match(/not found/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{bin}/crawlab")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: cobra root and `server` subcommand help exit 0
    # without touching MongoDB or creating state directories.
    assert_predicate bin/"crawlab", :executable?
    output = shell_output("#{bin}/crawlab --help 2>&1")
    assert_match "Start Crawlab node server", shell_output("#{bin}/crawlab server --help 2>&1")
    assert_match "Use \"crawlab [command] --help\"", output

    # 3. Service credentials and the external MongoDB/filer are
    # documented in caveats, never baked into environment_variables.
    # Secrets belong in the private config file (chmod 600), not the
    # brew services env file, which Homebrew serializes into the
    # generated (0644) service file. The generated unit must carry
    # the non-secret filer/workspace/repo/task-log settings aligned
    # with the API port, and no secret keys at all.
    assert_match "conf/config.yml", caveats
    assert_match "chmod 600", caveats
    assert_match "0644", caveats
    assert_match "CRAWLAB_MONGO_HOST", caveats
    assert_match "SeaweedFS", caveats
    assert_match "18019", caveats
    generated = OS.mac? ? service.to_plist : service.to_systemd_unit
    refute_match(/CRAWLAB_MONGO_PASSWORD|CRAWLAB_GRPC_AUTHKEY|CRAWLAB_FS_FILER_AUTHKEY/, generated)
    refute_match(/CRAWLAB_SPIDER_/, generated)
    assert_match "CRAWLAB_FS_FILER_URL", generated
    assert_match "http://127.0.0.1:18019/filer", generated
    assert_match "CRAWLAB_FS_WORKSPACE_PATH", generated
    assert_match "CRAWLAB_FS_REPO_PATH", generated
    assert_match "CRAWLAB_LOG_DIR", caveats
    assert_match "fs.filer.proxy", caveats
    assert_match "only when CRAWLAB_LOG_DIR is unset", caveats
    assert_match "./conf/config.yml", caveats
    assert_match "/var/log/crawlab", caveats
    assert_match "CRAWLAB_LOG_DIR", generated
    assert_match "crawlab/logs", generated

    # 4. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
