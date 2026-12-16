class Xwiki < Formula
  desc "Enterprise wiki platform and collaborative application runtime"
  homepage "https://www.xwiki.org/"
  url "https://maven.xwiki.org/releases/org/xwiki/platform/xwiki-platform-distribution-war/18.10.1/xwiki-platform-distribution-war-18.10.1.war"
  sha256 "fb3930561487e3bf456c969858ae874608fa2362ac58ae40be606841b24a7f8e"
  license "LGPL-2.1-or-later"

  livecheck do
    url "https://github.com/xwiki/xwiki-platform.git"
    strategy :git
    regex(/^xwiki-platform-(\d+(?:\.\d+)+)$/i)
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "openjdk@25"

  # Upstream publishes the XWiki distribution as a WAR on its Maven
  # repository and runs it inside Apache Tomcat (xwiki-docker mirrors
  # tomcat:10-jre25 with the WAR extracted as the ROOT webapp). This
  # formula installs that same WAR pre-extracted under
  # libexec/xwiki/webapps/ROOT and stages the pinned Apache Tomcat
  # distribution under libexec/tomcat as the read-only CATALINA_HOME.
  # The Tomcat tarball and the PostgreSQL JDBC driver (used by
  # xwiki-docker's postgres flavor) are pinned resources so the bottle
  # and standalone package are self-contained and checksum-verified.
  resource "apache-tomcat" do
    url "https://www.apache.org/dyn/closer.lua?path=tomcat/tomcat-10/v10.1.63/bin/apache-tomcat-10.1.63.tar.gz"
    sha256 "3672298a13a4ae32ea0608cf90a570e1ee1b7301395af088178dc5c91383d72a"
  end

  resource "postgresql-jdbc" do
    url "https://search.maven.org/remotecontent?filepath=org/postgresql/postgresql/42.7.15/postgresql-42.7.15.jar"
    sha256 "9776fca62dfc84f312d5c1aff9791f6f3cf56d518a8eca4a3a8dca7a95ef8881"
  end

  # XWiki needs an external database; this tap build ships only the
  # PostgreSQL JDBC driver (upstream's postgres-tomcat flavor) and
  # configures Hibernate for PostgreSQL. There is no embedded database
  # server: the operator creates the database and role and supplies
  # DB_PASSWORD (plus DB_HOST/DB_PORT/DB_DATABASE/DB_USER if not the
  # defaults) through the brew-services env file documented in caveats.
  # State boundary: the launcher never writes into the keg. Tomcat's
  # mutable CATALINA_BASE, the deployed webapp copy, the permanent
  # directory and the editable config copies all live under var/xwiki
  # (or XWIKI_VAR) so they survive upgrades and bottle reinstalls.
  def install
    # Stage the pinned Tomcat distribution (without its sample apps:
    # manager/host-manager/docs/examples are not needed and would only
    # widen the attack surface).
    tomcat_home = libexec/"tomcat"
    resource("apache-tomcat").stage do
      # Homebrew enters the archive's sole top-level directory before
      # yielding the block, so copy the staged working directory itself.
      tomcat_home.mkpath
      cp_r Pathname.pwd.children, tomcat_home
    end
    rm_r tomcat_home/"webapps"
    rm_r tomcat_home/"logs"
    rm_r tomcat_home/"temp"
    rm_r tomcat_home/"work"
    Dir[tomcat_home/"bin/*.bat"].each { |bat| File.unlink(bat) }
    Dir[tomcat_home/"bin/*.sh"].each { |script| File.chmod(0755, script) }

    # Extract the pinned XWiki WAR as the ROOT webapp, exactly as
    # upstream's Dockerfile unzips it into Tomcat's webapps/ROOT.
    war = Pathname(Dir["*.war"].first || Dir["**/*.war"].first)
    odie "XWiki WAR not found in buildpath" unless war&.exist?
    webapp_dir = libexec/"xwiki/webapps/ROOT"
    webapp_dir.mkpath
    system "unzip", "-q", war.to_s, "-d", webapp_dir.to_s

    # Add the PostgreSQL JDBC driver to the deployed webapp (upstream's
    # postgres flavor copies it into WEB-INF/lib).
    resource("postgresql-jdbc").stage do
      (webapp_dir/"WEB-INF/lib").install "postgresql-42.7.15.jar"
    end

    # The pristine PostgreSQL Hibernate configuration seeded into the
    # editable data directory on first start (upstream xwiki-docker
    # postgres-tomcat/xwiki/hibernate.cfg.xml with its deployment
    # placeholders replaced by the launcher from the database env vars).
    (pkgshare/"hibernate.cfg.xml").write <<~XML
      <?xml version="1.0" encoding="UTF-8"?>

      <!--
       * See the NOTICE file distributed with this work for additional
       * information regarding copyright ownership.
       *
       * This is free software; you can redistribute it and/or modify
       * it under the terms of the GNU Lesser General Public License as
       * published by the Free Software Foundation; either version 2.1 of
       * the License, or (at your option) any later version.
       *
       * This software is distributed in the hope that it will be useful,
       * but WITHOUT ANY WARRANTY; without even the implied warranty of
       * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
       * Lesser General Public License for more details.
       *
       * You should have received a copy of the GNU Lesser General Public
       * License along with this software; if not, write to the Free
       * Software Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA
       * 02110-1301 USA, or see the FSF site: http://www.fsf.org.
      -->

      <!DOCTYPE hibernate-configuration PUBLIC
        "-//Hibernate/Hibernate Configuration DTD//EN"
        "http://www.hibernate.org/dtd/hibernate-configuration-3.0.dtd">
      <hibernate-configuration>
        <session-factory>

          <!-- Generic parameters common to all Databases -->

          <property name="show_sql">false</property>
          <property name="use_outer_join">true</property>

          <!-- Without it, some queries fail in MS SQL. XWiki doesn't need scrollable result sets, anyway. -->
          <property name="jdbc.use_scrollable_resultset">false</property>

          <!-- DBCP Connection Pooling configuration. -->
          <property name="dbcp.defaultAutoCommit">false</property>
          <property name="dbcp.maxTotal">50</property>
          <property name="dbcp.maxIdle">5</property>
          <property name="dbcp.maxWaitMillis">30000</property>
          <property name="connection.provider_class">com.xpn.xwiki.store.DBCPConnectionProvider</property>

          <!-- PostgreSQL configuration.
               The launcher seeds this editable copy from the packaged
               template with the PostgreSQL connection values supplied in
               the service environment. The JDBC driver is resolved from
               WEB-INF/lib (postgresql-42.7.15.jar). -->
          <property name="connection.url">@XWIKI_JDBC_URL@</property>
          <property name="connection.username">@XWIKI_DB_USER@</property>
          <property name="connection.password">@XWIKI_DB_PASSWORD@</property>
          <property name="connection.driver_class">org.postgresql.Driver</property>
          <property name="jdbc.use_streams_for_binary">false</property>
          <property name="xwiki.virtual_mode">schema</property>

          <property name="hibernate.connection.charSet">UTF-8</property>
          <property name="hibernate.connection.useUnicode">true</property>
          <property name="hibernate.connection.characterEncoding">utf8</property>

          <mapping resource="xwiki.postgresql.hbm.xml"/>
          <mapping resource="feeds.hbm.xml"/>
          <mapping resource="instance.hbm.xml"/>
          <mapping resource="notification-filter-preferences.hbm.xml"/>
          <mapping resource="mailsender.hbm.xml"/>
        </session-factory>
      </hibernate-configuration>
    XML

    # Self-locating launcher: resolves its keg/package root from its own
    # real path and keeps all mutable state under XWIKI_VAR (default
    # var/xwiki in the Homebrew keg, relocated to <package>/var/xwiki in
    # the standalone tarball). Only XWIKI_JAVA and the var default are
    # keg-specific; relocate_xwiki in pkg/build-standalone.sh rewrites
    # both for standalone hosts (which must provide Java 25).
    (bin/"xwiki").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the xwiki Homebrew formula. Do not edit.
      set -euo pipefail

      XWIKI_VERSION="__VERSION__"
      XWIKI_TOMCAT_VERSION="__TOMCAT_VERSION__"
      XWIKI_JAVA="${XWIKI_JAVA:-__JAVA__}"
      XWIKI_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"
      XWIKI_VAR="${XWIKI_VAR:-__VAR__}"

      xwiki_usage() {
        cat <<'USAGE'
      Usage: xwiki [--help|--version|start]

        (no command) or `start`
            run Apache Tomcat with the packaged XWiki WAR in the foreground,
            seeding the editable configuration from the packaged samples on
            first start and syncing it into the deployed webapp before launch
        --help
            show this help and exit (creates no state)
        --version
            print the packaged XWiki and Tomcat versions and exit
            (creates no state)

      XWiki requires an external PostgreSQL database. Create the database
      and role first, then export DB_PASSWORD (and DB_HOST, DB_PORT,
      DB_DATABASE, DB_USER when they differ from 127.0.0.1, 5432, xwiki,
      xwiki). For the brew-managed service, put DB_PASSWORD etc. in the
      mode-0600 per-service env file described by `brew info xwiki`.
      The launcher binds Tomcat to XWIKI_HOST:XWIKI_PORT (default
      127.0.0.1:18121; upstream Tomcat default 0.0.0.0:8080) and stores
      Tomcat base, the deployed webapp, permanent data and editable
      config under XWIKI_VAR (default: the packaged var/xwiki).
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          xwiki_usage
          exit 0
          ;;
        --version)
          printf 'xwiki %s (XWiki %s, Apache Tomcat %s)\n' "$XWIKI_VERSION" "$XWIKI_VERSION" "$XWIKI_TOMCAT_VERSION"
          exit 0
          ;;
        "")
          ;;
        start)
          shift
          ;;
        *)
          printf 'xwiki: error: unknown command: %s (try --help)\n' "$1" >&2
          exit 2
          ;;
      esac

      if [[ $# -gt 0 ]]; then
        printf 'xwiki: error: unexpected argument: %s\n' "$1" >&2
        exit 2
      fi

      # Resolve Java (upstream's image runs the XWiki 18 WAR on Java 25).
      _java="$XWIKI_JAVA"
      if [[ "$_java" != */* ]]; then
        _java="$(command -v "$_java" 2>/dev/null || true)"
      fi
      if [[ -z "$_java" || ! -x "$_java" ]]; then
        printf 'xwiki: error: Java runtime not found (%s); install Java 25 (for example brew install openjdk@25) or set XWIKI_JAVA.\n' "$XWIKI_JAVA" >&2
        exit 1
      fi
      XWIKI_JAVA="$_java"
      unset _java

      # Validate XWIKI_VAR: absolute, normalized and never a system root.
      if [[ "$XWIKI_VAR" != /* ]]; then
        printf 'xwiki: error: XWIKI_VAR must be an absolute path; got %s.\n' "$XWIKI_VAR" >&2
        exit 1
      fi
      while [[ "$XWIKI_VAR" == */ && "$XWIKI_VAR" != "/" ]]; do
        XWIKI_VAR="${XWIKI_VAR%/}"
      done
      case "$XWIKI_VAR" in
        //* | */../* | */./* | */.. | */. | /)
          printf 'xwiki: error: refusing unsafe XWIKI_VAR path: %s\n' "$XWIKI_VAR" >&2
          exit 1
          ;;
        *)
          ;;
      esac
      case "$XWIKI_VAR" in
        /|/bin|/boot|/dev|/etc|/home|/lib|/lib64|/opt|/proc|/root|/run|/sbin|/sys|/tmp|/usr|/var|"${HOME:-/nonexistent}")
          printf 'xwiki: error: refusing unsafe XWIKI_VAR path: %s\n' "$XWIKI_VAR" >&2
          exit 1
          ;;
        *)
          ;;
      esac

      # Validate the HTTP bind and database settings before creating any
      # state. Only safe characters reach server.xml and hibernate.cfg.xml.
      XWIKI_HOST="${XWIKI_HOST:-127.0.0.1}"
      XWIKI_PORT="${XWIKI_PORT:-18121}"
      DB_HOST="${DB_HOST:-127.0.0.1}"
      DB_PORT="${DB_PORT:-5432}"
      DB_DATABASE="${DB_DATABASE:-xwiki}"
      DB_USER="${DB_USER:-xwiki}"
      JDBC_PARAMS="${JDBC_PARAMS-?}"

      case "$XWIKI_HOST" in
        '' | *[!A-Za-z0-9.:-]*)
          printf 'xwiki: error: invalid XWIKI_HOST value: %s (expected an IPv4 address, localhost, ::1, or 0.0.0.0)\n' "$XWIKI_HOST" >&2
          exit 1
          ;;
        *)
          ;;
      esac
      case "$XWIKI_PORT" in
        '' | *[!0-9]*)
          printf 'xwiki: error: invalid XWIKI_PORT value: %s\n' "$XWIKI_PORT" >&2
          exit 1
          ;;
        *)
          ;;
      esac
      if ((10#$XWIKI_PORT < 1 || 10#$XWIKI_PORT > 65535)); then
        printf 'xwiki: error: XWIKI_PORT out of range (1-65535): %s\n' "$XWIKI_PORT" >&2
        exit 1
      fi
      XWIKI_PORT=$((10#$XWIKI_PORT))
      case "$DB_HOST" in
        '' | *[!A-Za-z0-9.:-]*)
          printf 'xwiki: error: invalid DB_HOST value: %s\n' "$DB_HOST" >&2
          exit 1
          ;;
        *)
          ;;
      esac
      case "$DB_PORT" in
        '' | *[!0-9]*)
          printf 'xwiki: error: invalid DB_PORT value: %s\n' "$DB_PORT" >&2
          exit 1
          ;;
        *)
          ;;
      esac
      if ((10#$DB_PORT < 1 || 10#$DB_PORT > 65535)); then
        printf 'xwiki: error: DB_PORT out of range (1-65535): %s\n' "$DB_PORT" >&2
        exit 1
      fi
      DB_PORT=$((10#$DB_PORT))
      case "$DB_DATABASE" in
        '' | *[!A-Za-z0-9_.-]*)
          printf 'xwiki: error: invalid DB_DATABASE value: %s\n' "$DB_DATABASE" >&2
          exit 1
          ;;
        *)
          ;;
      esac
      case "$DB_USER" in
        '' | *[!A-Za-z0-9_.-]*)
          printf 'xwiki: error: invalid DB_USER value: %s\n' "$DB_USER" >&2
          exit 1
          ;;
        *)
          ;;
      esac
      case "$JDBC_PARAMS" in
        *[!A-Za-z0-9=_?.\&%-]*)
          printf 'xwiki: error: invalid JDBC_PARAMS value: %s\n' "$JDBC_PARAMS" >&2
          exit 1
          ;;
        *)
          ;;
      esac
      if [[ -z "${DB_PASSWORD:-}" ]]; then
        printf 'xwiki: error: DB_PASSWORD is not set; create the external PostgreSQL database and role, supply DB_PASSWORD (for the brew service, in the mode-0600 services/xwiki.env file; see `brew info xwiki` caveats), and retry.\n' >&2
        exit 1
      fi
      case "$DB_PASSWORD" in
        *$'\n'* | *$'\r'*)
          printf 'xwiki: error: DB_PASSWORD must not contain newlines.\n' >&2
          exit 1
          ;;
        *)
          ;;
      esac

      XWIKI_TOMCAT_HOME="$XWIKI_ROOT/libexec/tomcat"
      XWIKI_WEBAPP_SRC="$XWIKI_ROOT/libexec/xwiki/webapps/ROOT"
      XWIKI_SAMPLE_DIR="$XWIKI_ROOT/share/xwiki"
      if [[ ! -x "$XWIKI_TOMCAT_HOME/bin/catalina.sh" ]]; then
        printf 'xwiki: error: packaged Tomcat not found at %s.\n' "$XWIKI_TOMCAT_HOME" >&2
        exit 1
      fi
      if [[ ! -d "$XWIKI_WEBAPP_SRC" ]]; then
        printf 'xwiki: error: packaged XWiki webapp not found at %s.\n' "$XWIKI_WEBAPP_SRC" >&2
        exit 1
      fi
      if [[ ! -f "$XWIKI_SAMPLE_DIR/hibernate.cfg.xml" ]]; then
        printf 'xwiki: error: packaged configuration sample not found at %s.\n' "$XWIKI_SAMPLE_DIR/hibernate.cfg.xml" >&2
        exit 1
      fi

      xwiki_xml_escape() {
        printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
      }

      xwiki_sed_escape() {
        printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/|/\\|/g' -e 's/&/\\&/g'
      }

      XWIKI_TOMCAT_BASE="$XWIKI_VAR/tomcat"
      XWIKI_DATA="$XWIKI_VAR/data"
      XWIKI_WEBAPP="$XWIKI_TOMCAT_BASE/webapps/ROOT"

      mkdir -p -- "$XWIKI_VAR" "$XWIKI_TOMCAT_BASE" "$XWIKI_DATA/logs" "$XWIKI_DATA/tmp"
      chmod 700 "$XWIKI_VAR" "$XWIKI_TOMCAT_BASE" "$XWIKI_DATA"

      # Deploy the packaged webapp once per package version. Config files
      # live outside the copy under $XWIKI_DATA and are synced in below,
      # so an upgrade refreshes the application while preserving edits.
      _webapp_marker="$XWIKI_TOMCAT_BASE/.xwiki-webapp-version"
      _current_marker="$(cat -- "$_webapp_marker" 2>/dev/null || true)"
      if [[ "$_current_marker" != "$XWIKI_VERSION" || ! -d "$XWIKI_WEBAPP" ]]; then
        mkdir -p -- "$XWIKI_TOMCAT_BASE/webapps"
        rm -rf -- "$XWIKI_WEBAPP"
        cp -a -- "$XWIKI_WEBAPP_SRC" "$XWIKI_WEBAPP"
        printf '%s\n' "$XWIKI_VERSION" >"$_webapp_marker"
      fi

      # Seed Tomcat's immutable conf files from CATALINA_HOME once.
      if [[ ! -f "$XWIKI_TOMCAT_BASE/conf/web.xml" ]]; then
        mkdir -p -- "$XWIKI_TOMCAT_BASE/conf"
        cp -a -- "$XWIKI_TOMCAT_HOME/conf/." "$XWIKI_TOMCAT_BASE/conf/"
      fi

      # Seed the editable configs once (mode 0600, never overwritten once
      # present). hibernate.cfg.xml is rendered from the packaged sample
      # with the validated PostgreSQL connection values.
      if [[ ! -f "$XWIKI_DATA/hibernate.cfg.xml" ]]; then
        _jdbc_hostport="$DB_HOST:$DB_PORT"
        _jdbc_url="jdbc:postgresql://${_jdbc_hostport}/${DB_DATABASE}${JDBC_PARAMS}"
        _esc_url="$(xwiki_sed_escape "$(xwiki_xml_escape "$_jdbc_url")")"
        _esc_user="$(xwiki_sed_escape "$(xwiki_xml_escape "$DB_USER")")"
        _esc_pass="$(xwiki_sed_escape "$(xwiki_xml_escape "$DB_PASSWORD")")"
        (
          umask 077
          sed \
            -e "s|@XWIKI_JDBC_URL@|${_esc_url}|g" \
            -e "s|@XWIKI_DB_USER@|${_esc_user}|g" \
            -e "s|@XWIKI_DB_PASSWORD@|${_esc_pass}|g" \
            "$XWIKI_SAMPLE_DIR/hibernate.cfg.xml" >"$XWIKI_DATA/hibernate.cfg.xml"
        )
        unset _jdbc_hostport _jdbc_url _esc_url _esc_user _esc_pass
      fi
      chmod 600 "$XWIKI_DATA/hibernate.cfg.xml"

      if [[ ! -f "$XWIKI_DATA/xwiki.properties" ]]; then
        _data_esc="$(xwiki_sed_escape "$XWIKI_DATA")"
        (
          umask 077
          sed -e "s|^# environment\\.permanentDirectory = .*|environment.permanentDirectory = ${_data_esc}|" \
            "$XWIKI_WEBAPP_SRC/WEB-INF/xwiki.properties" >"$XWIKI_DATA/.xwiki.properties.tmp.$$"
          mv -f -- "$XWIKI_DATA/.xwiki.properties.tmp.$$" "$XWIKI_DATA/xwiki.properties"
        )
        unset _data_esc
      fi
      chmod 600 "$XWIKI_DATA/xwiki.properties"

      if [[ ! -f "$XWIKI_DATA/xwiki.cfg" ]]; then
        (
          umask 077
          cp -- "$XWIKI_WEBAPP_SRC/WEB-INF/xwiki.cfg" "$XWIKI_DATA/xwiki.cfg"
        )
      fi
      chmod 600 "$XWIKI_DATA/xwiki.cfg"

      # Emit the Tomcat server configuration for the validated bind. The
      # shutdown port is disabled (-1): systemd/brew signals stop Tomcat.
      cat >"$XWIKI_TOMCAT_BASE/conf/server.xml" <<EOF
      <?xml version="1.0" encoding="UTF-8"?>
      <Server port="-1" shutdown="SHUTDOWN">
        <Listener className="org.apache.catalina.startup.VersionLoggerListener" />
        <Listener className="org.apache.catalina.core.JreMemoryLeakPreventionListener" />
        <Listener className="org.apache.catalina.core.ThreadLocalLeakPreventionListener" />
        <Service name="Catalina">
          <Connector port="${XWIKI_PORT}" address="${XWIKI_HOST}" protocol="HTTP/1.1"
                     connectionTimeout="20000" redirectPort="8443"
                     maxParameterCount="1000" URIEncoding="UTF-8" />
          <Engine name="Catalina" defaultHost="localhost">
            <Host name="localhost" appBase="webapps"
                  unpackWARs="false" autoDeploy="false" />
          </Engine>
        </Service>
      </Server>
      EOF

      # Sync the stable editable configs into the deployed webapp before
      # every start (upstream's restoreConfigurationFile behavior).
      for _cfg in hibernate.cfg.xml xwiki.cfg xwiki.properties; do
        if [[ ! -f "$XWIKI_DATA/$_cfg" ]]; then
          printf 'xwiki: error: configuration file missing: %s\n' "$XWIKI_DATA/$_cfg" >&2
          exit 1
        fi
        (umask 077; cp -- "$XWIKI_DATA/$_cfg" "$XWIKI_WEBAPP/WEB-INF/$_cfg")
      done
      unset _cfg

      # Empty the permanent temporary directory on every start (XWiki's
      # Solr/other libraries write java.io.tmpdir there) and keep logs dir.
      rm -rf -- "$XWIKI_DATA/tmp"
      mkdir -p -- "$XWIKI_DATA/tmp" "$XWIKI_DATA/logs"

      XWIKI_JAVA_HOME="$(dirname -- "$(dirname -- "$(readlink -f -- "$XWIKI_JAVA")")")"
      export JRE_HOME="$XWIKI_JAVA_HOME"
      export JAVA_HOME="$XWIKI_JAVA_HOME"
      export CATALINA_HOME="$XWIKI_TOMCAT_HOME"
      export CATALINA_BASE="$XWIKI_TOMCAT_BASE"
      export CATALINA_TMPDIR="$XWIKI_DATA/tmp"
      export JAVA_OPTS="${JAVA_OPTS:--Xmx1024m -Dorg.apache.tomcat.util.buf.UDecoder.ALLOW_ENCODED_SLASH=true -Dorg.apache.catalina.connector.CoyoteAdapter.ALLOW_BACKSLASH=true -Djava.security.egd=file:/dev/./urandom -Djava.awt.headless=true}"
      unset XWIKI_JAVA_HOME

      cd -- "$XWIKI_TOMCAT_BASE"
      exec "$CATALINA_HOME/bin/catalina.sh" run
    EOS
    (bin/"xwiki").chmod 0755
    inreplace bin/"xwiki", "__VERSION__", version.to_s
    inreplace bin/"xwiki", "__TOMCAT_VERSION__", "10.1.63"
    inreplace bin/"xwiki", "__JAVA__", (formula_opt_bin("openjdk@25")/"java").to_s
    inreplace bin/"xwiki", "__VAR__", (var/"xwiki").to_s

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "java",
      tomcat:  "10.1.63",
      webapp:  "XWiki WAR 18.10.1 (PostgreSQL JDBC 42.7.15)",
    )
  end

  # Create the state root on install/bottle pour; the launcher populates
  # its subdirectories and seeds configs on first start.
  post_install_steps do
    mkdir_p "xwiki", base: :var
  end

  def caveats
    <<~EOS
      XWiki (#{version}) is a Java wiki platform. This formula stages
      upstream's pinned XWiki WAR (Maven distribution) pre-extracted
      under libexec/xwiki/webapps/ROOT, Apache Tomcat 10.1.63 under
      libexec/tomcat, and the PostgreSQL JDBC driver 42.7.15, and runs
      them on the openjdk@25 dependency (upstream's image uses Java 25;
      the wrapper at #{bin}/xwiki names the keg-only java explicitly and
      honours XWIKI_JAVA). Only the PostgreSQL JDBC driver is bundled:
      create an external PostgreSQL database and role before starting.

      PostgreSQL is required and external (no database server is
      bundled). Create the database and owner role first, for example:
        createuser --pwprompt xwiki
        createdb -O xwiki -E UTF8 xwiki
      The launcher requires DB_PASSWORD (it exits naming the variable
      and creates no state without it). DB_HOST defaults to 127.0.0.1,
      DB_PORT to 5432, DB_DATABASE to xwiki, DB_USER to xwiki; set any
      of them in the environment or in the service env file below.
      JDBC_PARAMS defaults to "?" and is appended to the JDBC URL.

      For the brew-managed service, supply the database settings through
      the per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+; it persists across upgrades).
      Never commit secrets to this formula's environment_variables.
      Resolve the config home the way brew does (XDG vars win over
      ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/xwiki.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add the database variables (one KEY=value line each, no quotes):
        DB_HOST=127.0.0.1
        DB_PORT=5432
        DB_DATABASE=xwiki
        DB_USER=xwiki
        DB_PASSWORD=<your database role password>
      Then start the non-sudo user service:
        brew services start heretek-ai/tap/xwiki
      WARNING (Linux): mode 600 is only the condition for Homebrew to
      accept the env file; it does not keep the password confidential
      under `brew services`, because Homebrew merges the file's values
      into the generated systemd unit (mode 0644). On a multi-user host,
      do not use the brew service with a real secret; run `xwiki`
      directly with DB_PASSWORD exported in your shell instead. On
      Homebrew < 6.0.15 the env file is ignored: upgrade Homebrew or run
      `xwiki` directly.

      State and editable configuration live under #{var}/xwiki (the
      launcher's XWIKI_VAR; override it to an absolute path to store
      elsewhere). The first start deploys the webapp into
      #{var}/xwiki/tomcat/webapps/ROOT and seeds:
        #{var}/xwiki/data/hibernate.cfg.xml   (XML-escaped DB connection)
        #{var}/xwiki/data/xwiki.properties    (permanent directory set to
                                               #{var}/xwiki/data)
        #{var}/xwiki/data/xwiki.cfg
      Those files are mode 0600, survive upgrades, and are copied into
      the deployed webapp before every start. Edit them in #{var}/xwiki/data
      (not the webapp copy) and restart with `brew services restart xwiki`.
      The permanent data directory (attachments, extension repository,
      search index, logs and other state) is #{var}/xwiki/data; back up
      that whole directory together with the PostgreSQL database.
      On package upgrades the webapp is refreshed while the data
      directory and edited config files are preserved.

      First start opens the XWiki Distribution Wizard in the browser:
      follow it to create the admin user and initial wiki. No default
      application credentials are seeded. Tomcat also initializes the
      database schema on the first request, which can take a while.

      Port/bind: the brew service binds 127.0.0.1:18121 (the tap port;
      upstream Tomcat defaults to 0.0.0.0:8080). Change XWIKI_HOST and
      XWIKI_PORT in the service env file if needed. The connector speaks
      plain HTTP with no TLS listener configured; front it with your own
      TLS reverse proxy for non-loopback use.

      LibreOffice is not bundled (upstream's Docker image installs it
      for JODConverter office-document import/export). Text/wiki
      features work without it; office-document conversion requires a
      separately managed LibreOffice installation and XWiki configuration.
      Logs go to #{var}/log/xwiki.log via the brew service (and the
      console appender); XWiki/Tomcat logs are captured there.

      The standalone package (pkg/packages.json) ships the same
      pre-extracted WAR, Tomcat, JDBC driver and launcher with the java
      default relocated to `java` on PATH and the var root defaulting to
      <package>/var/xwiki (set XWIKI_VAR to keep state outside the
      versioned keg): the host must provide Java 25 (for example Debian
      13 openjdk-25-jre-headless) and an external PostgreSQL instance.

      Licence: LGPL-2.1-or-later (XWiki Platform; bundled third-party
      libraries carry their own licences in META-INF/NOTICE and
      WEB-INF/lib).
    EOS
  end

  service do
    run [opt_bin/"xwiki"]
    keep_alive true
    working_dir var
    environment_variables PATH:       std_service_path_env,
                          XWIKI_VAR:  var/"xwiki",
                          XWIKI_HOST: "127.0.0.1",
                          XWIKI_PORT: "18121"
    log_path var/"log/xwiki.log"
    error_log_path var/"log/xwiki.log"
  end

  test do
    assert_predicate bin/"xwiki", :executable?
    assert_path_exists pkgshare/"hibernate.cfg.xml"
    assert_path_exists pkgshare/"build-manifest.json"
    assert_path_exists libexec/"tomcat/bin/catalina.sh"
    assert_predicate libexec/"tomcat/bin/catalina.sh", :executable?
    assert_path_exists libexec/"xwiki/webapps/ROOT/WEB-INF/hibernate.cfg.xml"
    assert_path_exists libexec/"xwiki/webapps/ROOT/WEB-INF/lib/postgresql-42.7.15.jar"
    refute_path_exists libexec/"tomcat/webapps"

    version_out = shell_output("#{bin}/xwiki --version")
    assert_match(/^xwiki #{version} \(XWiki #{version}, Apache Tomcat 10\.1\.63\)$/, version_out)
    help_out = shell_output("#{bin}/xwiki --help")
    assert_match(/Usage: xwiki/, help_out)

    # Read-only commands and missing-credential preflight create no state.
    env = "XWIKI_VAR=#{testpath}/var"
    refute_path_exists testpath/"var"
    help_only = shell_output("#{env} #{bin}/xwiki --help")
    assert_match(/Usage: xwiki/, help_only)
    version_only = shell_output("#{env} #{bin}/xwiki --version")
    assert_match(/^xwiki #{version}/, version_only)
    refute_path_exists testpath/"var"
    failure = shell_output("#{env} #{bin}/xwiki 2>&1", 1)
    assert_match(/DB_PASSWORD is not set/, failure)
    refute_path_exists testpath/"var"
    failure = shell_output("#{env} DB_PASSWORD=test XWIKI_HOST='bad host' #{bin}/xwiki 2>&1", 1)
    assert_match(/XWIKI_HOST/, failure)
    refute_path_exists testpath/"var"
    failure = shell_output("#{env} DB_PASSWORD=test XWIKI_PORT=99999 #{bin}/xwiki 2>&1", 1)
    assert_match(/XWIKI_PORT out of range/, failure)
    refute_path_exists testpath/"var"

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "10.1.63", manifest["tomcat"]
  end
end
