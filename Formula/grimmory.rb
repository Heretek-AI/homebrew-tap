class Grimmory < Formula
  desc "Self-hosted digital library for ebooks, comics and audiobooks"
  homepage "https://grimmory.org/"
  url "https://github.com/grimmory-tools/grimmory/releases/download/v3.6.0/grimmory.jar"
  sha256 "b01aa8896a10544a97610f6670a0c085e0cef9faa4ee4ea44c214e162db660aa"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "ffmpeg"
  depends_on "kepubify"
  depends_on "openjdk@25"

  # Upstream's canonical distribution is the Docker Compose stack
  # (deploy/compose/docker-compose.yml: app image plus MariaDB). The
  # release workflow also attaches the Spring Boot fat jar it builds
  # for the image (grimmory.jar, built with JDK 25) plus a redundant
  # frontend.zip; grimmory.jar already embeds the built Angular web UI
  # under BOOT-INF/classes/static (verified in the pinned v3.6.0
  # asset: 3038 static entries and the 418-byte Boot manifest naming
  # Start-Class org.booklore.BookloreApplication), so the formula
  # installs the pinned jar verbatim under pkgshare and launches it
  # through a small self-locating wrapper on the openjdk@25 runtime
  # dependency (keg-only, so the wrapper names its java binary
  # explicitly and honours GRIMMORY_JAVA).
  #
  # The jar is compiled with --enable-preview and upstream requires
  # Java 25; the wrapper passes --enable-preview and
  # --enable-native-access=ALL-UNNAMED exactly like upstream's
  # Dockerfile CMD. Database migrations are Flyway migrations embedded
  # in the jar and run automatically on startup against the external
  # database (no database is bundled; DATABASE_URL/DATABASE_USERNAME/
  # DATABASE_PASSWORD are operator-supplied, defaulting to the
  # upstream MariaDB JDBC shape on loopback). The pinned jar embeds
  # only the MariaDB JDBC driver (mariadb-java-client + flyway-mysql),
  # so MariaDB is the only supported database.
  #
  # The pinned jar also embeds the PDFium native library only for
  # linux-x64, so PDF metadata reads and page rendering are
  # unsupported on macOS (declared in the caveats and README; no
  # library-path override is used).
  #
  # ffmpeg supplies ffprobe (audiobook chapter extraction) and
  # kepubify supplies the Kobo epub->kepub converter, both installed in
  # the upstream image (the image uses static ffmpeg and a kepubify
  # layer); the app degrades cleanly without them, but the brew deps
  # match the image feature set and put both on the service PATH.
  # Upstream's data/bookdrop/books volumes (/app/data, /bookdrop,
  # /books) become var/grimmory/{data,bookdrop,books} through the
  # APP_PATH_CONFIG / APP_BOOKDROP_FOLDER defaults below (library
  # paths inside the UI point at the books directory).
  def install
    pkgshare.install "grimmory.jar"

    # Self-locating launcher: resolve the keg/package root from the
    # wrapper's own real path so the same script works in the Homebrew
    # keg (bin/../share/grimmory) and in the standalone package. The
    # java and var defaults are keg-specific; relocate_grimmory in
    # pkg/build-standalone.sh rewrites those two lines to PATH-resolved
    # java ("java") and package-relative <root>/var/grimmory for
    # standalone hosts (which must provide Java 25 and an external
    # MariaDB server). DATABASE_PASSWORD is read from a private secrets
    # file inside the launcher rather than the brew services env file,
    # which Homebrew serializes into the mode-0644 systemd unit.
    # Upstream requires -XX:-UseBASE64Intrinsics outside Docker
    # (CVE-2026-114938); pass it unconditionally, independent of the
    # replaceable GRIMMORY_JAVA_OPTS string.
    (bin/"grimmory").write <<~EOS
      #!/bin/bash
      set -euo pipefail
      GRIMMORY_JAVA="${GRIMMORY_JAVA:-#{formula_opt_bin("openjdk@25")}/java}"
      GRIMMORY_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"
      GRIMMORY_VAR="${GRIMMORY_VAR:-#{var}/grimmory}"
      GRIMMORY_JAVA_OPTS="${GRIMMORY_JAVA_OPTS:--XX:MaxRAMPercentage=60.0 -XX:+ExitOnOutOfMemoryError}"
      GRIMMORY_SECRETS_FILE="${GRIMMORY_SECRETS_FILE:-}"
      if [[ -z "$GRIMMORY_SECRETS_FILE" ]]; then
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          GRIMMORY_SECRETS_FILE="$XDG_CONFIG_HOME/homebrew/services/grimmory.secrets"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          GRIMMORY_SECRETS_FILE="$HOMEBREW_XDG_CONFIG_HOME/homebrew/services/grimmory.secrets"
        elif [[ -n "${HOME:-}" ]]; then
          GRIMMORY_SECRETS_FILE="$HOME/.homebrew/services/grimmory.secrets"
        fi
      fi
      if [[ -n "$GRIMMORY_SECRETS_FILE" && -f "$GRIMMORY_SECRETS_FILE" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
          line="${line%$'\\r'}"
          case "$line" in
          DATABASE_PASSWORD=*)
            if [[ -z "${DATABASE_PASSWORD:-}" ]]; then
              DATABASE_PASSWORD="${line#DATABASE_PASSWORD=}"
              export DATABASE_PASSWORD
            fi
            ;;
          esac
        done < "$GRIMMORY_SECRETS_FILE"
      fi
      export SERVER_ADDRESS="${SERVER_ADDRESS:-127.0.0.1}"
      export SERVER_PORT="${SERVER_PORT:-18102}"
      export APP_PATH_CONFIG="${APP_PATH_CONFIG:-$GRIMMORY_VAR/data}"
      export APP_BOOKDROP_FOLDER="${APP_BOOKDROP_FOLDER:-$GRIMMORY_VAR/bookdrop}"
      export DATABASE_URL="${DATABASE_URL:-jdbc:mariadb://127.0.0.1:3306/grimmory}"
      export DATABASE_USERNAME="${DATABASE_USERNAME:-grimmory}"
      mkdir -p -- "$APP_PATH_CONFIG" "$APP_BOOKDROP_FOLDER" "$GRIMMORY_VAR/books"
      # shellcheck disable=SC2086 # GRIMMORY_JAVA_OPTS is intentionally word-split
      exec "$GRIMMORY_JAVA" --enable-preview --enable-native-access=ALL-UNNAMED -XX:-UseBASE64Intrinsics $GRIMMORY_JAVA_OPTS -jar "$GRIMMORY_ROOT/share/grimmory/grimmory.jar" "$@"
    EOS
    (bin/"grimmory").chmod 0755

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "java",
      jar:     "grimmory.jar (grimmory-tools/grimmory v#{version} release asset)",
    )
  end

  # The app creates its data directory tree and Flyway schema inside
  # APP_PATH_CONFIG on first start; create the var roots here so the
  # service working directory and volume defaults always exist.
  post_install_steps do
    mkdir_p "grimmory", base: :var
  end

  def caveats
    <<~EOS
      Grimmory (#{version}) is a self-hosted digital library for
      ebooks, comics and audiobooks (the community successor to
      BookLore). This formula installs upstream's pinned release jar
      (grimmory.jar from grimmory-tools/grimmory v#{version}, the same
      Spring Boot artifact upstream's Docker image is built from; it
      embeds the web UI) and runs it on the openjdk@25 runtime
      dependency (Java 25 exactly is required: the jar is compiled with
      --enable-preview). Set GRIMMORY_JAVA to override the java binary
      the wrapper uses, and GRIMMORY_JAVA_OPTS to replace the default
      JVM memory/OOM flags.

      A MariaDB database is required and is NOT bundled; MariaDB is
      the only supported database (the pinned release jar bundles only
      the MariaDB JDBC driver). Upstream's compose file uses MariaDB
      (lscr.io/linuxserver/mariadb); create a database and user for
      Grimmory first, for example on a local MariaDB:
        CREATE DATABASE grimmory CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
        CREATE USER 'grimmory'@'localhost' IDENTIFIED BY '<strong password>';
        GRANT ALL ON grimmory.* TO 'grimmory'@'localhost';
        FLUSH PRIVILEGES;
      Flyway migrations embedded in the jar run automatically against
      the database on first start and on every upgrade; back up the
      database together with the data directory.

      The following environment variables configure the service
      (upstream has no config file; all settings are environment
      variables):
        DATABASE_URL         default jdbc:mariadb://127.0.0.1:3306/grimmory
        DATABASE_USERNAME    default grimmory
        DATABASE_PASSWORD    REQUIRED; the database user's password
        API_DOCS_ENABLED     default false; public API docs/OpenAPI JSON
        DISK_TYPE            default LOCAL (NETWORK disables file ops)
        ALLOWED_ORIGINS      CORS origins; unset allows all origins (*);
                             set an explicit comma-separated allowlist
      DATABASE_PASSWORD is operator-supplied and never stored in the
      formula. The launcher reads it at startup from a private secrets
      file (mode 0600), so `brew services` never copies it into the
      generated systemd unit. Resolve the config home the way brew does
      (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        secrets_file="$config_home/services/grimmory.secrets"
        mkdir -p "$(dirname -- "$secrets_file")"
        (umask 077; printf 'DATABASE_PASSWORD=%s\\n' '<strong password>' > "$secrets_file")
        chmod 600 "$secrets_file"
      Set GRIMMORY_SECRETS_FILE to use another path. Keep
      DATABASE_PASSWORD out of the brew service env file
      ($config_home/services/grimmory.env): Homebrew serializes the env
      file values into the generated systemd user unit (mode 0644 on
      Linux), while the secrets file is only read inside the launcher
      process. Use grimmory.env only for non-secret overrides
      (DATABASE_URL/DATABASE_USERNAME/SERVER_ADDRESS/SERVER_PORT/
      API_DOCS_ENABLED/DISK_TYPE/ALLOWED_ORIGINS), one KEY=value line
      per variable (no quotes), mode 600. Never commit credentials to
      this formula's `environment_variables`. Then restart the
      (non-sudo) user service:
        brew services restart grimmory
      Homebrew skips the env file if it is group- or world-writable and
      ignores overrides for root/`sudo` services, so keep the default
      user service. On a multi-user host, keep DATABASE_PASSWORD out of
      grimmory.env (the mode 0644 systemd unit copies it) and run
      `grimmory` directly with the variables exported from a privately
      sourced file instead of via `brew services`; alternatively point
      GRIMMORY_SECRETS_FILE at the secrets file. An explicitly exported
      DATABASE_PASSWORD takes precedence over the secrets file.

      The brew service binds loopback 127.0.0.1:18102 (the tap port
      registry; upstream's Docker default binds all interfaces on
      6060) and speaks plain HTTP with no TLS listener. For public or
      LAN use, keep the loopback bind and put your own TLS reverse
      proxy in front of it; set SERVER_ADDRESS/SERVER_PORT in the
      service env file only when placing it behind that proxy or on a
      trusted network, and never expose the plain-HTTP port raw.

      PDF metadata and page rendering are unsupported on macOS: the
      pinned release jar bundles the PDFium native library only for
      linux-x64, and this formula installs no PDFium library. On macOS
      the app starts and non-PDF features work, but operations that
      initialize PDFium fail.

      Data directories default to #{var}/grimmory/data (APP_PATH_CONFIG)
      and #{var}/grimmory/bookdrop (APP_BOOKDROP_FOLDER); create or
      mount your library directory (for example
      #{var}/grimmory/books) and add it as a library path in the web
      UI. On first visit the browser opens the setup wizard at /setup
      to create the initial admin account; no default credentials are
      seeded. ffprobe (from the ffmpeg dependency) enables audiobook
      chapter extraction and kepubify enables Kobo epub-to-kepub
      conversion, matching the upstream image; both are on the service
      PATH via std_service_path_env.

      Manage the service with:
        brew services start heretek-ai/tap/grimmory
      Logs go to #{var}/log/grimmory.log.

      The standalone package (pkg/packages.json) ships the same jar and
      wrapper with the java default relocated to `java` on PATH and the
      var default to <package>/var/grimmory. The host must provide
      Java 25 (or set GRIMMORY_JAVA), an external MariaDB server,
      and the optional ffprobe/kepubify tools for audiobook
      chapters and Kobo conversion; no JRE or database is bundled.
      Upstream license: AGPL-3.0-only.
    EOS
  end

  service do
    run [opt_bin/"grimmory"]
    keep_alive true
    working_dir var
    environment_variables PATH:                std_service_path_env,
                          SERVER_ADDRESS:      "127.0.0.1",
                          SERVER_PORT:         "18102",
                          DATABASE_URL:        "jdbc:mariadb://127.0.0.1:3306/grimmory",
                          DATABASE_USERNAME:   "grimmory",
                          APP_PATH_CONFIG:     (var/"grimmory/data").to_s,
                          APP_BOOKDROP_FOLDER: (var/"grimmory/bookdrop").to_s,
                          API_DOCS_ENABLED:    "false",
                          DISK_TYPE:           "LOCAL"
    log_path var/"log/grimmory.log"
    error_log_path var/"log/grimmory.log"
  end

  test do
    assert_predicate bin/"grimmory", :executable?
    assert_path_exists pkgshare/"grimmory.jar"

    # The pinned release jar is the Spring Boot fat jar with the web UI
    # embedded, built for Java 25.
    manifest = shell_output("unzip -p #{pkgshare}/grimmory.jar META-INF/MANIFEST.MF")
    assert_match(/Start-Class: org\.booklore\.BookloreApplication/, manifest)
    assert_match(/Implementation-Version: #{version}/, manifest)

    # Wrapper behaviour without booting the server: a fake java binary
    # prints the exact command line (preview/native-access flags, jar
    # path and pass-through args) and exits 0.
    java_probe = testpath/"java-probe"
    java_probe.write <<~SH
      #!/bin/sh
      printf 'ARGS=%s\\n' "$*"
      printf 'DATABASE_URL=%s\\n' "${DATABASE_URL:-}"
      printf 'DATABASE_USERNAME=%s\\n' "${DATABASE_USERNAME:-}"
    SH
    java_probe.chmod 0755
    wrapper_out = shell_output(
      "env -u DATABASE_URL -u DATABASE_USERNAME -u DATABASE_PASSWORD " \
      "-u GRIMMORY_SECRETS_FILE " \
      "GRIMMORY_JAVA=#{java_probe} GRIMMORY_VAR=#{testpath}/var " \
      "#{bin}/grimmory --probe-arg",
    )
    assert_match(
      /--enable-preview --enable-native-access=ALL-UNNAMED -XX:-UseBASE64Intrinsics /,
      wrapper_out,
    )
    # The Base64 mitigation must stay even when GRIMMORY_JAVA_OPTS is replaced.
    opts_out = shell_output(
      "env -u DATABASE_URL -u DATABASE_USERNAME -u DATABASE_PASSWORD " \
      "-u GRIMMORY_SECRETS_FILE GRIMMORY_JAVA_OPTS=-Xmx1g " \
      "GRIMMORY_JAVA=#{java_probe} GRIMMORY_VAR=#{testpath}/var " \
      "#{bin}/grimmory",
    )
    assert_match(/-XX:-UseBASE64Intrinsics/, opts_out)
    assert_match(/-Xmx1g/, opts_out)
    jar_path = Regexp.escape((pkgshare / "grimmory.jar").to_s)
    assert_match(/-jar #{jar_path} --probe-arg/, wrapper_out)
    assert_match(%r{^DATABASE_URL=jdbc:mariadb://127\.0\.0\.1:3306/grimmory$}, wrapper_out)
    assert_match(/^DATABASE_USERNAME=grimmory$/, wrapper_out)

    # Explicit database overrides must survive the launcher defaults.
    override_out = shell_output(
      "DATABASE_URL=jdbc:mariadb://db.example:3307/custom " \
      "DATABASE_USERNAME=customuser " \
      "GRIMMORY_JAVA=#{java_probe} GRIMMORY_VAR=#{testpath}/var " \
      "#{bin}/grimmory",
    )
    assert_match(%r{^DATABASE_URL=jdbc:mariadb://db\.example:3307/custom$}, override_out)
    assert_match(/^DATABASE_USERNAME=customuser$/, override_out)

    # Caveats must keep the external database, required password,
    # loopback bind, first-run setup, macOS PDF limit and standalone
    # boundaries visible.
    assert_match(/MariaDB database is required/, caveats)
    refute_match(/PostgreSQL/, caveats)
    assert_match(/ALLOWED_ORIGINS.*all origins/, caveats)
    assert_match(/PDF metadata and page rendering are unsupported on macOS/, caveats)
    assert_match(/DATABASE_PASSWORD/, caveats)
    assert_match(/127\.0\.0\.1:18102/, caveats)
    assert_match(%r{/setup}, caveats)
    assert_match(/host must provide\s+Java 25 \(or set GRIMMORY_JAVA\)/, caveats)
    refute_match(/Java >= 25/, caveats)
    assert_match(/AGPL-3\.0-only/, caveats)

    # Build metadata.
    metadata = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, metadata["version"]
    assert_equal "cpu", metadata["variant"]
    assert_equal "java", metadata["runtime"]
  end
end
