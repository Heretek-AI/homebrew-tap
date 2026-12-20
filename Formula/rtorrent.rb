class Rtorrent < Formula
  desc "Ncurses BitTorrent client based on libtorrent-rakshasa"
  homepage "https://github.com/rakshasa/rtorrent"
  url "https://github.com/rakshasa/rtorrent/releases/download/v0.16.30/rtorrent-0.16.30.tar.gz"
  sha256 "26223bba538b55247bc8110c0e3a14db19534b5209024586bcae033dadeeb6fc"
  license "GPL-2.0-or-later"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    manifest_sha256 "1676bd0c24546df08127495f3d312d792c0da98fa2d4697d8058a297e9ab48c0"
    sha256 cellar: :any, x86_64_linux: "7c3e774bc6e7c5c39e394978e75820f83c6e70fd3a13873dcdf6dd1bc3b1d616"
  end

  depends_on "autoconf" => :build
  depends_on "autoconf-archive" => :build
  depends_on "automake" => :build
  depends_on "libtool" => :build
  depends_on "pkgconf" => :build

  # libtorrent-rakshasa is the same-version C++ library half of the pair
  # (rakshasa/libtorrent releases track the rtorrent version; 0.16.29 here):
  # rtorrent cannot build without it, and Homebrew core bottles it, so it is
  # a declared runtime dependency rather than a vendored resource. The
  # xmlrpc-c runtime dependency enables rtorrent's XMLRPC interface over
  # SCGI (--with-xmlrpc-c below), which the external ruTorrent/Flood web
  # interfaces talk to; neither UI is bundled by this formula.
  depends_on "libtorrent-rakshasa"
  # The binary directly links libxml2.so (pulled in by the xmlrpc-c link
  # line), so it is a direct dependency, not merely xmlrpc-c's transitive
  # one; `brew linkage --test` flags undeclared direct linkage.
  depends_on "libxml2"
  depends_on "xmlrpc-c"

  uses_from_macos "curl"
  uses_from_macos "ncurses"

  on_linux do
    depends_on "zlib-ng-compat"
  end

  # rtorrent is an interactive ncurses TUI client, not a daemon: it needs a
  # terminal and is normally run in a terminal multiplexer (tmux/screen).
  # There is deliberately no `service do` block and no entry in
  # scripts/port_registry.json: a brew service has no controlling terminal
  # for the ncurses UI, and the listening peer/DHT ports are torrent-stack
  # settings the operator chooses in rtorrent itself (-p / the
  # network.listen.port.range and network.local_port.* commands), not a
  # loopback web service this tap can pin. See caveats.

  def install
    # Follow the Homebrew core recipe for this pair: regenerate the
    # autotools tree, then configure with SCGI XMLRPC support.
    system "autoreconf", "--force", "--install", "--verbose"
    system "./configure", "--with-xmlrpc-c", *std_configure_args
    system "make", "-j#{ENV.make_jobs}"
    system "make", "install"

    # Ship upstream's annotated sample configuration verbatim as the
    # pristine reference in the keg; the editable copy lives in the user's
    # config home (see caveats) and is never seeded over an existing file.
    pkgshare.install "doc/rtorrent.rc"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:    "cpu",
      version:    version.to_s,
      arch:       Hardware::CPU.arch.to_s,
      builder:    "autoreconf + ./configure --with-xmlrpc-c + make (pinned v#{version} release tarball)",
      libtorrent: "libtorrent-rakshasa (homebrew/core), same-version pairing with rakshasa/libtorrent",
    )
  end

  def caveats
    <<~EOS
      rtorrent is an interactive ncurses TUI BitTorrent client, not a
      daemon. This formula installs the single `rtorrent` binary and
      deliberately has no `brew services` service: a service has no
      terminal for the ncurses UI. Run it in a terminal (or in tmux/screen
      for a long-lived session) instead:
        rtorrent
      There is also no tap service port for rtorrent. Its peer listen
      port/range and DHT port are torrent-stack choices made in rtorrent
      itself (the `-p` flag or `network.listen.port.range.set` /
      `network.local_port.set` in the config), so open and publish
      whatever ranges you pick in your firewall yourself.

      Configuration: copy the packaged sample once and edit the copy:
        mkdir -p ~/.config/rtorrent
        cp #{pkgshare}/rtorrent.rc ~/.config/rtorrent/rtorrent.rc
      rtorrent reads $XDG_CONFIG_HOME/rtorrent/rtorrent.rc, then
      ~/.config/rtorrent/rtorrent.rc, then ~/.rtorrent.rc; use `-n` to
      skip the rc entirely, `-s <dir>` for the session directory and
      `-d <dir>` for the default download directory. Note the commented
      `session.path.set` in the sample: a session directory belongs to a
      single running instance.

      Web interfaces are external and are NOT bundled by this formula.
      ruTorrent and Flood both talk to rtorrent over its SCGI XMLRPC
      socket; enable it in your rtorrent.rc (the packaged sample shows
      both forms, commented out):
        #network.scgi.open_port = "127.0.0.1:5000"
        #network.scgi.open_local = (cat,(session.path),/rpc.sock)
      then run the UI of your choice against that socket with your own
      web server (ruTorrent additionally needs a PHP-capable server).
      Packaging those front ends is a separate step from this binary.

      The C++ library half of the pair, libtorrent-rakshasa, is a declared
      dependency on the Homebrew core bottle of the same upstream version
      (0.16.29 lineage); `brew install --build-from-source` builds only
      this formula from source and may still pour available dependency
      bottles (including libtorrent-rakshasa).
    EOS
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    if OS.linux?
      out = shell_output("ldd #{bin}/rtorrent 2>&1")
      refute_match(/not found/, out)
      assert_match(/libtorrent/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{bin}/rtorrent")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: `-h` prints the versioned help and usage text
    #    without needing a terminal (upstream src/main.cc print_help).
    assert_predicate bin/"rtorrent", :executable?
    help_out = shell_output("#{bin}/rtorrent -h 2>&1")
    assert_match "Rakshasa's BitTorrent client version #{version}", help_out
    assert_match(/Usage: rtorrent/, help_out)

    # 3. Headless smoke test (the Homebrew core recipe): with the rc file
    #    disabled (-n) and an isolated session directory (-s), the client
    #    starts and creates its session lock file. Poll for the lock
    #    instead of sleeping a fixed interval, then shut it down via
    #    SIGHUP (upstream maps it to a normal shutdown request).
    pid = nil
    begin
      pid = spawn bin/"rtorrent", "-n", "-s", testpath, "-d", testpath
      lock = testpath/"rtorrent.lock"
      50.times do
        break if lock.exist?

        sleep 0.2
      end
      assert_path_exists lock
    ensure
      if pid
        begin
          Process.kill("HUP", pid)
        rescue Errno::ESRCH
          # Already exited; the lock assertion above is the real check.
          nil
        end
      end
    end

    # 4. Packaged sample config and build metadata ship in the keg.
    assert_path_exists pkgshare/"rtorrent.rc"
    assert_match(/network\.scgi\.open_port/, (pkgshare/"rtorrent.rc").read)
    assert_match(/network\.scgi\.open_local/, (pkgshare/"rtorrent.rc").read)

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
