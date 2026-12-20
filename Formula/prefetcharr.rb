class Prefetcharr < Formula
  desc "Prefetch upcoming Sonarr episodes from Jellyfin/Emby/Plex playback"
  homepage "https://github.com/p-hueber/prefetcharr"
  url "https://github.com/p-hueber/prefetcharr/archive/refs/tags/v1.7.1.tar.gz"
  sha256 "89b45e3025bca437f015e6f1685391c19cd320ec926db0cf7979123ff6eac6d3"
  license any_of: ["MIT", "Apache-2.0"]
  revision 1

  # Upstream tags v1.x releases without publishing GitHub releases for
  # them (the last GitHub release is 0.10.0 from 2025-02, and the tag
  # push workflow publishes only the phueber/prefetcharr Docker image),
  # so a latest-GitHub-release livecheck would downgrade this formula
  # to 0.10.0. Track the v-prefixed git tags instead (the bluesky-pds
  # pattern).
  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "rust" => :build

  deny_network_access!

  def fetch
    system "cargo", "fetch", *std_cargo_fetch_args
  end

  # Upstream publishes no binary release assets for v1.7.1 (GitHub
  # releases stop at 0.10.0; distribution since then is the Docker
  # image and `cargo install --git`), so build the single prefetcharr
  # binary from the pinned source tarball with cargo against the
  # committed Cargo.lock (edition 2024, rust-version 1.88). The daemon
  # periodically polls a media server (Jellyfin/Emby/Plex/Tautulli)
  # for active TV playback and asks Sonarr to monitor and search the
  # upcoming episodes/seasons, or to monitor for new seasons when none
  # remain. It opens no listening socket; the only TcpListener in the
  # tree is the #[cfg(test)] fake_sonarr stub. Configuration is a TOML
  # file (two API keys plus the polling policy), so the brew service
  # points `--config` at the editable etc copy seeded below instead of
  # relying on upstream's Docker PREFETCHARR_CONFIG env rendering.
  def install
    system "cargo", "install", *std_cargo_args

    # Ship an editable starting config: upstream has no usable default
    # (the binary requires --config or the legacy flag set, and both
    # API keys are operator-supplied). The immutable sample stays in
    # the versioned keg (pkgshare) for the standalone package; the
    # editable Homebrew config lives under etc (the
    # post_install_steps block below seeds it from this sample on
    # first install). log_dir is left commented: with it unset the
    # daemon logs to stderr only, which the brew service captures
    # under var/log; uncomment it for daily-rotating log files.
    config_toml = <<~TOML
      # prefetcharr configuration. Replace the two api_key values (and
      # the URLs if Sonarr or the media server live elsewhere), then
      # keep this file owner-only (chmod 600): it holds your API keys.
      interval = 900
      log_level = "Info"
      prefetch_num = 2
      request_seasons = true
      append_to_queue = false
      connection_retries = 6
      # log_dir = "/path/to/log/dir"

      [media_server]
      type = "Jellyfin"
      url = "http://127.0.0.1:8096"
      api_key = "REPLACE_WITH_MEDIA_SERVER_API_KEY"
      # users = [ "John" ]
      # libraries = [ "TV Shows", "Anime" ]

      [sonarr]
      url = "http://127.0.0.1:8989"
      api_key = "REPLACE_WITH_SONARR_API_KEY"
      # exclude_tag = "no_prefetch"
      # apply_tag = "prefetched"
    TOML
    (pkgshare/"config.toml").write config_toml
    (etc/"prefetcharr").mkpath
    # Never overwrite an existing editable config on upgrade; only the
    # post_install_steps seed (bottle pours) plus this first-install write
    # create it. The editable copy will hold API keys, so create it
    # owner-only (0600) instead of the umask default (0644).
    etc_config = etc/"prefetcharr/config.toml"
    unless etc_config.exist?
      etc_config.write config_toml
      etc_config.chmod 0600
    end
    (var/"prefetcharr").mkpath

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version,
      arch:    Hardware::CPU.arch.to_s,
      builder: "cargo install --locked --path . (root prefetcharr package, upstream default features)",
      config:  "etc/prefetcharr/config.toml via --config (no listening socket; 18045 reserved only)",
    )
  end

  # Seed the editable config under etc on first install only. Upgrades must
  # never overwrite a user's edited URLs or API keys; the packaged sample
  # in pkgshare is the pristine reference for resets.
  post_install_steps do
    mkdir_p "prefetcharr", base: :var
    unless_path_exists "prefetcharr/config.toml", base: :etc do
      mkdir_p "prefetcharr", base: :etc
      copy "share/prefetcharr/config.toml", "prefetcharr/config.toml", source_base: :prefix, target_base: :etc
      # The editable copy will hold API keys; keep it owner-only
      # (0600) rather than the copy's umask-default mode.
      set_permissions "prefetcharr/config.toml", "0600", base: :etc, recursive: false
    end
  end

  def caveats
    <<~EOS
      prefetcharr (#{version}) periodically polls your media server
      (Jellyfin, Emby, Plex, or Plex via Tautulli) for active TV
      playback. When the episodes remaining in the current season
      reach your configured count (or the pilot of a watched show is
      playing), it asks Sonarr to monitor the missing episodes and
      start a search -- individual episodes, or full seasons to
      prefer season packs when `request_seasons` is on. When no
      seasons remain, the series is monitored for new seasons
      instead. Sonarr, the media server, and their download clients
      are external components and are not bundled here.

      Edit the configuration before first start; the daemon probes
      Sonarr (GET <sonarr.url>/api) at startup and exits when it is
      unreachable or the keys are rejected:
        #{etc}/prefetcharr/config.toml
      It is seeded owner-only (0600) from the pristine sample at
      #{pkgshare}/config.toml and persists across upgrades (upgrades
      never overwrite etc). Set [media_server] type/url/api_key and
      [sonarr] url/api_key, plus the polling policy (interval,
      prefetch_num as a count or a percentage like "50%",
      request_seasons, connection_retries, optional users/libraries
      filters and Sonarr exclude_tag/apply_tag). API keys: Sonarr
      Settings -> General -> Security; Jellyfin/Emby administration
      API keys; the Plex server token; Tautulli Settings -> Web
      Interface -> API. `append_to_queue` is experimental, off by
      default, unsupported by all clients, and a no-op with Tautulli.

      prefetcharr binds no network port: it is an outbound-only
      poller toward the configured Sonarr and media-server hosts, so
      nothing listens locally. Reserved tap port = 18045 in
      scripts/port_registry.json only (configurable: false); do not
      expect a local endpoint. Manage the daemon with:
        brew services start heretek-ai/tap/prefetcharr
      The service logs to #{var}/log/prefetcharr.log (stderr). To
      also get daily-rotating prefetcharr.log files, set `log_dir`
      in the config to a writable directory. Run it directly with
      `prefetcharr --config <path>` (a legacy flag-only config style
      also exists upstream; prefer the TOML file).

      The standalone package (pkg/packages.json) ships the same
      binary with a $ORIGIN/../lib RPATH for root consumption inside
      LXCs: copy share/prefetcharr/config.toml to a writable
      location, chmod 600 it, edit the keys/URLs, and run
      `./bin/prefetcharr --config <path>`. The host loader path must
      resolve the system libc/libm/libdl sonames; no other host
      runtime is required.
    EOS
  end

  service do
    run [opt_bin/"prefetcharr", "--config", etc/"prefetcharr/config.toml"]
    keep_alive true
    working_dir var
    # prefetcharr binds no socket (outbound poller only); reserved
    # tap port = 18045 only (see scripts/port_registry.json).
    log_path var/"log/prefetcharr.log"
    error_log_path var/"log/prefetcharr.log"
  end

  test do
    # 1. CLI behaviour (verified against the upstream v1.7.1 binary):
    #    --version/--help are answered by clap before any config read
    #    or network probe. Note the config() fallback: the legacy
    #    flag parser rejects --config, then the TOML parser answers.
    assert_predicate bin/"prefetcharr", :executable?
    assert_match "prefetcharr #{version}",
                 shell_output("#{bin}/prefetcharr --version")
    help_out = shell_output("#{bin}/prefetcharr --help 2>&1")
    assert_match(/--config <CONFIG>/, help_out)
    assert_match(/Path to config file/, help_out)

    # 2. The packaged sample ships in the keg with both placeholder
    #    keys and the media_server/sonarr sections; the etc copy is
    #    user-editable, so content assertions apply only to the
    #    pristine pkgshare sample.
    assert_predicate pkgshare/"config.toml", :file?
    sample = (pkgshare/"config.toml").read
    assert_includes sample, 'type = "Jellyfin"'
    assert_includes sample, "REPLACE_WITH_MEDIA_SERVER_API_KEY"
    assert_includes sample, "REPLACE_WITH_SONARR_API_KEY"

    # 3. A missing config file fails before any network use, naming
    #    the path it tried to read.
    output = shell_output("#{bin}/prefetcharr --config #{testpath}/missing.toml 2>&1", 1)
    assert_match "reading config from", output

    # 4. A syntactically valid config with connection_retries = 0
    #    probes Sonarr once and fails fast against a closed loopback
    #    port (no external network). This pins the startup contract
    #    the brew service relies on: an unreachable Sonarr is a hard
    #    startup failure, not a silently idling daemon.
    (testpath/"prefetcharr.toml").write <<~TOML
      interval = 900
      prefetch_num = 2
      request_seasons = true
      connection_retries = 0

      [media_server]
      type = "Jellyfin"
      url = "http://127.0.0.1:8096"
      api_key = "test-key"

      [sonarr]
      url = "http://127.0.0.1:1"
      api_key = "test-key"
    TOML
    output = shell_output("#{bin}/prefetcharr --config #{testpath}/prefetcharr.toml 2>&1", 1)
    assert_match "Probing Sonarr failed", output

    # 5. Caveats must keep the reserved-only port and the no-socket
    #    contract visible to service users.
    assert_match(/18045/, caveats)
    assert_match(/binds no network port/, caveats)

    # 6. Dynamic linker audit.
    if OS.linux?
      ldd_out = shell_output("ldd #{bin}/prefetcharr 2>&1")
      refute_match(/not found/, ldd_out)
    elsif OS.mac?
      otool_out = shell_output("otool -L #{bin}/prefetcharr")
      refute_match(/not found/, otool_out)
    end

    # 7. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
