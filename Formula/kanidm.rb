class Kanidm < Formula
  desc "Identity management server and client tools"
  homepage "https://kanidm.com"
  url "https://github.com/kanidm/kanidm/archive/refs/tags/v1.12.4.tar.gz"
  sha256 "475b4f4094669bd09cc8407d992ba2e72c7433b7355ea2a4abcc1b1a3063b232"
  license "MPL-2.0"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "rust" => :build

  on_linux do
    # Upstream's .cargo/config.toml links Linux targets with clang + lld
    # (the default GNU ld is, in upstream's words, impossibly slow and
    # memory-hungry for this workspace), so the LLVM toolchain is a build
    # dependency on Linux. The client tools also pull libudev in through
    # webauthn-authenticator-rs (FIDO2 authenticators on Linux); brew's
    # keg-only systemd ships libudev and its pkg-config file, so it is a
    # declared Linux dependency instead of relying on a host libudev.pc.
    # The server daemon itself does not link libudev.
    depends_on "lld" => :build
    depends_on "llvm" => :build
    depends_on "pkgconf" => :build
    depends_on "systemd"
  end

  # Upstream publishes no binary release assets for v1.12.4 (the GitHub
  # release has no attachments; server deployment is documented as a
  # container, and .deb/.rpm packages are built separately in
  # kanidm/kanidm_ppa_automation). This tap therefore builds the server
  # daemon and the client tools from the pinned source tarball, the same
  # route upstream's own Homebrew formula uses for the client. Repackaging
  # the distro .deb would bypass Homebrew's source-build/bottle contract
  # and drag in systemd unit/postinst machinery for /etc and /var paths
  # that Homebrew owns instead.
  #
  # Kanidm's build profiles (libs/profiles/*.toml, selected with
  # KANIDM_BUILD_PROFILE; server/Dockerfile uses container_generic the
  # same way) bake install-time paths into the binaries: the admin unix
  # socket, the Web UI package directory, and the default config
  # locations. The server exits if the UI package path does not exist,
  # and that path has no runtime/config override. The `homebrew` profile
  # written below points those compiled-in paths into the Homebrew
  # prefix (opt/var/etc/share under the prefix), which Homebrew's bottle
  # relocation rewrites on pour like any other prefix string. Every other
  # path (db, TLS, bind, migration dir, admin socket) is additionally set
  # explicitly in the shipped server.toml, so users can relocate them
  # without rebuilding.
  #
  # Out of scope, matching upstream's separate packages: the unixd
  # resolver daemon and the PAM/NSS modules (libpam-kanidm,
  # libnss-kanidm). This formula ships kanidmd (HTTPS/LDAP server), the
  # kanidm client CLI, and kanidm_ssh_authorizedkeys_direct.

  deny_network_access!

  def fetch
    system "cargo", "fetch", *std_cargo_fetch_args
  end

  def install
    if OS.linux?
      ENV.append_path "PKG_CONFIG_PATH", formula_opt_lib("systemd")/"pkgconfig"
    end
    ENV["KANIDM_BUILD_PROFILE"] = "homebrew"

    profile = <<~TOML
      server_admin_bind_path = "#{var}/kanidm/run/kanidmd.sock"
      server_ui_pkg_path = "#{opt_prefix}/share/kanidm/ui"
      server_config_path = "#{etc}/kanidm/server.toml"
      server_migration_path = "#{opt_prefix}/share/kanidm/migrations.d"
      client_config_path = "#{etc}/kanidm/config"
      resolver_config_path = "#{etc}/kanidm/unixd"
      resolver_service_account_token_path = "#{var}/kanidm/token"
      resolver_unix_shell_path = "/bin/bash"
    TOML
    (buildpath/"libs/profiles/homebrew.toml").write profile

    # Install the server daemon crate and the client tools crate. The
    # tools crate installs both of its binaries (kanidm and
    # kanidm_ssh_authorizedkeys_direct); crates are prefetched in the
    # fetch phase and both installs run offline against Cargo.lock.
    system "cargo", "install", *std_cargo_args(path: "server/daemon")
    system "cargo", "install", *std_cargo_args(path: "tools/cli")

    # Web UI assets. The compiled-in server_ui_pkg_path points at
    # opt_prefix/share/kanidm/ui and the server refuses to start without
    # it (unless role is "WriteReplicaNoUI").
    (pkgshare/"ui").mkpath
    cp_r (buildpath/"server/core/static").children, pkgshare/"ui"

    # Migrations: the active directory ships empty (only a README whose
    # name does not match the NN-*.hjson pattern the server applies).
    # Upstream's examples/migrations are demo data (users "tobias",
    # groups "lions"/"lion_admins") and must never be applied implicitly;
    # they are kept as a clearly-named sample for manual use.
    (pkgshare/"migrations.d").mkpath
    (pkgshare/"migrations.d/README").write <<~EOS
      Place migration files here matching the pattern NN-name.hjson
      (two digits, a hyphen, then a name). The server applies them in
      order at startup. Upstream demo migrations ship separately under
      share/kanidm/migrations-examples/ and are NOT applied from here.
    EOS
    pkgshare.install "examples/migrations" => "migrations-examples"
    pkgshare.install "examples/config" => "client-config.example"

    # Editable server configuration. The pristine sample stays in the
    # keg (pkgshare); the etc copy is seeded
    # on first install only (here and in post_install_steps for bottle
    # pours) and is never overwritten on upgrade. The defaults bind the
    # tap-reserved loopback port instead of upstream's [::]:443 and keep
    # all state under var/kanidm.
    server_toml = <<~TOML
      version = "2"
      bindaddress = "127.0.0.1:18044"
      db_path = "#{var}/kanidm/kanidm.db"
      tls_chain = "#{var}/kanidm/chain.pem"
      tls_key = "#{var}/kanidm/key.pem"
      migration_path = "#{opt_prefix}/share/kanidm/migrations.d"
      adminbindpath = "#{var}/kanidm/run/kanidmd.sock"
      domain = "idm.example.com"
      origin = "https://idm.example.com:18044"

      [online_backup]
      path = "#{var}/kanidm/backups/"
      schedule = "00 22 * * *"
      versions = 7
      compression = "gzip"
    TOML
    (pkgshare/"server.toml").write server_toml
    (etc/"kanidm").mkpath
    etc_config = etc/"kanidm/server.toml"
    etc_config.write server_toml unless etc_config.exist?
    (var/"kanidm/run").mkpath
    (var/"kanidm/backups").mkpath
    # cert-generate writes key.pem/cakey.pem under the umask default
    # (0644 at umask 0022), so the state tree must be owner-only
    # regardless of umask; the post_install_steps block below
    # enforces the same modes on bottle pours and upgrades.
    (var/"kanidm").chmod 0700
    (var/"kanidm/run").chmod 0700
    (var/"kanidm/backups").chmod 0700

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:  "cpu",
      version:  version.to_s,
      arch:     Hardware::CPU.arch.to_s,
      builder:  "cargo install --locked --path server/daemon and --path tools/cli " \
                "with KANIDM_BUILD_PROFILE=homebrew (generated profile pointing " \
                "compiled-in paths into the Homebrew prefix)",
      binaries: "bin/kanidmd, bin/kanidm, bin/kanidm_ssh_authorizedkeys_direct",
    )
  end

  # Seed the editable config and state directories on first install only.
  # Upgrades must never overwrite a user's edited server.toml; the
  # packaged sample in pkgshare is the pristine reference for resets.
  post_install_steps do
    mkdir_p "kanidm/run", base: :var
    mkdir_p "kanidm/backups", base: :var
    # Enforce owner-only state (see install): cert-generate keys land
    # here at the umask default, and this also repairs a pre-existing
    # permissive directory on upgrade.
    set_permissions %w[kanidm kanidm/run kanidm/backups], "0700",
                    recursive: false, base: :var
    unless_path_exists "kanidm/server.toml", base: :etc do
      mkdir_p "kanidm", base: :etc
      copy "share/kanidm/server.toml", "kanidm/server.toml", source_base: :prefix, target_base: :etc
    end
  end

  service do
    run [opt_bin/"kanidmd", "server", "-c", etc/"kanidm/server.toml"]
    keep_alive true
    working_dir var
    log_path var/"log/kanidm.log"
    error_log_path var/"log/kanidm.log"
  end

  def caveats
    <<~EOS
      Kanidm is an identity server: the brew service will not stay up
      until you replace the placeholder domain/origin, install TLS
      certificates, and initialise the admin account. The editable
      configuration lives at:
        #{etc}/kanidm/server.toml
      It persists across upgrades (upgrades never overwrite etc); the
      pristine packaged sample is kept at #{pkgshare}/server.toml.

      1. Set domain and origin to your real hostname. The shipped
         idm.example.com values only pass configtest; WebAuthn and
         OAuth2 break if domain/origin later disagree with the name
         clients use. Bind, TLS and origin port must change together:
         the shipped config binds 127.0.0.1:18044 (the tap-reserved
         range; upstream defaults to [::]:443), so origin carries the
         non-standard port. To serve publicly, put a TLS-terminating
         reverse proxy in front of the loopback bind (or change
         bindaddress and accept the privilege requirements).
      2. Generate development certificates, or replace tls_chain /
         tls_key with your own. `cert-generate` is for evaluation only
         and writes a new CA beside the key:
           kanidmd cert-generate -c #{etc}/kanidm/server.toml
      3. Validate, then start the service:
           kanidmd configtest -c #{etc}/kanidm/server.toml
           brew services start heretek-ai/tap/kanidm
      4. Recover/set the admin password over the admin socket while the
         server is running, and record it:
           kanidmd recover-account admin -c #{etc}/kanidm/server.toml
        Database, certificates, backups and the admin socket live under
        #{var}/kanidm; logs go to #{var}/log/kanidm.log. Online backups
        default to #{var}/kanidm/backups daily at 22:00 local time, 7 kept.

      LDAP is disabled unless ldapbindaddress is set in server.toml
      (upstream container default is 3636). This formula does not ship
      the kanidm-unixd resolver or the PAM/NSS modules; upstream
      distributes those as separate packages and recommends the server
      container deployment for production. Client and server versions
      must match: keep `kanidm` at the same release as `kanidmd`. A
      client configuration sample ships at
      #{pkgshare}/client-config.example (copy it to
      #{etc}/kanidm/config on Linuxbrew-style layouts, or pass
      -H/-D/--ca-path flags per invocation).

      Demo migrations under #{pkgshare}/migrations-examples create
      sample entries (tobias, lions) and are not applied automatically;
      the active #{pkgshare}/migrations.d ships empty.
    EOS
  end

  test do
    # 1. CLI introspection (verified against the upstream v1.12.4 binaries).
    assert_match "kanidmd #{version}", shell_output("#{bin}/kanidmd version")
    assert_match(/kanidm #{version}/, shell_output("#{bin}/kanidm version"))
    help_out = shell_output("#{bin}/kanidmd --help 2>&1")
    assert_match(/Usage:/, help_out)
    assert_match(/configtest/, help_out)
    assert_predicate bin/"kanidm_ssh_authorizedkeys_direct", :executable?

    # 2. Shipped configuration: the pristine pkgshare sample must carry
    #    the loopback tap port and var/ paths. The etc copy is
    #    user-editable, so only its existence is asserted.
    sample = (pkgshare/"server.toml").read
    assert_includes sample, 'bindaddress = "127.0.0.1:18044"'
    assert_includes sample, "kanidm.db"
    assert_path_exists etc/"kanidm/server.toml"
    assert_path_exists pkgshare/"ui/external/bootstrap.bundle.min.js"
    assert_path_exists opt_prefix/"share/kanidm/ui"
    assert_path_exists pkgshare/"migrations.d/README"
    assert_path_exists pkgshare/"migrations-examples/00-basic.hjson"
    assert_path_exists pkgshare/"client-config.example"

    # 3. End-to-end configtest: generate development certificates with
    #    the shipped binary, then validate a throwaway server.toml.
    #    configtest loads TLS, opens/creates the SQLite database and
    #    builds the full server core without binding any listener.
    (testpath/"migrations.d").mkpath
    (testpath/"server.toml").write <<~TOML
      version = "2"
      bindaddress = "127.0.0.1:18044"
      db_path = "#{testpath}/kanidm.db"
      tls_chain = "#{testpath}/chain.pem"
      tls_key = "#{testpath}/key.pem"
      migration_path = "#{testpath}/migrations.d"
      adminbindpath = "#{testpath}/kanidmd.sock"
      domain = "idm.example.com"
      origin = "https://idm.example.com:18044"
    TOML
    shell_output("#{bin}/kanidmd cert-generate -c #{testpath}/server.toml 2>&1")
    assert_path_exists testpath/"chain.pem"
    assert_path_exists testpath/"key.pem"
    configtest_out = shell_output("#{bin}/kanidmd configtest -c #{testpath}/server.toml 2>&1")
    assert_match "config rocks", configtest_out

    # 4. Dynamic linker audit.
    if OS.linux?
      [bin/"kanidmd", bin/"kanidm"].each do |binary|
        ldd_out = shell_output("ldd #{binary} 2>&1")
        refute_match(/not found/, ldd_out)
      end
    elsif OS.mac?
      [bin/"kanidmd", bin/"kanidm"].each do |binary|
        otool_out = shell_output("otool -L #{binary}")
        refute_match(/not found/, otool_out)
      end
    end

    # 5. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
