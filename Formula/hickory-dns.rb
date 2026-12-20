class HickoryDns < Formula
  desc "Safe and secure DNS server (authoritative, forwarding and stub resolver)"
  homepage "https://github.com/hickory-dns/hickory-dns"
  url "https://github.com/hickory-dns/hickory-dns/archive/refs/tags/v0.26.4.tar.gz"
  sha256 "deb0bb4ef15a373b517a235170796e1c876a9d1f4b12a122588b1baf02c00ba5"
  license any_of: ["MIT", "Apache-2.0"]
  revision 1

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "rust" => :build

  deny_network_access!

  def fetch
    system "cargo", "fetch", *std_cargo_fetch_args
  end

  def install
    # Upstream publishes no binary release assets for v0.26.4 (Rust workspace
    # only), so build the `hickory-dns` server binary from the pinned source
    # tarball with its default features (sqlite, resolver). The binary crate
    # lives in bin/ of the workspace; crates are prefetched in the fetch phase
    # and the install runs offline against the committed Cargo.lock.
    system "cargo", "install", *std_cargo_args(path: "bin")

    # Ship a loopback forwarding config so the server runs out of the box on
    # an unprivileged port (upstream defaults bind 0.0.0.0:53 and reference
    # zone files that are not installed). The immutable sample stays in the
    # versioned keg (pkgshare) for the standalone package; the editable
    # Homebrew config lives under etc (the `post_install_steps` block below seeds
    # it from this sample on first install). The caveats show how to edit
    # it; replace the upstream 8.8.8.8 forwarders with your own resolvers.
    # Both UDP and TCP connections are configured: in v0.26.4 a truncated
    # UDP response disables UDP for the retry, so without TCP the resolver
    # cannot obtain the complete answer.
    named_toml = <<~TOML
      listen_addrs_ipv4 = ["127.0.0.1"]
      listen_port = 18053

      [[zones]]
      zone = "."
      zone_type = "External"

      [zones.stores]
      type = "forward"

      [[zones.stores.name_servers]]
      ip = "8.8.8.8"
      connections = [
          { protocol = { type = "udp" } },
          { protocol = { type = "tcp" } },
      ]

      [zones.stores.options]
      timeout = 5
    TOML
    (pkgshare/"named.toml").write named_toml
    (etc/"hickory-dns").mkpath
    # Never overwrite an existing editable config on upgrade; only the
    # post_install_steps seed (bottle pours) plus this first-install write
    # create it.
    etc_config = etc/"hickory-dns/named.toml"
    etc_config.write named_toml unless etc_config.exist?
    (var/"hickory-dns").mkpath

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version,
      arch:    Hardware::CPU.arch.to_s,
      builder: "cargo install --locked --path bin (upstream default features: sqlite, resolver)",
      config:  "etc/hickory-dns/named.toml (loopback forwarder on 127.0.0.1:18053)",
    )
  end

  # Seed the editable config under etc on first install only. Upgrades must
  # never overwrite a user's edited resolvers/zones (CodeRabbit #160 OLS);
  # the packaged sample in pkgshare is the pristine reference for resets.
  post_install_steps do
    mkdir_p "hickory-dns", base: :var
    unless_path_exists "hickory-dns/named.toml", base: :etc do
      mkdir_p "hickory-dns", base: :etc
      copy "share/hickory-dns/named.toml", "hickory-dns/named.toml", source_base: :prefix, target_base: :etc
    end
  end

  service do
    run [opt_bin/"hickory-dns", "-c", etc/"hickory-dns/named.toml", "-z", var/"hickory-dns"]
    keep_alive true
    working_dir var
    log_path var/"log/hickory-dns.log"
    error_log_path var/"log/hickory-dns.log"
  end

  def caveats
    <<~EOS
      hickory-dns is an upstream Rust DNS server. This tap builds the
      `hickory-dns` binary from the pinned v#{version} source tarball (upstream
      publishes no binary assets) with its default features (sqlite, resolver).

      The editable loopback forwarding configuration lives at:
        #{etc}/hickory-dns/named.toml

      It persists across upgrades (upgrades never overwrite etc); the
      pristine packaged sample is kept at #{pkgshare}/named.toml. It
      listens on 127.0.0.1:18053 (an unprivileged port; upstream defaults to
      0.0.0.0:53) and forwards to 8.8.8.8 over UDP and TCP. Edit it to point
      at your own resolvers and zones, then manage the service with:
        brew services start heretek-ai/tap/hickory-dns
        hickory-dns --validate -c #{etc}/hickory-dns/named.toml -z #{var}/hickory-dns

      The service logs to #{var}/log/hickory-dns.log. Binding the standard
      DNS port 53 requires privileges a Homebrew service does not have; the
      shipped configuration deliberately stays on unprivileged 18053.

      The standalone package (pkg/packages.json) ships the same binary with a
      $ORIGIN/../lib RPATH for root consumption inside LXCs; see the
      homebrew-tap README for the standalone pipeline contract.
    EOS
  end

  test do
    # 1. CLI introspection (verified against the upstream v0.26.4 binary).
    #    Note: `cargo install` builds print an empty bin name in the clap
    #    Usage line ("Usage: " with no program name), unlike `cargo build`
    #    binaries; assert on the stable option text instead.
    assert_match "Hickory DNS named server #{version}", shell_output("#{bin}/hickory-dns --version")
    help_out = shell_output("#{bin}/hickory-dns --help 2>&1")
    assert_match(/Usage:/, help_out)
    assert_match(/--validate/, help_out)

    # 2. Configuration validation: both shipped configs (editable etc copy
    #    and pristine pkgshare sample) must parse and load cleanly without
    #    binding any socket. The UDP/TCP transport assertions apply only to
    #    the pristine pkgshare sample (via an isolated testpath copy): the
    #    etc config is user-editable, so equivalent TOML formatting variants
    #    such as `type="tcp"` must pass. The sample must carry both UDP and
    #    TCP connections so truncated UDP answers can be retried over TCP
    #    (v0.26.4 disables UDP for the retry after truncation).
    [etc/"hickory-dns/named.toml", pkgshare/"named.toml"].each do |config|
      assert_match(/configuration files are validated/,
                   shell_output("#{bin}/hickory-dns --validate -c #{config} -z #{testpath} 2>&1"))
    end
    cp pkgshare/"named.toml", testpath/"named.toml"
    sample_text = (testpath/"named.toml").read
    assert_includes sample_text, 'type = "udp"'
    assert_includes sample_text, 'type = "tcp"'
    assert_match(/configuration files are validated/,
                 shell_output("#{bin}/hickory-dns --validate -c #{testpath}/named.toml -z #{testpath} 2>&1"))

    # 3. Dynamic linker audit: the Rust binary must not have unresolved libs.
    #    macOS has no `ldd`; use platform-conditional linkage display
    #    (same pattern as Formula/project-maya.rb).
    if OS.linux?
      ldd_out = shell_output("ldd #{bin}/hickory-dns 2>&1")
      refute_match(/not found/, ldd_out)
    elsif OS.mac?
      otool_out = shell_output("otool -L #{bin}/hickory-dns")
      refute_match(/not found/, otool_out)
    end

    # 4. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
