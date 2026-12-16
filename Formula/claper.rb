class Claper < Formula
  desc "Interactive live presentations from uploaded slides (self-hosted)"
  homepage "https://github.com/ClaperCo/Claper"
  url "https://github.com/ClaperCo/Claper/archive/refs/tags/v3.3.0.tar.gz"
  sha256 "5922a00e4ec28ca66c57470118e67ae233403e43c396b01b6a4c13a7a9b77aa7"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Upstream publishes no release binaries for v3.3.0 (the release has no
  # assets); distribution is the ghcr.io/claperco/claper Docker image or a
  # source build. This formula reproduces the upstream Dockerfile builder
  # stage from the pinned tarball: Elixir 1.18.4 on Erlang/OTP 28
  # (.tool-versions / Dockerfile builder image hexpm/elixir:1.18.4-erlang-
  # 28.0.1), Node assets, then `mix release`. The release bundles its own
  # ERTS (erts-16.4.x), so the keg runs without a linked Erlang/Elixir;
  # brewed OTP 28 is still required at build time because homebrew-core's
  # elixir formula depends on the default erlang (OTP 29.x), and upstream
  # pins OTP 28 -- compiling on OTP 29 would bundle ERTS 17.x the pinned
  # sources were never built or tested against. Erlang@28 is keg-only, so
  # the install puts its bin/ first on PATH for mix (and mix's shebang
  # resolves erl from that same PATH pin).
  #
  # PostgreSQL is external and not bundled: DATABASE_URL must point at an
  # operator database (upstream's compose uses postgres:15). The required
  # DATABASE_URL / SECRET_KEY_BASE values live in a private mode-600 env
  # file that the launcher parses at runtime (CLAPER_ENV_FILE; the brew
  # service unit carries only the path, never the secrets), never
  # committed here and never seeded. Migrations + the default-admin seed
  # run explicitly through `claper migrate` / `claper seed` (the
  # release's Claper.Release tasks, mirroring the Docker CMD) instead of
  # mutating the database on every service start.
  #
  # Slide conversion is the one genuinely host-sided piece: converting an
  # uploaded PPT/PPTX to PDF shells out to `libreoffice`/`soffice`
  # (Claper.Tasks.Converter.get_libreoffice_binary/0), PDF pages to JPG to
  # `gs` (ghostscript, hard-coded name), and thumbnails to ImageMagick
  # (`magick`/`convert`/`convert-im6.q16` by name). Ghostscript and
  # ImageMagick are brewed runtime deps; LibreOffice has no Homebrew
  # formula or cask, so a host `libreoffice` on PATH (or `soffice` on
  # macOS/Homebrew cask installs) is required for PPT/PPTX uploads (see
  # caveats). PDF uploads need only the two packaged tools.
  #
  # Uploaded slides land under PRESENTATION_STORAGE_DIR/uploads.
  # Upstream sets :storage_dir only at compile time (config/config.exs
  # reads the env), and the endpoint's /uploads plug snapshots it with
  # Application.compile_env/2 -- upstream's Dockerfile bakes
  # /app/uploads that way. Baking the Homebrew var path at compile time
  # instead would ship a /home/linuxbrew literal inside the release
  # (claper.app + endpoint beam), breaking the standalone/$ORIGIN
  # contract (no Homebrew-prefix reference may ship in the package).
  # This formula therefore compiles with the env unset (upstream's
  # relative "priv/static" default is baked, which is prefix-free) and
  # patches the pinned sources so the launcher-provided
  # PRESENTATION_STORAGE_DIR wins at runtime: a runtime.exs override
  # for the Application.get_env(:claper, :storage_dir) callers
  # (converter, presentations), and a runtime /uploads plug in the
  # endpoint. The launcher defaults the env to the packaged
  # var/claper (or <package>/var/claper after standalone relocation),
  # so bottle and standalone agree by construction.
  depends_on "elixir" => :build
  depends_on "erlang@28" => :build
  depends_on "node" => :build
  depends_on "ghostscript"
  depends_on "imagemagick"
  # The bundled ERTS links these directly (beam.smp DT_NEEDED
  # libncursesw.so.6/libz.so.1; the crypto NIF needs libcrypto.so.4),
  # so they are declared runtime deps instead of relying on
  # erlang@28's own dependency tree (brew linkage --test).
  depends_on :linux
  depends_on "ncurses"
  depends_on "openssl@4"
  depends_on "zlib-ng-compat"

  def install
    # OTP 28 pin (see header comment): erlang@28 is keg-only, so elect
    # its bin/ ahead of the default erlang/29 the elixir formula pulls.
    # mix's shebang resolves `erl` through PATH, so this single prepend
    # selects both the compiler VM and the bundled ERTS.
    ENV.prepend_path "PATH", formula_opt_bin("erlang@28").to_s

    ENV["MIX_ENV"] = "prod"

    # Storage-dir patches (see header comment). The compile-time
    # PRESENTATION_STORAGE_DIR stays unset so no Homebrew-prefix path
    # is baked into the release (standalone/$ORIGIN contract); the
    # launcher-provided env wins at boot through these two patches to
    # the pinned upstream sources:
    #   * config/runtime.exs gains a :storage_dir override from the env
    #     (every runtime Application.get_env(:claper, :storage_dir)
    #     caller: converter, presentations, event form).
    #   * the endpoint's compile-time /uploads Plug.Static becomes a
    #     runtime plug reading the same env-configured dir.
    runtime_storage_patch = <<-ELIXIR

    # Homebrew formula patch: take the slide storage dir from the
    # launcher-provided PRESENTATION_STORAGE_DIR at boot. Upstream
    # sets :storage_dir only at compile time (config/config.exs);
    # overriding it here keeps every runtime storage caller in
    # agreement with the environment, with no prefix path baked
    # into the release (standalone/$ORIGIN contract).
    if runtime_storage_dir = System.get_env("PRESENTATION_STORAGE_DIR") do
      config :claper, :storage_dir, runtime_storage_dir
    end
    ELIXIR
    runtime_exs = buildpath/"config/runtime.exs"
    # atomic_write (not Pathname#write): Homebrew 7's write guard
    # refuses to overwrite an existing file; atomic_write is the
    # documented overwrite path (cf. Utils::Inreplace internals).
    runtime_exs.atomic_write runtime_exs.read + runtime_storage_patch

    endpoint_ex = buildpath/"lib/claper_web/endpoint.ex"
    inreplace endpoint_ex,
              "  plug Plug.Static,\n    " \
              "at: \"/uploads\",\n    " \
              "from: Path.join([Application.compile_env(:claper, :storage_dir), \"uploads\"]),\n    " \
              "gzip: false\n",
              "  plug(:serve_uploads)\n"
    serve_uploads = <<-ELIXIR
    # Homebrew formula patch: serve /uploads from the
    # runtime-configured storage dir (see the runtime.exs patch
    # above) instead of upstream's compile-time
    # Application.compile_env(:claper, :storage_dir) snapshot,
    # which would bake a build-machine path into the endpoint
    # beam (standalone/$ORIGIN contract).
    def serve_uploads(conn, _opts) do
      opts =
        Plug.Static.init(
          at: "/uploads",
          from: Path.join([Application.get_env(:claper, :storage_dir), "uploads"]),
          gzip: false
        )

      Plug.Static.call(conn, opts)
    end

    ELIXIR
    inreplace endpoint_ex,
              "  def runtime_session(conn, _opts) do\n",
              serve_uploads + "  def runtime_session(conn, _opts) do\n"

    # Distribution defaults off in the release environment itself, not
    # only in the launcher: upstream rel/env.sh.eex hard-exports
    # RELEASE_DISTRIBUTION=sname, which overrides an exported `none`
    # when the release script sources releases/<vsn>/env.sh, and direct
    # release-bin invocation must not open an Erlang distribution
    # listener with the release-baked cookie. Patch the template so the
    # generated env.sh defaults distribution to none and refuses the
    # sname/name admin modes without a private RELEASE_COOKIE (the
    # artifact's releases/COOKIE is never accepted for administration).
    env_sh_eex = buildpath/"rel/env.sh.eex"
    odie "upstream release env template missing: #{env_sh_eex}" unless env_sh_eex.exist?
    env_sh_text = env_sh_eex.read
    if env_sh_text.include?("export RELEASE_DISTRIBUTION=sname")
      inreplace env_sh_eex,
                "export RELEASE_DISTRIBUTION=sname",
                'export RELEASE_DISTRIBUTION="${RELEASE_DISTRIBUTION:-none}"'
    else
      odie "unexpected upstream rel/env.sh.eex (RELEASE_DISTRIBUTION=sname missing)"
    end
    if env_sh_text.include?("export RELEASE_NODE=<%= @release.name %>")
      inreplace env_sh_eex,
                "export RELEASE_NODE=<%= @release.name %>",
                'export RELEASE_NODE="${RELEASE_NODE:-<%= @release.name %>}"'
    else
      odie "unexpected upstream rel/env.sh.eex (RELEASE_NODE missing)"
    end
    env_sh_eex.atomic_write env_sh_eex.read + <<~SH
      # Homebrew patch: refuse distributed modes without a private
      # per-install cookie; the public release artifact's releases/COOKIE
      # is never used for administration.
      case "${RELEASE_DISTRIBUTION:-none}" in
        none|sname|name) ;;
        *)
          echo "ERROR: Expected RELEASE_DISTRIBUTION to be none, sname or name" >&2
          exit 1
          ;;
      esac
      if [ "${RELEASE_DISTRIBUTION:-none}" != "none" ] && [ -z "${RELEASE_COOKIE:-}" ]; then
        echo "ERROR: distributed release requires a private RELEASE_COOKIE" >&2
        exit 1
      fi
    SH

    # Upstream builder-stage steps (Dockerfile): mix deps.get, npm install
    # under assets/, mix compile, mix assets.deploy, mix release. The
    # pinned assets mix task also runs `cmd --cd assets npm install`
    # itself; keep the explicit install so a missing JS toolchain fails
    # at the install step rather than inside the assets task. Deps live
    # in assets/package.json only (no root package.json); run the
    # hardened install from assets/ so its fetch limits cover the real
    # download. The later `mix assets.deploy` then finds node_modules
    # already present.
    system "mix", "deps.get", "--only", "prod"
    # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
    # fetches and retry with backoff; mitigation for registry egress
    # flakes (fider/dasharr precedent), not a cure for runner outages.
    cd "assets" do
      system "npm", "install", *std_npm_args(prefix: false),
             "--maxsockets", "1",
             "--fetch-retries=5",
             "--fetch-retry-mintimeout=20000",
             "--fetch-retry-maxtimeout=120000"
    end
    system "mix", "compile"
    system "mix", "assets.deploy"
    system "mix", "release", "--overwrite"

    release = buildpath/"_build/prod/rel/claper"
    odie "mix release output missing: #{release}" unless (release/"bin/claper").exist?

    # Stage the release under libexec/release; bin/claper is the
    # release's own start script (it self-locates the bundled ERTS).
    libexec.mkpath
    cp_r release, libexec/"release"
    # The release tree ships priv/repo/seeds.exs (verified against the
    # local build); Claper.Release.seeds/0 evals it via app_dir, so the
    # migrate/seed commands below rely on it. Die loudly if upstream
    # ever stops shipping it rather than staging a dead command.
    seeds = libexec/"release/lib/claper-#{version}/priv/repo/seeds.exs"
    odie "release seeds.exs missing: #{seeds}" unless seeds.exist?
    # Verify the env.sh.eex patch reached the staged release.
    staged_env_sh = Dir.glob(libexec/"release/releases/*/env.sh")
    odie "release env.sh missing under #{libexec}/release/releases" if staged_env_sh.empty?
    patched_env_sh = staged_env_sh.any? do |path|
      File.read(path).include?('RELEASE_DISTRIBUTION="${RELEASE_DISTRIBUTION:-none}"')
    end
    odie "release env.sh was not patched for distribution default" unless patched_env_sh

    (libexec/"claper").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the claper Homebrew formula. Do not edit.
      set -euo pipefail

      CLAPER_VERSION="__VERSION__"
      CLAPER_RELEASE_BIN="__RELEASE_BIN__"
      CLAPER_STORAGE_DEFAULT="__STORAGE_DEFAULT__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: claper [start|migrate|seed|remote|stop]

      Runs Claper (upstream ClaperCo/Claper) from the Elixir release
      staged in this keg. PostgreSQL is external and not bundled.
      Two variables are required (see the formula caveats -- for the
      brew service they come from the private mode-600 file named by
      CLAPER_ENV_FILE):
        DATABASE_URL     postgres://user:pass@host:5432/claper
        SECRET_KEY_BASE  openssl rand -base64 48 (at least 32 bytes)
      Defaults applied here when unset: LISTEN_IP=127.0.0.1,
      PORT=18041, BASE_URL=http://127.0.0.1:18041,
      PRESENTATION_STORAGE_DIR=<packaged var/claper>,
      PRESENTATION_STORAGE=local. Apply the migrations and seed
      once before first use (commands in caveats); `claper` with no
      arguments is `claper start`.
      USAGE
          exit 0
          ;;
        --version)
          printf 'claper %s (upstream ClaperCo/Claper %s)\n' \
            "$CLAPER_VERSION" "$CLAPER_VERSION"
          exit 0
          ;;
      esac

      # Load credentials/config from a private env file when
      # CLAPER_ENV_FILE is set. Homebrew merges services/<formula>.env
      # values into the generated systemd unit as Environment= lines
      # (mode 0644, and systemd expands `%` specifiers there), so the
      # service unit passes only this file path and the launcher parses
      # the file itself. Parse KEY=value line-by-line and export
      # verbatim -- never source or eval shell code -- so percent-encoded
      # URLs (%40) and shell metacharacters reach Claper unchanged.
      if [[ -n "${CLAPER_ENV_FILE:-}" ]]; then
        if [[ ! -f "$CLAPER_ENV_FILE" ]]; then
          printf 'claper: CLAPER_ENV_FILE is not a regular file: %s\n' "$CLAPER_ENV_FILE" >&2
          exit 1
        fi
        env_mode="$(stat -c '%a' -- "$CLAPER_ENV_FILE")" || {
          printf 'claper: cannot stat CLAPER_ENV_FILE: %s\n' "$CLAPER_ENV_FILE" >&2
          exit 1
        }
        if [[ "${env_mode: -2}" != "00" ]]; then
          printf 'claper: CLAPER_ENV_FILE must not be group/world accessible (chmod 600 %s)\n' "$CLAPER_ENV_FILE" >&2
          exit 1
        fi
        while IFS= read -r env_line || [[ -n "$env_line" ]]; do
          env_line="${env_line%$'\r'}"
          [[ -z "$env_line" || "$env_line" == \#* ]] && continue
          if [[ "$env_line" != *=* ]]; then
            printf 'claper: invalid line in %s (expected KEY=value)\n' "$CLAPER_ENV_FILE" >&2
            exit 1
          fi
          env_key="${env_line%%=*}"
          env_val="${env_line#*=}"
          if [[ ! "$env_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            printf 'claper: invalid variable name in %s: %s\n' "$CLAPER_ENV_FILE" "$env_key" >&2
            exit 1
          fi
          export "$env_key=$env_val"
        done < "$CLAPER_ENV_FILE"
      fi

      missing=0
      for var in DATABASE_URL SECRET_KEY_BASE; do
        if [[ -z "${!var:-}" ]]; then
          printf 'claper: %s is not set (see formula caveats)\n' "$var" >&2
          missing=1
        fi
      done
      if (( missing )); then
        exit 1
      fi

      # Upstream (config/runtime.exs) raises unless SECRET_KEY_BASE is
      # at least 32 bytes (byte_size/1); fail here with the actionable
      # message first. Prefer pure Bash: count bytes with wc -c on a
      # printf of the value (no fork of the release, no RELEASE_TMP
      # dependency, no eval stderr to triage). Under LC_ALL=C Bash
      # ${#...} counts characters, while the Elixir binary view is raw
      # bytes, so wc -c (byte count) is the correct comparator; the
      # release's own check remains the backstop for exotic encodings.
      # (Round 4 used the release eval here with a separate nonzero
      # branch; the eval made every start depend on a writable
      # RELEASE_TMP, so a valid secret plus an unwritable tmp
      # misreported "must be at least 32 bytes long".)
      secret_len="$(printf '%s' "${SECRET_KEY_BASE:-}" | LC_ALL=C wc -c)"
      secret_len="${secret_len//[[:space:]]/}"
      if [[ -z "$secret_len" || "$secret_len" -lt 32 ]]; then
        printf 'claper: SECRET_KEY_BASE must be at least 32 bytes long (openssl rand -base64 48)\n' >&2
        exit 1
      fi

      export LISTEN_IP="${LISTEN_IP:-127.0.0.1}"
      export PORT="${PORT:-18041}"
      export BASE_URL="${BASE_URL:-http://127.0.0.1:$PORT}"
      export PRESENTATION_STORAGE_DIR="${PRESENTATION_STORAGE_DIR:-$CLAPER_STORAGE_DEFAULT}"
      export PRESENTATION_STORAGE="${PRESENTATION_STORAGE:-local}"

      # Upstream rel/env.sh.eex ships RELEASE_DISTRIBUTION=sname, so
      # `start` boots an Erlang distribution listener with the
      # release-baked cookie even though the HTTP endpoint binds the
      # loopback (RELEASE_DISTRIBUTION controls epmd/distribution,
      # not the Phoenix endpoint). Default the listener off: with
      # `none` the release still serves HTTP but accepts no
      # distribution connections (remote shells, `remote`, `stop`).
      # An operator who needs the admin shell opts back in
      # explicitly per boot with a private per-install cookie:
      #   RELEASE_DISTRIBUTION=sname RELEASE_NODE=claper \
      #     RELEASE_COOKIE="$(cat ~/.claper_cookie)" claper remote
      # Never commit or ship that value. `start` rejects a cookie in
      # the default undistributed mode and rejects distributed startup
      # without a private cookie; `remote`/`stop` require both the
      # explicit sname/name opt-in and that private cookie. The
      # packaged env.sh enforces the same rule at the release boundary.
      : "${RELEASE_DISTRIBUTION:=none}"
      export RELEASE_DISTRIBUTION
      case "$RELEASE_DISTRIBUTION" in
        none|sname|name) ;;
        *)
          printf 'claper: refusing RELEASE_DISTRIBUTION=%s (expected none|sname|name)\n' "$RELEASE_DISTRIBUTION" >&2
          exit 1
          ;;
      esac

      case "${1:-start}" in
        start)
          if [[ "$RELEASE_DISTRIBUTION" == "none" && -n "${RELEASE_COOKIE:-}" ]]; then
            printf 'claper: RELEASE_COOKIE is set but `start` runs undistributed; unset it or set RELEASE_DISTRIBUTION=sname with a private cookie\n' >&2
            exit 1
          fi
          if [[ "$RELEASE_DISTRIBUTION" != "none" && -z "${RELEASE_COOKIE:-}" ]]; then
            printf 'claper: RELEASE_DISTRIBUTION=%s requires a private per-install RELEASE_COOKIE (never the shipped default)\n' "$RELEASE_DISTRIBUTION" >&2
            exit 1
          fi
          exec "$CLAPER_RELEASE_BIN" start
          ;;
        migrate)
          exec "$CLAPER_RELEASE_BIN" eval 'Claper.Release.migrate()'
          ;;
        seed)
          exec "$CLAPER_RELEASE_BIN" eval 'Claper.Release.seeds()'
          ;;
        remote|stop)
          if [[ "$RELEASE_DISTRIBUTION" == "none" ]]; then
            printf 'claper: `%s` needs Erlang distribution; rerun with RELEASE_DISTRIBUTION=sname RELEASE_NODE=claper RELEASE_COOKIE="$(cat <private-cookie-file>)"\n' "$1" >&2
            exit 1
          fi
          if [[ -z "${RELEASE_COOKIE:-}" ]]; then
            printf 'claper: RELEASE_COOKIE is not set; distribution requires a private per-install cookie, never a shipped default\n' >&2
            exit 1
          fi
          exec "$CLAPER_RELEASE_BIN" "$1"
          ;;
        *)
          printf 'claper: unknown command: %s (try --help)\n' "$1" >&2
          exit 1
          ;;
      esac
    EOS
    (libexec/"claper").chmod 0755
    {
      "__VERSION__"         => version.to_s,
      "__RELEASE_BIN__"     => (libexec/"release/bin/claper").to_s,
      "__STORAGE_DEFAULT__" => (var/"claper").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"claper", placeholder, escaped
    end

    bin.install_symlink libexec/"claper"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "elixir-otp28",
    )
  end

  # Uploaded slides (converted images + thumbs) live under
  # var/claper/uploads. Create the writable target directory here; the
  # service pins PRESENTATION_STORAGE_DIR at it, and the release reads
  # that directory at boot (see the runtime.exs patch in install).
  post_install_steps do
    mkdir_p "claper/uploads", base: :var
  end

  def caveats
    <<~EOS
      Claper (#{version}) is a Phoenix/LiveView application backed by
      PostgreSQL; no database is bundled. Provision PostgreSQL >= 15
      yourself (upstream's Docker compose uses postgres:15), create a
      database and user, and apply the pinned schema + seed once
      before first use (from any directory -- `claper` is on PATH
      after `brew install`):
        export DATABASE_URL='postgres://claper:CHANGE_ME@host:5432/claper'
        export SECRET_KEY_BASE='<openssl rand -base64 48 output>'
        claper migrate
        claper seed
      `claper migrate` runs Claper.Release.migrate/0 and
      `claper seed` runs Claper.Release.seeds/0 (the tasks in the
      upstream Docker CMD), both idempotent; re-run migrate after
      upgrading this formula. The seed creates the default admin
      admin@claper.co / claper when no users exist -- log in and change
      that password immediately. The brew service does not run either
      command on start, so a service started before migrate/seed will
      fail its database connections (see the service log).

      Two environment variables are required before the service can
      start (generate the secret once, never reuse or commit it):
        DATABASE_URL     postgres://claper:CHANGE_ME@host:5432/claper
        SECRET_KEY_BASE  openssl rand -base64 48 (at least 32 bytes)

      For the brew-managed service, supply both through a private
      mode-600 env file at #{var}/claper.env. The service unit carries
      only its path (CLAPER_ENV_FILE=#{var}/claper.env), never the
      values; the launcher parses the file at runtime without sourcing
      or evaluating shell code, so percent-encoded and metacharacter
      values reach Claper unchanged. Create it once (persists across
      upgrades):
        env_file="#{var}/claper.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DATABASE_URL=postgres://claper:CHANGE_ME@host:5432/claper
        SECRET_KEY_BASE=<base64 secret>
      The launcher refuses a CLAPER_ENV_FILE that is missing or
      group/world accessible (hence 600). Do NOT put these values in
      Homebrew's per-service env file
      ($XDG_CONFIG_HOME/homebrew/services/claper.env): Homebrew merges
      that file into the generated unit (mode 0644) and systemd expands
      `%` in `Environment=` lines, exposing the credentials and
      corrupting percent-encoded URLs. For direct shell commands, export
      the values in your shell or prefix them with the same file (e.g.
      CLAPER_ENV_FILE="#{var}/claper.env" claper migrate). The standalone
      package has no service env file: always export the two variables
      in the shell (single-quoted; never commit them). Then restart the
      (non-sudo) user service:
        brew services restart claper
      Homebrew still applies a services/claper.env override if one
      exists, so keep secrets out of that path; it ignores overrides for
      root/`sudo` services, so keep the default user service.

      The brew service binds 127.0.0.1:18041 via
      LISTEN_IP/PORT/BASE_URL in its environment (upstream default
      0.0.0.0:4000). Set BASE_URL in the private env file to your
      public URL (e.g. https://claper.example.com) before first use:
      it is baked into generated URLs, cookies and the endpoint config
      at boot, so changing it later requires a service restart with
      the new value (session cookies signed with the old URL stop
      matching). Front the loopback port with your own TLS reverse
      proxy for public deployments; attendees join by event code from
      their phones, so the service is unusable from outside loopback
      without one. To also render PDF/PPT uploads the host additionally
      needs Ghostscript (brewed `ghostscript` formula, declared dep)
      and ImageMagick (brewed `imagemagick` formula, declared dep) on
      the service PATH (the service sets std_service_path_env).

      Slide conversion needs host tools the keg cannot bundle:
      PPT/PPTX uploads are converted to PDF by LibreOffice
      (`libreoffice` on Linux, `soffice` on macOS -- upstream
      Claper.Tasks.Converter), PDF pages to JPG by Ghostscript (`gs`,
      packaged here as the brewed ghostscript dep), and thumbnails by
      ImageMagick (`magick`/`convert`, packaged here). LibreOffice has
      no Homebrew formula or cask, so install it from your OS package
      manager (Debian/Ubuntu: `sudo apt install libreoffice-impress`,
      which provides the `soffice` binary upstream looks up first on
      some distros; upstream's Docker image installs
      libreoffice-impress for the same reason) and make sure
      `libreoffice` (or `soffice`) is on the service PATH. Without it,
      PDF uploads still work; PPT/PPTX uploads fail conversion and
      stay in progress state.

      Uploaded slides live under #{var}/claper/uploads (created on
      install). PRESENTATION_STORAGE_DIR controls where the conversion
      writes and the /uploads serving read from at boot: both the
      launcher and the service environment default it to
      #{var}/claper (the parent; the release appends `uploads`, so
      the default serves #{var}/claper/uploads). Point it at another
      parent directory to relocate both together (the formula patches
      upstream to read it at runtime; see the formula header
      comment), e.g. PRESENTATION_STORAGE_DIR=/srv/claper serves
      /srv/claper/uploads -- not PRESENTATION_STORAGE_DIR=/srv/claper/uploads,
      which would serve /srv/claper/uploads/uploads.
      PRESENTATION_STORAGE=local is
      the default; S3 storage (PRESENTATION_STORAGE=s3 plus the
      S3_* variables from upstream's .env.sample) is supported
      unchanged through the private env file.

      Manage the service with:
        brew services start heretek-ai/tap/claper
      The service logs to #{var}/log/claper.log. The standalone
      package (pkg/packages.json) ships the same release with
      $ORIGIN-relative ERTS paths for root consumption inside LXCs;
      run it with DATABASE_URL/SECRET_KEY_BASE in the environment,
      `claper migrate` + `claper seed` once, then
      `claper start`. The host must additionally provide
      PostgreSQL (DATABASE_URL), ghostscript (`gs`), imagemagick
      (`magick`/`convert`), and `libreoffice`/`soffice` for PPT/PPTX
      conversion, plus the usual glibc loader libraries for the
      bundled ERTS binaries and a libcrypto.so.4 provider (OpenSSL 4;
      the bundled crypto NIF links libcrypto.so.4, which most
      distributions do not ship system-wide -- Ubuntu provides only
      libcrypto.so.3 -- so copy or symlink the brewed openssl@4
      libcrypto.so.4 into the host loader path, e.g.
      /usr/local/lib, and run ldconfig).
    EOS
  end

  service do
    run [opt_bin/"claper"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, so the
    # converter's exec of `gs`/`magick`/`convert` (runtime deps in
    # their own kegs) and of host `libreoffice`/`soffice` fails.
    environment_variables PATH:                     std_service_path_env,
                          LISTEN_IP:                "127.0.0.1",
                          PORT:                     "18041",
                          BASE_URL:                 "http://127.0.0.1:18041",
                          PRESENTATION_STORAGE_DIR: (var/"claper").to_s,
                          PRESENTATION_STORAGE:     "local",
                          CLAPER_ENV_FILE:          (var/"claper.env").to_s
    log_path var/"log/claper.log"
    error_log_path var/"log/claper.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit: the bundled ERTS binaries must
    # resolve every library (host glibc loader path; no Homebrew
    # prefix reference may ship in the keg).
    # Linux-only formula (depends_on :linux): audit the bundled ERTS
    # with ldd. Deliberately no macOS branch: the bottle-matrix
    # classifier (scripts/classify_changed_formulae.py) treats any
    # macOS reference as portable and would schedule this formula on
    # macOS, where test-bot skips it and the workflow fails the skip.
    out = shell_output("ldd #{libexec}/release/erts-*/bin/beam.smp 2>&1")
    refute_match(/not found/, out)
    assert_equal 0, shell_output("grep -rl /home/linuxbrew #{libexec}/release/lib/claper-#{version} 2>/dev/null | wc -l").strip.to_i

    # 2. CLI behaviour: --help/--version answer without a database;
    # without the required secrets the launcher exits 1 naming them.
    assert_predicate bin/"claper", :executable?
    assert_predicate libexec/"release/bin/claper", :executable?
    assert_path_exists libexec/"release/lib/claper-#{version}/priv/repo/seeds.exs"
    help = shell_output("#{bin}/claper --help")
    assert_match "Usage: claper", help
    version_out = shell_output("#{bin}/claper --version")
    assert_match "claper #{version} (upstream ClaperCo/Claper #{version})", version_out

    # Service credentials are supplied via the private env file named by
    # CLAPER_ENV_FILE (parsed by the launcher), never via
    # environment_variables or Homebrew's services/claper.env merge.
    assert_match "claper.env", caveats
    assert_match "chmod 600", caveats
    assert_match "DATABASE_URL", caveats
    assert_match "SECRET_KEY_BASE", caveats
    assert_match "18041", caveats
    # The generated unit carries only the private env-file path, never
    # the credentials or a percent-encoded URL value (systemd would
    # expand `%` escapes and install the unit mode 0644).
    generated = service.to_systemd_unit
    assert_match "CLAPER_ENV_FILE=#{var}/claper.env", generated
    refute_match(/DATABASE_URL|SECRET_KEY_BASE/, generated)
    # The release env.sh itself defaults distribution off and refuses
    # distributed modes without a private cookie (even if the release
    # binary is invoked directly).
    env_sh = Dir.glob((libexec/"release/releases/*/env.sh").to_s).first
    refute_nil env_sh
    env_sh_text = File.read(env_sh)
    assert_match 'RELEASE_DISTRIBUTION="${RELEASE_DISTRIBUTION:-none}"', env_sh_text
    assert_match "private RELEASE_COOKIE", env_sh_text
    assert_equal "none",
                 shell_output("env -u RELEASE_DISTRIBUTION -u RELEASE_COOKIE sh -c " \
                              "'. #{env_sh}; printf %s \"$RELEASE_DISTRIBUTION\"'")
    distributed = shell_output(
      "env -u RELEASE_COOKIE RELEASE_DISTRIBUTION=sname sh -c '. #{env_sh}' 2>&1",
      1,
    )
    assert_match "private RELEASE_COOKIE", distributed
    output = shell_output(
      "env -u DATABASE_URL -u SECRET_KEY_BASE #{bin}/claper 2>&1",
      1,
    )
    assert_match "DATABASE_URL is not set", output
    assert_match "SECRET_KEY_BASE is not set", output

    # A too-short secret is rejected up front with the actionable
    # message (upstream raises the same requirement in runtime.exs).
    output = shell_output(
      "env DATABASE_URL=postgres://u:p@host/db SECRET_KEY_BASE=abc #{bin}/claper 2>&1",
      1,
    )
    assert_match "at least 32 bytes", output

    # 2b. Runtime tool dependencies: the converter execs gs and
    # magick/convert by name; they live in their own kegs, so resolve
    # them through the test PATH rather than bin/.
    assert_path_exists which("gs")
    assert_path_exists which("magick")

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
    assert_equal "elixir-otp28", manifest["runtime"]
  end
end
