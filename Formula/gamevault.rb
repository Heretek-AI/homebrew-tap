class Gamevault < Formula
  desc "Self-hosted gaming platform for DRM-free games (backend server)"
  homepage "https://github.com/Phalcode/gamevault-backend"
  url "https://github.com/Phalcode/gamevault-backend/archive/refs/tags/17.2.0.tar.gz"
  sha256 "77610c5de50e580e45fb67e61b5b0ff3b014ee35cce1f2273b7184f2a2080e24"
  license "CC-BY-NC-SA-4.0"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream's canonical distribution is the Docker image (Dockerfile:
  # node:lts-slim, `pnpm install --frozen-lockfile`, `pnpm run build`, then
  # a production-dependencies stage with `pnpm install --prod
  # --frozen-lockfile`; the release stage runs `node dist/src/main.js`
  # with production node_modules and the volume roots /config, /files,
  # /media, /logs, /db, /plugins, /savefiles). This formula mirrors that
  # build from the pinned source tarball instead of repacking the
  # container image: the keg is dist/ plus the production node_modules
  # (better-sqlite3 and bcrypt are the native addons, built by pnpm as
  # the upstream pnpm-workspace.yaml allowBuilds permits), and a thin
  # launcher supplies the Docker volume defaults under var/ (see
  # caveats). The compose-only PostgreSQL service is NOT bundled: the
  # launcher defaults DB_SYSTEM=SQLITE (upstream's supported
  # docker-compose.sqlite.yml mode, database under VOLUMES_SQLITEDB);
  # point DB_SYSTEM=POSTGRESQL plus DB_HOST/DB_PORT/DB_USERNAME/
  # DB_PASSWORD/DB_DATABASE at your own PostgreSQL instance to use it.
  # The pinned node@24 runtime (both build and run, the same major the
  # addons are built for) keeps the better-sqlite3 addon ABI stable
  # independently of the default brew node major.
  depends_on "pnpm" => :build
  # Upstream's PostgreSQL backup/restore shells out to pg_dump,
  # pg_restore, dropdb and createdb by name (its Docker image installs
  # the latest postgresql-client package for exactly this; pg_dump is
  # backward-compatible with prior servers). The brew `libpq` keg
  # supplies those client tools without bundling a PostgreSQL server;
  # it is keg-only, so the launcher prepends its bin dir to PATH and
  # the install-time patch below preserves PATH in the exec env
  # upstream otherwise replaces with only PGPASSWORD.
  depends_on "libpq"
  depends_on "node@24"
  # node-7z shells out to a `7z` binary by name when indexing game
  # archives (upstream files.service.ts / web-ui.service.ts; the
  # Dockerfile installs p7zip-full + p7zip-rar). The brew service PATH
  # resolves it from the prefix; see caveats for the RAR-codec note.
  depends_on "p7zip"

  def install
    var_root = var/"gamevault"

    # Mirror the Dockerfile build stage: frozen-lockfile install, then
    # `pnpm run build` (rimraf dist && nest build; nest copies
    # package.json into dist/, so dist/src/configuration.js resolves
    # ../package.json inside the keg). pnpm's lifecycle scripts resolve
    # `node` from PATH, and node@24 is keg-only (not linked into the
    # prefix), so prepend its bin to build the addons for Node 24.
    ENV.prepend_path "PATH", (formula_opt_bin("node@24")/"node").dirname
    system "pnpm", "install", "--frozen-lockfile"
    system "pnpm", "run", "build"

    # Mirror the Dockerfile prod-deps stage in a scratch directory so
    # devDependencies never enter the keg.
    prod_deps = buildpath/"prod-deps"
    prod_deps.mkpath
    %w[package.json pnpm-lock.yaml pnpm-workspace.yaml].each do |file|
      cp buildpath/file, prod_deps/file
    end
    cd prod_deps do
      system "pnpm", "install", "--prod", "--frozen-lockfile"
    end

    libexec.install "dist"
    libexec.install "package.json"
    cp_r prod_deps/"node_modules", libexec/"node_modules"

    # Upstream's PostgreSQL backup/restore runs pg_dump, pg_restore,
    # dropdb and createdb via exec() with `{ env: { PGPASSWORD } }`.
    # Node replaces the whole environment with that object, so the
    # child shell falls back to its compiled-in default PATH
    # (/usr/local/bin:/usr/bin) and never sees the keg-only libpq bin
    # dir the launcher prepends. Preserve PATH (which the launcher
    # has already prepended with the libpq clients) alongside
    # PGPASSWORD in every such exec, so a host client on PATH also
    # works unchanged in the standalone package.
    inreplace libexec/"dist/src/modules/database/database.service.js",
              /env:\s*\{\s*PGPASSWORD:\s*this\.config\.DB\.PASSWORD\s*\}/,
              'env: { PATH: process.env.PATH ?? "/usr/local/bin:/usr/bin", ' \
              "PGPASSWORD: this.config.DB.PASSWORD }"

    # better-sqlite3/bcrypt ship multi-arch prebuilds (every OS, CPU
    # and libc flavour). brew audit rejects foreign-arch ELF in the
    # keg and linkage reports the musl prebuilds' libc as missing, so
    # prune every prebuild except this OS/arch/glibc flavour; the
    # runtime loaders pick exactly that file. bcrypt groups its
    # builds per platform directory (linux-x64/bcrypt.glibc.node
    # beside bcrypt.musl.node), so the prefix keep alone would leave
    # the musl build in the kept directory; drop *.musl.node files
    # explicitly (Homebrew's Linux is glibc-only).
    arch_token = { "x86_64" => "x64", "arm64" => "arm64" }[Hardware::CPU.arch.to_s]
    prebuild_dirs = Dir[libexec/"node_modules/.pnpm/*/node_modules/better-sqlite3/prebuilds",
                        libexec/"node_modules/.pnpm/*/node_modules/bcrypt/prebuilds"]
    prebuild_dirs.each do |prebuilds|
      Dir[File.join(prebuilds, "*")].each do |entry|
        name = File.basename(entry)
        keep = if OS.mac?
          name.start_with?("darwin-#{arch_token}")
        else
          name.start_with?("linux-#{arch_token}")
        end
        rm_r entry if !keep || name.include?("musl")
      end
      Dir[File.join(prebuilds, "**", "*.musl.node")].each { |entry| rm entry }
    end

    # Upstream's sample environment ships with the pinned tarball;
    # install the dev sample as the operator reference for the
    # VOLUMES_*/DB_*/SERVER_* surface (its ./.local paths are dev-only;
    # the launcher defaults below are the packaged ones).
    pkgshare.install ".dev.env"

    (libexec/"gamevault").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the gamevault Homebrew formula. Do not edit.
      set -euo pipefail

      GAMEVAULT_VERSION="__VERSION__"
      GAMEVAULT_NODE="__NODE__"
      GAMEVAULT_NODE_MAJOR="24"
      GAMEVAULT_VAR_DEFAULT="__VAR__"
      GAMEVAULT_PG_BIN="__LIBPQ_BIN__"

      # PostgreSQL client tools (pg_dump/pg_restore/dropdb/createdb)
      # for DB_SYSTEM=POSTGRESQL backups: the keg-only libpq bin dir,
      # prepended so the server's subprocesses find them by name. The
      # standalone relocation empties this (no Homebrew prefix; the
      # host's own client tools are expected on PATH).
      if [[ -n "$GAMEVAULT_PG_BIN" ]]; then
        export PATH="$GAMEVAULT_PG_BIN${PATH:+:$PATH}"
      fi

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: gamevault

      Runs the GameVault backend server (upstream
      Phalcode/gamevault-backend; NestJS entrypoint dist/src/main.js).
      Defaults applied here when unset: DB_SYSTEM=SQLITE,
      SERVER_PORT=18024, NODE_ENV=production, and the VOLUMES_* roots
      under var/ (config, files, media, logs, db, plugins, savefiles).
      Set DB_SYSTEM=POSTGRESQL plus DB_HOST/DB_USERNAME/DB_PASSWORD to
      use an external PostgreSQL instance instead (see the formula
      caveats). Requires Node 24.x (the packaged native addons' ABI)
      and a `7z` binary on PATH (p7zip runtime dependency).
      USAGE
          exit 0
          ;;
        --version)
          printf 'gamevault %s (upstream Phalcode/gamevault-backend %s)\n' \
            "$GAMEVAULT_VERSION" "$GAMEVAULT_VERSION"
          exit 0
          ;;
      esac

      # The packaged native addons (better-sqlite3, bcrypt) are built
      # for Node "$GAMEVAULT_NODE_MAJOR" (keep in sync with
      # depends_on "node@24" above). Refuse any other major up front
      # instead of dying with NODE_MODULE_VERSION when SQLite opens.
      GAMEVAULT_NODE_VERSION="$("$GAMEVAULT_NODE" --version 2>/dev/null || true)"
      if [[ "$GAMEVAULT_NODE_VERSION" != v"$GAMEVAULT_NODE_MAJOR".* ]]; then
        printf 'gamevault: error: requires Node %s.x (the packaged native addons were built for it); found %s (%s). Install Node %s.x and retry.\n' \
          "$GAMEVAULT_NODE_MAJOR" "${GAMEVAULT_NODE_VERSION:-none}" "$GAMEVAULT_NODE" "$GAMEVAULT_NODE_MAJOR" >&2
        exit 1
      fi

      # Upstream resolveEnv precedence is _FILE, then the direct
      # variable, then the operator's config.yaml, then upstream's
      # own default -- so exporting packaged defaults before Node
      # starts would shadow YAML volumes (and DB_SYSTEM/SERVER_PORT)
      # entirely. The helpers below extract just the scalar values
      # this launcher needs (direct key first, then the nested
      # VOLUMES:/DB:/SERVER: mapping, case-insensitively like
      # upstream's getYamlValueByPath; plain nulls read as empty);
      # resolution order is applied per variable where used.
      _gamevault_yaml_scalar() {
        local _yu_value="$1" _yu_rest="" _yu_char="" _yu_out=""
        local _yu_i=0 _yu_next=0 _yu_backslash=$'\\'
        _gv_scalar_value=""
        _gv_scalar_quoted=0
        _yu_value="${_yu_value#"${_yu_value%%[![:space:]]*}"}"
        if [[ "$_yu_value" == \"* ]]; then
          _gv_scalar_quoted=1
          _yu_rest="${_yu_value:1}"
          while [[ "$_yu_i" -lt "${#_yu_rest}" ]]; do
            _yu_char="${_yu_rest:_yu_i:1}"
            _yu_next=$((_yu_i + 1))
            if [[ "$_yu_char" == "$_yu_backslash" && "$_yu_next" -lt "${#_yu_rest}" ]]; then
              _yu_i="$_yu_next"
              _yu_out+="${_yu_rest:_yu_i:1}"
            elif [[ "$_yu_char" == '"' ]]; then
              break
            else
              _yu_out+="$_yu_char"
            fi
            _yu_i=$((_yu_i + 1))
          done
          _gv_scalar_value="$_yu_out"
        elif [[ "$_yu_value" == \'* ]]; then
          _gv_scalar_quoted=1
          _yu_rest="${_yu_value:1}"
          while [[ "$_yu_i" -lt "${#_yu_rest}" ]]; do
            _yu_char="${_yu_rest:_yu_i:1}"
            _yu_next=$((_yu_i + 1))
            if [[ "$_yu_char" == "'" ]]; then
              if [[ "$_yu_next" -lt "${#_yu_rest}" && \
                    "${_yu_rest:_yu_next:1}" == "'" ]]; then
                _yu_out+="$_yu_char"
                _yu_i=$((_yu_next + 1))
                continue
              fi
              break
            fi
            _yu_out+="$_yu_char"
            _yu_i=$((_yu_i + 1))
          done
          _gv_scalar_value="$_yu_out"
        else
          if [[ "$_yu_value" == \#* ]]; then
            _yu_value=""
          fi
          _yu_value="${_yu_value%%[[:space:]]#*}"
          _yu_value="${_yu_value%"${_yu_value##*[![:space:]]}"}"
          _gv_scalar_value="$_yu_value"
        fi
      }
      _gamevault_yaml_lookup() {
        local _yl_name_lower="" _yl_suffix_lower="" _yl_parent_lower=""
        local _yl_line="" _yl_trimmed="" _yl_key="" _yl_rest=""
        local _yl_key_lower="" _yl_indent=0
        local _yl_in_volumes=0 _yl_direct_found=0 _yl_nested_found=0
        local _yl_direct_value="" _yl_nested_value=""
        _gamevault_yaml_found=0
        _gamevault_yaml_value=""
        _yl_name_lower="$(printf %s "$2" | tr '[:upper:]' '[:lower:]')"
        _yl_suffix_lower="$(printf %s "$3" | tr '[:upper:]' '[:lower:]')"
        _yl_parent_lower="$(printf %s "${2%%_*}" | tr '[:upper:]' '[:lower:]')"
        while IFS= read -r _yl_line || [[ -n "$_yl_line" ]]; do
          _yl_line="${_yl_line%$'\r'}"
          _yl_trimmed="${_yl_line#"${_yl_line%%[![:space:]]*}"}"
          if [[ -z "$_yl_trimmed" || "$_yl_trimmed" == \#* || \
                "$_yl_trimmed" == "-"* ]]; then
            continue
          fi
          _yl_indent=$(( ${#_yl_line} - ${#_yl_trimmed} ))
          if [[ "$_yl_trimmed" != *:* ]]; then
            continue
          fi
          _yl_key="${_yl_trimmed%%:*}"
          _yl_rest="${_yl_trimmed#*:}"
          _yl_key="${_yl_key%"${_yl_key##*[![:space:]]}"}"
          if [[ "${#_yl_key}" -ge 2 ]]; then
            if [[ "$_yl_key" == \"*\" && "$_yl_key" == *\" ]] || \
               [[ "$_yl_key" == \'*\' && "$_yl_key" == *\' ]]; then
              _yl_key="${_yl_key:1:${#_yl_key}-2}"
            fi
          fi
          _yl_key_lower="$(printf %s "$_yl_key" | tr '[:upper:]' '[:lower:]')"
          _gamevault_yaml_scalar "$_yl_rest"
          if [[ "$_gv_scalar_quoted" -eq 0 ]]; then
            case "$_gv_scalar_value" in
              '~'|'null'|'Null'|'NULL') _gv_scalar_value="" ;;
            esac
          fi
          if [[ "$_yl_indent" -eq 0 ]]; then
            if [[ "$_yl_key_lower" == "$_yl_parent_lower" ]]; then
              # The nested parent (VOLUMES:/DB:/SERVER:) only when
              # its value is empty (a mapping heading).
              if [[ -z "$_gv_scalar_value" ]]; then
                _yl_in_volumes=1
              else
                _yl_in_volumes=0
              fi
            else
              _yl_in_volumes=0
              if [[ "$_yl_key_lower" == "$_yl_name_lower" && \
                    "$_yl_direct_found" -eq 0 ]]; then
                _yl_direct_found=1
                _yl_direct_value="$_gv_scalar_value"
              fi
            fi
          elif [[ "$_yl_in_volumes" -eq 1 && \
                "$_yl_key_lower" == "$_yl_suffix_lower" && \
                "$_yl_nested_found" -eq 0 ]]; then
            _yl_nested_found=1
            _yl_nested_value="$_gv_scalar_value"
          fi
        done < "$1"
        if [[ "$_yl_direct_found" -eq 1 ]]; then
          _gamevault_yaml_found=1
          _gamevault_yaml_value="$_yl_direct_value"
        elif [[ "$_yl_nested_found" -eq 1 ]]; then
          _gamevault_yaml_found=1
          _gamevault_yaml_value="$_yl_nested_value"
        fi
      }

      # Upstream's Docker volume defaults are the absolute roots
      # /config, /files, /media, /logs, /db, /plugins, /savefiles; map
      # them under the Homebrew var root unless the operator overrode
      # any of them. Upstream resolves each VOLUMES_*_FILE secret file
      # in precedence over the direct VOLUMES_* variable (trimmed), so
      # resolve the effective paths here too: mkdir below must create
      # the directories the server will actually use, and relative
      # values must be anchored at the caller's directory before the
      # cd into libexec (plugin loading uses a relative dist/ path).
      # The YAML file is chosen once, before any default is applied,
      # mirroring upstream's cached getYamlConfiguration():
      # getConfigVolumePath() reads the raw VOLUMES_CONFIG env (one
      # trailing slash stripped, empty falling back to the default,
      # here the packaged var config dir in place of upstream's
      # /config), then config.yaml before config.yml.
      _gamevault_yaml_file=""
      _gamevault_yaml_dir="$GAMEVAULT_VAR_DEFAULT/config"
      if [[ -n "${VOLUMES_CONFIG:-}" ]]; then
        _gamevault_yaml_dir="${VOLUMES_CONFIG%/}"
        if [[ -z "$_gamevault_yaml_dir" ]]; then
          _gamevault_yaml_dir="$GAMEVAULT_VAR_DEFAULT/config"
        fi
      fi
      if [[ "$_gamevault_yaml_dir" != /* ]]; then
        _gamevault_yaml_dir="$PWD/$_gamevault_yaml_dir"
      fi
      for _gamevault_candidate in config.yaml config.yml; do
        if [[ -f "$_gamevault_yaml_dir/$_gamevault_candidate" ]]; then
          _gamevault_yaml_file="$_gamevault_yaml_dir/$_gamevault_candidate"
          break
        fi
      done
      for _gamevault_volume in VOLUMES_CONFIG VOLUMES_FILES VOLUMES_MEDIA \
        VOLUMES_LOGS VOLUMES_SQLITEDB VOLUMES_PLUGINS VOLUMES_SAVEFILES; do
        case "$_gamevault_volume" in
          VOLUMES_CONFIG) _gamevault_default="$GAMEVAULT_VAR_DEFAULT/config"; _gamevault_suffix="CONFIG" ;;
          VOLUMES_FILES) _gamevault_default="$GAMEVAULT_VAR_DEFAULT/files"; _gamevault_suffix="FILES" ;;
          VOLUMES_MEDIA) _gamevault_default="$GAMEVAULT_VAR_DEFAULT/media"; _gamevault_suffix="MEDIA" ;;
          VOLUMES_LOGS) _gamevault_default="$GAMEVAULT_VAR_DEFAULT/logs"; _gamevault_suffix="LOGS" ;;
          VOLUMES_SQLITEDB) _gamevault_default="$GAMEVAULT_VAR_DEFAULT/db"; _gamevault_suffix="SQLITEDB" ;;
          VOLUMES_PLUGINS) _gamevault_default="$GAMEVAULT_VAR_DEFAULT/plugins"; _gamevault_suffix="PLUGINS" ;;
          VOLUMES_SAVEFILES) _gamevault_default="$GAMEVAULT_VAR_DEFAULT/savefiles"; _gamevault_suffix="SAVEFILES" ;;
        esac
        _gamevault_file_var="${_gamevault_volume}_FILE"
        if [[ -n "${!_gamevault_file_var:-}" ]]; then
          _gamevault_value="$(cat -- "${!_gamevault_file_var}")"
          # Trim whitespace from the ends of the complete value only
          # (upstream's whole-string .trim()), preserving internal
          # whitespace: a per-line trim would keep a leading newline,
          # which the anchoring below would prefix with $PWD.
          _gamevault_value="${_gamevault_value#"${_gamevault_value%%[![:space:]]*}"}"
          _gamevault_value="${_gamevault_value%"${_gamevault_value##*[![:space:]]}"}"
          if [[ -n "$_gamevault_value" ]]; then
            export "${_gamevault_volume}=${_gamevault_value}"
          else
            # An empty/whitespace-only _FILE still takes precedence
            # over any direct VOLUMES_* value (upstream resolveEnv):
            # fall back to this volume's packaged default, not to
            # the direct value or the YAML value.
            export "${_gamevault_volume}=${_gamevault_default}"
          fi
          # Unset the consumed override: upstream re-reads _FILE in
          # Node after the cd into libexec below, which would
          # reselect a relative contents path under libexec instead
          # of the anchored export above.
          unset "${_gamevault_file_var}"
        elif [[ -n "${!_gamevault_volume:-}" ]]; then
          # Direct override: export it explicitly (it may be set but
          # unexported in the launching shell).
          export "${_gamevault_volume}=${!_gamevault_volume}"
        elif [[ -n "${!_gamevault_volume+x}" ]]; then
          # Set-but-empty direct value: upstream resolveEnv returns
          # it without consulting YAML, and parsePath then falls
          # back to the default -- here the packaged default.
          export "${_gamevault_volume}=${_gamevault_default}"
        else
          # Unset: the operator's config.yaml (if any) outranks the
          # packaged default, exactly as upstream's YAML fallback
          # outranks its own /files-style defaults.
          _gamevault_yaml_found=0
          _gamevault_yaml_value=""
          if [[ -n "$_gamevault_yaml_file" ]]; then
            _gamevault_yaml_lookup "$_gamevault_yaml_file" \
              "$_gamevault_volume" "$_gamevault_suffix"
          fi
          if [[ "$_gamevault_yaml_found" -eq 1 && \
                -n "$_gamevault_yaml_value" ]]; then
            export "${_gamevault_volume}=${_gamevault_yaml_value}"
          else
            export "${_gamevault_volume}=${_gamevault_default}"
          fi
        fi
        _gamevault_value="${!_gamevault_volume:-}"
        if [[ -n "$_gamevault_value" && "$_gamevault_value" != /* ]]; then
          export "${_gamevault_volume}=$PWD/$_gamevault_value"
        fi
      done
      unset _gamevault_volume _gamevault_file_var _gamevault_value \
        _gamevault_default _gamevault_suffix _gamevault_candidate \
        _gamevault_yaml_dir _gv_scalar_value _gv_scalar_quoted
      # DB_SYSTEM/SERVER_PORT carry the same precedence: a set
      # _FILE is Node's to read (resolveEnv checks it first) and a
      # set direct value wins outright; only a fully unset variable
      # may take its config.yaml value before the packaged default.
      if [[ -z "${DB_SYSTEM+x}" && -z "${DB_SYSTEM_FILE:-}" && \
            -n "$_gamevault_yaml_file" ]]; then
        _gamevault_yaml_lookup "$_gamevault_yaml_file" DB_SYSTEM SYSTEM
        if [[ "$_gamevault_yaml_found" -eq 1 && \
              -n "$_gamevault_yaml_value" ]]; then
          export DB_SYSTEM="$_gamevault_yaml_value"
        fi
      fi
      if [[ -z "${SERVER_PORT+x}" && -z "${SERVER_PORT_FILE:-}" && \
            -n "$_gamevault_yaml_file" ]]; then
        _gamevault_yaml_lookup "$_gamevault_yaml_file" SERVER_PORT PORT
        if [[ "$_gamevault_yaml_found" -eq 1 && \
              -n "$_gamevault_yaml_value" ]]; then
          export SERVER_PORT="$_gamevault_yaml_value"
        fi
      fi
      unset _gamevault_yaml_file _gamevault_yaml_found \
        _gamevault_yaml_value
      # Packaged default is upstream's SQLite mode (no database server
      # to provision); PostgreSQL stays one env file away (see caveats).
      export DB_SYSTEM="${DB_SYSTEM:-SQLITE}"
      export SERVER_PORT="${SERVER_PORT:-18024}"
      export NODE_ENV="${NODE_ENV:-production}"
      mkdir -p "$VOLUMES_CONFIG" "$VOLUMES_FILES" "$VOLUMES_MEDIA" \
        "$VOLUMES_LOGS" "$VOLUMES_SQLITEDB" "$VOLUMES_PLUGINS" \
        "$VOLUMES_SAVEFILES"
      # Self-locating so the same launcher works from the Homebrew keg
      # (bin/ symlink) and from the standalone package: run the built
      # entrypoint next to this script (dist/src/main.js resolves its
      # package.json and node_modules from the libexec tree).
      GAMEVAULT_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      cd "$GAMEVAULT_LIBEXEC"
      exec "$GAMEVAULT_NODE" dist/src/main.js "$@"
    EOS
    (libexec/"gamevault").chmod 0755
    {
      "__VERSION__"   => version.to_s,
      "__NODE__"      => (formula_opt_bin("node@24")/"node").to_s,
      "__VAR__"       => var_root.to_s,
      "__LIBPQ_BIN__" => formula_opt_bin("libpq").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"gamevault", placeholder, escaped
    end

    bin.install_symlink libexec/"gamevault"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "node",
    )
  end

  # Game library, media, SQLite database, plugins, savefiles, logs and
  # the optional config.yaml live under var/gamevault (the launcher's
  # VOLUMES_* defaults); create the tree on install.
  post_install_steps do
    mkdir_p "gamevault/config", base: :var
    mkdir_p "gamevault/files", base: :var
    mkdir_p "gamevault/media", base: :var
    mkdir_p "gamevault/logs", base: :var
    mkdir_p "gamevault/db", base: :var
    mkdir_p "gamevault/plugins", base: :var
    mkdir_p "gamevault/savefiles", base: :var
  end

  def caveats
    <<~EOS
      GameVault is a self-hosted game library server (upstream's
      Docker image serves port 8080); this formula packages the same
      build without Docker. Put your DRM-free games under
      #{var}/gamevault/files (VOLUMES_FILES; indexed recursively by
      default) and reach the server with the GameVault desktop client
      or the built-in Web UI. Upstream license is CC-BY-NC-SA-4.0
      (non-commercial); this tap only redistributes the pinned build.
      Each VOLUMES_* root (and DB_SYSTEM / SERVER_PORT) can also be
      set in #{var}/gamevault/config/config.yaml: explicit
      environment and VOLUMES_*_FILE values outrank YAML, which
      outranks the packaged var/ defaults above.

      Packaged default database: SQLite (upstream's supported
      DB_SYSTEM=SQLITE mode). The database file is
      #{var}/gamevault/db/database.sqlite and embedded migrations run
      at startup, so no database server is needed. To use PostgreSQL
      instead (upstream's docker-compose.yml mode), set
      DB_SYSTEM=POSTGRESQL with DB_HOST, DB_PORT (default 5432),
      DB_USERNAME, DB_PASSWORD and DB_DATABASE (default gamevault) in
      the service env file below instead. PostgreSQL backup/restore
      shells out to pg_dump/pg_restore (and dropdb/createdb): the
      keg-only `libpq` runtime dependency supplies those clients, the
      launcher prepends its bin dir to PATH, and the packaged build
      preserves PATH in those subprocesses (upstream otherwise passes
      only PGPASSWORD), so no separate client install is needed.

      Set a stable AUTH_SEED before first use (openssl rand -hex 32).
      Upstream derives its token/session signing seed from AUTH_SEED,
      falling back to DB_PASSWORD / SERVER_ADMIN_PASSWORD and finally
      to a fresh random value per process start; without a stable
      seed every restart invalidates all sessions and access tokens.
      Optional: SERVER_ADMIN_USERNAME / SERVER_ADMIN_PASSWORD seed an
      initial admin account; registration stays enabled by default
      (SERVER_REGISTRATION_DISABLED=true turns it off).

      For the brew-managed service, supply AUTH_SEED (and any DB_*/
      SERVER_ADMIN_* secrets above) through the per-service
      environment file that `brew services` reads on every (re)start
      (Homebrew 6.0.15+; it persists across upgrades). Never commit
      them to this formula's `environment_variables`. Resolve the
      config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/gamevault.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        AUTH_SEED=<64 hex chars>
      Then restart the (non-sudo) user service:
        brew services restart gamevault
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. WARNING (Linux): that mode 600
      is only the condition for Homebrew to accept the file; it does
      not keep the values confidential under `brew services`.
      Homebrew merges the file's values into the generated systemd
      user unit and installs that unit mode 0644, so any local user
      who can traverse your home directory can read AUTH_SEED (and
      DB_PASSWORD, if set) from the unit. On a multi-user host, do
      not use the brew service with real secrets; run `gamevault`
      directly with AUTH_SEED in a mode-600 file sourced by your own
      shell instead. On Homebrew < 6.0.15 the env file is ignored:
      upgrade Homebrew, or run `gamevault` directly with the
      variables set in your shell instead of via the service.

      The service listens on the effective SERVER_PORT (18024 by
      default; tap registry port; upstream's default is 8080).
      Upstream passes only the port to listen(), so there is no host
      knob to bind loopback the way other tap services do: the port
      binds all interfaces. Do not expose it raw to the internet;
      front it with your own TLS reverse proxy, and restrict the
      effective SERVER_PORT (18024 by default) to the proxy host with
      a host firewall -- the proxy alone leaves the port reachable.
      (Upstream's HTTPS mode is SERVER_HTTPS_ENABLED=true with
      SERVER_HTTPS_KEY_PATH /
      SERVER_HTTPS_CERT_PATH). Verify a running service from another
      terminal (a directly-run `gamevault` stays in the foreground):
        curl http://127.0.0.1:18024/api/status

      Game archives are indexed with a `7z` binary resolved from PATH
      (the p7zip runtime dependency; the brew service PATH includes
      the prefix). Upstream's Docker image also installs p7zip-rar:
      brew's p7zip may lack the RAR decompression codec, so .rar game
      archives can fail to index here while .zip/.7z work.

      Two upstream defaults phone home on first start: the Web UI
      downloads its frontend bundle from GitHub into
      #{var}/gamevault/config/frontend (set WEB_UI_ENABLED=false for
      an offline, API-only server), and analytics reporting is
      enabled by default (set ANALYTICS_ENABLED=false to opt out).
      A pristine upstream sample environment installs at
      #{pkgshare}/.dev.env (its ./.local volume paths are dev-only;
      the launcher's var/ defaults above are the packaged ones).
    EOS
  end

  service do
    run [opt_bin/"gamevault"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, so node-7z's
    # exec of `7z` by name (p7zip runtime dep in its own keg) fails.
    # The keg-only libpq clients are not in this PATH; the launcher
    # prepends their bin dir (see GAMEVAULT_PG_BIN).
    environment_variables PATH:        std_service_path_env,
                          DB_SYSTEM:   "SQLITE",
                          SERVER_PORT: "18024"
    log_path var/"log/gamevault.log"
    error_log_path var/"log/gamevault.log"
  end

  test do
    help = shell_output("#{bin}/gamevault --help")
    assert_match "Usage: gamevault", help

    version_out = shell_output("#{bin}/gamevault --version")
    assert_match "gamevault #{version} (upstream Phalcode/gamevault-backend #{version})", version_out

    # The keg carries the built entrypoint (with the package.json nest
    # copies beside it) and the production node_modules, including the
    # better-sqlite3 and bcrypt native addons.
    assert_path_exists libexec/"dist/src/main.js"
    assert_path_exists libexec/"dist/package.json"
    assert_path_exists libexec/"package.json"
    assert_path_exists libexec/"node_modules/better-sqlite3/package.json"
    assert_path_exists libexec/"node_modules/bcrypt/package.json"
    addons = Dir[libexec/"node_modules/better-sqlite3/prebuilds/*.node"]
    refute_empty addons
    assert_path_exists addons.first
    # bcrypt's glibc prebuild ships beside its musl build; the musl
    # ELF must have been pruned or brew linkage fails on its libc.
    unless OS.mac?
      refute_empty Dir[libexec/"node_modules/bcrypt/prebuilds/**/*.glibc.node"]
    end
    assert_empty Dir[libexec/"node_modules/bcrypt/prebuilds/**/*.musl.node"]
    assert_path_exists pkgshare/".dev.env"

    # Service secrets are supplied via the `brew services` env file
    # documented in caveats, never via environment_variables.
    assert_match "gamevault.env", caveats
    assert_match "chmod 600", caveats
    assert_match "generated systemd", caveats
    assert_match "AUTH_SEED", caveats
    assert_match "DB_SYSTEM=SQLITE", caveats

    # Launcher invariants: Node 24 ABI pin and the VOLUMES_* defaults
    # under var/ (never upstream's absolute /config-style roots).
    launcher = (libexec/"gamevault").read
    assert_match 'GAMEVAULT_NODE_MAJOR="24"', launcher
    assert_match 'VOLUMES_SQLITEDB) _gamevault_default="$GAMEVAULT_VAR_DEFAULT/db"', launcher
    assert_match "_gamevault_yaml_lookup", launcher
    assert_match 'DB_SYSTEM="${DB_SYSTEM:-SQLITE}"', launcher

    # PostgreSQL clients: the launcher prepends the libpq bin dir,
    # and the built database service preserves PATH in the
    # pg_dump/pg_restore subprocess env (upstream passes only
    # PGPASSWORD otherwise).
    assert_match 'GAMEVAULT_PG_BIN="', launcher
    assert_match "process.env.PATH",
                 (libexec/"dist/src/modules/database/database.service.js").read
    assert_match "effective SERVER_PORT", caveats

    # Cold start: boot against a throwaway SQLite-backed tree in the
    # test sandbox (real var/ is never touched) and require the
    # upstream health endpoint to answer.
    require "net/http"
    require "socket"
    require "uri"

    probe = TCPServer.new("127.0.0.1", 0)
    port = probe.addr[1]
    probe.close

    test_var = testpath/"var"
    env = {
      "ANALYTICS_ENABLED" => "false",
      "AUTH_SEED"         => "0123456789abcdef0123456789abcdef" \
                             "0123456789abcdef0123456789abcdef",
      "DB_SYSTEM"         => "SQLITE",
      "SERVER_PORT"       => port.to_s,
      "VOLUMES_CONFIG"    => (test_var/"config").to_s,
      "VOLUMES_FILES"     => (test_var/"files").to_s,
      "VOLUMES_LOGS"      => (test_var/"logs").to_s,
      "VOLUMES_MEDIA"     => (test_var/"media").to_s,
      "VOLUMES_PLUGINS"   => (test_var/"plugins").to_s,
      "VOLUMES_SAVEFILES" => (test_var/"savefiles").to_s,
      "VOLUMES_SQLITEDB"  => (test_var/"db").to_s,
      "WEB_UI_ENABLED"    => "false",
    }
    log = testpath/"gamevault-test.log"
    pid = spawn(env, bin/"gamevault", [:out, :err] => log.to_s)
    begin
      status = nil
      30.times do
        begin
          response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/api/status"))
          status = JSON.parse(response.body) if response.is_a?(Net::HTTPSuccess)
          break if status
        rescue
          # Server not listening yet; keep polling until the deadline.
        end
        sleep 1
      end
      assert_equal "HEALTHY", status&.dig("status"),
                   "gamevault did not become healthy; log: #{log.read}"
      assert_equal version.to_s, status&.dig("version")
    ensure
      Process.kill("TERM", pid)
      Process.wait(pid)
    end

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
