class Crawlab < Formula
  desc "Distributed web crawler management platform"
  homepage "https://github.com/crawlab-team/crawlab"
  url "https://github.com/crawlab-team/crawlab/archive/refs/tags/v0.6.4.tar.gz"
  sha256 "1cf5e6333c0bb106c77d3c96028e8833033a48351a245a9a9870d430481c9a5c"
  license "BSD-3-Clause"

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

  # Upstream defaults spider storage to the root-absolute paths
  # /spiders, /workspace, and /repo (crawlab-core
  # config/default_config.go), which the user service cannot write.
  # Create the Homebrew targets here; the service block points
  # CRAWLAB_SPIDER_FS/WORKSPACE/REPO at them (see caveats).
  post_install_steps do
    mkdir_p "crawlab/spiders", base: :var
    mkdir_p "crawlab/workspace", base: :var
    mkdir_p "crawlab/repo", base: :var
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
      config/default_config.go). Point the node at your MongoDB with
      these environment variables (CRAWLAB_ prefix, "." mapped to "_"):
        CRAWLAB_MONGO_HOST       default localhost
        CRAWLAB_MONGO_PORT       default 27017
        CRAWLAB_MONGO_DB         default crawlab_test
        CRAWLAB_MONGO_USERNAME   default empty
        CRAWLAB_MONGO_PASSWORD   default empty
        CRAWLAB_MONGO_AUTHSOURCE default admin

      Spider file sync also needs a reachable SeaweedFS filer. The
      upstream image runs `weed server -filer`; here the
      filer proxy defaults to http://localhost:8888. Run SeaweedFS
      there or set CRAWLAB_FS_FILER_PROXY in the service env file
      below. Workers reach the filer through the master's /filer API
      (CRAWLAB_FS_FILER_URL, default http://localhost:8000/filer).

      Do not keep the upstream default shared secrets
      ("Crawlab2021!" for both gRPC and the filer). Set strong values
      for CRAWLAB_GRPC_AUTHKEY and CRAWLAB_FS_FILER_AUTHKEY, and use
      the same values on every worker node.

      For the brew-managed service, supply MongoDB and auth-key
      variables through the per-service environment file that
      `brew services` reads on every (re)start (Homebrew 6.0.15+; it
      persists across upgrades). Never commit secrets to this
      formula's `environment_variables`. Resolve the config home the
      way brew does (XDG vars win over ~/.homebrew):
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
      Add one KEY=value line per variable (no quotes), for example:
        CRAWLAB_MONGO_HOST=mongo.internal
        CRAWLAB_MONGO_PASSWORD=<mongo password>
        CRAWLAB_GRPC_AUTHKEY=<strong random token>
        CRAWLAB_FS_FILER_AUTHKEY=<strong random token>
      Then restart the (non-sudo) user service:
        brew services restart crawlab
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. On Homebrew < 6.0.15 the env file
      is ignored: upgrade Homebrew, or run `crawlab server` directly
      with the variables set in your shell instead of via the service.

      The brew service runs a master node bound to loopback: API on
      127.0.0.1:18017 (upstream default 0.0.0.0:8000) and gRPC on
      127.0.0.1:9666. Workers on other hosts cannot reach loopback
      listeners: override CRAWLAB_SERVER_HOST, CRAWLAB_SERVER_PORT,
      and CRAWLAB_GRPC_SERVER_ADDRESS in the same env file, and set
      each worker's CRAWLAB_GRPC_ADDRESS (default localhost:9666),
      CRAWLAB_FS_FILER_URL, and matching auth keys. To run this
      keg as a worker instead of a master, set CRAWLAB_NODE_MASTER=N
      (upstream default Y) in the env file, or run
      `crawlab server` with it set in your shell.

      The service sets CRAWLAB_SPIDER_FS=#{var}/crawlab/spiders,
      CRAWLAB_SPIDER_WORKSPACE=#{var}/crawlab/workspace, and
      CRAWLAB_SPIDER_REPO=#{var}/crawlab/repo (upstream defaults are
      the root-absolute /spiders, /workspace, and /repo). An optional
      YAML config can be placed at #{var}/conf/config.yml; the
      CRAWLAB_* environment variables take precedence over it.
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
                          CRAWLAB_SERVER_PORT:         "18017",
                          CRAWLAB_GRPC_SERVER_ADDRESS: "127.0.0.1:9666",
                          CRAWLAB_SPIDER_FS:           "#{var}/crawlab/spiders",
                          CRAWLAB_SPIDER_WORKSPACE:    "#{var}/crawlab/workspace",
                          CRAWLAB_SPIDER_REPO:         "#{var}/crawlab/repo"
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
    assert_match "crawlab.env", caveats
    assert_match "chmod 600", caveats
    assert_match "CRAWLAB_MONGO_HOST", caveats
    assert_match "CRAWLAB_GRPC_AUTHKEY", caveats
    assert_match "SeaweedFS", caveats
    assert_match "18017", caveats

    # 4. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
