class Lemmy < Formula
  desc "Federated link aggregator and forum server for the fediverse"
  homepage "https://join-lemmy.org/"
  url "https://github.com/LemmyNet/lemmy/archive/refs/tags/0.19.22.tar.gz"
  sha256 "7bbceeb998f8e865b14bc15ea7fc266ca7c6c3b94f3028430eaba3a38c997067"
  license "AGPL-3.0-or-later"
  revision 1

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "rust" => :build
  # The Diesel "postgres" backend links libpq via pq-sys, so libpq is a
  # runtime dependency (upstream's Docker runner likewise installs
  # libpq-dev/libpq5 alongside the server binary).
  depends_on "libpq"

  # crates/utils/translations is a git submodule of the lemmy repo
  # (LemmyNet/lemmy-translations), so the GitHub source tarball ships it
  # empty while lemmy_utils' build script reads translations/email/*.json.
  # Stage the pinned submodule commit (the SHA recorded for tag 0.19.22)
  # as a resource instead of a checkout.
  resource "translations" do
    url "https://github.com/LemmyNet/lemmy-translations/archive/95f0bd4339c761164743f9e269dbaff6cdb7e009.tar.gz"
    sha256 "8c28fc7ad63428cd13a51213ae78f74c81eded8749e8437ec6cb0e877b58f38a"
  end

  deny_network_access!

  def fetch
    system "cargo", "fetch", *std_cargo_fetch_args
  end

  # Upstream publishes no binary release assets for 0.19.22 (the GitHub
  # release carries no assets; only Docker images are published), so build
  # the root `lemmy_server` binary from the pinned source tarball with
  # cargo, upstream default features, against the committed Cargo.lock.
  # Database migrations are embedded in the binary (embed_migrations) and
  # run against the external PostgreSQL instance at startup; no database
  # is bundled in this formula. The binary loads its HJSON configuration
  # from $LEMMY_CONFIG_LOCATION (default: config/config.hjson relative to
  # the working directory), so the brew service points it at the editable
  # etc copy seeded below.
  def install
    # Stage the pinned translations submodule into crates/utils/translations
    # (lemmy_utils' build script reads translations/email/*.json from it).
    resource("translations").stage do
      email_src = Pathname.pwd/"email"
      email_src = Pathname(Dir[Pathname.pwd/"*/email"].first) unless email_src.exist?
      email_dest = buildpath/"crates/utils/translations/email"
      email_dest.mkpath
      cp_r email_src.children, email_dest
    end

    # pq-sys locates libpq via the PG_CONFIG environment variable (the
    # Homebrew libpq keg is not on the default search path).
    ENV["PG_CONFIG"] = formula_opt_bin("libpq")/"pg_config"
    system "cargo", "install", *std_cargo_args

    # Ship a loopback sample config so the server has a concrete starting
    # point: upstream's defaults bind 0.0.0.0:8536 with hostname "unset"
    # (which the binary refuses) and expect a pict-rs image server. The
    # immutable sample stays in the versioned keg (pkgshare) for the
    # standalone package; the editable Homebrew config lives under etc
    # (the post_install_steps block below seeds it from this sample on
    # first install). The sample deliberately carries no credentials: the
    # database URI and the public hostname must be edited before first
    # start, and with no `setup` block the first registered account
    # becomes the admin.
    config_hjson = <<~HJSON
      {
        # Instance domain seen by users and federation peers. Change this
        # to the public hostname before first start; actor URLs derive
        # from it.
        hostname: "example.com"

        # Loopback bind for the brew service. Put a TLS reverse proxy in
        # front for public/federated use (keep tls_enabled: true then).
        bind: "127.0.0.1"
        port: 18036
        tls_enabled: true

        database: {
          # An external PostgreSQL instance is required; this formula
          # does not embed one. Create the database and user first, then
          # set the URI here (or override with LEMMY_DATABASE_URL).
          uri: "postgres://lemmy:change-me@127.0.0.1:5432/lemmy"
        }

        pictrs: {
          # No pict-rs image server is packaged here. "None" leaves
          # remote images as direct links; run pict-rs separately, set
          # its url (and api_key) here, and set image_mode to
          # "StoreLinkPreviews" to enable local image hosting and
          # thumbnail generation.
          url: "http://127.0.0.1:8080"
          image_mode: "None"
        }
      }
    HJSON
    (pkgshare/"config.hjson").write config_hjson
    (etc/"lemmy").mkpath
    # Never overwrite an existing editable config on upgrade; only the
    # post_install_steps seed (bottle pours) plus this first-install write
    # create it. The editable copy will hold the database password, so
    # create it owner-only (0600) instead of the umask default (0644).
    etc_config = etc/"lemmy/config.hjson"
    unless etc_config.exist?
      etc_config.write config_hjson
      etc_config.chmod 0600
    end
    (var/"lemmy").mkpath

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version,
      arch:    Hardware::CPU.arch.to_s,
      builder: "cargo install --locked --path . (root lemmy_server package, upstream default features)",
      config:  "etc/lemmy/config.hjson (loopback API server on 127.0.0.1:18036 via LEMMY_CONFIG_LOCATION)",
    )
  end

  # Seed the editable config under etc on first install only. Upgrades must
  # never overwrite a user's edited hostname/database settings; the
  # packaged sample in pkgshare is the pristine reference for resets.
  post_install_steps do
    mkdir_p "lemmy", base: :var
    unless_path_exists "lemmy/config.hjson", base: :etc do
      mkdir_p "lemmy", base: :etc
      copy "share/lemmy/config.hjson", "lemmy/config.hjson", source_base: :prefix, target_base: :etc
      # The editable copy will hold the database password; keep it
      # owner-only (0600) rather than the copy's umask-default mode.
      set_permissions "lemmy/config.hjson", "0600", base: :etc, recursive: false
    end
  end

  def caveats
    <<~EOS
      Lemmy (#{version}) is the fediverse link-aggregator/forum backend API
      server. This formula packages only the `lemmy_server` binary; the
      web UI (lemmy-ui), PostgreSQL, and pict-rs are separate components
      that are not bundled here.

      PostgreSQL is required. Create a database and user first, then edit
      the editable configuration at:
        #{etc}/lemmy/config.hjson
      Set `hostname:` to your instance's public domain and
      `database.uri:` to your PostgreSQL connection string (or override
      the database with the LEMMY_DATABASE_URL environment variable).
      The pristine packaged sample is kept at
      #{pkgshare}/config.hjson; the etc copy persists across
      upgrades. Embedded migrations run against your database
      automatically on first start. The binary refuses to start while
      `hostname` is unset or the config file is missing.

      The brew service binds 127.0.0.1:18036 (`bind`/`port` in the config
      above; upstream defaults to 0.0.0.0:8536) and starts the server
      with LEMMY_CONFIG_LOCATION pointing at the etc config. The sample
      ships no `setup` credentials: register the first account
      immediately after first start -- it becomes the admin -- then close
      or restrict registration in the site settings. For public or
      federated use, keep `tls_enabled: true` and put a TLS reverse
      proxy in front of 127.0.0.1:18036; federation actor URLs are built
      from `hostname`.

      The sample config sets pictrs `image_mode: "None"` because no
      pict-rs image server is packaged here; run pict-rs separately,
      point `pictrs.url` (and `api_key`) at it, and set
      `image_mode: "StoreLinkPreviews"` to enable local image hosting
      and thumbnails (with `"None"`, no thumbnails are generated and
      the original remote image URL is used instead).

      Manage the service with:
        brew services start heretek-ai/tap/lemmy
      The service logs to #{var}/log/lemmy.log.

      The standalone package (pkg/packages.json) ships the same binary
      with a $ORIGIN/../lib RPATH for root consumption inside LXCs; set
      LEMMY_CONFIG_LOCATION to your edited copy of
      share/lemmy/config.hjson there, and provide PostgreSQL plus the
      host libpq.so.5 library (e.g. the Debian libpq5 package) that the
      binary links against.
    EOS
  end

  service do
    run [opt_bin/"lemmy_server"]
    keep_alive true
    working_dir var
    environment_variables LEMMY_CONFIG_LOCATION: etc/"lemmy/config.hjson"
    log_path var/"log/lemmy.log"
    error_log_path var/"log/lemmy.log"
  end

  test do
    # 1. CLI behaviour: upstream loads SETTINGS (from
    #    $LEMMY_CONFIG_LOCATION, default config/config.hjson) before clap
    #    parses arguments, so --help/--version need a readable config
    #    with a hostname set. Point the binary at the shipped configs.
    assert_match(/lemmy_server #{version}/,
                 shell_output("LEMMY_CONFIG_LOCATION=#{pkgshare}/config.hjson #{bin}/lemmy_server --version"))
    help_out = shell_output("LEMMY_CONFIG_LOCATION=#{etc}/lemmy/config.hjson #{bin}/lemmy_server --help 2>&1")
    assert_match(/link aggregator for the fediverse/, help_out)
    assert_match(/--disable-scheduled-tasks/, help_out)
    assert_match(/--federate-process-count/, help_out)

    # 2. Missing configuration is fatal before argument parsing: the
    #    binary exits nonzero naming the settings load failure.
    missing_out = shell_output("LEMMY_CONFIG_LOCATION=#{testpath}/missing.hjson #{bin}/lemmy_server 2>&1", 101)
    assert_match(/Failed to load settings file/, missing_out)

    # 3. Caveats must keep the external-PostgreSQL requirement and the
    #    config-location mechanism visible to service users.
    assert_match(/PostgreSQL is required/, caveats)
    assert_match(/LEMMY_CONFIG_LOCATION/, caveats)
    assert_match(/LEMMY_DATABASE_URL/, caveats)
    assert_match(/StoreLinkPreviews/, caveats)

    # 4. Dynamic linker audit: the Rust binary links libpq and must not
    #    have unresolved libraries.
    if OS.linux?
      ldd_out = shell_output("ldd #{bin}/lemmy_server 2>&1")
      refute_match(/not found/, ldd_out)
    elsif OS.mac?
      otool_out = shell_output("otool -L #{bin}/lemmy_server")
      refute_match(/not found/, otool_out)
    end

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
