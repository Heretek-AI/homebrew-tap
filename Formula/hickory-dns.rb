class HickoryDns < Formula
  desc "Safe and secure DNS server (authoritative, forwarding and stub resolver)"
  homepage "https://github.com/hickory-dns/hickory-dns"
  url "https://github.com/hickory-dns/hickory-dns/archive/refs/tags/v0.26.4.tar.gz"
  sha256 "deb0bb4ef15a373b517a235170796e1c876a9d1f4b12a122588b1baf02c00ba5"
  license any_of: ["MIT", "Apache-2.0"]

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
    # zone files that are not installed). The caveats below show how to run
    # it; replace the upstream 8.8.8.8 forwarders with your own resolvers.
    (pkgshare/"named.toml").write <<~TOML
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
      ]

      [zones.stores.options]
      timeout = 5
    TOML
    (var/"hickory-dns").mkpath

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version,
      arch:    Hardware::CPU.arch.to_s,
      builder: "cargo install --locked --path bin (upstream default features: sqlite, resolver)",
      config:  "pkgshare/named.toml (loopback forwarder on 127.0.0.1:18053)",
    )
  end

  service do
    run [opt_bin/"hickory-dns", "-c", opt_pkgshare/"named.toml", "-z", var/"hickory-dns"]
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

      A loopback forwarding configuration is installed at:
        #{pkgshare}/named.toml

      It listens on 127.0.0.1:18053 (an unprivileged port; upstream defaults to
      0.0.0.0:53) and forwards to 8.8.8.8. Edit it to point at your own
      resolvers and zones, then manage the service with:
        brew services start heretek-ai/tap/hickory-dns
        hickory-dns --validate -c #{pkgshare}/named.toml -z #{var}/hickory-dns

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

    # 2. Configuration validation: the shipped loopback forwarder config must
    #    parse and load cleanly without binding any socket.
    assert_match(/configuration files are validated/,
                 shell_output("#{bin}/hickory-dns --validate -c #{pkgshare}/named.toml -z #{testpath} 2>&1"))

    # 3. Dynamic linker audit: the Rust binary must not have unresolved libs.
    ldd_out = shell_output("ldd #{bin}/hickory-dns 2>&1")
    refute_match(/not found/, ldd_out)

    # 4. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
