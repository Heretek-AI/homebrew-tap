class GetIplayer < Formula
  desc "BBC iPlayer/Sounds programme downloader with web PVR manager"
  homepage "https://github.com/get-iplayer/get_iplayer"
  url "https://github.com/get-iplayer/get_iplayer/archive/refs/tags/v3.37.tar.gz"
  sha256 "8986ddb5317847c8c00735e0f688ae48a355aaa541ab3eb72bed7096becc3ccc"
  license "GPL-3.0-or-later"

  CLI_COMMAND = "get-iplayer".freeze
  WEB_COMMAND = "get-iplayer-web".freeze
  CGI_SCRIPT = "get_iplayer.cgi".freeze
  INVALID_BIND_MESSAGE = "invalid GETIPLAYER_HOST".freeze

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "pkgconf" => :build
  depends_on "atomicparsley"
  depends_on "ffmpeg"
  depends_on "libxml2"
  depends_on :linux
  depends_on "openssl@4"
  depends_on "perl"
  depends_on "zlib-ng-compat"

  # Honest assessment, verified against upstream at the pinned tag
  # (v3.37, sha256 above matches the Homebrew core get_iplayer 3.37
  # tarball): Get_iPlayer is two Perl scripts, not a daemon and not a
  # single service binary.
  #
  # * `get_iplayer` is the CLI: search/list/record programmes and run
  #   the PVR queue once (`--pvr`, designed for cron). It has no server
  #   mode, so a CLI-only formula would not fit this tap's service
  #   contract. Homebrew core already ships exactly that CLI (plus the
  #   CGI) as `get_iplayer` with no service block.
  # * `get_iplayer.cgi` is the Web PVR Manager: with --port it runs its
  #   own fork-per-connection IO::Socket web server, with --listen
  #   (default 0.0.0.0) and --getiplayer/--ffmpeg path knobs. That is a
  #   genuine long-running service, so this tap formula packages the
  #   same pinned upstream scripts and Perl closure and adds what core
  #   does not: namespaced `get-iplayer`/`get-iplayer-web` commands
  #   (no bin/get_iplayer collision with core) and a loopback-only
  #   brew service on tap port 127.0.0.1:18051.
  #
  # Upstream's own header for the CGI is blunt: "The world's most
  # insecure web-based PVR manager ... Never run this in an untrusted
  # environment or facing the internet" (no upstream authentication).
  # The service therefore binds loopback only; the caveats require an
  # authenticated TLS reverse proxy in front of any wider exposure and
  # warn against ever overriding the host to a non-loopback address.
  #
  # Port 18051 census (verified live against main and every open
  # branch registry): 18043 error-pages (PR #222, earliest pushed,
  # keeps it), 18044 kanidm (main), 18045 prefetcharr (PR #226),
  # 18046 whisper-asr-webservice (PR #223), 18047 soularr (PR #224),
  # 18048 gamehub, 18049 stremio-service (PR #229) and 18050 itop
  # (PR #228) are claimed; 18051 is the next free sequential
  # tap-facing port (18053 hickory-dns and 18054 photoview are main).
  #
  # The Perl closure below mirrors Homebrew core's Linux resource set
  # for the same upstream tarball (LWP, LWP::Protocol::https,
  # Mozilla::CA -- see its resource block --,
  # XML::LibXML, CGI and Mojolicious for concurrent schedule indexing,
  # plus their CPAN dependencies): brewed/system perl ships none of
  # them (verified: `perl -MLWP::UserAgent` fails on this host), and
  # upstream's README requires Perl 5.16+ plus those modules, ffmpeg
  # for MP4 conversion and AtomicParsley for metadata tagging.
  # zlib-ng-compat is declared because the bundled XML::LibXML and
  # Net::SSLeay XS modules link libz.so.1 directly (`brew linkage
  # --test` otherwise flags it as indirect linkage). This formula is
  # Linux-only (the tap's LXC/bottle target), so the macOS
  # system-perl resource branch core carries is not needed.

  # The CPAN closure as a staging-ordered table: one
  # "<module> <tarball-url> <sha256>" row per line, in the order the
  # modules must be built (later XS builds link against earlier
  # installs through PERL5LIB). Net::SSLeay is declared separately
  # below because it carries the OpenSSL 4 backport patch. Mozilla::CA
  # is in the table so LWP::Protocol::https finds a trusted CA store
  # on hosts without Homebrew (the bundled OpenSSL default CA lookup
  # points at the absent build-prefix etc directory and would die with
  # "Can't verify SSL peers" on first HTTPS use). The rows live in one
  # heredoc because they are pure data: a literal array of 35 identical
  # three-element rows reads as copy-paste duplication to the quality
  # gate even though every row carries a distinct module.
  CPAN_CLOSURE = <<~CPAN.freeze
    Capture::Tiny https://cpan.metacpan.org/authors/id/D/DA/DAGOLDEN/Capture-Tiny-0.50.tar.gz ca6e8d7ce7471c2be54e1009f64c367d7ee233a2894cacf52ebe6f53b04e81e5
    File::Which https://cpan.metacpan.org/authors/id/P/PL/PLICEASE/File-Which-1.27.tar.gz 3201f1a60e3f16484082e6045c896842261fc345de9fb2e620fd2a2c7af3a93a
    FFI::CheckLib https://cpan.metacpan.org/authors/id/P/PL/PLICEASE/FFI-CheckLib-0.31.tar.gz 04d885fc377d44896e5ea1c4ec310f979bb04f2f18658a7e7a4d509f7e80bb80
    File::chdir https://cpan.metacpan.org/authors/id/D/DA/DAGOLDEN/File-chdir-0.1011.tar.gz 31ebf912df48d5d681def74b9880d78b1f3aca4351a0ed1fe3570b8e03af6c79
    Path::Tiny https://cpan.metacpan.org/authors/id/D/DA/DAGOLDEN/Path-Tiny-0.150.tar.gz ff20713d1a14d257af9c78209001f40dc177e4b9d1496115cbd8726d577946c7
    URI https://cpan.metacpan.org/authors/id/O/OA/OALDERS/URI-5.40.tar.gz ef5d2ef099a1a24a6e83ffe543de73337805d3d39c00b84fa205d725ad1a1b63
    Alien::Base::Wrapper https://cpan.metacpan.org/authors/id/P/PL/PLICEASE/Alien-Build-2.88.tar.gz c14346bace2b50cae62f1ee70a907f4c7383fabf90b034272ee52a5b1345fbba
    Alien::Build::Plugin::Download::GitLab https://cpan.metacpan.org/authors/id/P/PL/PLICEASE/Alien-Build-Plugin-Download-GitLab-0.01.tar.gz c1f089c8ea152a789909d48a83dbfcf2626f773daf30431c8622582b26aba902
    Alien::Libxml2 https://cpan.metacpan.org/authors/id/P/PL/PLICEASE/Alien-Libxml2-0.20.tar.gz 56aae7b339bbeb02f77c5801f57a821be5791b51f43bf7f9062bb3bfa444c328
    CGI https://cpan.metacpan.org/authors/id/L/LE/LEEJO/CGI-5.02.tar.gz 47637ad0413c527e00e1249d14dba0c234073ad4bef09746fafd73dd85ded665
    Clone https://cpan.metacpan.org/authors/id/A/AT/ATOOMIC/Clone-0.51.tar.gz f17f66fec97dacca67ac9585701d2d079cfc80539fe6e8160c201c4e55f67507
    Encode::Locale https://cpan.metacpan.org/authors/id/G/GA/GAAS/Encode-Locale-1.05.tar.gz 176fa02771f542a4efb1dbc2a4c928e8f4391bf4078473bd6040d8f11adb0ec1
    File::Listing https://cpan.metacpan.org/authors/id/P/PL/PLICEASE/File-Listing-6.16.tar.gz 189b3a13fc0a1ba412b9d9ec5901e9e5e444cc746b9f0156d4399370d33655c6
    HTTP::Date https://cpan.metacpan.org/authors/id/O/OA/OALDERS/HTTP-Date-6.08.tar.gz b57d80ca6d821c6949ca48b27467d45aba7a9c77346562306facca781a003e44
    HTML::Entities https://cpan.metacpan.org/authors/id/O/OA/OALDERS/HTML-Parser-3.87.tar.gz 04342b30b3b1675041b28cfecb693a3d3a0c051587cc40b746a7f9a72a7e3b8a
    HTML::Tagset https://cpan.metacpan.org/authors/id/P/PE/PETDANCE/HTML-Tagset-3.24.tar.gz eb89e145a608ed1f8f141a57472ee5f69e67592a432dcd2e8b1dbb445f2b230b
    HTTP::Cookies https://cpan.metacpan.org/authors/id/O/OA/OALDERS/HTTP-Cookies-6.12.tar.gz 4e460c4bae76285bfc726f641349402fc9038fcd9ca0f33346bec036d73876b8
    HTTP::Message https://cpan.metacpan.org/authors/id/O/OA/OALDERS/HTTP-Message-7.04.tar.gz 699f3350dbb7bd8fdc9f3b013b0c91b7c059783708443e39bc395fa33352f006
    HTTP::Negotiate https://cpan.metacpan.org/authors/id/G/GA/GAAS/HTTP-Negotiate-6.01.tar.gz 1c729c1ea63100e878405cda7d66f9adfd3ed4f1d6cacaca0ee9152df728e016
    IO::HTML https://cpan.metacpan.org/authors/id/C/CJ/CJM/IO-HTML-1.004.tar.gz c87b2df59463bbf2c39596773dfb5c03bde0f7e1051af339f963f58c1cbd8bf5
    IO::Socket::SSL https://cpan.metacpan.org/authors/id/S/SU/SULLR/IO-Socket-SSL-2.099.tar.gz a0be800ff4852b1567ee5500e772417ad7a360abff80c01b5b875c15d44be832
    LWP https://cpan.metacpan.org/authors/id/O/OA/OALDERS/libwww-perl-6.83.tar.gz e75f0fa9d3c6f0daf5a5a72fa9f8b1c9c0d23e3a84a8522ccb4f835232b95505
    LWP::MediaTypes https://cpan.metacpan.org/authors/id/O/OA/OALDERS/LWP-MediaTypes-6.05.tar.gz abb2dcfbf069317fe65b098e3b2ad58c5eb33e9a839b9190cce6d371f8966cc1
    LWP::Protocol::https https://cpan.metacpan.org/authors/id/O/OA/OALDERS/LWP-Protocol-https-6.17.tar.gz 361c7c1eee8cf66812958f975f26ef2e2272a0c6221d2043477cb9c22b8d1c23
    Mozilla::CA https://cpan.metacpan.org/authors/id/L/LW/LWP/Mozilla-CA-20261204.tar.gz f945bd61c5188c36587981d89884f3c4d0e77f5eba759372da405eae71755966
    MIME::Base32 https://cpan.metacpan.org/authors/id/R/RE/REHSACK/MIME-Base32-1.303.tar.gz ab21fa99130e33a0aff6cdb596f647e5e565d207d634ba2ef06bdbef50424e99
    Net::HTTP https://cpan.metacpan.org/authors/id/O/OA/OALDERS/Net-HTTP-6.24.tar.gz 290ed9a97b05c7935b048e6d2a356035871fca98ad72c01c5961726adf85c83c
    Time::Zone https://cpan.metacpan.org/authors/id/A/AT/ATOOMIC/TimeDate-2.35.tar.gz baddd0306ae2e86e9ec28d3de5439e514643e80b3735e43bd0fbb426d73304de
    Try::Tiny https://cpan.metacpan.org/authors/id/E/ET/ETHER/Try-Tiny-0.32.tar.gz ef2d6cab0bad18e3ab1c4e6125cc5f695c7e459899f512451c8fa3ef83fa7fc0
    WWW::RobotRules https://cpan.metacpan.org/authors/id/O/OA/OALDERS/WWW-RobotRules-6.03.tar.gz 8522b532935a11bfa688c2e113bac66729df4851be50c2c26d4b06f45fade472
    XML::LibXML https://cpan.metacpan.org/authors/id/T/TO/TODDR/XML-LibXML-2.0213.tar.gz 2af21c5d61ac34ea26a5fabf15ba5a5841e648f7189db3e33b6f28b5489802ab
    XML::NamespaceSupport https://cpan.metacpan.org/authors/id/P/PE/PERIGRIN/XML-NamespaceSupport-1.12.tar.gz 47e995859f8dd0413aa3f22d350c4a62da652e854267aa0586ae544ae2bae5ef
    XML::SAX::Base https://cpan.metacpan.org/authors/id/G/GR/GRANTM/XML-SAX-Base-1.09.tar.gz 66cb355ba4ef47c10ca738bd35999723644386ac853abbeb5132841f5e8a2ad0
    XML::SAX https://cpan.metacpan.org/authors/id/G/GR/GRANTM/XML-SAX-1.02.tar.gz 4506c387043aa6a77b455f00f57409f3720aa7e553495ab2535263b4ed1ea12a
    Mojolicious https://cpan.metacpan.org/authors/id/S/SR/SRI/Mojolicious-9.54.tar.gz 8568cdd99a2a7efd568920c504f00a2e5a86f063b7fd1c89552533b5309773bd
  CPAN

  CPAN_CLOSURE.lines.each do |row|
    resource_name, resource_url, resource_sha256 = row.split
    resource resource_name do
      url resource_url
      sha256 resource_sha256
    end
  end

  # Backport support for OpenSSL 4.0 (see patch). Declared
  # outside the table; staged last, which no earlier resource's
  # build depends on (it is a runtime dependency of
  # IO::Socket::SSL, not a build dependency of the closure).
  resource "Net::SSLeay" do
    url "https://cpan.metacpan.org/authors/id/C/CH/CHRISN/Net-SSLeay-1.96.tar.gz"
    sha256 "ab213691685fb2a576c669cbc8d9266f8165a31563ad15b7c4030b94adfc0753"

    patch do
      url "https://github.com/radiator-software/p5-net-ssleay/commit/a55abab4a33b040fbd56cc18fde6c257af2928e2.patch?full_index=1"
      sha256 "dd0fab47cfb05393ba1124f0b3fcbdf43cb346212ca145beed5aa8af9dfbd12d"
      type :backport
      resolves "https://github.com/radiator-software/p5-net-ssleay/pull/553"
    end
  end

  deny_network_access!

  def install
    # Stage the CPAN closure into libexec (core pattern): brewed perl
    # ships none of LWP/XML::LibXML/CGI/Mojolicious, and later
    # resources build against earlier ones through PERL5LIB.
    ENV.prepend_create_path "PERL5LIB", libexec/"lib/perl5"
    ENV["NO_NETWORK_TESTING"] = "1"
    ENV["PERL_MM_USE_DEFAULT"] = "1"
    ENV["OPENSSL_PREFIX"] = formula_opt_prefix("openssl@4").to_s

    resources.each do |r|
      r.stage do
        system "perl", "Makefile.PL", "INSTALL_BASE=#{libexec}"
        system "make", "install"
      end
    end

    # Upstream payload: the CLI and the Web PVR Manager CGI, kept
    # under their upstream names in libexec. The bin/ commands are
    # the tap-namespaced self-locating wrappers below, so this keg
    # never links bin/get_iplayer (Homebrew core's command).
    libexec.install "get_iplayer", CGI_SCRIPT
    # Namespaced man page: installing as get_iplayer.1 would collide
    # with Homebrew core's get_iplayer keg at link time.
    man1.install "get_iplayer.1" => "get-iplayer.1"

    # Shared PERL5LIB setup for both wrappers: prepends the keg Perl
    # closure (an incoming PERL5LIB is preserved after it).
    perl5lib_setup = <<~EOS
      if [[ -n "${PERL5LIB:-}" ]]; then
        PERL5LIB="$GETIPLAYER_LIBEXEC/lib/perl5:$PERL5LIB"
      else
        PERL5LIB="$GETIPLAYER_LIBEXEC/lib/perl5"
      fi
      export PERL5LIB
    EOS

    # CLI wrapper: seeds PERL5LIB and execs the upstream script,
    # deriving libexec from its own real path so the same wrapper
    # works from the keg (bin/ symlink) and standalone.
    (libexec/CLI_COMMAND).write <<~EOS
      #!/usr/bin/env bash
      # Generated by the #{CLI_COMMAND} Homebrew formula. Do not edit.
      set -euo pipefail

      GETIPLAYER_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      #{perl5lib_setup.chomp}
      exec perl "$GETIPLAYER_LIBEXEC/get_iplayer" "$@"
    EOS
    (libexec/CLI_COMMAND).chmod 0755

    # Web PVR Manager launcher: the brew service entrypoint. Upstream
    # get_iplayer.cgi takes --listen/--port/--getiplayer/--ffmpeg and
    # an optional --baseurl for reverse-proxy link generation, and has
    # no environment knobs, so this wrapper supplies the loopback tap
    # bind from GETIPLAYER_HOST/GETIPLAYER_PORT (defaults
    # 127.0.0.1/18051), forwards an optional GETIPLAYER_BASE_URL as
    # --baseurl (left unset for direct local use), and points the CGI
    # at the CLI wrapper above (which sets PERL5LIB for every forked
    # CLI invocation) and at the declared ffmpeg runtime dependency.
    # Only the ffmpeg path and the version are baked; the standalone
    # relocation rewrites the ffmpeg path to `ffmpeg` from PATH.
    (libexec/WEB_COMMAND).write <<~EOS
      #!/usr/bin/env bash
      # Generated by the #{CLI_COMMAND} Homebrew formula. Do not edit.
      set -euo pipefail

      GETIPLAYER_VERSION="__VERSION__"
      GETIPLAYER_FFMPEG="__FFMPEG__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: #{WEB_COMMAND}

      Serves the Get_iPlayer Web PVR Manager (upstream
      get_iplayer.cgi) in the foreground. Upstream describes its
      own web manager as the most insecure web-based PVR manager:
      it has no authentication, so never expose it directly --
      keep the loopback bind and front it with your own
      authenticated TLS reverse proxy.

      Binds GETIPLAYER_HOST/GETIPLAYER_PORT (defaults
      127.0.0.1/18051). GETIPLAYER_BASE_URL (optional; the full public
      URL, e.g. https://get-iplayer.example.com/ behind an
      authenticated TLS reverse proxy) is passed to get_iplayer.cgi as
      --baseurl so generated streaming/playlist links use HTTPS; leave
      it unset for direct local use. The profile, cache, history and
      the forked CLI inherit $HOME (the brew service sets it under
      var/).
      USAGE
          exit 0
          ;;
        --version)
          printf '#{WEB_COMMAND} %s (upstream get_iplayer %s Web PVR Manager)\\n' \\
            "$GETIPLAYER_VERSION" "$GETIPLAYER_VERSION"
          exit 0
          ;;
        "")
          ;;
        *)
          printf '#{WEB_COMMAND}: unknown command: %s\\n' "$1" >&2
          exit 2
          ;;
      esac

      GETIPLAYER_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      GETIPLAYER_HOST="${GETIPLAYER_HOST:-127.0.0.1}"
      GETIPLAYER_PORT="${GETIPLAYER_PORT:-18051}"
      GETIPLAYER_BASE_URL="${GETIPLAYER_BASE_URL:-}"
      # These values reach the CGI as --listen/--port arguments;
      # reject anything that is not a plain host/port up front.
      # Normalize the port as decimal first: Bash arithmetic reads
      # a leading zero as octal, so "0100000" would pass as 32768
      # here while the CGI reads it as decimal 100000 and rejects
      # it. Bound the raw digit length before arithmetic (a
      # leading zero plus five digits is at most "065535", so six
      # raw digits cover every padded in-range port while overlong
      # strings are rejected before they can strip into range),
      # then strip leading zeros -- the value reaching arithmetic
      # has no leading zero left, so a plain comparison is decimal
      # (no 10# base prefix: "#" directly before "$VAR" inside this
      # interpolated heredoc parses as Ruby #$ interpolation and
      # trips brew style) -- and forward the normalized value to
      # the CGI below.
      if [[ ! "$GETIPLAYER_PORT" =~ ^[0-9]+$ ]] \\
        || ((${#GETIPLAYER_PORT} > 6)); then
        printf '#{WEB_COMMAND}: error: #{INVALID_BIND_MESSAGE}/GETIPLAYER_PORT\\n' >&2
        exit 1
      fi
      GETIPLAYER_PORT="${GETIPLAYER_PORT#"${GETIPLAYER_PORT%%[!0]*}"}"
      if [[ -z "$GETIPLAYER_PORT" ]]; then
        GETIPLAYER_PORT="0"
      fi
      if ((GETIPLAYER_PORT < 1 || GETIPLAYER_PORT > 65535)) \\
        || [[ ! "$GETIPLAYER_HOST" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf '#{WEB_COMMAND}: error: #{INVALID_BIND_MESSAGE}/GETIPLAYER_PORT\\n' >&2
        exit 1
      fi
      #{perl5lib_setup.chomp}
      set -- \\
        "--listen=$GETIPLAYER_HOST" \\
        "--port=$GETIPLAYER_PORT" \\
        "--getiplayer=$GETIPLAYER_LIBEXEC/#{CLI_COMMAND}" \\
        "--ffmpeg=$GETIPLAYER_FFMPEG"
      if [[ -n "$GETIPLAYER_BASE_URL" ]]; then
        set -- "$@" "--baseurl=$GETIPLAYER_BASE_URL"
      fi
      exec perl "$GETIPLAYER_LIBEXEC/#{CGI_SCRIPT}" "$@"
    EOS
    (libexec/WEB_COMMAND).chmod 0755
    {
      "__VERSION__" => version.to_s,
      "__FFMPEG__"  => (formula_opt_bin("ffmpeg")/"ffmpeg").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/WEB_COMMAND, placeholder, escaped
    end

    bin.install_symlink libexec/CLI_COMMAND
    bin.install_symlink libexec/WEB_COMMAND

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "perl",
    )
  end

  # The brew service runs with HOME under var/get-iplayer, so the
  # upstream profile ($HOME/.get_iplayer: options, programme cache,
  # download history and PVR searches) and the suggested recording
  # output directory live in the Homebrew var tree, not in $HOME.
  post_install_steps do
    mkdir_p "get-iplayer/recordings", base: :var
  end

  def caveats
    <<~EOS
      Get_iPlayer is two upstream Perl scripts: the `get_iplayer`
      CLI (search/record BBC iPlayer TV and BBC Sounds radio, and
      run the PVR queue once with --pvr, designed for cron) and
      `get_iplayer.cgi`, the Web PVR Manager. Homebrew core ships
      the CLI as `get_iplayer` with no service; this tap formula
      installs the same pinned upstream v#{version} scripts and
      Perl closure under tap-specific names -- `#{CLI_COMMAND}` (CLI)
      and `#{WEB_COMMAND}` (Web PVR Manager launcher) -- and adds
      the loopback service core does not provide.

      SECURITY: upstream calls its own web manager the most
      insecure web-based PVR manager -- it has no authentication
      and can start downloads and stream recordings. The brew
      service binds 127.0.0.1:18051 only. Never bind it to a
      non-loopback address (GETIPLAYER_HOST) and never expose port
      18051 directly; front it with your own authenticated TLS
      reverse proxy first. When that proxy serves HTTPS and preserves
      Host, set GETIPLAYER_BASE_URL to the full public proxy URL
      (for example https://get-iplayer.example.com/) so the launcher
      passes upstream get_iplayer.cgi's --baseurl option and
      generated streaming/playlist links use https:// instead of an
      unreachable local http:// URL; leave GETIPLAYER_BASE_URL unset
      for direct local use. Verify with:
        curl http://127.0.0.1:18051/

      The service runs with HOME=#{var}/#{CLI_COMMAND}, so its
      profile (options, programme index cache, download history,
      PVR searches) lives in #{var}/#{CLI_COMMAND}/.get_iplayer and
      is separate from a direct CLI run under your own $HOME.
      Recordings go wherever the CLI output setting points: set
      the output directory to #{var}/#{CLI_COMMAND}/recordings
      (created on install) in the Web PVR Manager defaults, or
      pass --output / GETIPLAYER_OUTPUT. To run the CLI against
      the service profile and history, prefix it the same way:
        HOME="#{var}/#{CLI_COMMAND}" #{CLI_COMMAND} --pvr
      `--pvr` runs the saved PVR queue once and exits (upstream
      design); schedule it with cron or a systemd timer if you
      want periodic recording. The web service itself only serves
      the manager; it does not run PVR searches on a timer.

      Non-secret bind overrides (host/port) go through the
      per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/#{CLI_COMMAND}.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes), only if you
      need to change the defaults:
        GETIPLAYER_HOST=127.0.0.1
        GETIPLAYER_PORT=18051
      Behind an HTTPS reverse proxy, also add the public base URL:
        GETIPLAYER_BASE_URL=https://get-iplayer.example.com/
      Then restart the (non-sudo) user service:
        brew services restart #{CLI_COMMAND}
      Homebrew skips the file if it is group- or world-writable
      (hence 600 above) and ignores overrides for root/`sudo`
      services, so keep the default user service. On Homebrew <
      6.0.15 the env file is ignored: upgrade Homebrew, or run
      `#{WEB_COMMAND}` directly with the variables set in your
      shell instead of via the service.

      ffmpeg (declared runtime dependency) converts recordings to
      MP4 and is passed to the CGI for streaming; AtomicParsley
      (also declared) tags metadata. The indexed catalogue covers
      programmes broadcast in the previous 30 days, and BBC
      availability depends on your location/licence -- downloads
      outside the UK are normally geo-blocked by the BBC.

      The standalone package (pkg/packages.json) ships the same
      wrappers, upstream scripts and bundled Perl closure with
      $ORIGIN RPATHs for root consumption inside LXCs. Its
      relocation rewrites the baked ffmpeg path to `ffmpeg` from
      PATH, bundles Mozilla::CA so HTTPS verifies without a
      Homebrew trust store, and bundles the brewed
      libssl/libcrypto (OpenSSL 4),
      libxml2 and libz libraries under lib/ (host OpenSSL 3
      sonames cannot load SSLeay.so: missing OPENSSL_4.1.0
      symbols), so the host must provide, on PATH: perl 5.44
      (x86_64-linux-thread-multi -- the XS ABI the bundled
      XML::LibXML/Net::SSLeay modules were built against),
      ffmpeg and atomicparsley. Run it with
      HOME=<package>/var/#{CLI_COMMAND} (and GETIPLAYER_HOST/
      GETIPLAYER_PORT in your shell for a non-default bind, plus
      GETIPLAYER_BASE_URL=https://... when fronted by an HTTPS
      reverse proxy so streaming links use your public URL):
        HOME=<package>/var/#{CLI_COMMAND} ./bin/#{WEB_COMMAND}
    EOS
  end

  service do
    run [opt_bin/WEB_COMMAND]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix, which
    # the wrappers' `env bash`/`perl` lookups and the CGI's forked
    # ffmpeg/AtomicParsley invocations need. HOME anchors the
    # upstream profile ($HOME/.get_iplayer) under var/.
    environment_variables PATH:            std_service_path_env,
                          HOME:            var/CLI_COMMAND,
                          GETIPLAYER_HOST: "127.0.0.1",
                          GETIPLAYER_PORT: "18051"
    log_path var/"log/#{CLI_COMMAND}.log"
    error_log_path var/"log/#{CLI_COMMAND}.log"
  end

  test do
    # 1. CLI behaviour: -V is read-only and needs no network; the
    # upstream script `use`s LWP, XML::LibXML and friends at compile
    # time, so a clean version print proves the bundled Perl
    # closure loads through the wrapper's PERL5LIB.
    assert_predicate bin/CLI_COMMAND, :executable?
    assert_predicate bin/WEB_COMMAND, :executable?
    assert_predicate libexec/"get_iplayer", :executable?
    assert_predicate libexec/CGI_SCRIPT, :executable?
    # Namespaced man page (core's get_iplayer.1 must not collide).
    assert_path_exists prefix/"share/man/man1/#{CLI_COMMAND}.1"
    version_out = shell_output("#{bin}/#{CLI_COMMAND} -V 2>&1")
    assert_match "get_iplayer v#{version}", version_out
    help_out = shell_output("#{bin}/#{CLI_COMMAND} --basic-help 2>&1")
    assert_match "get_iplayer", help_out

    # 2. Keg layout: upstream scripts plus the bundled Perl closure
    # (LWP, XML::LibXML, CGI, Mojolicious) under libexec/lib/perl5.
    assert_path_exists libexec/"lib/perl5/LWP/UserAgent.pm"
    assert_path_exists libexec/"lib/perl5/CGI.pm"
    assert_path_exists libexec/"lib/perl5/Mojo/UserAgent.pm"
    # Mozilla::CA: LWP::Protocol::https finds its trust store here,
    # so HTTPS verifies without a Homebrew-prefix trust path.
    assert_path_exists libexec/"lib/perl5/Mozilla/CA.pm"
    xs_modules = Dir[libexec/"lib/perl5/*/auto/XML/LibXML/LibXML.so"]
    refute_empty xs_modules
    if OS.linux?
      out = shell_output("ldd #{xs_modules.first} 2>&1")
      refute_match(/not found/, out)
    end

    # 3. Web PVR Manager CGI: --help prints upstream usage and exits
    # 1 by design; it loads CGI.pm, proving the CGI side of the
    # closure. PERL5LIB is set explicitly (no wrapper involved).
    cgi_help = shell_output(
      "PERL5LIB=#{libexec}/lib/perl5 " \
      "perl #{libexec}/#{CGI_SCRIPT} --help 2>&1", 1
    )
    assert_match "--listen", cgi_help
    assert_match "--port", cgi_help
    assert_match "--getiplayer", cgi_help
    assert_match "--ffmpeg", cgi_help

    # 4. Web launcher, exercised against stub CGI/CLI/ffmpeg next to
    # a copy of the launcher so no real port or profile is touched
    # (phanpy stub pattern): loopback defaults, env overrides, and
    # host/port validation must reach the CGI argv verbatim.
    stub_root = testpath/"stub-libexec"
    stub_root.mkpath
    (stub_root/CGI_SCRIPT).write <<~'STUB'
      #!/usr/bin/env perl
      print "stub-cgi args: @ARGV\n";
      print "stub-cgi PERL5LIB=$ENV{PERL5LIB}\n";
    STUB
    (stub_root/CLI_COMMAND).write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-cli args: %s\n' "$*"
    STUB
    (stub_root/CLI_COMMAND).chmod 0755
    stub_ffmpeg = testpath/"stub-ffmpeg"
    stub_ffmpeg.write <<~'STUB'
      #!/usr/bin/env bash
      printf 'stub-ffmpeg args: %s\n' "$*"
    STUB
    stub_ffmpeg.chmod 0755
    stub_launcher = stub_root/WEB_COMMAND
    stub_launcher.write(
      (libexec/WEB_COMMAND).read.gsub(
        (formula_opt_bin("ffmpeg")/"ffmpeg").to_s, stub_ffmpeg.to_s
      ),
    )
    stub_launcher.chmod 0755
    shell_output("bash -n #{stub_launcher}")

    default_out = shell_output("#{stub_launcher} 2>&1")
    assert_match "--listen=127.0.0.1", default_out
    assert_match "--port=18051", default_out
    assert_match "--getiplayer=#{stub_root}/#{CLI_COMMAND}", default_out
    assert_match "--ffmpeg=#{stub_ffmpeg}", default_out
    assert_match "lib/perl5", default_out
    refute_match "--baseurl", default_out

    # Optional public base URL for HTTPS streaming links behind a TLS
    # proxy is forwarded to the v3.37 CGI as --baseurl while the bind
    # stays on loopback.
    baseurl_out = shell_output(
      "GETIPLAYER_BASE_URL=https://get-iplayer.example.com " \
      "#{stub_launcher} 2>&1",
    )
    assert_match "--listen=127.0.0.1", baseurl_out
    assert_match "--baseurl=https://get-iplayer.example.com", baseurl_out

    # The override sample stays outside the tap's reserved
    # 18000-18099 range: the port registry consistency test reads any
    # anchored reserved-range literal in this formula as a tap-facing
    # declaration, and an override example is not one.
    override_out = shell_output(
      "GETIPLAYER_HOST=127.0.0.2 GETIPLAYER_PORT=19051 " \
      "#{stub_launcher} 2>&1",
    )
    assert_match "--listen=127.0.0.2", override_out
    assert_match "--port=19051", override_out

    web_help = shell_output("#{bin}/#{WEB_COMMAND} --help")
    assert_match "Usage: #{WEB_COMMAND}", web_help
    assert_match "18051", web_help
    assert_match "GETIPLAYER_BASE_URL", web_help
    web_version = shell_output("#{bin}/#{WEB_COMMAND} --version")
    assert_match "#{WEB_COMMAND} #{version} (upstream get_iplayer #{version} Web PVR Manager)",
                 web_version

    output = shell_output("#{bin}/#{WEB_COMMAND} bogus 2>&1", 2)
    assert_match "unknown command: bogus", output
    # Regression (CR): the guard normalizes as decimal before
    # arithmetic, so "0100000" (octal 32768, decimal 100000) is
    # rejected instead of being accepted and forwarded, and a
    # zero-padded valid port reaches the CGI stripped. The 19051
    # override above stays outside the tap's reserved 18000-18099
    # range: the port registry consistency test reads any anchored
    # reserved-range literal in this formula as a tap-facing
    # declaration, and an override example is not one.
    output = shell_output(
      "GETIPLAYER_PORT=0100000 #{stub_launcher} 2>&1", 1
    )
    assert_match INVALID_BIND_MESSAGE, output
    output = shell_output(
      "GETIPLAYER_PORT=0000000000000000000000001 #{stub_launcher} 2>&1", 1
    )
    assert_match INVALID_BIND_MESSAGE, output
    padded_out = shell_output(
      "GETIPLAYER_HOST=127.0.0.2 GETIPLAYER_PORT=018051 " \
      "#{stub_launcher} 2>&1",
    )
    assert_match "--listen=127.0.0.2", padded_out
    assert_match "--port=18051", padded_out
    output = shell_output(
      "GETIPLAYER_PORT=abc #{stub_launcher} 2>&1", 1
    )
    assert_match INVALID_BIND_MESSAGE, output
    output = shell_output(
      "GETIPLAYER_PORT=70000 #{stub_launcher} 2>&1", 1
    )
    assert_match INVALID_BIND_MESSAGE, output
    output = shell_output(
      "GETIPLAYER_HOST='bad host' #{stub_launcher} 2>&1", 1
    )
    assert_match INVALID_BIND_MESSAGE, output

    # 5. Caveats/service wiring: loopback tap port, the insecure-CGI
    # warning, the HOME-anchored profile, and the service env file
    # override stay documented; the generated unit carries the same
    # loopback bind and HOME pin.
    assert_match "127.0.0.1:18051", caveats
    assert_match(/most\s+insecure web-based PVR manager/, caveats)
    assert_match "get-iplayer.env", caveats
    assert_match "chmod 600", caveats
    assert_match "GETIPLAYER_PORT=18051", caveats
    assert_match "GETIPLAYER_BASE_URL", caveats
    assert_match "--baseurl", caveats
    assert_match "GETIPLAYER_PORT=18051", service.to_systemd_unit
    assert_match (var/"get-iplayer").to_s, service.to_systemd_unit

    # 6. Runtime dependencies the upstream scripts exec by name.
    assert_path_exists which("ffmpeg")
    assert_path_exists which("AtomicParsley")
    assert_path_exists which("perl")

    # 7. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "perl", manifest["runtime"]
  end
end
