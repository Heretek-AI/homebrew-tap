class Icecast < Formula
  desc "Streaming media server for Ogg, Opus, WebM and MP3 audio/video"
  homepage "https://icecast.org/"
  url "https://downloads.xiph.org/releases/icecast/icecast-2.5.0.tar.gz"
  sha256 "d9aa07c7429aec19d950ff6fd425c371f77158cd34ff220fc191b2c186c67c7a"
  license "GPL-2.0-only"
  revision 1

  livecheck do
    url "https://icecast.org/download/"
    regex(/href=.*?icecast[._-]v?(\d+(?:\.\d+)*)\.t/i)
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "pkgconf" => :build

  # Upstream 2.5.0 requires libigloo >= 0.9.4 and librhash (both checked
  # via pkg-config); libvorbis is required, while libogg, theora, speex,
  # curl and openssl are optional modules configure auto-enables when
  # present (declared here so the bottle ships the full format set the
  # upstream tarball documents). libmaxminddb stays undeclared: geo-IP
  # lookup is off by default upstream (--without-maxminddb).
  depends_on "curl"
  depends_on "libigloo"
  depends_on "libogg"
  depends_on "libvorbis"
  depends_on "libxml2"
  depends_on "libxslt"
  # Direct linkage (src/tls.c, src/prng.c): configure probes the generic
  # `openssl` pkg-config module, which resolves to the linked openssl@4
  # (libssl.so.4), not the keg-only openssl@3 -- declaring @3 left @4 as an
  # indirect dep and `brew linkage --test` failed on the Linux bottle.
  depends_on "openssl@4"
  depends_on "rhash"
  depends_on "speex"
  depends_on "theora"

  on_linux do
    # Direct linkage (src/util_crypt.c crypt_r via configure's
    # AC_SEARCH_LIBS crypt probe): on Linux that is libxcrypt's
    # libcrypt.so.2, previously an undeclared indirect dep.
    depends_on "libxcrypt"
  end

  allow_network_access! :test

  # Upstream publishes only the source tarball for Linux/macOS (Windows
  # gets an installer), so build the pinned 2.5.0 tarball from source.
  # `--with-default-config` points bare `icecast` invocations at the
  # mode-600 editable config the launcher seeds under var/icecast on
  # first run (post_install_steps pre-creates its directories).
  def install
    # macOS patch (upstream 2.5.0 src/common/thread/thread.c is
    # glibc-shaped): configure's AC_CHECK_FUNCS([pthread_setname_np])
    # links on Darwin (the 1-arg symbol exists) but the call sites use
    # the glibc 2-arg (thread, name) form, and
    # pthread_condattr_setclock is used unguarded while Darwin has no
    # such declaration. Guard both out on macOS: thread naming is
    # cosmetic, and thread_cond_timedwait_c pairs CLOCK_MONOTONIC
    # deadlines with the condvar, so on Darwin keep the default
    # (realtime-clock) condvar and the matching realtime deadline
    # instead of the monotonic one the attr was meant to select.
    if OS.mac?
      thread_c = buildpath/"src/common/thread/thread.c"
      before_setname = "#ifdef HAVE_PTHREAD_SETNAME_NP\n            " \
                       "if (pthread_setname_np(thread->sys_thread, name) != 0) {"
      after_setname = "#if defined(HAVE_PTHREAD_SETNAME_NP) && !defined(__APPLE__)\n            " \
                      "if (pthread_setname_np(thread->sys_thread, name) != 0) {"
      inreplace thread_c, before_setname, after_setname
      before_setclock = "    pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);"
      after_setclock = "#ifndef __APPLE__\n    " \
                       "pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);\n" \
                       "#endif"
      inreplace thread_c, before_setclock, after_setclock
      before_clock = "    clock_gettime(CLOCK_MONOTONIC, &time);"
      after_clock = "#ifdef __APPLE__\n    " \
                    "clock_gettime(CLOCK_REALTIME, &time);\n" \
                    "#else\n    " \
                    "clock_gettime(CLOCK_MONOTONIC, &time);\n" \
                    "#endif"
      inreplace thread_c, before_clock, after_clock
    end

    args = %W[
      --disable-silent-rules
      --with-default-config=#{var}/icecast/icecast.xml
      --sysconfdir=#{etc}
      --localstatedir=#{var}
    ]
    system "./configure", *args, *std_configure_args
    system "make", "install"

    # Ship a password-free sample config instead of upstream's stock
    # icecast.xml (which carries the placeholder `hackme` passwords,
    # binds all interfaces on 8000 and invites uncommenting YP). The
    # three role passwords are generate-on-seed markers: the launcher
    # substitutes a fresh hex secret for each when it seeds the
    # editable config on first run, so no credential is ever baked
    # into the bottle. The immutable sample stays in the versioned keg
    # (pkgshare) for the standalone package; the editable copy lives
    # under var/icecast and persists across upgrades.
    (var/"icecast").mkpath
    sample_xml = <<~XML
      <?xml version="1.0"?>
      <icecast>
          <!--
            Icecast #{version} sample configuration (password-free).

            The launcher copies this file to the editable config
            (#{var}/icecast/icecast.xml) on first run and replaces the
            three generate markers below with generated passwords.
            Never paste the upstream stock placeholder passwords into
            a live config: the launcher refuses to start while any
            placeholder remains.

            The service binds loopback 127.0.0.1:18034 (the tap port
            registry port; upstream defaults to all interfaces on
            8000). For public streaming, change <bind-address> and
            <port> here and front the server with your own TLS
            reverse proxy / port-forward; the YP directory stays
            disabled in this sample.
          -->
          <location>Earth</location>
          <admin>icemaster@localhost</admin>
          <hostname>localhost</hostname>

          <limits>
              <clients>100</clients>
              <sources>2</sources>
              <queue-size>524288</queue-size>
              <client-timeout>30</client-timeout>
              <header-timeout>15</header-timeout>
              <source-timeout>10</source-timeout>
              <burst-size>65535</burst-size>
          </limits>

          <authentication>
              <!-- Sources log in with username 'source' -->
              <source-password>__ICECAST_GENERATE_source__</source-password>
              <!-- Relays log in with username 'relay' -->
              <relay-password>__ICECAST_GENERATE_relay__</relay-password>
              <!-- Admin logs in with the username given below -->
              <admin-user>admin</admin-user>
              <admin-password>__ICECAST_GENERATE_admin__</admin-password>
          </authentication>

          <listen-socket>
              <port>18034</port>
              <bind-address>127.0.0.1</bind-address>
          </listen-socket>

          <http-headers>
              <header type="cors" name="Access-Control-Allow-Origin" />
              <header type="cors" name="Access-Control-Allow-Headers" />
              <header type="cors" name="Access-Control-Expose-Headers" />
          </http-headers>

          <paths>
              <!-- basedir is only used if chroot is enabled. The
                   webroot/adminroot/reportxmldb paths use the stable
                   opt_pkgshare symlink (not the versioned keg path)
                   so this persisted config keeps resolving after
                   upgrades and `brew cleanup`. -->
              <basedir>#{opt_pkgshare}</basedir>
              <logdir>#{var}/log/icecast</logdir>
              <webroot>#{opt_pkgshare}/web</webroot>
              <adminroot>#{opt_pkgshare}/admin</adminroot>
              <reportxmldb>#{opt_pkgshare}/report-db.xml</reportxmldb>
              <alias source="/" destination="/status.xsl"/>
          </paths>

          <logging>
              <accesslog>access.log</accesslog>
              <errorlog>error.log</errorlog>
              <loglevel>information</loglevel>
              <logsize>10000</logsize>
          </logging>

          <security>
              <chroot>false</chroot>
          </security>
      </icecast>
    XML
    (pkgshare/"icecast.xml").write sample_xml

    # Self-locating launcher (bin/icecast; the upstream binary moves to
    # libexec/icecast.real). It seeds the editable config on first run,
    # generating the source/relay/admin passwords where -- and only
    # where -- the seed copy still carries a generate marker, and
    # refuses to start while any placeholder survives in the effective
    # config (the stock upstream placeholder or a forgotten marker).
    # This keeps known credentials out of every shipped artifact while
    # letting the standalone package work without a Homebrew prefix:
    # the standalone builder rewrites only the baked var/libexec paths.
    libexec.mkpath
    (libexec/"icecast").write <<~'EOS'
      #!/bin/bash
      # icecast __ICECAST_VERSION__ launcher: seed the editable config
      # on first run (generated passwords, mode 600), then exec the
      # server. (Sentinel string, not a heredoc interpolation: the
      # launcher body must keep its backslashes verbatim.)
      set -euo pipefail
      ICECAST_VERSION="__ICECAST_VERSION__"
      ICECAST_REAL_BIN="__ICECAST_LIBEXEC__/icecast.real"
      ICECAST_SAMPLE="__ICECAST_PKG_SHARE__/icecast.xml"
      ICECAST_VAR_DEFAULT="__ICECAST_VAR__/icecast"
      ICECAST_CONFIG="${ICECAST_CONFIG:-$ICECAST_VAR_DEFAULT/icecast.xml}"

      # Portable in-place edit: BSD sed -i requires a backup suffix,
      # GNU sed -i does not; rewrite through a same-directory temp file
      # so the edit works on Linux and macOS and never follows a
      # symlinked target (sed -i replaces the link itself on GNU sed).
      icecast_sed_inplace() {
        local _file="$1"; shift
        local _tmp
        _tmp="$(mktemp "$(dirname -- "$_file")/.icecast-sed.XXXXXX")"
        if ! sed "$@" "$_file" > "$_tmp"; then
          rm -f -- "$_tmp"
          return 1
        fi
        chmod --reference="$_file" "$_tmp" 2>/dev/null || chmod "$(stat -f %Lp "$_file" 2>/dev/null || stat -c %a "$_file")" "$_tmp"
        mv -f -- "$_tmp" "$_file"
      }

      case "${1:-}" in
        -h | --help)
          cat <<USAGE
      Usage: icecast [-b] [-c <file>] [-v|--version|-V|--export-database]
        -c <file>    configuration file (default: the seeded config)
        -b           background (daemonize; the service runs foreground)
        -v, --version  print version and exit
        -V           print version with build dependencies and exit
        --export-database  export the runtime database and exit
      Environment:
        ICECAST_CONFIG  config file to seed and guard (default: the
                        seeded file under the var directory)
      The launcher seeds the editable config (loopback bind
      127.0.0.1:18034, generated source/relay/admin passwords, mode
      600) on first run when the target file does not exist, and
      refuses to start while a placeholder password remains in it.
      USAGE
          exit 0
          ;;
        --version | -v | -V)
          # Version queries are answered before any config seeding or
          # placeholder check ONLY when they arrive as $1: a full
          # argv scan below handles every other position, so this
          # fast path stays for the common bare invocation.
          if [[ "${1:-}" == "-V" ]]; then
            exec "$ICECAST_REAL_BIN" -V "$@"
          fi
          echo "Icecast $ICECAST_VERSION"
          exit 0
          ;;
        --export-database)
          # Upstream exports its built-in database during option
          # parsing and exits before loading any config
          # (src/main.c _parse_config_opts), so forward directly:
          # no config prerequisite, no seeding (read-only export).
          exec "$ICECAST_REAL_BIN" --export-database "$@"
          ;;
      esac

      # Version options in any argv position are answered before any
      # config write or placeholder check (upstream 2.5.0 handles them
      # during option parsing and exits before loading the config):
      # `icecast -c fresh.xml -V` must print build info without
      # creating fresh.xml, even when the selected config carries
      # placeholders. -c consumes its filename so a version-looking
      # filename (e.g. -c -V) is never mistaken for the option; `--`
      # ends option parsing (a later -V is a filename). Upstream exits
      # at the FIRST version option (icecast 2.5.0 prints only the
      # short version for `-c clean.xml -V -v`), so the scan stops
      # selecting once a kind is set while still consuming later -c
      # filenames. The -h/--help and $1 cases above already returned;
      # this scan covers the rest.
      ICECAST_VERSION_KIND=""
      ICECAST_SKIP_NEXT=0
      ICECAST_SEEN_DASHDASH=0
      for ICECAST_OPT in "$@"; do
        if [[ "$ICECAST_SKIP_NEXT" -eq 1 ]]; then
          ICECAST_SKIP_NEXT=0
          continue
        fi
        if [[ "$ICECAST_SEEN_DASHDASH" -eq 1 ]]; then
          continue
        fi
        case "$ICECAST_OPT" in
          --)
            ICECAST_SEEN_DASHDASH=1
            ;;
          -c)
            ICECAST_SKIP_NEXT=1
            ;;
          -v | --version)
            if [[ -z "$ICECAST_VERSION_KIND" ]]; then
              ICECAST_VERSION_KIND="short"
            fi
            ;;
          -V)
            if [[ -z "$ICECAST_VERSION_KIND" ]]; then
              ICECAST_VERSION_KIND="full"
            fi
            ;;
        esac
      done
      if [[ "$ICECAST_VERSION_KIND" == "short" ]]; then
        echo "Icecast $ICECAST_VERSION"
        exit 0
      fi
      if [[ "$ICECAST_VERSION_KIND" == "full" ]]; then
        exec "$ICECAST_REAL_BIN" -V "$@"
      fi

      if [[ ! -x "$ICECAST_REAL_BIN" ]]; then
        echo "icecast: error: server binary not found at $ICECAST_REAL_BIN" >&2
        exit 1
      fi

      # Resolve the effective config BEFORE any seeding or guarding:
      # an explicit -c anywhere in argv wins over ICECAST_CONFIG and
      # the seeded default, so the file checked below is exactly the
      # file handed to upstream. (Upstream parses -c during option
      # parsing; the last -c wins.) A pending -c consumes its operand
      # BEFORE the `--` check: `--` only ends option parsing when it
      # is not itself a -c filename, so `-c -- -c bad.xml` selects
      # bad.xml (the file upstream loads) instead of the default.
      ICECAST_HAS_CONFIG_C=0
      ICECAST_EFFECTIVE_CONFIG=""
      ICECAST_PREV_ARG=""
      ICECAST_SEEN_DASHDASH_C=0
      for ICECAST_ARG in "$@"; do
        if [[ "$ICECAST_PREV_ARG" == "-c" ]]; then
          if [[ "$ICECAST_SEEN_DASHDASH_C" -eq 0 ]]; then
            ICECAST_HAS_CONFIG_C=1
            ICECAST_EFFECTIVE_CONFIG="$ICECAST_ARG"
          fi
          ICECAST_PREV_ARG="$ICECAST_ARG"
          continue
        fi
        if [[ "$ICECAST_SEEN_DASHDASH_C" -eq 1 ]]; then
          ICECAST_PREV_ARG="$ICECAST_ARG"
          continue
        fi
        case "$ICECAST_ARG" in
          --)
            ICECAST_SEEN_DASHDASH_C=1
            ICECAST_PREV_ARG="$ICECAST_ARG"
            continue
            ;;
        esac
        ICECAST_PREV_ARG="$ICECAST_ARG"
      done
      if [[ "$ICECAST_HAS_CONFIG_C" -eq 0 ]]; then
        ICECAST_EFFECTIVE_CONFIG="$ICECAST_CONFIG"
      fi

      # Seed the editable config on first run only. A pre-existing file
      # is never overwritten (operator edits persist across upgrades);
      # the packaged sample in pkgshare is the pristine reference for
      # resets. Seeding is atomic-ish (tempfile + mv -n on the same
      # filesystem): a concurrent first launch that lands first wins
      # and this copy is dropped, so two launches cannot race a
      # half-written config.
      mkdir -p -- "$(dirname -- "$ICECAST_EFFECTIVE_CONFIG")"
      if [[ ! -e "$ICECAST_EFFECTIVE_CONFIG" ]]; then
        umask 077
        ICECAST_SEED_TMP="$(mktemp "${ICECAST_EFFECTIVE_CONFIG}.tmp.XXXXXX")"
        trap 'rm -f -- "$ICECAST_SEED_TMP"' EXIT
        cp -- "$ICECAST_SAMPLE" "$ICECAST_SEED_TMP"
        # Standalone relocation rewrites the sample's absolute keg
        # roots to a __ICECAST_PKG_ROOT__ token; substitute this
        # package's own root (derived from the launcher location, so
        # the keg and standalone layouts share the derivation) before
        # the file becomes a live config. Keg samples carry absolute
        # paths and no token, making this a no-op there.
        if grep -q -- "__ICECAST_PKG_ROOT__" "$ICECAST_SEED_TMP"; then
          ICECAST_PACKAGE_ROOT="$(dirname -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")")"
          ICECAST_ESCAPED_ROOT="$(printf '%s' "$ICECAST_PACKAGE_ROOT" | sed 's/[&|\\]/\\&/g')"
          icecast_sed_inplace "$ICECAST_SEED_TMP" "s|__ICECAST_PKG_ROOT__|$ICECAST_ESCAPED_ROOT|g"
          if grep -q -- "__ICECAST_PKG_ROOT__" "$ICECAST_SEED_TMP"; then
            echo "icecast: error: failed to relocate the seeded config paths" >&2
            exit 1
          fi
        fi
        # Generate each role password where the seed still carries its
        # marker. Secrets are hex tokens from /dev/urandom, which
        # contain no sed metacharacters, so substitution is verbatim;
        # each substitution is verified inline so a silent no-op
        # fails loudly instead of leaving a marker in a live config.
        for ICECAST_ROLE in source relay admin; do
          ICECAST_MARKER="__ICECAST_GENERATE_${ICECAST_ROLE}__"
          if grep -q -- "$ICECAST_MARKER" "$ICECAST_SEED_TMP"; then
            ICECAST_SECRET="$(od -An -N32 -tx1 /dev/urandom | tr -d ' __ICECAST_NEWLINE__')"
            icecast_sed_inplace "$ICECAST_SEED_TMP" "s|$ICECAST_MARKER|$ICECAST_SECRET|g"
            if grep -q -- "$ICECAST_MARKER" "$ICECAST_SEED_TMP"; then
              echo "icecast: error: failed to generate the $ICECAST_ROLE password" >&2
              exit 1
            fi
          fi
        done
        chmod 600 "$ICECAST_SEED_TMP"
        if ! mv -n -- "$ICECAST_SEED_TMP" "$ICECAST_EFFECTIVE_CONFIG"; then
          echo "icecast: error: could not create the config at $ICECAST_EFFECTIVE_CONFIG" >&2
          exit 1
        fi
        trap - EXIT
        echo "icecast: seeded $ICECAST_EFFECTIVE_CONFIG (mode 600, generated passwords)" >&2
        echo "icecast: edit the passwords before exposing the server" >&2
      fi

      # Refuse to start while any shipped placeholder survives in the
      # effective config (the -c file when given, else the seeded
      # default): the stock upstream password, a verbatim copy of the
      # pristine sample, or a forgotten generate marker would each
      # boot the server with a known/guessable credential. An unused
      # default config never blocks a valid -c config. The `--` keeps
      # a filename starting with `-` (e.g. -c -config.xml, which
      # upstream accepts verbatim) from being parsed as grep options;
      # without it GNU grep exits 2 on the missing file and the `if`
      # skips refusal, booting a placeholder config unchecked. An
      # inspection error (exit > 1: unreadable/missing file) must also
      # refuse -- only a clean no-match (exit 1) proceeds.
      ICECAST_GREP_STATUS=0
      if grep -Eq -- 'hackme|__ICECAST_GENERATE_(source|relay|admin)__' "$ICECAST_EFFECTIVE_CONFIG"; then
        echo "icecast: error: $ICECAST_EFFECTIVE_CONFIG has a placeholder password" >&2
        echo "icecast: set strong source, relay and admin passwords first" >&2
        exit 1
      else
        ICECAST_GREP_STATUS=$?
        if [[ "$ICECAST_GREP_STATUS" -ne 1 ]]; then
          echo "icecast: error: cannot inspect $ICECAST_EFFECTIVE_CONFIG (grep exit $ICECAST_GREP_STATUS)" >&2
          exit 1
        fi
      fi

      # Upstream refuses to run as root (src/main.c root check) unless
      # it is PID 1; a launcher exec from a root shell would hit that
      # refusal after seeding. Fail earlier with the supported path:
      # run as an unprivileged user (see `brew info` caveats). PID 1
      # (container entrypoint) passes through to upstream unchanged.
      if [[ "$(id -u)" -eq 0 && "$$" -ne 1 ]]; then
        echo "icecast: error: refusing to run as root (upstream icecast2 refuses root too)" >&2
        echo "icecast: run as an unprivileged user that owns the config and log directories:" >&2
        echo "icecast:   sudo -u icecast icecast   # or: brew services start icecast" >&2
        echo "icecast: (inside an LXC/container: create the user and chown var/icecast + var/log/icecast to it first)" >&2
        exit 1
      fi

      # Default to the seeded config; an explicit -c anywhere in argv
      # (the brew service passes one) is passed through untouched.
      if [[ "$ICECAST_HAS_CONFIG_C" -eq 0 ]]; then
        exec "$ICECAST_REAL_BIN" -c "$ICECAST_EFFECTIVE_CONFIG" "$@"
      fi
      exec "$ICECAST_REAL_BIN" "$@"
    EOS
    # Substitute the baked keg paths into the sentinel-marked
    # launcher (the <<~'EOS' heredoc keeps every backslash verbatim,
    # so the sed programs and the od|tr pipeline survive intact).
    launcher_path = libexec/"icecast"
    launcher_text = launcher_path.read
                                 .gsub("__ICECAST_VERSION__", version.to_s)
                                 .gsub("__ICECAST_LIBEXEC__", libexec.to_s)
                                 .gsub("__ICECAST_PKG_SHARE__", pkgshare.to_s)
                                 .gsub("__ICECAST_VAR__", var.to_s)
    launcher_text.gsub!("__ICECAST_NEWLINE__", "\n")
    # Pathname#write refuses to overwrite the sentinel copy above.
    File.binwrite launcher_path, launcher_text
    launcher_path.chmod 0755

    # Move the upstream binary beside the launcher; bin/icecast is the
    # launcher symlink, so `brew linkage` still scans the real ELF.
    (bin/"icecast").rename(libexec/"icecast.real")
    bin.install_symlink libexec/"icecast"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      builder: "./configure --with-default-config=<var>/icecast/icecast.xml " \
               "--sysconfdir=<etc> --localstatedir=<var> && make install",
      config:  "var/icecast/icecast.xml seeded by the launcher on first run " \
               "(loopback 127.0.0.1:18034, generated passwords, mode 600); " \
               "pkgshare/icecast.xml is the password-free pristine sample",
    )
  end

  # The server logs under var/log/icecast (the sample config's
  # <logdir>) and the launcher seeds its editable config under
  # var/icecast; create both trees on install, including bottle pours.
  post_install_steps do
    mkdir_p "icecast", base: :var
    mkdir_p "log/icecast", base: :var
  end

  def caveats
    <<~EOS
      Icecast (#{version}) is a streaming media (audio/video) server
      supporting Ogg (Vorbis/Theora), Opus, WebM and MP3 streams: a
      source (encoder) connects with the `source` credentials, and
      listeners fetch the mountpoints it publishes. This formula
      builds the pinned upstream 2.5.0 source tarball (upstream
      publishes no Linux/macOS binaries) with its full format set.

      The brew service binds 127.0.0.1:18034 (the tap port registry
      port; upstream defaults to all interfaces on 8000). The
      editable configuration lives at:
        #{var}/icecast/icecast.xml
      It is seeded on first start from the password-free sample at
      #{pkgshare}/icecast.xml, with the source, relay and admin
      passwords generated for you (mode 600). Read them there before
      connecting a source, and change them before any exposure:
        grep -E 'source-password|relay-password|admin-password' #{var}/icecast/icecast.xml
      Icecast refuses to start while the upstream stock placeholder
      password (or a leftover generate marker) is present, so a
      copied-but-unedited sample cannot go live. The sample binds
      loopback only and leaves the YP directory disabled; the file
      persists across upgrades (upgrades never overwrite it) and the
      pkgshare copy is the pristine reference for resets.

      Running on the loopback bind is plausible for local/private
      use: a source encoder on this host (or a relay pulling from
      another Icecast) can publish to 127.0.0.1:18034 and listeners
      on the same host can play the mount. Public streaming is NOT
      served by the default bind: edit <bind-address>/<port> in the
      config above (and restart the service), then expose the
      chosen port with your own TLS reverse proxy or host
      port-forward. Put TLS in front: listener and source traffic
      (including the passwords above) is plain HTTP on the loopback
      socket until you add it.

      The web status pages are at http://127.0.0.1:18034/status.xsl
      and http://127.0.0.1:18034/status-json.xsl; the admin interface
      (/admin/) uses the `admin` credentials from the config. Logs
      Running as root: upstream icecast2 refuses to run as UID 0
      (unless it is PID 1), and this launcher refuses with guidance
      before seeding. In an LXC/container or a root shell, create an
      unprivileged user that owns the config and log trees, then
      launch as that user:
        useradd --system --no-create-home --shell /usr/sbin/nologin icecast
        chown -R icecast:icecast #{var}/icecast #{var}/log/icecast
        chmod 700 #{var}/icecast
        sudo -u icecast #{bin}/icecast
      (For the standalone package: chown <package>/var/icecast and
      <package>/var/log/icecast to the same user and run
      ./bin/icecast as them.) The brew service already runs as your
      user via launchd/systemd --user, so it needs none of this.

      Logs go to #{var}/log/icecast/ (access.log and error.log); the
      service itself logs to #{var}/log/icecast.log. Manage it with:
        brew services start heretek-ai/tap/icecast

      The standalone package (pkg/packages.json) ships the same
      launcher and server binary with $ORIGIN/../lib RPATHs for root
      consumption inside LXCs; relocation rewrites the baked var and
      libexec paths, so it seeds <package>/var/icecast/icecast.xml
      (mode 600, generated passwords) the same way. Host libraries
      must resolve libxml2.so.2, libxslt.so.1, libvorbis.so.0,
      libogg.so.0 and libcurl.so.4 via the host
      loader path (the Homebrew keg links the brewed copies);
      libigloo.so.0, librhash.so.1, libtheora.so.1, libspeex.so.1,
      libcrypt.so.2, libssl.so.4 and
      libcrypto.so.4 (the openssl@4 closure; libssl needs libcrypto)
      are bundled under lib/ with $ORIGIN RPATHs.
    EOS
  end

  service do
    run [opt_bin/"icecast", "-c", var/"icecast/icecast.xml"]
    keep_alive true
    working_dir var
    log_path var/"log/icecast.log"
    error_log_path var/"log/icecast.log"
  end

  test do
    # 1. CLI behaviour: the launcher answers --version/--help itself
    #    and forwards -V to the real binary (verified against upstream
    #    2.5.0: --version prints "Icecast 2.5.0").
    assert_predicate bin/"icecast", :executable?
    assert_predicate libexec/"icecast.real", :executable?
    assert_match(/Icecast #{version}/, shell_output("#{bin}/icecast --version"))
    help_out = shell_output("#{bin}/icecast --help 2>&1")
    assert_match(/Usage: icecast/, help_out)
    assert_match(/ICECAST_CONFIG/, help_out)
    assert_match(/Icecast #{version}/, shell_output("#{libexec}/icecast.real -V 2>&1"))

    # 2. The packaged sample is password-free (no stock placeholder or
    #    credential ships in the keg) and carries the loopback tap
    #    bind. Read-only commands must not seed anything: --version
    #    with a fresh ICECAST_CONFIG leaves no file behind.
    sample_text = (pkgshare/"icecast.xml").read
    refute_includes sample_text, "<source-password>hackme</source-password>"
    refute_includes sample_text, "<relay-password>hackme</relay-password>"
    refute_includes sample_text, "<admin-password>hackme</admin-password>"
    assert_includes sample_text, "__ICECAST_GENERATE_source__"
    assert_includes sample_text, "__ICECAST_GENERATE_relay__"
    assert_includes sample_text, "__ICECAST_GENERATE_admin__"
    assert_includes sample_text, "<port>18034</port>"
    assert_includes sample_text, "<bind-address>127.0.0.1</bind-address>"
    # Persisted resource paths use the stable opt_pkgshare symlink,
    # never the versioned keg path (which vanishes on `brew cleanup`).
    assert_includes sample_text, "<webroot>#{opt_pkgshare}/web</webroot>"
    assert_includes sample_text, "<adminroot>#{opt_pkgshare}/admin</adminroot>"
    assert_includes sample_text, "<reportxmldb>#{opt_pkgshare}/report-db.xml</reportxmldb>"
    refute_includes sample_text, "<webroot>#{pkgshare}/web</webroot>"
    refute_includes sample_text, "<adminroot>#{pkgshare}/admin</adminroot>"
    refute_includes sample_text, "<reportxmldb>#{pkgshare}/report-db.xml</reportxmldb>"

    seeded_config = testpath/"seeded/icecast.xml"
    assert_match(/Icecast #{version}/,
                 shell_output("ICECAST_CONFIG=#{seeded_config} #{bin}/icecast --version"))
    refute_path_exists seeded_config

    # 2b. Version options in non-leading positions are answered before
    #     any config write or placeholder check (upstream parses them
    #     during option parsing and exits before loading the config):
    #     `-c fresh.xml -V` prints build info without creating the
    #     file, even when the selected config carries placeholders;
    #     `-c` consumes its filename so a version-looking filename is
    #     treated as data. (ICECAST_CONFIG isolation: nothing is
    #     seeded under the fresh paths.)
    fresh_version = testpath/"fresh-version/icecast.xml"
    assert_match(/Icecast #{version}/,
                 shell_output("ICECAST_CONFIG=#{fresh_version} #{bin}/icecast -c #{fresh_version} -V 2>&1"))
    refute_path_exists fresh_version
    trailing_version = testpath/"trailing/icecast.xml"
    assert_match(/Icecast #{version}/,
                 shell_output("ICECAST_CONFIG=#{trailing_version} #{bin}/icecast -c #{trailing_version} -v 2>&1"))
    refute_path_exists trailing_version
    placeholder_default = testpath/"placeholder-default.xml"
    cp pkgshare/"icecast.xml", placeholder_default
    assert_match(/Icecast #{version}/,
      shell_output("ICECAST_CONFIG=#{placeholder_default} " \
                   "#{bin}/icecast -c #{trailing_version} --version 2>&1"))
    version_filename = testpath/"-V"
    cp pkgshare/"icecast.xml", version_filename
    dash_c_v_out = shell_output("cd #{testpath} && ICECAST_CONFIG=#{trailing_version} #{bin}/icecast -c -V 2>&1", 1)
    assert_match(/placeholder password/, dash_c_v_out)
    refute_match(/Icecast #{version}/, dash_c_v_out)

    # 2c. The placeholder guard terminates grep option parsing: both
    #     `-c -config.xml` and `-c ./-config.xml` inspect the same
    #     hyphen-leading filename (upstream accepts it verbatim), so
    #     both refuse the placeholder config instead of skipping on a
    #     grep exit-2 option error. The args stay relative (cd testpath)
    #     so the leading dash reaches the guard; absolute paths would
    #     never exercise the option-parsing branch. The pristine
    #     sample copy carries the generate markers, which the guard
    #     treats as placeholders.
    dash_guard_out = shell_output(
      "cd #{testpath} && cp #{pkgshare}/icecast.xml ./-config.xml && " \
      "ICECAST_CONFIG=#{trailing_version} #{bin}/icecast -c -config.xml 2>&1; " \
      "status=$?; echo \"---\"; " \
      "ICECAST_CONFIG=#{trailing_version} #{bin}/icecast -c ./-config.xml 2>&1; " \
      "echo \"status=$status\"; exit $status",
      1,
    )
    assert_match(/placeholder password/, dash_guard_out)
    assert_includes dash_guard_out, "-config.xml"

    # Shared configs for the -c option-order cases below: bad_c_config
    # still carries the generate markers, clean_default has stable
    # passwords so it passes the placeholder guard.
    bad_c_config = testpath/"bad-c.xml"
    cp pkgshare/"icecast.xml", bad_c_config
    clean_default = testpath/"clean-default.xml"
    clean_default.write(sample_text
                  .gsub("__ICECAST_GENERATE_source__", "cleanpass1")
                  .gsub("__ICECAST_GENERATE_relay__", "cleanpass2")
                  .gsub("__ICECAST_GENERATE_admin__", "cleanpass3"))

    # 2d. First version option wins (upstream exits at the first one):
    #     `-c clean.xml -V -v` prints build info, `-c clean.xml -v
    #     -V` prints only the short version. Both run before any
    #     config write (nothing seeded under the fresh paths).
    first_v_capital = testpath/"first-v-capital/icecast.xml"
    assert_match(/Icecast #{version}/,
                shell_output("ICECAST_CONFIG=#{first_v_capital} #{bin}/icecast -c #{clean_default} -V -v 2>&1"))
    refute_path_exists first_v_capital
    first_v_short = testpath/"first-v-short/icecast.xml"
    short_out = shell_output("ICECAST_CONFIG=#{first_v_short} #{bin}/icecast -c #{clean_default} -v -V 2>&1")
    assert_match(/^Icecast #{Regexp.escape(version)}\s*$/, short_out.strip)
    refute_path_exists first_v_short

    # 2e. `-c -- -c bad.xml` is refused: `--` is the operand of the
    #     first -c (upstream reads it as that -c's filename), so the
    #     guard must check bad.xml -- the file the server would load
    #     -- and not the clean default. Mirrors the `-c bad.xml`
    #     refusal above.
    dashdash_c_out = shell_output(
      "ICECAST_CONFIG=#{clean_default} #{bin}/icecast -c -- -c #{bad_c_config} 2>&1",
      1,
    )
    assert_match(/placeholder password/, dashdash_c_out)
    assert_includes dashdash_c_out, bad_c_config.to_s

    # 3. Placeholder guard: launching with the pristine sample as the
    #    config must refuse to start (a verbatim copy still carries
    #    the generate markers).
    guard_config = testpath/"guard.xml"
    cp pkgshare/"icecast.xml", guard_config
    guard_out = shell_output("ICECAST_CONFIG=#{guard_config} #{bin}/icecast 2>&1", 1)
    assert_match(/placeholder password/, guard_out)
    # The upstream stock placeholder is refused the same way.
    stock_config = testpath/"stock.xml"
    stock_text = sample_text
                 .gsub("__ICECAST_GENERATE_source__", "hackme")
                 .gsub("__ICECAST_GENERATE_relay__", "hackme")
                 .gsub("__ICECAST_GENERATE_admin__", "hackme")
    stock_config.write stock_text
    stock_out = shell_output("ICECAST_CONFIG=#{stock_config} #{bin}/icecast 2>&1", 1)
    assert_match(/placeholder password/, stock_out)

    # The guard must check the config SELECTED BY -c, not the default:
    # a placeholder -c file is refused even when the default config is
    # clean, and a clean -c file runs even when the default (pointed
    # at the pristine sample by ICECAST_CONFIG) still has placeholders.
    bad_c_out = shell_output("ICECAST_CONFIG=#{clean_default} #{bin}/icecast -c #{bad_c_config} 2>&1", 1)
    assert_match(/placeholder password/, bad_c_out)
    assert_includes bad_c_out, bad_c_config.to_s
    # A clean -c file with a placeholder-carrying default must not be
    # blocked: it reaches upstream and serves (spawn, poll, kill --
    # a clean config runs the server, so shell_output would hang).
    clean_c_port = free_port
    (testpath/"cleanc-log").mkpath
    clean_c_config = testpath/"clean-c.xml"
    clean_c_config.write(clean_default.read
                  .gsub("<port>18034</port>", "<port>#{clean_c_port}</port>")
                  .gsub("<logdir>#{var}/log/icecast</logdir>",
                        "<logdir>#{testpath}/cleanc-log</logdir>"))
    clean_c_pid = nil
    begin
      clean_c_pid = spawn({ "ICECAST_CONFIG" => guard_config.to_s },
                          bin/"icecast", "-c", clean_c_config.to_s,
                          out: [testpath/"clean-c.log", "w"],
                          err: [testpath/"clean-c.log", "w"])
      clean_c_ready = false
      50.times do
        begin
          clean_c_ready = shell_output("curl -fsS http://127.0.0.1:#{clean_c_port}/status-json.xsl")
                          .include?("icestats")
          break if clean_c_ready
        rescue Minitest::Assertion
          # Server not up yet; keep polling.
        end
        sleep 0.2
      end
      assert clean_c_ready,
             "clean -c config did not serve despite placeholder default"
      refute_match(/placeholder password/, (testpath/"clean-c.log").read)
    ensure
      if clean_c_pid
        begin
          Process.kill("TERM", clean_c_pid)
        rescue Errno::ESRCH
          nil
        end
        clean_c_dead = false
        50.times do
          begin
            clean_c_dead = !Process.waitpid2(clean_c_pid, Process::WNOHANG).nil?
          rescue Errno::ECHILD
            clean_c_dead = true
          end
          break if clean_c_dead

          sleep 0.1
        end
        begin
          Process.kill("KILL", clean_c_pid) unless clean_c_dead
        rescue Errno::ESRCH
          nil
        end
        begin
          Process.wait(clean_c_pid)
        rescue Errno::ECHILD
          nil
        end
      end
    end

    # 3b. --export-database is forwarded before any config exists
    #     (upstream exports during option parsing and exits): no
    #     config prerequisite and no seeding side effect.
    export_config = testpath/"export/icecast.xml"
    export_out = shell_output("ICECAST_CONFIG=#{export_config} #{bin}/icecast --export-database")
    refute_path_exists export_config
    refute_match(/no config at/, export_out)
    # Upstream prints its built-in database (libigloo ValueFile
    # text, one entry per line); the forward must produce that
    # output, not an error.
    assert_match(/ValueFile/, export_out)

    # 4. Live smoke test on a free loopback port with an isolated
    #    logdir: the launch passes -c test_config, so the effective
    #    config is test_config (already clean) and nothing is seeded
    #    at ICECAST_CONFIG; the status pages answer, the admin
    #    interface requires the configured credentials, and a
    #    loopback source push registers its mount.
    port = free_port
    (testpath/"log").mkpath
    test_config = testpath/"test.xml"
    test_text = sample_text
                .gsub("__ICECAST_GENERATE_source__", "testsourcepass")
                .gsub("__ICECAST_GENERATE_relay__", "testrelaypass")
                .gsub("__ICECAST_GENERATE_admin__", "testadminpass")
                .gsub("<port>18034</port>", "<port>#{port}</port>")
                .gsub("<logdir>#{var}/log/icecast</logdir>", "<logdir>#{testpath}/log</logdir>")
    test_config.write test_text

    pid = nil
    push_pid = nil
    begin
      pid = spawn({ "ICECAST_CONFIG" => seeded_config.to_s },
                  bin/"icecast", "-c", test_config.to_s,
                  out: [testpath/"server.log", "w"], err: [testpath/"server.log", "w"])
      status_url = "http://127.0.0.1:#{port}/status-json.xsl"
      ready = false
      50.times do
        begin
          ready = shell_output("curl -fsS #{status_url}").include?("icestats")
          break if ready
        rescue Minitest::Assertion
          # Server not up yet; keep polling.
        end
        sleep 0.2
      end
      assert ready, "icecast did not serve status-json.xsl on loopback #{port}"
      assert_match(/Icecast Server/, shell_output("curl -fsS http://127.0.0.1:#{port}/status.xsl"))
      assert_match(/icestats/,
                   shell_output("curl -fsS -u admin:testadminpass http://127.0.0.1:#{port}/admin/stats.xml"))

      # The launch passed -c test_config, so the effective config is
      # test_config and the fresh ICECAST_CONFIG path stays unseeded.
      refute_path_exists seeded_config
      # Seed the default config on a separate first launch (no -c):
      # mode 600, no marker or stock placeholder left, and three
      # distinct 64-hex-digit generated passwords. The seeded file
      # binds the tap port 18034; the throwaway launch either serves
      # there briefly (killed below) or exits on a bind conflict --
      # either way the seeding already happened before the exec.
      seed_pid = spawn({ "ICECAST_CONFIG" => seeded_config.to_s },
                       bin/"icecast",
                       out: [testpath/"seed.log", "w"], err: [testpath/"seed.log", "w"])
      begin
        50.times do
          break if seeded_config.exist?

          sleep 0.2
        end
        assert_path_exists seeded_config
      ensure
        begin
          Process.kill("TERM", seed_pid)
        rescue Errno::ESRCH
          nil
        end
        seed_dead = false
        50.times do
          begin
            seed_dead = !Process.waitpid2(seed_pid, Process::WNOHANG).nil?
          rescue Errno::ECHILD
            seed_dead = true
          end
          break if seed_dead

          sleep 0.1
        end
        begin
          Process.kill("KILL", seed_pid) unless seed_dead
        rescue Errno::ESRCH
          nil
        end
        begin
          Process.wait(seed_pid)
        rescue Errno::ECHILD
          nil
        end
      end
      assert_match(/seeded/, (testpath/"seed.log").read)
      assert_equal 0600, seeded_config.stat.mode & 0777
      seeded_text = seeded_config.read
      %w[source relay admin].each do |role|
        refute_includes seeded_text, "__ICECAST_GENERATE_#{role}__"
      end
      refute_includes seeded_text, "<source-password>hackme</source-password>"
      refute_includes seeded_text, "<relay-password>hackme</relay-password>"
      refute_includes seeded_text, "<admin-password>hackme</admin-password>"
      %w[source relay admin].each do |role|
        match = seeded_text.match(%r{<#{role}-password>([0-9a-f]{64})</#{role}-password>})
        assert match, "seeded #{role}-password is not a generated 64-hex secret"
      end
      secrets = %w[source relay admin].map do |role|
        seeded_text[%r{<#{role}-password>([^<]+)</#{role}-password>}, 1]
      end
      assert_equal 3, secrets.uniq.size

      # Source push on the loopback socket: a valid MPEG1 Layer3
      # frame (128 kbps, 44.1 kHz) repeated while the mount registers,
      # then a listener pull proves the stream is served. The pusher
      # holds the connection open so the mount is listed while the
      # assertions run.
      push_script = <<~PY
        import base64, socket, time
        frame = bytes.fromhex("fffb9000") + bytes(413)
        crlf = chr(13) + chr(10)
        auth = base64.b64encode(b"source:testsourcepass").decode()
        s = socket.create_connection(("127.0.0.1", #{port}), timeout=5)
        parts = ["PUT /test.mp3 HTTP/1.0", "Authorization: Basic " + auth,
                 "Content-Type: audio/mpeg", "", ""]
        head = crlf.join(parts)
        s.sendall(head.encode())
        for _ in range(20):
            s.sendall(frame)
        time.sleep(30)
        s.close()
      PY
      (testpath/"push.py").write push_script
      push_pid = spawn("python3", testpath/"push.py", out: "/dev/null", err: "/dev/null")
      listed = false
      50.times do
        begin
          listed = shell_output("curl -fsS #{status_url}").include?("/test.mp3")
          break if listed
        rescue Minitest::Assertion
          # Mount not registered yet; keep polling.
        end
        sleep 0.2
      end
      assert listed, "pushed /test.mp3 mount did not appear in status-json.xsl"
    ensure
      [push_pid, pid].compact.each do |child|
        begin
          Process.kill("TERM", child)
        rescue Errno::ESRCH
          next
        end
        reaped = false
        50.times do
          begin
            reaped = !Process.waitpid2(child, Process::WNOHANG).nil?
          rescue Errno::ECHILD
            reaped = true
          end
          break if reaped

          sleep 0.1
        end
        begin
          Process.kill("KILL", child) unless reaped
        rescue Errno::ESRCH
          nil
        end
        begin
          Process.wait(child)
        rescue Errno::ECHILD
          nil
        end
      end
    end

    # 5. Dynamic linker audit: the real binary must not have
    #    unresolved libraries.
    if OS.linux?
      ldd_out = shell_output("ldd #{libexec}/icecast.real 2>&1")
      refute_match(/not found/, ldd_out)
    elsif OS.mac?
      otool_out = shell_output("otool -L #{libexec}/icecast.real")
      refute_match(/not found/, otool_out)
    end

    # 6. Caveats keep the loopback contract, the generated-password
    #    seeding and the public-streaming operator step visible.
    assert_match(/127\.0\.0\.1:18034/, caveats)
    assert_match(/placeholder/, caveats)
    assert_match(/mode 600/, caveats)
    assert_match(/port-forward/, caveats)

    # 7. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
