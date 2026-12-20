class Gerbera < Formula
  desc "UPnP/DLNA media server with web UI"
  homepage "https://gerbera.io/"
  url "https://github.com/gerbera/gerbera/archive/refs/tags/v3.3.0.tar.gz"
  sha256 "79db1b4d9fcfafe5cb6a30eb29174f912f1b2c04a644bd5fe5075bccad10eb97"
  license "GPL-2.0-only"
  revision 1

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned v3.3.0 source tarball
  # and upstream's CMakeLists.txt: upstream publishes no Linux/macOS
  # binary release assets (the releases are source tags; Docker images
  # are the upstream binary distribution), so build `gerbera` from
  # source with CMake. This formula is Linux-only (depends_on :linux):
  # the build/test workflow here is exercised on Linux, and the bundled
  # shared-library closure for the standalone package is Linux ELF only.
  #
  # Enabled upstream defaults that have Homebrew deps here: libupnp
  # (pupnp) UPnP stack, libmagic, curl, inotify, duktape JS scripting,
  # TagLib audio metadata, libexif JPEG EXIF, libmatroska/libebml MKV
  # metadata, ICU transliteration, and SQLite storage. Deliberately
  # disabled optional features (honest limits):
  #   * WITH_EXIV2=OFF: libexiv2 is optional upstream (README lists it
  #     disabled by default even though the CMake option defaults ON);
  #     libexif still extracts JPEG EXIF. Disabling it avoids dragging
  #     the large libexiv2/curl/OpenSSL closure into the standalone
  #     tarball and the bottle.
  #   * WITH_MYSQL=OFF, WITH_PGSQL=OFF: only SQLite storage is built.
  #   * WITH_AVCODEC=OFF, WITH_WAVPACK=OFF, WITH_FFMPEGTHUMBNAILER=OFF,
  #     WITH_LASTFM=OFF, WITH_ZIP=OFF (libzippp is not packaged in
  #     homebrew/core), WITH_ONLINE_SERVICES=OFF, WITH_NPUPNP=OFF.
  #   * WITH_SYSTEMD=OFF: Homebrew supplies the service supervision;
  #     upstream's unit expects /etc/gerbera and is not installed.
  # Transcoding profiles in the sample config are disabled upstream
  # defaults (ffmpeg/vlc are not declared dependencies; operators can
  # install them and enable profiles if desired).
  #
  # Upstream's CMakeLists installs bash completion to an absolute
  # /usr/share/bash-completion/completions destination, which is not
  # writable in a Homebrew build or relocatable in a keg; install
  # patches it to the prefix-relative share/bash-completion/completions.
  depends_on "cmake" => :build
  depends_on "pkgconf" => :build
  depends_on "curl"
  depends_on "duktape"
  depends_on "fmt"
  depends_on "icu4c@79"
  depends_on "jsoncpp"
  depends_on "libebml"
  depends_on "libexif"
  depends_on "libmagic"
  depends_on "libmatroska"
  depends_on "libupnp"
  depends_on :linux
  depends_on "pugixml"
  depends_on "spdlog"
  depends_on "sqlite"
  depends_on "taglib"
  depends_on "util-linux"
  depends_on "zlib"

  def install
    # Prefix-relative bash completion destination (see header comment).
    inreplace "CMakeLists.txt",
              'set(BASH_COMPLETION_DIR "/usr/share/bash-completion/completions")',
              'set(BASH_COMPLETION_DIR "share/bash-completion/completions")'

    # Make every dependency's pkg-config and CMake config visible even
    # when a keg-only formula (icu4c@79, util-linux) is not linked.
    %w[
      curl duktape fmt icu4c@79 jsoncpp libebml libexif libmagic
      libmatroska libupnp pugixml spdlog sqlite taglib util-linux zlib
    ].each do |dep|
      ENV.prepend_path "PKG_CONFIG_PATH", formula_opt_lib(dep)/"pkgconfig"
    end
    prefix_paths = [
      HOMEBREW_PREFIX.to_s,
      *%w[
        curl duktape fmt icu4c@79 jsoncpp libebml libexif libmagic
        libmatroska libupnp pugixml spdlog sqlite taglib util-linux zlib
      ].map { |dep| formula_opt_prefix(dep).to_s },
    ].uniq.join(";")

    system "cmake", "-S", ".", "-B", "build", *std_cmake_args,
           "-DCMAKE_BUILD_TYPE=Release",
           "-DCMAKE_PREFIX_PATH=#{prefix_paths}",
           "-DWITH_NPUPNP=OFF",
           "-DWITH_MAGIC=ON",
           "-DWITH_MYSQL=OFF",
           "-DWITH_PGSQL=OFF",
           "-DWITH_CURL=ON",
           "-DWITH_INOTIFY=ON",
           "-DWITH_JS=ON",
           "-DWITH_TAGLIB=ON",
           "-DWITH_AVCODEC=OFF",
           "-DWITH_WAVPACK=OFF",
           "-DWITH_FFMPEGTHUMBNAILER=OFF",
           "-DWITH_EXIF=ON",
           "-DWITH_EXIV2=OFF",
           "-DWITH_MATROSKA=ON",
           "-DWITH_SYSTEMD=OFF",
           "-DWITH_LASTFM=OFF",
           "-DWITH_ICU=ON",
           "-DWITH_ZIP=OFF",
           "-DWITH_ONLINE_SERVICES=OFF",
           "-DWITH_DEBUG=OFF",
           "-DWITH_DEBUG_OPTIONS=OFF",
           "-DWITH_TESTS=OFF"
    system "cmake", "--build", "build", "--parallel", ENV.make_jobs.to_s
    system "cmake", "--install", "build"

    # Ship a loopback sample config. The immutable sample stays in the
    # versioned keg (pkgshare) for the standalone package and as the
    # pristine reset reference; the editable copy is seeded under
    # var/gerbera by the launcher on first run with a fresh admin
    # password (the sample carries a generate marker, never a credential).
    #
    # The sample deliberately uses the stable opt_pkgshare path for
    # web/js assets (so a seeded config survives upgrades and
    # `brew cleanup`), keeps SQLite storage (the only DB compiled), and
    # enables UI accounts so the filesystem browser and config editor are
    # not open to every local network client. Loopback 127.0.0.1:18107 is
    # the tap registry port; upstream defaults to an auto-selected port
    # (>=49152 per docs) and a network interface. Gerbera's config check
    # accepts 18107 and libupnp 22.4.1 binds it (upstream docs still say
    # >=49152; verified against the pinned 3.3.0 build). <udn> is
    # grb_udn_auto so each installation generates and stores a unique UDN
    # in its own database instead of shipping a build-time UUID.
    sample_config = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <config version="2" xmlns="http://gerbera.io/config/2" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://gerbera.io/config/2 http://gerbera.io/config/2.xsd">
        <!--
           Gerbera #{version} sample configuration (packaged by the
           heretek-ai/tap formula). The launcher copies this file to the
           editable #{var}/gerbera/config.xml on first run and replaces
           the admin password generate marker with a fresh random secret
           (mode 600). The service binds loopback 127.0.0.1:18107 (the tap
           port registry port) and enables UI accounts. For LAN UPnP
           clients change <ip> to a specific LAN interface address (Gerbera
           cannot bind 0.0.0.0) and allow TCP 18107 plus UDP 1900 (SSDP);
           front public UI access with your own TLS reverse proxy. Upstream
           defaults to an automatically selected port (>=49152 per docs)
           and a network interface.
        -->
        <server>
          <ui enabled="yes" show-tooltips="yes">
            <accounts enabled="yes" session-timeout="30">
              <account user="admin" password="__GERBERA_GENERATE_admin__" />
            </accounts>
          </ui>
          <name>Gerbera</name>
          <udn>grb_udn_auto</udn>
          <home override="no">#{var}/gerbera</home>
          <webroot>#{opt_pkgshare}/web</webroot>
          <port>18107</port>
          <ip>127.0.0.1</ip>
          <!--
              How frequently (in seconds) to send ssdp:alive advertisements.
              Minimum alive value accepted is: 62
          -->
          <alive>180</alive>
          <storage>
            <sqlite3 enabled="yes">
              <database-file>gerbera.db</database-file>
              <backup enabled="yes" interval="600" />
            </sqlite3>
          </storage>
          <containers enabled="yes">
            <container location="/LastAdded" title="Recently Added" sort="-last_updated">
              <filter>upnp:class derivedfrom "object.item" and last_updated &gt; "@last7"</filter>
            </container>
            <container location="/LastModified" title="Recently Modified" sort="-last_modified">
              <filter>upnp:class derivedfrom "object.item" and last_modified &gt; "@last7"</filter>
            </container>
            <container location="/LastPlayed" title="Music Recently Played" sort="-upnp:lastPlaybackTime" upnp-shortcut="MUSIC_LAST_PLAYED">
              <filter>upnp:class derivedfrom "object.item.audioItem" and upnp:lastPlaybackTime &gt; "@last7"</filter>
            </container>
          </containers>
          <extended-runtime-options>
            <mark-played-items enabled="no" suppress-cds-updates="yes">
              <string mode="prepend">*</string>
              <mark>
                <content>video</content>
              </mark>
            </mark-played-items>
          </extended-runtime-options>
        </server>
        <import hidden-files="no">
          <magic-file />
          <scripting script-charset="UTF-8">
            <script-folder>
              <common>#{opt_pkgshare}/js</common>
            </script-folder>
            <import-function>
              <playlist>importPlaylist</playlist>
              <meta-file>importMetadata</meta-file>
              <cuesheet>importCuesheet</cuesheet>
              <audio-file>importAudio</audio-file>
              <video-file>importVideo</video-file>
              <image-file>importImage</image-file>
            </import-function>
            <virtual-layout type="js">
              <boxlayout>
                <box key="Root" title="Root" class="object.container" sort-key="00000" />
                <box key="PCDirectory" title="PC Directory" class="object.container" sort-key="00000" />
                <box key="Audio/allAlbums" title="Albums" class="object.container" upnp-shortcut="MUSIC_ALBUMS" />
                <box key="Audio/allArtists" title="Artists" class="object.container" upnp-shortcut="MUSIC_ARTISTS" />
                <box key="Audio/allAudio" title="All Audio" class="object.container" />
                <box key="Audio/allComposers" title="Composers" class="object.container" />
                <box key="Audio/allDirectories" title="Directories" class="object.container" upnp-shortcut="MUSIC_FOLDER_STRUCTURE" />
                <box key="Audio/allGenres" title="Genres" class="object.container" upnp-shortcut="MUSIC_GENRES" />
                <box key="Audio/allSongs" title="All Songs" class="object.container" />
                <box key="Audio/allTracks" title="All - full name" class="object.container" upnp-shortcut="MUSIC_ALL" />
                <box key="Audio/allYears" title="Year" class="object.container" />
                <box key="Audio/audioRoot" title="Audio" class="object.container" />
                <box key="Audio/artistChronology" title="Album Chronology" class="object.container" />
                <box key="AudioInitial/abc" title="ABC" class="object.container" />
                <box key="AudioInitial/allArtistTracks" title="000 All" class="object.container" />
                <box key="AudioInitial/allBooks" title="Books" class="object.container" />
                <box key="AudioInitial/audioBookRoot" title="AudioBooks" class="object.container" upnp-shortcut="MUSIC_AUDIOBOOKS" />
                <box key="AudioStructured/allAlbums" title="-Album-" class="object.container" upnp-shortcut="MUSIC_ALBUMS" size="6" />
                <box key="AudioStructured/allArtistTracks" title="all" class="object.container" />
                <box key="AudioStructured/allArtists" title="-Artist-" class="object.container" upnp-shortcut="MUSIC_ARTISTS" size="9" />
                <box key="AudioStructured/allGenres" title="-Genre-" class="object.container" upnp-shortcut="MUSIC_GENRES" size="6" />
                <box key="AudioStructured/allTracks" title="-Track-" class="object.container" upnp-shortcut="MUSIC_ALL" size="6" />
                <box key="AudioStructured/allYears" title="-Year-" class="object.container" />
                <box key="Video/allDates" title="Date" class="object.container" upnp-shortcut="VIDEOS_YEARS_MONTH" />
                <box key="Video/allDirectories" title="Directories" class="object.container" upnp-shortcut="VIDEOS_FOLDER_STRUCTURE" />
                <box key="Video/allVideo" title="All Video" class="object.container" upnp-shortcut="VIDEOS_ALL" />
                <box key="Video/allYears" title="Year" class="object.container" upnp-shortcut="VIDEOS_YEARS" />
                <box key="Video/unknown" title="Unknown" class="object.container" />
                <box key="Video/videoRoot" title="Video" class="object.container" upnp-shortcut="VIDEOS" />
                <box key="Image/allDates" title="Date" class="object.container" upnp-shortcut="IMAGES_YEARS_MONTH" />
                <box key="Image/allDirectories" title="Directories" class="object.container" upnp-shortcut="IMAGES_FOLDER_STRUCTURE" />
                <box key="Image/allImages" title="All Photos" class="object.container" upnp-shortcut="IMAGES_ALL" />
                <box key="Image/allYears" title="Year" class="object.container" upnp-shortcut="IMAGES_YEARS" />
                <box key="Image/imageRoot" title="Photos" class="object.container" upnp-shortcut="IMAGES" />
                <box key="Image/unknown" title="Unknown" class="object.container" />
                <box key="ImageDetail/allModels" title="All Models" class="object.container" />
                <box key="ImageDetail/yearMonth" title="Year+Month" class="object.container" />
                <box key="ImageDetail/yearDate" title="Year+Date" class="object.container" />
                <box key="Topic/topicRoot" title="Topics" class="object.container" />
                <box key="Topic/topic" title="Topic" class="object.container" />
                <box key="Topic/topicExtra" title="Extra" class="object.container" />
                <box key="Playlist/playlistRoot" title="Playlists" class="object.container" />
                <box key="Playlist/allPlaylists" title="All Playlists" class="object.container" />
                <box key="Playlist/allDirectories" title="Directories" class="object.container" upnp-shortcut="MUSIC_PLAYLISTS" />
              </boxlayout>
            </virtual-layout>
          </scripting>
          <mappings>
            <extension-mimetype ignore-unknown="no">
              <map from="asf" to="video/x-ms-asf" />
              <map from="asx" to="video/x-ms-asx" />
              <map from="cue" to="text/cue" />
              <map from="dff" to="audio/x-dff" />
              <map from="dsd" to="audio/x-dsd" />
              <map from="dsf" to="audio/x-dsf" />
              <map from="flv" to="video/x-flv" />
              <map from="m2ts" to="video/mp2t" />
              <map from="m3u" to="audio/x-mpegurl" />
              <map from="m3u8" to="audio/x-mpegurl" />
              <map from="m4a" to="audio/mp4" />
              <map from="mka" to="audio/x-matroska" />
              <map from="mkv" to="video/x-matroska" />
              <map from="mp3" to="audio/mpeg" />
              <map from="mts" to="video/mp2t" />
              <map from="oga" to="audio/ogg" />
              <map from="ogg" to="audio/ogg" />
              <map from="ogm" to="video/ogg" />
              <map from="ogv" to="video/ogg" />
              <map from="ogx" to="application/ogg" />
              <map from="pls" to="audio/x-scpls" />
              <map from="srt" to="application/x-srt" />
              <map from="ts" to="video/mp2t" />
              <map from="tsa" to="audio/mp2t" />
              <map from="tsv" to="video/mp2t" />
              <map from="wax" to="audio/x-ms-wax" />
              <map from="wm" to="video/x-ms-wm" />
              <map from="wma" to="audio/x-ms-wma" />
              <map from="wmv" to="video/x-ms-wmv" />
              <map from="wmx" to="video/x-ms-wmx" />
              <map from="wv" to="audio/x-wavpack" />
              <map from="wvx" to="video/x-ms-wvx" />
              <!-- Uncomment the line below for PS3 divx support -->
              <!-- <map from="avi" to="video/divx" /> -->
              <!-- Uncomment the line below for D-Link DSM / ZyXEL DMA-1000 -->
              <!-- <map from="avi" to="video/avi" /> -->
            </extension-mimetype>
            <mimetype-upnpclass>
              <map from="application/ogg" to="object.item.audioItem.musicTrack" />
              <map from="audio/*" to="object.item.audioItem.musicTrack" />
              <map from="image/*" to="object.item.imageItem" />
              <map from="video/*" to="object.item.videoItem" />
            </mimetype-upnpclass>
            <mimetype-contenttype>
              <treat mimetype="application/ogg" as="ogg" />
              <treat mimetype="audio/L16" as="pcm" />
              <treat mimetype="audio/flac" as="flac" />
              <treat mimetype="audio/mp4" as="mp4" />
              <treat mimetype="audio/mpeg" as="mp3" />
              <treat mimetype="audio/ogg" as="ogg" />
              <treat mimetype="audio/x-dsd" as="dsd" />
              <treat mimetype="audio/x-flac" as="flac" />
              <treat mimetype="audio/x-matroska" as="mka" />
              <treat mimetype="audio/x-mpegurl" as="playlist" />
              <treat mimetype="audio/x-ms-wma" as="wma" />
              <treat mimetype="audio/x-scpls" as="playlist" />
              <treat mimetype="audio/x-wav" as="pcm" />
              <treat mimetype="audio/x-wavpack" as="wv" />
              <treat mimetype="image/jpeg" as="jpg" />
              <treat mimetype="image/png" as="png" />
              <treat mimetype="text/cue" as="cuesheet" />
              <treat mimetype="video/mkv" as="mkv" />
              <treat mimetype="video/mp4" as="mp4" />
              <treat mimetype="video/mpeg" as="mpeg" />
              <treat mimetype="video/x-matroska" as="mkv" />
              <treat mimetype="video/x-mkv" as="mkv" />
              <treat mimetype="video/x-ms-asf" as="asf" />
              <treat mimetype="video/x-ms-asx" as="playlist" />
              <treat mimetype="video/x-msvideo" as="avi" />
            </mimetype-contenttype>
            <mimetype-dlnatransfermode>
              <map from="application/ogg" to="Streaming" />
              <map from="application/x-srt" to="Background" />
              <map from="audio/*" to="Streaming" />
              <map from="image/*" to="Interactive" />
              <map from="srt" to="Background" />
              <map from="text/*" to="Background" />
              <map from="video/*" to="Streaming" />
            </mimetype-dlnatransfermode>
            <contenttype-dlnaprofile>
              <map from="asf" to="VC_ASF_AP_L2_WMA" />
              <map from="avi" to="AVI" />
              <map from="dsd" to="DSF" />
              <map from="flac" to="FLAC" />
              <map from="jpg" to="JPEG_LRG" />
              <map from="mka" to="MKV" />
              <map from="mkv" to="MKV" />
              <map from="mp3" to="MP3" />
              <map from="mp4" to="AVC_MP4_EU" />
              <map from="mpeg" to="MPEG_PS_PAL" />
              <map from="ogg" to="OGG" />
              <map from="pcm" to="LPCM" />
              <map from="png" to="PNG_LRG" />
              <map from="wma" to="WMAFULL" />
            </contenttype-dlnaprofile>
          </mappings>
        </import>
        <transcoding enabled="no">
          <mimetype-profile-mappings>
            <transcode mimetype="application/ogg" using="vlcmpeg" />
            <transcode mimetype="audio/ogg" using="ogg2mp3" />
            <transcode mimetype="video/x-flv" using="vlcmpeg" />
          </mimetype-profile-mappings>
          <profiles>
            <profile name="ogg2mp3" enabled="no" type="external">
              <mimetype>audio/mpeg</mimetype>
              <accept-url>no</accept-url>
              <first-resource>yes</first-resource>
              <accept-ogg-theora>no</accept-ogg-theora>
              <agent command="ffmpeg" arguments="-y -i %in -f mp3 %out" />
              <buffer size="1048576" chunk-size="131072" fill-size="262144" timeout="10" retry-count="4" />
            </profile>
            <profile name="vlcmpeg" enabled="no" type="external">
              <mimetype>video/mpeg</mimetype>
              <accept-url>yes</accept-url>
              <first-resource>yes</first-resource>
              <accept-ogg-theora>yes</accept-ogg-theora>
              <agent command="vlc" arguments="-I dummy %in --sout #transcode{venc=ffmpeg,vcodec=mp2v,vb=4096,fps=25,aenc=ffmpeg,acodec=mpga,ab=192,samplerate=44100,channels=2}:standard{access=file,mux=ps,dst=%out} vlc://quit" />
              <buffer size="14400000" chunk-size="512000" fill-size="120000" timeout="2" retry-count="2" />
            </profile>
          </profiles>
        </transcoding>
      </config>
    XML
    (pkgshare/"config.xml").write sample_config
    (var/"gerbera").mkpath

    # Self-locating launcher: bin/gerbera points here; the upstream ELF
    # moves to libexec/gerbera.real. The launcher seeds the editable
    # config under var/gerbera on first run (generating the admin password
    # where the sample carries its marker, mode 600), refuses to start
    # while a placeholder survives, exports GERBERA_DATADIR to the keg's
    # bundled share/gerbera tree, and forwards read-only flags / explicit
    # -c configs untouched. The standalone builder rewrites only the
    # baked libexec/sample/var paths and substitutes the package-relative
    # tokens in the sample on the consuming host.
    libexec.mkpath
    (libexec/"gerbera").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the gerbera Homebrew formula. Do not edit.
      set -euo pipefail

      GERBERA_VERSION="__GERBERA_VERSION__"
      GERBERA_REAL_BIN="__GERBERA_REAL_BIN__"
      GERBERA_SAMPLE="__GERBERA_SAMPLE__"
      GERBERA_VAR_DEFAULT="__GERBERA_VAR_DEFAULT__"
      GERBERA_CONFIG="${GERBERA_CONFIG:-$GERBERA_VAR_DEFAULT/config.xml}"

      # Derive the package root from this launcher's real location so the
      # same script works in the Homebrew keg and in a relocated standalone
      # package. Exported because Gerbera's runtime reads GERBERA_DATADIR
      # for its sqlite3.sql/upgrade/drop defaults and JS folder fallback.
      GERBERA_PACKAGE_ROOT="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"
      export GERBERA_DATADIR="${GERBERA_DATADIR:-$GERBERA_PACKAGE_ROOT/share/gerbera}"

      case "${1:-}" in
        -h | --help)
          cat <<USAGE
      Usage: gerbera [options]

      Runs Gerbera (upstream gerbera/gerbera) from this keg. The launcher
      seeds the editable config at var/gerbera/config.xml (or the path in
      GERBERA_CONFIG) on first run with a generated admin password (mode
      600), then execs the real binary with -c <config>. Loopback bind
      127.0.0.1:18107 by default; UI accounts are enabled (user admin).
      Upstream options: --create-config, --create-example-config,
      --create-advanced-config, --check-config, --compile-info,
      --print-options, --offline, --add-file FILE, -c/--config FILE,
      -m/--home DIR, -p/--port PORT, -i/--ip IP, -e/--interface IF,
      -l/--logfile FILE, -d/--daemon, -u/--user UID, -P/--pidfile FILE,
      -s/--database DB, -v/--version, -h/--help.
      Environment:
        GERBERA_CONFIG  config file to seed/guard and pass to gerbera
        GERBERA_DATADIR data directory (defaults to <keg>/share/gerbera)
      USAGE
          exit 0
          ;;
        -v | --version)
          echo "Gerbera UPnP Server ${GERBERA_VERSION}"
          exit 0
          ;;
      esac

      # Read-only / config-generation / explicit-config invocations need
      # no seeding and are passed straight to the real binary. Check the
      # whole argv (options may appear in any order) but honour -- as the
      # end-of-options marker. An explicit -c/--config selects a file the
      # operator owns; the launcher neither seeds nor guards it.
      GERBERA_EXPLICIT_CONFIG=0
      GERBERA_SKIP_NEXT=0
      GERBERA_END_OPTS=0
      for GERBERA_ARG in "$@"; do
        if [[ "$GERBERA_SKIP_NEXT" -eq 1 ]]; then
          GERBERA_SKIP_NEXT=0
          continue
        fi
        if [[ "$GERBERA_END_OPTS" -eq 1 ]]; then
          continue
        fi
        case "$GERBERA_ARG" in
          --)
            GERBERA_END_OPTS=1
            ;;
          -c | --config)
            GERBERA_EXPLICIT_CONFIG=1
            GERBERA_SKIP_NEXT=1
            ;;
          --config=*)
            GERBERA_EXPLICIT_CONFIG=1
            ;;
          --compile-info | --print-options | --create-config | --create-config=* | --create-example-config | --create-example-config=* | --create-advanced-config | --create-advanced-config=*)
            exec "$GERBERA_REAL_BIN" "$@"
            ;;
          *)
            ;;
        esac
      done
      if [[ "$GERBERA_EXPLICIT_CONFIG" -eq 1 ]]; then
        exec "$GERBERA_REAL_BIN" "$@"
      fi

      if [[ ! -x "$GERBERA_REAL_BIN" ]]; then
        echo "gerbera: error: server binary not found at $GERBERA_REAL_BIN" >&2
        exit 1
      fi

      # Seed the editable config on first run only. A pre-existing file is
      # never overwritten (operator edits persist across upgrades); the
      # packaged sample in pkgshare is the pristine reference for resets.
      GERBERA_SEED_TMP=""
      trap 'rm -f -- "$GERBERA_SEED_TMP"' EXIT
      mkdir -p -- "$(dirname -- "$GERBERA_CONFIG")"
      if [[ ! -e "$GERBERA_CONFIG" ]]; then
        if [[ ! -r "$GERBERA_SAMPLE" ]]; then
          echo "gerbera: error: config sample not found at $GERBERA_SAMPLE" >&2
          exit 1
        fi
        umask 077
        GERBERA_SEED_TMP="$(mktemp "${GERBERA_CONFIG}.tmp.XXXXXX")"
        cp -- "$GERBERA_SAMPLE" "$GERBERA_SEED_TMP"
        # Standalone relocation rewrites the sample's absolute keg roots
        # to package-relative tokens; substitute this package's real paths
        # before the file becomes a live config. Keg samples carry
        # absolute paths and no token, making this a no-op there.
        if grep -q -- "__GERBERA_PKG_ROOT__" "$GERBERA_SEED_TMP"; then
          GERBERA_ESCAPED_ROOT="$(printf '%s' "$GERBERA_PACKAGE_ROOT" | sed 's/[&|\\]/\\&/g')"
          sed -i "s|__GERBERA_PKG_ROOT__|$GERBERA_ESCAPED_ROOT|g" "$GERBERA_SEED_TMP"
          if grep -q -- "__GERBERA_PKG_ROOT__" "$GERBERA_SEED_TMP"; then
            echo "gerbera: error: failed to relocate the seeded config paths" >&2
            exit 1
          fi
        fi
        if grep -q -- "__GERBERA_VAR_DIR__" "$GERBERA_SEED_TMP"; then
          GERBERA_ESCAPED_VAR="$(printf '%s' "$GERBERA_VAR_DEFAULT" | sed 's/[&|\\]/\\&/g')"
          sed -i "s|__GERBERA_VAR_DIR__|$GERBERA_ESCAPED_VAR|g" "$GERBERA_SEED_TMP"
          if grep -q -- "__GERBERA_VAR_DIR__" "$GERBERA_SEED_TMP"; then
            echo "gerbera: error: failed to relocate the seeded config home" >&2
            exit 1
          fi
        fi
        # Generate the admin password where the seed copies the marker.
        # Secrets are hex tokens from /dev/urandom, containing no sed
        # metacharacters; verify the substitution inline so a silent no-op
        # fails loudly instead of leaving a marker in a live config.
        GERBERA_MARKER="__GERBERA_GENERATE_admin__"
        if grep -q -- "$GERBERA_MARKER" "$GERBERA_SEED_TMP"; then
          GERBERA_SECRET="$(od -An -N32 -tx1 /dev/urandom | tr -d '[:space:]')"
          if [[ "${#GERBERA_SECRET}" -ne 64 ]]; then
            echo "gerbera: error: failed to generate the admin password" >&2
            exit 1
          fi
          sed -i "s|$GERBERA_MARKER|$GERBERA_SECRET|g" "$GERBERA_SEED_TMP"
          if grep -q -- "$GERBERA_MARKER" "$GERBERA_SEED_TMP"; then
            echo "gerbera: error: failed to substitute the admin password" >&2
            exit 1
          fi
          unset GERBERA_SECRET
        fi
        chmod 600 "$GERBERA_SEED_TMP"
        if ! mv -n -- "$GERBERA_SEED_TMP" "$GERBERA_CONFIG"; then
          echo "gerbera: error: could not create the config at $GERBERA_CONFIG" >&2
          exit 1
        fi
        if [[ ! -f "$GERBERA_CONFIG" ]]; then
          echo "gerbera: error: config was not created at $GERBERA_CONFIG" >&2
          exit 1
        fi
        trap - EXIT
        echo "gerbera: seeded $GERBERA_CONFIG (mode 600, generated admin password)" >&2
      fi

      # Refuse to start while a generate marker or the upstream stock
      # password survives in the effective config. An inspection error
      # (exit > 1: unreadable/missing file) must also refuse -- only a
      # clean no-match (exit 1) proceeds.
      GERBERA_GREP_STATUS=0
      if grep -Eq -- '__GERBERA_GENERATE_admin__|password="gerbera"' "$GERBERA_CONFIG"; then
        echo "gerbera: error: $GERBERA_CONFIG has a placeholder password" >&2
        echo "gerbera: set a strong admin password first" >&2
        exit 1
      else
        GERBERA_GREP_STATUS=$?
        if [[ "$GERBERA_GREP_STATUS" -ne 1 ]]; then
          echo "gerbera: error: cannot inspect $GERBERA_CONFIG (grep exit $GERBERA_GREP_STATUS)" >&2
          exit 1
        fi
      fi

      exec "$GERBERA_REAL_BIN" -c "$GERBERA_CONFIG" "$@"
    EOS
    launcher_path = libexec/"gerbera"
    launcher_text = launcher_path.read
                                 .gsub("__GERBERA_VERSION__", version.to_s)
                                 .gsub("__GERBERA_REAL_BIN__", (libexec/"gerbera.real").to_s)
                                 .gsub("__GERBERA_SAMPLE__", (opt_pkgshare/"config.xml").to_s)
                                 .gsub("__GERBERA_VAR_DEFAULT__", (var/"gerbera").to_s)
    File.binwrite launcher_path, launcher_text
    launcher_path.chmod 0755

    # Move the upstream binary beside the launcher; bin/gerbera is the
    # launcher symlink, so `brew linkage` still scans the real ELF.
    (bin/"gerbera").rename(libexec/"gerbera.real")
    bin.install_symlink libexec/"gerbera"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      builder: "cmake -S . -B build (Release; pupnp, SQLite, TagLib, " \
               "libexif, libmagic, Matroska, duktape, curl, ICU; " \
               "WITH_SYSTEMD=OFF WITH_ZIP=OFF WITH_EXIV2=OFF " \
               "WITH_MYSQL=OFF WITH_PGSQL=OFF)",
      config:  "var/gerbera/config.xml seeded by the launcher on first run " \
               "(loopback 127.0.0.1:18107, generated admin password, mode 600); " \
               "pkgshare/config.xml is the pristine sample",
    )
  end

  # Seed target directory + post-install state; the launcher creates the
  # editable config itself on first start (so the generated admin password
  # is created in the end operator's environment, not baked into a bottle).
  post_install_steps do
    mkdir_p "gerbera", base: :var
  end

  def caveats
    <<~EOS
      Gerbera (#{version}) is a UPnP/DLNA media server. Upstream
      publishes no Linux/macOS binaries (only source tags and Docker
      images), so this formula builds the pinned v3.3.0 source tarball
      with CMake (pupnp, SQLite, TagLib, libexif, libmagic,
      libmatroska/libebml, duktape scripting, curl and ICU enabled).
      Not compiled in this build: MySQL/PostgreSQL storage (SQLite only),
      libexiv2, ffmpeg/libavcodec, wavpack, ffmpegthumbnailer, LastFM,
      libzippp/ZIP package download, libsystemd integration, npupnp.
      Transcoding profiles in the sample are disabled upstream defaults
      whose ffmpeg/vlc commands are not declared dependencies; install
      them yourself and enable profiles in the config if you need
      transcoding.

      The editable configuration lives at:
        #{var}/gerbera/config.xml
      It is seeded on first start from the pristine sample at
      #{pkgshare}/config.xml (mode 600), with a generated 64-hex-digit
      admin password substituted for the sample's marker. The UI account
      is `admin`; read the generated password from the line:
        grep 'account user=' #{var}/gerbera/config.xml
      The sample enables UI accounts; the UI can browse and download
      files visible to the service user, so keep the password private
      and change it (or disable the UI) before exposing the service.
      Upgrades never overwrite the var config; the pkgshare sample is the
      reset reference. The SQLite database and bookmark live under
      #{var}/gerbera (database file gerbera.db is created on first start;
      a unique UDN is generated and saved there automatically).

      The brew service binds 127.0.0.1:18107 (tap port registry; upstream
      defaults to an auto-selected port starting at 49152 and a network
      interface). Gerbera's docs still say ports must be >=49152, but
      libupnp 22.4.1 removed that restriction and this build binds 18107
      on loopback. SSDP/UPnP discovery uses UDP port 1900, and a loopback
      bind does not advertise the server to LAN media renderers; for LAN
      UPnP clients set <ip> in the config to a specific LAN interface
      address (Gerbera cannot bind 0.0.0.0) and allow TCP 18107 plus UDP
      1900 on the firewall. The UI and UPnP media HTTP are plain HTTP and
      the UI's password encoding is a simple MD5 token scheme, not TLS:
      front public UI access with your own TLS reverse proxy. The service
      runs as your user via `brew services`:
        brew services start heretek-ai/tap/gerbera
      Logs go to #{var}/log/gerbera.log. Manage data files under Media
      Library via the web UI (Filesystem/Database views); there is no
      default media directory.

      The standalone package (pkg/packages.json) ships the same launcher
      and server binary with a $ORIGIN/../lib RPATH and bundles the
      Homebrew-linked shared-library closure under lib/ (libupnp, libixml,
      spdlog, fmt, jsoncpp, pugixml, duktape, taglib, libmagic, libexif,
      libebml, libmatroska, and ICU 79). The host must still provide
      libcurl.so.4, libsqlite3.so.0, libuuid.so.1, zlib, glibc and
      libstdc++ on the loader path. Standalone first run seeds
      <package>/var/gerbera/config.xml from the relocated sample (mode
      600) and resolves GERBERA_DATADIR to <package>/share/gerbera.
    EOS
  end

  service do
    run [opt_bin/"gerbera"]
    keep_alive true
    working_dir var
    log_path var/"log/gerbera.log"
    error_log_path var/"log/gerbera.log"
  end

  test do
    # 1. Layout and CLI introspection.
    assert_predicate bin/"gerbera", :executable?
    assert_predicate libexec/"gerbera.real", :executable?
    assert_match(/Gerbera UPnP Server #{version}/, shell_output("#{bin}/gerbera --version"))
    help_out = shell_output("#{bin}/gerbera --help 2>&1")
    assert_match(/Usage: gerbera/, help_out)
    assert_match(/GERBERA_CONFIG/, help_out)
    compile_info = shell_output("#{bin}/gerbera --compile-info 2>&1")
    assert_match(/WITH_ICU\s+ON/, compile_info)
    assert_match(/WITH_SYSTEMD\s+OFF/, compile_info)
    assert_match(/WITH_ZIP\s+OFF/, compile_info)

    # 2. Packaged sample: no stock credential, generated-password marker,
    #    loopback tap port, auto UDN, accounts enabled, opt-stable assets.
    sample_text = (pkgshare/"config.xml").read
    refute_includes sample_text, 'password="gerbera"'
    assert_includes sample_text, "__GERBERA_GENERATE_admin__"
    assert_includes sample_text, '<accounts enabled="yes"'
    assert_includes sample_text, '<account user="admin" password="__GERBERA_GENERATE_admin__"'
    assert_includes sample_text, "<port>18107</port>"
    assert_includes sample_text, "<ip>127.0.0.1</ip>"
    assert_includes sample_text, "<udn>grb_udn_auto</udn>"
    refute_match(/uuid:[0-9a-f-]{36}/, sample_text)
    assert_includes sample_text, "#{opt_pkgshare}/web"
    assert_includes sample_text, "#{var}/gerbera"

    # 3. Read-only --version must not seed a config.
    untouched = testpath/"untouched/config.xml"
    output = shell_output("env GERBERA_CONFIG=#{untouched} #{bin}/gerbera --version 2>&1")
    assert_match(/Gerbera UPnP Server #{version}/, output)
    refute_path_exists untouched

    # 4. Seeding: --check-config through the launcher seeds the editable
    #    config mode 600 with a generated admin password, validates it,
    #    and never prints the password. A second run preserves edits and
    #    does not regenerate the password.
    seeded = testpath/"seeded/config.xml"
    output = shell_output("env GERBERA_CONFIG=#{seeded} #{bin}/gerbera --check-config 2>&1")
    assert_path_exists seeded
    assert_equal 0600, seeded.stat.mode & 0777
    seeded_text = seeded.read
    refute_includes seeded_text, "__GERBERA_GENERATE_admin__"
    refute_includes seeded_text, 'password="gerbera"'
    match = seeded_text.match(%r{<account user="admin" password="([0-9a-f]{64})" />})
    assert match, "seeded admin password is not a generated 64-hex secret"
    password = match[1]
    refute_includes output, password
    # The seeded sample still carries the pristine loopback port and id.
    assert_includes seeded_text, "<port>18107</port>"
    assert_includes seeded_text, "<ip>127.0.0.1</ip>"
    # Explicit -c config (operator-owned) is passed through without seeding.
    explicit = testpath/"explicit/config.xml"
    explicit.dirname.mkpath
    explicit.write sample_text.gsub("__GERBERA_GENERATE_admin__", "explicitpass")
    explicit_out = shell_output("env GERBERA_CONFIG=#{untouched} #{bin}/gerbera --check-config -c #{explicit} 2>&1")
    assert_match(/Configuration check succeeded/, explicit_out)
    refute_path_exists untouched

    # Operator edit survives restart; password is not regenerated.
    edited_text = seeded_text.sub("<port>18107</port>", "<port>18109</port>")
    File.write seeded, edited_text
    shell_output("env GERBERA_CONFIG=#{seeded} #{bin}/gerbera --check-config 2>&1")
    assert_equal edited_text, seeded.read
    assert_includes seeded.read, "<port>18109</port>"

    # A config carrying the marker is refused before exec.
    marked = testpath/"marked/config.xml"
    marked.dirname.mkpath
    marked.write sample_text
    refused = shell_output("env GERBERA_CONFIG=#{marked} #{bin}/gerbera --check-config 2>&1", 1)
    assert_match(/placeholder password/, refused)

    # 5. Caveats keep the operator-facing security and scope notes.
    assert_match(/18107/, caveats)
    assert_match(/mode 600/, caveats)
    assert_match(/admin password/, caveats)
    assert_match(/TLS reverse proxy/, caveats)
    assert_match(/SQLite only/, caveats)
    assert_match(/__GERBERA_GENERATE_admin__/, sample_text)

    # 6. Build metadata and ELF sanity.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    ldd_out = shell_output("ldd #{libexec}/gerbera.real 2>&1")
    refute_match(/not found/, ldd_out)
  end
end
