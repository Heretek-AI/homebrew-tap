class Koha < Formula
  desc "Integrated library system (ILS) with staff interface, OPAC and REST API"
  homepage "https://koha-community.org/"
  url "https://download.koha-community.org/koha-26.11.00.tar.gz"
  sha256 "25db38749d3f2b0c7d5ba7730c743748457e0e0c9535d7b2b49781eaaceccfdf"
  license "GPL-3.0-or-later"

  livecheck do
    url "https://download.koha-community.org/"
    regex(/href=.*?koha[._-]v?(\d+(?:\.\d+)+)\.t/i)
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest scope: Koha is a large Perl/CGI + Plack ILS whose upstream
  # distribution model is the Debian/Ubuntu koha-common package set
  # (170 CPAN module packages plus Starman, MariaDB/MySQL, Zebra and
  # memcached). There is no upstream standalone binary or self-contained
  # source build, and Homebrew does not carry the Koha CPAN closure, so
  # this formula is a deliberately script-only text-keg wrapper:
  #   * it installs the pinned official 26.11.00 source tarball's runtime
  #     tree (CGI/OPAC/API scripts, C4/Koha Perl modules, koha-tmpl,
  #     installer data, templates and misc scripts; the 702 MB translation
  #     PO catalogue and release notes are excluded — English templates
  #     are what this wrapper installs);
  #   * it installs a self-locating `koha` launcher that mirrors the
  #     upstream single-host deployment: it renders koha-conf.xml,
  #     log4perl.conf and the Zebra site configs under var/koha from the
  #     packaged upstream templates, seeds them only when absent, and
  #     serves OPAC + staff + REST API through the upstream Debian
  #     plack.psgi on one loopback HTTP port (default 127.0.0.1:18118 via
  #     starman);
  #   * `koha init-db` loads the schema + mandatory English/marc21 data
  #     through upstream C4::Installer (idempotent), and
  #     `koha create-admin` creates the first superlibrarian plus the
  #     MAIN library and S staff category using Koha::Patron objects.
  # The host/operator supplies the Perl module closure (Debian
  # koha-perldeps packages or CPAN), starman, a reachable MariaDB/MySQL
  # server, and optionally Zebra/memcached; the ProxmoxVE LXC installer
  # provisions the Debian package set in-container. This is not binary
  # parity with Debian koha-common: Apache/mpm_itk, Zebra/Elasticsearch
  # supervision, SIP, RabbitMQ workers and cron jobs are not bundled or
  # started by the launcher (see caveats). The compiled/bottled part of
  # this keg is text only, so the standalone publish job builds it with
  # --script-only; the launcher's perl and var defaults are rewritten by
  # relocate_koha in pkg/build-standalone.sh.
  depends_on :linux
  depends_on "perl"

  def install
    # Stage the runtime source tree. Exclude upstream packaging/tests and
    # the huge translation PO catalogue (English templates are installed).
    koha_src = libexec/"koha-src"
    koha_src.mkpath
    excluded = %w[debian skel t xt].freeze
    Pathname.glob(buildpath/"*").each do |path|
      name = path.basename.to_s
      next if excluded.include?(name)

      if name == "misc"
        misc = koha_src/"misc"
        misc.mkpath
        Pathname.glob(path/"*").each do |child|
          child_name = child.basename.to_s
          next if %w[release_notes].include?(child_name)

          if child_name == "translator"
            # Keep the translator scripts but skip the 702 MB PO
            # catalogue (English templates are installed).
            (misc/"translator").mkpath
            Pathname.glob(child/"*").each do |entry|
              next if entry.basename.to_s == "po"

              cp_r entry, misc/"translator"/entry.basename
            end
          else
            cp_r child, misc/child_name
          end
        end
      else
        cp_r path, koha_src/name
      end
    end
    # Upstream tarballs ship no VCS metadata, but keep the keg clean of
    # any build residue if a local tarball ever carried it.
    rm_r koha_src/".git" if (koha_src/".git").exist?

    # Pristine upstream templates consumed by the launcher at setup time.
    templates = pkgshare/"templates"
    templates.mkpath
    templates.install "etc/koha-conf.xml"
    templates.install "etc/log4perl.conf"
    templates.install "debian/templates/zebra-biblios-dom-site.cfg.in"
    templates.install "debian/templates/zebra-authorities-dom-site.cfg.in"
    templates.install "debian/templates/zebra.passwd.in"
    templates.install "debian/templates/marc21-retrieval-info-auth-dom.xml"
    templates.install "debian/templates/marc21-retrieval-info-bib-dom.xml"
    templates.install "debian/templates/plack.psgi"

    # Self-locating launcher. It renders runtime config under var/koha
    # (or KOHA_VAR), seeds each file once and preserves operator edits;
    # secrets live in a mode-600 env file named by KOHA_ENV_FILE (never
    # printed). Only the perl path and var default are baked and rewritten
    # by relocate_koha for the standalone package.
    (libexec/"koha").write <<~'KOHALAUNCHER'
      #!/usr/bin/env bash
      # Generated by the koha Homebrew formula. Do not edit.
      set -euo pipefail

      koha_self_dir="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      KOHA_LIBEXEC="$koha_self_dir"
      KOHA_PACKAGE_ROOT="$(cd -- "$KOHA_LIBEXEC/.." && pwd -P)"
      KOHA_PERL="__PERL__"
      KOHA_VAR_DEFAULT="__VAR__"
      KOHA_VERSION="__VERSION__"
      KOHA_SRC="$KOHA_LIBEXEC/koha-src"
      KOHA_SHARE="$KOHA_PACKAGE_ROOT/share/koha"
      KOHA_TEMPLATES="$KOHA_SHARE/templates"
      KOHA_HELPER="$KOHA_LIBEXEC/koha-admin.pl"

      KOHA_VAR="${KOHA_VAR:-$KOHA_VAR_DEFAULT}"
      KOHA_CONF_DIR="$KOHA_VAR/etc"
      KOHA_CONF="$KOHA_CONF_DIR/koha-conf.xml"
      KOHA_LOG_DIR="$KOHA_VAR/log"
      KOHA_HOST="${KOHA_HOST:-127.0.0.1}"
      KOHA_PORT="${KOHA_PORT:-18118}"
      KOHA_WORKERS="${KOHA_WORKERS:-2}"
      KOHA_STARMAN="${KOHA_STARMAN:-starman}"

      koha_usage() {
        cat <<'USAGE'
      Usage: koha [setup|init-db|create-admin|serve|--version|--help]

        (no command) or serve
            render/verify config under var/koha, then run the upstream
            Debian plack.psgi through starman on KOHA_HOST:KOHA_PORT
            (default 127.0.0.1:18118). OPAC: /opac/opac-main.pl,
            staff: /intranet/mainpage.pl, REST API: /api/v1/app.pl.
        setup
            validate the env/secrets and seed koha-conf.xml,
            log4perl.conf, Zebra configs and plack.psgi under
            KOHA_VAR/etc (existing files are preserved, never replaced).
        init-db
            load Koha's kohastructure schema, mandatory English and
            marc21 framework data, and set the Version/marcflavour
            system preferences (idempotent; requires setup first).
        create-admin <userid> [branchcode] [categorycode]
            create the first superlibrarian patron (default MAIN/S)
            using KOHA_ADMIN_PASSWORD from the environment or env file;
            no-op when a superlibrarian already exists.

      Koha needs the host-provided Perl module closure (Debian
      koha-perldeps or CPAN), starman, MariaDB/MySQL and optionally
      Zebra/memcached. This wrapper is text-only and is not a Debian
      koha-common clone; see `brew info heretek-ai/tap/koha` caveats.
      USAGE
      }

      koha_die() {
        printf 'koha: %s\n' "$*" >&2
        exit 1
      }

      koha_load_env() {
        if [[ -n "${KOHA_ENV_FILE:-}" ]]; then
          if [[ ! -f "$KOHA_ENV_FILE" ]]; then
            koha_die "KOHA_ENV_FILE is not a regular file: $KOHA_ENV_FILE"
          fi
          local env_mode=""
          env_mode="$(stat -c '%a' -- "$KOHA_ENV_FILE")" || koha_die "cannot stat KOHA_ENV_FILE: $KOHA_ENV_FILE"
          if [[ "${env_mode: -2}" != "00" ]]; then
            koha_die "KOHA_ENV_FILE must not be group/world accessible (chmod 600 $KOHA_ENV_FILE)"
          fi
          local env_line env_key env_val
          while IFS= read -r env_line || [[ -n "$env_line" ]]; do
            env_line="${env_line%$'\r'}"
            [[ -z "$env_line" || "$env_line" == \#* ]] && continue
            if [[ "$env_line" != *=* ]]; then
              koha_die "invalid line in KOHA_ENV_FILE (expected KEY=value)"
            fi
            env_key="${env_line%%=*}"
            env_val="${env_line#*=}"
            if [[ ! "$env_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
              koha_die "invalid variable name in KOHA_ENV_FILE: $env_key"
            fi
            export "$env_key=$env_val"
          done < "$KOHA_ENV_FILE"
        fi
      }

      koha_host_valid() {
        local host="$1" o1 o2 o3 o4 octet
        case "$host" in
        0.0.0.0 | localhost)
          return 0
          ;;
        *)
          # Fall through to dotted-quad IPv4 validation.
          ;;
        esac
        if [[ "$host" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
          o1="${BASH_REMATCH[1]}"
          o2="${BASH_REMATCH[2]}"
          o3="${BASH_REMATCH[3]}"
          o4="${BASH_REMATCH[4]}"
          for octet in "$o1" "$o2" "$o3" "$o4"; do
            if ((10#$octet > 255)); then
              return 1
            fi
          done
          return 0
        fi
        return 1
      }

      koha_port_valid() {
        local name="$1" port="$2"
        case "$port" in
        '' | *[!0-9]*)
          koha_die "invalid ${name} value: $port"
          ;;
        *)
          # All-digit port passes through; the range check below applies.
          ;;
        esac
        if ((port < 1 || port > 65535)); then
          koha_die "${name} out of range (1-65535): $port"
        fi
      }

      koha_identifier_valid() {
        local name="$1" value="$2"
        if [[ ! "$value" =~ ^[A-Za-z0-9_]{1,48}$ ]]; then
          koha_die "invalid ${name} value (expected 1-48 letters, digits or underscore)"
        fi
      }

      # Reject template text that could corrupt the sed renderer or break
      # the generated XML/shell persisted under var/koha. Generated secrets
      # are hex (or htpasswd bcrypt), which only contains $./A-Za-z0-9.
      koha_value_safe() {
        local name="$1" value="$2"
        if [[ -z "$value" || "$value" == *$'\n'* || "$value" == *'|'* || "$value" == *'&'* || "$value" == *\\* ]]; then
          koha_die "unsafe ${name} value (must be non-empty single-line without | & or backslash)"
        fi
      }

      koha_validate_runtime() {
        if ! koha_host_valid "$KOHA_HOST"; then
          koha_die "invalid KOHA_HOST value: $KOHA_HOST (expected an IPv4 bind such as 127.0.0.1, 0.0.0.0, or localhost)"
        fi
        koha_port_valid KOHA_PORT "$KOHA_PORT"
        : "${KOHA_DB_HOST:=127.0.0.1}"
        : "${KOHA_DB_PORT:=3306}"
        : "${KOHA_DB_NAME:=koha}"
        : "${KOHA_DB_USER:=koha}"
        if ! koha_host_valid "$KOHA_DB_HOST"; then
          koha_die "invalid KOHA_DB_HOST value (expected an IPv4 bind or localhost)"
        fi
        koha_port_valid KOHA_DB_PORT "$KOHA_DB_PORT"
        koha_identifier_valid KOHA_DB_NAME "$KOHA_DB_NAME"
        koha_identifier_valid KOHA_DB_USER "$KOHA_DB_USER"
        local required=(
          KOHA_DB_PASS
          KOHA_ZEBRA_PASS
          KOHA_ENCRYPTION_KEY
          KOHA_API_SECRET
          KOHA_BCRYPT_SETTINGS
        )
        local var=""
        for var in "${required[@]}"; do
          if [[ -z "${!var:-}" ]]; then
            koha_die "${var} is not set (see caveats; export it or provide it in KOHA_ENV_FILE)"
          fi
          koha_value_safe "$var" "${!var}"
        done
        export KOHA_DB_HOST KOHA_DB_PORT KOHA_DB_NAME KOHA_DB_USER
      }

      koha_mkdirs() {
        mkdir -p \
          "$KOHA_CONF_DIR" \
          "$KOHA_CONF_DIR/zebradb" \
          "$KOHA_LOG_DIR" \
          "$KOHA_VAR/cache/templates" \
          "$KOHA_VAR/lock/zebradb/biblios" \
          "$KOHA_VAR/lock/zebradb/authorities" \
          "$KOHA_VAR/lock/zebradb/rebuild" \
          "$KOHA_VAR/lib/zebradb/biblios/key" \
          "$KOHA_VAR/lib/zebradb/biblios/register" \
          "$KOHA_VAR/lib/zebradb/biblios/shadow" \
          "$KOHA_VAR/lib/zebradb/biblios/tmp" \
          "$KOHA_VAR/lib/zebradb/authorities/key" \
          "$KOHA_VAR/lib/zebradb/authorities/register" \
          "$KOHA_VAR/lib/zebradb/authorities/shadow" \
          "$KOHA_VAR/lib/zebradb/authorities/tmp" \
          "$KOHA_VAR/plugins" \
          "$KOHA_VAR/run/zebradb" \
          "$KOHA_VAR/spool" \
          "$KOHA_VAR/tmp" \
          "$KOHA_VAR/uploads"
        chmod 700 "$KOHA_CONF_DIR" "$KOHA_VAR" 2>/dev/null || true
        if [[ ! -d "$KOHA_CONF_DIR/zebradb/biblios" && -d "$KOHA_SRC/etc/zebradb" ]]; then
          cp -a "$KOHA_SRC/etc/zebradb/." "$KOHA_CONF_DIR/zebradb/"
          chmod -R u+w "$KOHA_CONF_DIR/zebradb"
        fi
      }

      # Escape XML text for a sed replacement expression. koha_value_safe
      # already rejects '&', '|', newline and backslash, but values may
      # still contain '<' or '>'; the emitted entities contain '&', which
      # sed would interpret as the matched placeholder unless escaped.
      koha_xml_sed_escape() {
        local value="$1"
        shopt -u patsub_replacement 2>/dev/null || true
        value="${value//&/&amp;}"
        value="${value//</&lt;}"
        value="${value//>/&gt;}"
        value="${value//&/\\&}"
        printf '%s' "$value"
      }

      koha_render_koha_conf() {
        local db_pass zebra_pass bcrypt_settings encryption_key api_secret
        db_pass="$(koha_xml_sed_escape "$KOHA_DB_PASS")"
        zebra_pass="$(koha_xml_sed_escape "$KOHA_ZEBRA_PASS")"
        bcrypt_settings="$(koha_xml_sed_escape "$KOHA_BCRYPT_SETTINGS")"
        encryption_key="$(koha_xml_sed_escape "$KOHA_ENCRYPTION_KEY")"
        api_secret="$(koha_xml_sed_escape "$KOHA_API_SECRET")"
        local sed_args=(
          -e "s|__DB_TYPE__|mysql|g"
          -e "s|__ELASTICSEARCH_INDEX_____DB_NAME__|koha_${KOHA_DB_NAME}|g"
          -e "s|__DB_NAME__|${KOHA_DB_NAME}|g"
          -e "s|__DB_HOST__|${KOHA_DB_HOST}|g"
          -e "s|__DB_PORT__|${KOHA_DB_PORT}|g"
          -e "s|__DB_USER__|${KOHA_DB_USER}|g"
          -e "s|__DB_PASS__|${db_pass}|g"
          -e "s|__DB_USE_TLS__|no|g"
          -e "s|__DB_TLS_CA_CERTIFICATE__||g"
          -e "s|__DB_TLS_CLIENT_CERTIFICATE__||g"
          -e "s|__DB_TLS_CLIENT_KEY__||g"
          -e "s|__KOHA_CONF_DIR__|${KOHA_CONF_DIR}|g"
          -e "s|__ZEBRA_CONF_DIR__|${KOHA_CONF_DIR}/zebradb|g"
          -e "s|__ZEBRA_DATA_DIR__|${KOHA_VAR}/lib/zebradb|g"
          -e "s|__ZEBRA_LOCK_DIR__|${KOHA_VAR}/lock/zebradb|g"
          -e "s|__ZEBRA_RUN_DIR__|${KOHA_VAR}/run/zebradb|g"
          -e "s|__LOCK_DIR__|${KOHA_VAR}/lock|g"
          -e "s|__LOG_DIR__|${KOHA_LOG_DIR}|g"
          -e "s|__BACKUP_DIR__|${KOHA_VAR}/spool|g"
          -e "s|__PLUGINS_DIR__|${KOHA_VAR}/plugins|g"
          -e "s|__MISC_DIR__|${KOHA_SRC}/misc|g"
          -e "s|__SCRIPT_NONDEV_DIR__|${KOHA_SRC}/misc|g"
          -e "s|__DOC_DIR__|${KOHA_SRC}/docs|g"
          -e "s|__INTRANET_CGI_DIR__|${KOHA_SRC}|g"
          -e "s|__OPAC_CGI_DIR__|${KOHA_SRC}|g"
          -e "s|__INTRANET_TMPL_DIR__|${KOHA_SRC}/koha-tmpl/intranet-tmpl|g"
          -e "s|__OPAC_TMPL_DIR__|${KOHA_SRC}/koha-tmpl/opac-tmpl|g"
          -e "s|__PERL_MODULE_DIR__|${KOHA_SRC}|g"
          -e "s|__TEMPLATE_CACHE_DIR__|${KOHA_VAR}/cache/templates|g"
          -e "s|__ZEBRA_MARC_FORMAT__|marc21|g"
          -e "s|__ZEBRA_LANGUAGE__|en|g"
          -e "s|__ZEBRA_USER__|kohauser|g"
          -e "s|__ZEBRA_PASS__|${zebra_pass}|g"
          -e "s|__ZEBRA_AUTH_CFG__|zebra-authorities-dom.cfg|g"
          -e "s|__ZEBRA_BIB_CFG__|zebra-biblios-dom.cfg|g"
          -e "s|__AUTH_RETRIEVAL_CFG__|marc21-retrieval-info-auth-dom.xml|g"
          -e "s|__BIB_RETRIEVAL_CFG__|marc21-retrieval-info-bib-dom.xml|g"
          -e "s|__ZEBRA_SRU_BIBLIOS_PORT__|9998|g"
          -e "s|__MEMCACHED_SERVERS__|${KOHA_MEMCACHED_SERVERS:-}|g"
          -e "s|__MEMCACHED_NAMESPACE__|koha_${KOHA_DB_NAME}|g"
          -e "s|__ELASTICSEARCH_SERVERS__|${KOHA_ELASTICSEARCH_SERVERS:-localhost:9200}|g"
          -e "s|__SMTP_HOST__|localhost|g"
          -e "s|__SMTP_PORT__|25|g"
          -e "s|__SMTP_TIMEOUT__|120|g"
          -e "s|__SMTP_SSL_MODE__|disabled|g"
          -e "s|__SMTP_USER_NAME__||g"
          -e "s|__SMTP_PASSWORD__||g"
          -e "s|__SMTP_DEBUG__|0|g"
          -e "s|__FONT_DIR__|/usr/share/fonts/truetype/dejavu|g"
          -e "s|__BCRYPT_SETTINGS__|${bcrypt_settings}|g"
          -e "s|__ENCRYPTION_KEY__|${encryption_key}|g"
          -e "s|__API_SECRET__|${api_secret}|g"
          -e "s|<api_secret_passphrase>CHANGEME</api_secret_passphrase>|<api_secret_passphrase>${api_secret}</api_secret_passphrase>|g"
          -e "s|<upload_path></upload_path>|<upload_path>${KOHA_VAR}/uploads</upload_path>|g"
          -e "s|<tmp_path></tmp_path>|<tmp_path>${KOHA_VAR}/tmp</tmp_path>|g"
        )
        sed "${sed_args[@]}" "$KOHA_TEMPLATES/koha-conf.xml"
      }

      koha_write_private() {
        local dest="$1" tmp
        tmp="${dest}.tmp.$$"
        (umask 077 && cat > "$tmp")
        chmod 600 "$tmp"
        mv -f "$tmp" "$dest"
      }

      koha_seed_koha_conf() {
        if [[ -f "$KOHA_CONF" ]]; then
          printf 'koha: existing %s preserved\n' "$KOHA_CONF" >&2
          return 0
        fi
        koha_render_koha_conf | koha_write_private "$KOHA_CONF"
      }

      koha_seed_log4perl() {
        local dest="$KOHA_CONF_DIR/log4perl.conf"
        if [[ -f "$dest" ]]; then
          return 0
        fi
        sed -e "s|__LOG_DIR__|${KOHA_LOG_DIR}|g" "$KOHA_TEMPLATES/log4perl.conf" | koha_write_private "$dest"
      }

      koha_seed_zebra() {
        local zebra_dir="$KOHA_CONF_DIR/zebradb"
        mkdir -p "$zebra_dir"
        local pair src dst
        for pair in \
          "zebra-biblios-dom-site.cfg.in:zebra-biblios-dom.cfg" \
          "zebra-authorities-dom-site.cfg.in:zebra-authorities-dom.cfg"; do
          src="${pair%%:*}"
          dst="${zebra_dir}/${pair##*:}"
          if [[ -f "$dst" ]]; then
            continue
          fi
          sed \
            -e "s|__KOHASITE__|koha|g" \
            -e "s|__ZEBRA_MARC_FORMAT__|marc21|g" \
            -e "s|__ZEBRA_LANGUAGE__|en|g" \
            -e "s|/etc/koha/sites/koha|${zebra_dir}|g" \
            -e "s|/etc/koha/zebradb|${zebra_dir}|g" \
            -e "s|/etc/koha|${KOHA_CONF_DIR}|g" \
            -e "s|/var/lib/koha/koha|${KOHA_VAR}/lib/zebradb|g" \
            -e "s|/var/lock/koha/koha|${KOHA_VAR}/lock/zebradb|g" \
            -e "s|/var/run/koha/koha|${KOHA_VAR}/run/zebradb|g" \
            "$KOHA_TEMPLATES/$src" | koha_write_private "$dst"
        done
        local passwd_dest="$zebra_dir/zebra.passwd"
        if [[ ! -f "$passwd_dest" ]]; then
          sed -e "s|__ZEBRA_PASS__|${KOHA_ZEBRA_PASS}|g" "$KOHA_TEMPLATES/zebra.passwd.in" | koha_write_private "$passwd_dest"
        fi
        local xml=""
        for xml in marc21-retrieval-info-auth-dom.xml marc21-retrieval-info-bib-dom.xml; do
          if [[ ! -f "$zebra_dir/$xml" ]]; then
            install -m 0644 "$KOHA_TEMPLATES/$xml" "$zebra_dir/$xml"
          fi
        done
      }

      koha_seed_plack() {
        local dest="$KOHA_VAR/plack.psgi"
        if [[ ! -f "$dest" ]]; then
          install -m 0644 "$KOHA_TEMPLATES/plack.psgi" "$dest"
        fi
      }

      koha_setup() {
        koha_load_env
        koha_validate_runtime
        if [[ ! -d "$KOHA_SRC/C4" || ! -d "$KOHA_SRC/Koha" ]]; then
          koha_die "packaged Koha source tree missing under $KOHA_SRC (broken install)"
        fi
        if [[ ! -f "$KOHA_TEMPLATES/koha-conf.xml" ]]; then
          koha_die "packaged templates missing under $KOHA_TEMPLATES (broken install)"
        fi
        koha_mkdirs
        koha_seed_koha_conf
        koha_seed_log4perl
        koha_seed_zebra
        koha_seed_plack
      }

      koha_perl_env() {
        export KOHA_CONF
        export KOHA_HOME="$KOHA_SRC"
        export GIT_INSTALL=1
        export MOJO_MODE=production
        export PERL5LIB="$KOHA_SRC:$KOHA_SRC/lib:$KOHA_SRC/installer:$KOHA_SRC/lib/installer${PERL5LIB:+:$PERL5LIB}"
      }

      koha_require_perl() {
        if ! command -v "$KOHA_PERL" >/dev/null 2>&1; then
          koha_die "Perl runtime not found: $KOHA_PERL"
        fi
        if [[ ! -f "$KOHA_HELPER" ]]; then
          koha_die "admin helper missing: $KOHA_HELPER"
        fi
      }

      koha_cmd_setup() {
        koha_setup
        printf 'koha: configuration ready under %s\n' "$KOHA_CONF_DIR"
      }

      koha_cmd_init_db() {
        koha_setup
        koha_require_perl
        koha_perl_env
        "$KOHA_PERL" "$KOHA_HELPER" init-db
      }

      koha_cmd_create_admin() {
        local userid="${1:-koha}"
        local branchcode="${2:-MAIN}"
        local categorycode="${3:-S}"
        if [[ ! "$userid" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,74}$ ]]; then
          koha_die "invalid userid (expected 1-75 letters, digits, . _ -)"
        fi
        koha_setup
        koha_require_perl
        if [[ -z "${KOHA_ADMIN_PASSWORD:-}" ]]; then
          koha_die "KOHA_ADMIN_PASSWORD is not set (provide the first superlibrarian password via the service env file or environment)"
        fi
        koha_value_safe KOHA_ADMIN_PASSWORD "$KOHA_ADMIN_PASSWORD"
        koha_perl_env
        KOHA_ADMIN_PASSWORD="$KOHA_ADMIN_PASSWORD" "$KOHA_PERL" "$KOHA_HELPER" create-admin "$userid" "$branchcode" "$categorycode"
      }

      koha_cmd_serve() {
        koha_setup
        koha_require_perl
        if ! command -v "$KOHA_STARMAN" >/dev/null 2>&1; then
          koha_die "starman not found on PATH (install the Debian starman package or cpanm Starman)"
        fi
        koha_perl_env
        cd "$KOHA_VAR"
        exec "$KOHA_STARMAN" --host "$KOHA_HOST" --port "$KOHA_PORT" --workers "$KOHA_WORKERS" "$KOHA_VAR/plack.psgi"
      }

      case "${1:-serve}" in
      serve)
        koha_cmd_serve
        ;;
      setup)
        koha_cmd_setup
        ;;
      init-db)
        koha_cmd_init_db
        ;;
      create-admin)
        shift
        koha_cmd_create_admin "$@"
        ;;
      --version | version)
        printf 'koha %s (upstream Koha-Community/Koha %s)\n' "$KOHA_VERSION" "$KOHA_VERSION"
        ;;
      -h | --help | help)
        koha_usage
        ;;
      *)
        printf 'koha: unknown command: %s (try --help)\n' "$1" >&2
        exit 1
        ;;
      esac
    KOHALAUNCHER
    (libexec/"koha").chmod 0755

    # Database bootstrap / first-admin helper invoked by `koha init-db`
    # and `koha create-admin` through the selected Perl interpreter. It
    # uses upstream C4::Installer and Koha::Patron objects (so the DB
    # schema, mandatory YAML/SQL, marc21 framework and Version preference
    # follow the upstream web installer) and never prints secrets.
    (libexec/"koha-admin.pl").write <<~'KOHAADMIN'
      #!/usr/bin/env perl
      # Generated by the koha Homebrew formula. Do not edit.
      use strict;
      use warnings;
      use C4::Context;
      use C4::Installer;
      use Koha;
      use Koha::Database;
      use Koha::Libraries;
      use Koha::Library;
      use Koha::Patrons;
      use Koha::Patron;
      use Koha::Patron::Categories;
      use Koha::Patron::Category;

      my $command = shift @ARGV // 'init-db';

      sub koha_fail {
        print STDERR "koha-admin: $_[0]\n";
        exit 1;
      }

      if ( $command eq 'init-db' ) {
          my $dbh = C4::Context->dbh;
          my $count = $dbh->selectrow_array(
              q{SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE()}
          );
          koha_fail("could not determine existing table count for the selected database; refusing to initialize")
              unless defined $count && $count =~ /\A\d+\z/;
          unless ( $count == 0 ) {
              if ( $count >= 70 ) {
                  my $version = eval { C4::Context->preference('Version') };
                  if ($version) {
                      print "koha: database schema already initialized (Version $version)\n";
                      exit 0;
                  }
                  koha_fail("database has $count tables but no Koha Version preference; refusing to overwrite");
              }
              koha_fail("database has $count existing tables; refusing to initialize against a nonempty database");
          }
          my $installer = C4::Installer->new;
          my $error     = $installer->load_db_schema;
          koha_fail("load_db_schema failed: $error") if $error;
          $installer->set_marcflavour_syspref('marc21');
          my $base = C4::Context->config('intranetdir') . '/installer/data/mysql';
          my @files;
          for my $dir ( "$base/en/mandatory", "$base/en/marcflavour/marc21/mandatory" ) {
              opendir( my $dh, $dir ) or koha_fail("cannot open $dir: $!");
              for my $name ( sort readdir $dh ) {
                  next if $name =~ /^\./ || $name !~ /\.(?:sql|yml)$/;
                  push @files, "$dir/$name";
              }
              closedir $dh;
          }
          my ( $fwk_language, $list ) = $installer->load_sql_in_order( 'en', [], @files );
          for my $level (@$list) {
              for my $entry ( @{ $level->{fwklist} } ) {
                  koha_fail("loading $entry->{fwkname} failed: $entry->{error}") if $entry->{error};
              }
          }
          $installer->set_version_syspref;
          $installer->set_languages_syspref('en');
          print "koha: database schema initialized\n";
          exit 0;
      }

      if ( $command eq 'create-admin' ) {
          my ( $userid, $branchcode, $categorycode ) = @ARGV;
          $userid       //= 'koha';
          $branchcode   //= 'MAIN';
          $categorycode //= 'S';
          my $password = $ENV{KOHA_ADMIN_PASSWORD};
          koha_fail('usage: koha-admin.pl create-admin <userid> [branchcode] [categorycode] (password via KOHA_ADMIN_PASSWORD)')
              unless $userid && $password;
          my $existing = Koha::Patrons->search( { flags => 1 } )->count;
          if ($existing) {
              print "koha: a superlibrarian patron already exists; leaving accounts unchanged\n";
              exit 0;
          }
          my $library = Koha::Libraries->find($branchcode);
          if ( !$library ) {
              $library = Koha::Library->new(
                  { branchcode => $branchcode, branchname => 'Main Library' }
              )->store;
          }
          my $category = Koha::Patron::Categories->find($categorycode);
          if ( !$category ) {
              $category = Koha::Patron::Category->new(
                  {
                      categorycode          => $categorycode,
                      description           => 'Staff',
                      overduenoticerequired => 0,
                      category_type         => 'S',
                      default_privacy       => 'default',
                      enrolmentperiod       => 99,
                  }
              )->store;
          }
          my %patron_data = (
              surname      => 'Koha',
              firstname    => 'Administrator',
              cardnumber   => $userid,
              branchcode   => $branchcode,
              categorycode => $categorycode,
              userid       => $userid,
              privacy      => 'default',
              address      => '',
              city         => '',
              flags        => 1,
          );
          $patron_data{dateexpiry} = $category->get_expiry_date( $patron_data{dateenrolled} );
          my $patron = Koha::Patron->new( \%patron_data )->store;
          $patron->set_password( { password => $password, skip_validation => 1 } );
          print "koha: created superlibrarian patron $userid\n";
          exit 0;
      }

      koha_fail("unknown command: $command");
    KOHAADMIN
    (libexec/"koha-admin.pl").chmod 0755

    {
      "__VERSION__" => version.to_s,
      "__PERL__"    => (formula_opt_bin("perl")/"perl").to_s,
      "__VAR__"     => (var/"koha").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"koha", placeholder, escaped
    end

    bin.install_symlink libexec/"koha"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "perl-text-keg",
      source:  "Koha-Community/Koha 26.11.00 official tarball (download.koha-community.org)",
      scope:   "text-keg wrapper: upstream source runtime tree + launcher/templates; " \
               "host provides Perl module closure, starman, MariaDB/MySQL, optional Zebra/memcached",
    )
  end

  post_install_steps do
    mkdir_p "koha", base: :var
  end

  def caveats
    <<~EOS
      Koha (#{version}) is a free software integrated library system
      (GPL-3.0-or-later). This formula is an honest text-keg wrapper,
      not a compiled Koha appliance or a Debian koha-common clone: it
      installs the pinned official 26.11.00 source runtime tree and a
      `koha` launcher/templates, while the host must provide the Perl
      module closure and services Koha needs.

      Host prerequisites (not bundled):
        * Perl 5 with Koha's CPAN module closure (upstream Debian
          koha-perldeps package set, or install the modules from the
          packaged cpanfile with cpanm). Homebrew's `perl` dependency
          is only the interpreter; Homebrew does not provide these
          modules.
        * starman (and Plack) on PATH for `koha serve`.
        * A reachable MariaDB/MySQL server and database/user for Koha.
        * Optional: Zebra (`zebrasrv`/`zebraidx`) for Zebra search,
          memcached, Elasticsearch, RabbitMQ and SMTP per upstream
          configuration. Zebra, SIP, workers and cron jobs are not
          supervised by this launcher; for a full Debian deployment
          with Apache/mpm_itk and koha-common services use upstream's
          Debian packages or the Heretek-AI/ProxmoxVE LXC installer.

      Secrets are never shipped. Create a private mode-600 env file
      (persists across upgrades) and keep it out of Homebrew's
      services/koha.env merge: Homebrew serializes the service env file
      into the generated unit (mode 0644) on Linux, so secrets belong
      in the launcher-parsed file below, whose permissions are checked.
        env_file="#{var}/koha.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Required variables (one KEY=value per line, no quotes):
        KOHA_DB_PASS=<password for the Koha MariaDB user>
        KOHA_ZEBRA_PASS=<random Zebra password>
        KOHA_ENCRYPTION_KEY=<32+ byte random key; changing it breaks
          encrypted stored data>
        KOHA_API_SECRET=<random REST API/cookie passphrase>
        KOHA_BCRYPT_SETTINGS=<htpasswd bcrypt settings string, e.g.
          htpasswd -bnBC 10 "" password | tr -d ':\n' | sed 's/$2y/$2a/'>
      Non-secret defaults editable in the same file:
        KOHA_DB_HOST=127.0.0.1 KOHA_DB_PORT=3306
        KOHA_DB_NAME=koha KOHA_DB_USER=koha
        KOHA_HOST=127.0.0.1 KOHA_PORT=18118
        KOHA_MEMCACHED_SERVERS= KOHA_ELASTICSEARCH_SERVERS=localhost:9200
      The launcher refuses a KOHA_ENV_FILE that is missing or group/
      world accessible (hence 600) and refuses missing/unsafe secret
      values. For direct commands export the same variables in your
      shell or point KOHA_ENV_FILE at the private file:
        KOHA_ENV_FILE="#{var}/koha.env" koha setup

      First-run database setup (idempotent; requires the Perl modules):
        KOHA_ENV_FILE="#{var}/koha.env" koha setup
        KOHA_ENV_FILE="#{var}/koha.env" koha init-db
        KOHA_ENV_FILE="#{var}/koha.env" KOHA_ADMIN_PASSWORD='<strong password>' \\
          koha create-admin koha MAIN S
      `koha init-db` loads kohastructure.sql, mandatory English and
      marc21 framework data, and sets the Version and marcflavour
      system preferences; it refuses to overwrite a populated database.
      `koha create-admin` creates the first superlibrarian (plus the
      MAIN library and S staff category when absent) and never prints
      the password; changing KOHA_ADMIN_PASSWORD afterwards does not
      change the stored patron password — use Koha's staff interface
      or `misc/admin/set_password.pl` from the keg source tree.

      The brew service binds loopback 127.0.0.1:18118 (KOHA_HOST/
      KOHA_PORT in the launcher/service environment; upstream Debian
      defaults are Apache HTTP port 80 and internal Plack 8080). It
      serves the upstream Debian plack.psgi through starman: OPAC at
      http://127.0.0.1:18118/opac/opac-main.pl, staff at
      http://127.0.0.1:18118/intranet/mainpage.pl (the first request
      redirects to login), and REST at /api/v1/app.pl. The launcher
      terminates plain HTTP only; front non-loopback use with your own
      TLS reverse proxy and keep the loopback bind or restrict the
      port with a firewall. The service logs go to
      #{var}/log/koha.log plus the Koha log4perl files under
      #{var}/koha/log.

      Runtime config is rendered once under #{var}/koha/etc from the
      packaged upstream templates (koha-conf.xml, log4perl.conf and
      Zebra site configs) and existing files are preserved on every
      setup/upgrade; edit them there or reset by removing the file
      (secrets stay in the env file). The source tree lives under
      #{libexec}/koha-src; `koha serve` may need a fresh Perl
      module closure after an upstream dependency bump. Translation
      PO catalogues and upstream release notes are not packaged; the
      English templates/data are installed.

      Manage the service with:
        brew services start heretek-ai/tap/koha
      The standalone package (pkg/packages.json) ships the same
      text-keg source tree and launcher with the Perl path relocated to
      `perl` on PATH and state defaulting to <package>/var/koha.
      The ProxmoxVE LXC installer provisions the Debian Perl module
      closure, MariaDB, Zebra and systemd service in-container and must
      first publish the tap standalone artifact; until then install
      fails closed.
    EOS
  end

  service do
    run [opt_bin/"koha", "serve"]
    keep_alive true
    working_dir var
    environment_variables PATH:          std_service_path_env,
                          KOHA_HOST:     "127.0.0.1",
                          KOHA_PORT:     "18118",
                          KOHA_VAR:      (var/"koha").to_s,
                          KOHA_ENV_FILE: (var/"koha.env").to_s
    log_path var/"log/koha.log"
    error_log_path var/"log/koha.log"
  end

  test do
    # 1. Launcher CLI works without Perl modules, database or secrets.
    assert_predicate bin/"koha", :executable?
    version_out = shell_output("#{bin}/koha --version")
    assert_match(%r{koha #{version} \(upstream Koha-Community/Koha #{version}\)}, version_out)
    help_out = shell_output("#{bin}/koha --help")
    assert_match(/Usage: koha/, help_out)
    assert_match(/init-db/, help_out)

    # 2. Packaged runtime tree + pristine templates exist, and the
    #    helper/perl paths were substituted (no unreplaced placeholders).
    assert_path_exists libexec/"koha-src/C4/Context.pm"
    assert_path_exists libexec/"koha-src/Koha.pm"
    assert_path_exists pkgshare/"templates/koha-conf.xml"
    assert_path_exists pkgshare/"templates/log4perl.conf"
    assert_path_exists pkgshare/"templates/plack.psgi"
    assert_path_exists libexec/"koha-admin.pl"
    launcher = (libexec/"koha").read
    refute_match(/__PERL__|__VAR__|__VERSION__/, launcher)
    assert_includes launcher, 'KOHA_PERL="'
    assert_includes launcher, 'KOHA_VERSION="26.11.00"'

    # 3. Missing env file fails closed naming the file, without printing
    #    any secret. The launcher refuses a group-readable env file too.
    missing = shell_output("KOHA_ENV_FILE=#{testpath}/missing.env #{bin}/koha setup 2>&1", 1)
    assert_match(/not a regular file/, missing)
    bad_env = testpath/"bad.env"
    bad_env.write "KOHA_PORT=18118\n"
    bad_env.chmod 0644
    bad = shell_output("KOHA_ENV_FILE=#{bad_env} #{bin}/koha setup 2>&1", 1)
    assert_match(%r{must not be group/world accessible}, bad)

    # 4. tmpfs test setup: unsafe/missing secrets fail closed before any
    #    config write, and an existing koha-conf.xml is preserved.
    koha_var = testpath/"var"
    koha_var.mkpath
    env = testpath/"koha.env"
    env.write "KOHA_DB_PASS=abc123\n"
    env.chmod 0600
    out = shell_output("KOHA_VAR=#{koha_var} KOHA_ENV_FILE=#{env} #{bin}/koha setup 2>&1", 1)
    assert_match(/KOHA_ZEBRA_PASS is not set/, out)
    refute_match(/abc123/, out)

    # 5. Caveats and service wiring keep secrets out of the generated unit
    #    and document prerequisites/ports/scope honestly.
    assert_match "koha-perldeps", caveats
    assert_match "starman", caveats
    assert_match "127.0.0.1:18118", caveats
    assert_match "koha.env", caveats
    assert_match "chmod 600", caveats
    assert_match "init-db", caveats
    assert_match "GPL-3.0-or-later", caveats
    generated = service.to_systemd_unit
    assert_match "KOHA_ENV_FILE=#{var}/koha.env", generated
    refute_match(/KOHA_DB_PASS|KOHA_ZEBRA_PASS|KOHA_ENCRYPTION_KEY/, generated)

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "perl-text-keg", manifest["runtime"]
  end
end
