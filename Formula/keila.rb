class Keila < Formula
  desc "Open-source newsletter tool (email marketing campaigns and sign-up forms)"
  homepage "https://keila.io"
  url "https://github.com/pentacent/keila/archive/refs/tags/v0.40.2.tar.gz"
  sha256 "15de91971e54070dd620176848e6f417f597822c01694df979b5ca00b35dfaf8"
  license "AGPL-3.0-only"
  revision 1

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "cmake" => :build
  depends_on "elixir" => :build
  depends_on "erlang" => :build
  depends_on "node" => :build
  # fast_html's lexbor C build shells out to cmake (its bundled
  # Makefile), so cmake is a genuine build dependency. The mjml
  # Rustler NIF ships precompiled (rustler_precompiled), so no Rust
  # toolchain is needed.
  depends_on "ncurses"
  depends_on "openssl@4"
  depends_on "zlib-ng-compat"

  # Upstream publishes no binary release assets (the v0.40.2 GitHub
  # release carries none; distribution is the pentacent/keila Docker
  # image), so the server is built from the pinned source tarball,
  # mirroring the upstream ops/Dockerfile stages:
  #   * build: mix deps.get + deps.compile, `npm ci --prefix assets`,
  #     `mix deps.clean mime --build`, `mix assets.deploy` (esbuild/
  #     tailwind bundles plus phx.digest into priv/static), then a
  #     default `mix release`.
  #   * runtime: the release tree under _build/prod/rel/keila (full
  #     Erlang runtime included) is copied verbatim into
  #     libexec/keila-app, mirroring the upstream image layout where
  #     /opt/app holds the release and ENTRYPOINT runs bin/keila
  #     start. The keg owns no port of its own: PORT (upstream
  #     default 4000) is set by the service block.
  # Postgresql is external (the Ecto/postgrex driver needs no libpq
  # runtime dependency): DB_URL is required. Upstream's application
  # otherwise runs Keila.ReleaseTasks.init() (migrate + seed) on
  # every boot unless :skip_migrations is set, so the packaged
  # production config sets that flag before `mix release`: the
  # server never migrates or seeds on start, and the documented
  # one-time `Keila.ReleaseTasks.init()` / post-upgrade
  # `Keila.ReleaseTasks.migrate()` eval steps own schema changes
  # and the seeded root account. Required DB_URL /
  # SECRET_KEY_BASE / MAILER_SMTP_* values are documented in
  # caveats and supplied via the per-service `brew services` env
  # file, never committed here.

  def install
    ENV["MIX_ENV"] = "prod"
    ENV["MIX_HOME"] = buildpath/"mix-home"
    ENV["HEX_HOME"] = buildpath/"hex-home"
    # `mix local.hex` resolves MIX_HOME with Mix.Local.read_path!/2,
    # which raises :badpath when the directory does not exist yet;
    # create the toolchain homes before the first mix invocation.
    (buildpath/"mix-home").mkpath
    (buildpath/"hex-home").mkpath
    # NOTE: do not set HEX_MIRROR here. Mix.Hex.url/0 falls back to
    # System.get_env("HEX_MIRROR"), and an empty string is truthy in
    # Elixir, which yields a relative metadata path and a :badpath
    # CaseClauseError in `mix local.hex`.

    # The upstream Dockerfile installs Hex/rebar with
    # `mix local.hex --force` / `mix local.rebar --force`, then
    # fetches and compiles the locked dependency closure.
    system "mix", "local.hex", "--force"
    system "mix", "local.rebar", "--force"
    system "mix", "deps.get"
    system "mix", "deps.compile"

    # --- Assets (upstream Dockerfile) ---
    # npm fetch hardening (tap standard, see CONTRIBUTING.md):
    # serialize tarball fetches and retry with backoff.
    system "npm", "ci",
           "--prefix", "assets",
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"

    # Upstream rebuilds the mime app after the asset copy
    # (`mix deps.clean mime --build`) so the static-file digest step
    # picks up the freshly written priv/static tree.
    system "mix", "deps.clean", "mime", "--build"
    system "mix", "assets.deploy"

    # --- Release (upstream Dockerfile) ---
    # Upstream Keila.Application auto-runs ReleaseTasks.init()
    # (migrate + seed) at boot unless :skip_migrations is set, and
    # neither config/prod.exs nor the Docker image sets it. Append
    # the flag to the packaged production config so restarts never
    # mutate the database; schema changes stay explicit eval steps
    # (see caveats).
    (buildpath/"config/prod.exs").open("a") do |f|
      f.write "\nconfig :keila, :skip_migrations, true\n"
    end
    system "mix", "release"

    # Stage the release tree exactly as the Dockerfile runtime stage
    # copies it into /opt/app.
    app_dir = libexec/"keila-app"
    app_dir.mkpath
    (buildpath/"_build/prod/rel/keila").children.each do |entry|
      app_dir.install entry
    end

    # `mix release` bakes a single distribution cookie into
    # releases/COOKIE; publishing it in a bottle would give every
    # install the same Erlang distribution secret. The launcher
    # generates a per-install cookie under var/keila instead (see
    # below), so drop the shipped one.
    shipped_cookie = app_dir/"releases/COOKIE"
    shipped_cookie.unlink if shipped_cookie.exist?

    # Self-locating launcher: resolve this script's real directory
    # (through the bin/ symlink) and exec the packaged release start
    # command (upstream ENTRYPOINT ["bin/keila"], CMD ["start"]) from
    # the packaged tree, wherever the package lives. Subcommands
    # (start, version, eval ...) pass through unchanged, so
    # `keila eval "Keila.ReleaseTasks.migrate()"` runs the upstream
    # migration task against the configured DB_URL.
    (libexec/"keila").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the keila Homebrew formula. Do not edit.
      set -euo pipefail

      KEILA_VERSION="__VERSION__"

      case "${1:-}" in
        -h|--help)
          cat <<'USAGE'
      Usage: keila [start|start_iex|daemon|version|eval "EXPR"|...]

        (no command)   start the Keila server (upstream default)
        start          start the Keila server in the foreground
        version        print the release name and version
        eval "EXPR"    run an Elixir expression on a non-booted system
                       (e.g. eval "Keila.ReleaseTasks.migrate()")

      Keila is configured entirely by environment variables; the
      required ones (DB_URL, SECRET_KEY_BASE and the MAILER_SMTP_*
      system-mailer settings) are listed in the formula caveats
      (brew info keila). Without them the process exits naming the
      first missing variable.

      The release resolves its priv/, templates and static assets
      relative to the packaged tree, so this launcher cds into
      libexec/keila-app (mirroring the upstream Docker /opt/app
      layout) before exec'ing bin/keila.
      USAGE
          exit 0
          ;;
        --version)
          printf 'keila %s (upstream pentacent/keila %s)\n' \
            "$KEILA_VERSION" "$KEILA_VERSION"
          exit 0
          ;;
      esac

      KEILA_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      KEILA_APP="$KEILA_LIBEXEC/keila-app"
      # Package root for var/: a Homebrew keg is
      # <prefix>/Cellar/keila/<version>/libexec, so the prefix (home of
      # var/) is three levels above the keg root; in the flat
      # standalone layout libexec sits directly under the package
      # root. Ascend three levels only when the keg's grandparent is
      # really a Cellar directory, so uploads and the cookie never
      # land (or vanish) inside the versioned keg.
      KEILA_KEG_ROOT="$(cd "$KEILA_LIBEXEC/.." && pwd -P)"
      if [ "$(basename -- "$(dirname -- "$(dirname -- "$KEILA_KEG_ROOT")")")" = "Cellar" ]; then
        KEILA_PACKAGE_ROOT="$(cd "$KEILA_KEG_ROOT/../../.." && pwd -P)"
      else
        KEILA_PACKAGE_ROOT="$KEILA_KEG_ROOT"
      fi
      # The var/ root holds uploads and the per-install Erlang
      # cookie. An explicit absolute KEILA_VAR relocates it (the
      # formula test points it at testpath so brew test never writes
      # outside its sandbox); otherwise it defaults next to the
      # package/prefix.
      if [ -n "${KEILA_VAR:-}" ]; then
        case "$KEILA_VAR" in
          /*) ;;
          *)
            printf 'keila: KEILA_VAR must be an absolute path: %s\n' "$KEILA_VAR" >&2
            exit 1
            ;;
        esac
      else
        KEILA_VAR="$KEILA_PACKAGE_ROOT/var/keila"
      fi
      mkdir -p "$KEILA_VAR/uploads" || true
      # Direct starts must not fall back to upstream's ./uploads
      # default: the cd below would resolve it inside the versioned
      # keg, losing uploads on upgrade. Default to the persistent
      # var tree (the brew service sets the same path explicitly);
      # an explicit USER_CONTENT_DIR always wins.
      export USER_CONTENT_DIR="${USER_CONTENT_DIR:-$KEILA_VAR/uploads}"
      # Per-install Erlang distribution cookie (mode 600 under var);
      # the bottle ships no releases/COOKIE, so RELEASE_COOKIE is
      # always set from this file unless the caller provided one:
      # the upstream release script cats releases/COOKIE when
      # RELEASE_COOKIE is unset and exits 1 (set -e) on the missing
      # file, so ERLANG_COOKIE alone never reaches it. ERLANG_COOKIE
      # is set to the same value for direct erl invocations; a
      # caller-provided ERLANG_COOKIE feeds RELEASE_COOKIE. Concurrent
      # first starts converge on one cookie: each contender writes a
      # complete mode-0600 temp file and publishes it with a
      # no-replace hard link, then reads back the winning file. A
      # cookie that cannot be persisted aborts startup instead of
      # booting a node later remote/rpc commands cannot reach.
      if [ -z "${RELEASE_COOKIE:-}" ]; then
        if [ -z "${ERLANG_COOKIE:-}" ]; then
          cookie_file="$KEILA_VAR/.erlang.cookie"
          if [ ! -s "$cookie_file" ]; then
            # Never delete an existing cookie file here: a concurrent
            # first start may have published one between the -s probe
            # and the removal. A stale empty regular file cannot win
            # the no-replace publish below, so the read-back fails
            # closed ("cannot persist") and must be removed by hand.
            cookie_tmp="$KEILA_VAR/.erlang.cookie.tmp.$$"
            cookie_new="$(head -c 48 /dev/urandom | od -An -tx1 | tr -d ' \n')" || exit 1
            (umask 077; printf '%s' "$cookie_new" > "$cookie_tmp" 2>/dev/null) || {
              printf 'keila: cannot write Erlang cookie under %s; refusing to start\n' "$KEILA_VAR" >&2
              exit 1
            }
            ln "$cookie_tmp" "$cookie_file" 2>/dev/null || true
            rm -f "$cookie_tmp"
          fi
          if [ -s "$cookie_file" ]; then
            RELEASE_COOKIE="$(cat "$cookie_file")"
          else
            printf 'keila: cannot persist Erlang cookie at %s; refusing to start\n' "$cookie_file" >&2
            exit 1
          fi
        else
          RELEASE_COOKIE="$ERLANG_COOKIE"
        fi
        export RELEASE_COOKIE
      fi
      export ERLANG_COOKIE="${ERLANG_COOKIE:-$RELEASE_COOKIE}"
      cd "$KEILA_APP"
      exec ./bin/keila "${@:-start}"
    EOS
    (libexec/"keila").chmod 0755
    inreplace libexec/"keila", "__VERSION__", version.to_s

    bin.install_symlink libexec/"keila"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "elixir",
    )
  end

  def caveats
    <<~EOS
      Keila (#{version}) is an open-source newsletter tool: campaigns,
      sign-up forms and subscriber management, served by an
      Elixir/Phoenix (LiveView) application with Oban background jobs.
      Upstream distributes only a Docker image (no release binaries),
      so this formula builds the same `mix release` tree from the
      pinned source tarball (upstream ops/Dockerfile) and stages it
      under #{libexec}/keila-app, mirroring the upstream /opt/app
      image layout; the `keila` launcher runs bin/keila start from
      there, and every other release command (version, eval, remote,
      ...) passes through unchanged.

      PostgreSQL is required and external (Ecto/postgrex driver,
      nothing to install from this formula): create a database and
      user first. Four environment groups are required before the
      server can start; without them the process exits naming the
      first missing one:
        DB_URL                postgres://user:pass@host:5432/keila
        SECRET_KEY_BASE       strong random secret, at least 64
                              characters (openssl rand -hex 48)
        MAILER_SMTP_HOST      system-mailer relay host (SMTP is the
                              upstream default system mailer)
        MAILER_SMTP_FROM_EMAIL sender address for system mail
                              (MAILER_SMTP_USER defaults to it;
                              MAILER_SMTP_PASSWORD is required
                              unless MAILER_SMTP_AUTH_METHOD=none)

      For the brew-managed service, supply all of them through the
      per-service environment file that `brew services` reads on
      every (re)start (Homebrew 6.0.15+; it persists across
      upgrades). Never commit them to this formula's
      `environment_variables`. Resolve the config home the way brew
      does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/keila.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        DB_URL=postgres://keila:password@127.0.0.1:5432/keila
        SECRET_KEY_BASE=<openssl rand -hex 48 output>
        MAILER_SMTP_HOST=smtp.example.com
        MAILER_SMTP_FROM_EMAIL=noreply@example.com
        MAILER_SMTP_PASSWORD=<smtp password>
      WARNING (Linux): that mode 600 is only the condition for
      Homebrew to accept the file; it does not keep the values
      confidential under `brew services`. Homebrew merges the file's
      values into the generated systemd user unit and installs that
      unit mode 0644, so any local user who can traverse your home
      directory can read the database password and SECRET_KEY_BASE
      from the unit. On a multi-user host, do not use the brew
      service with real secrets; run `keila` directly with the
      variables set in a mode-600 file sourced by your own shell
      instead. On Homebrew < 6.0.15 the env file is ignored:
      upgrade Homebrew, or run `keila` directly with the variables
      set in your shell.

      Initialize the database once before first start, and apply
      migrations again after upgrades that ship new ones. The
      packaged server never migrates or seeds on start (its
      production config sets :skip_migrations, overriding
      upstream's boot-time init), so these explicit eval steps own
      all schema changes: init() migrates and seeds the root
      account (set KEILA_USER/KEILA_PASSWORD beforehand to choose
      its credentials; otherwise a root@localhost account is
      created with a generated password printed by the eval run),
      migrate() applies later migrations after upgrades. Your
      shell does not inherit the service env file, so set the
      variables there first, single-quoted so shell operators such
      as `&` in the password are not interpreted; do not source
      the service env file, its unquoted values are not safe to
      source:
        export DB_URL='postgres://keila:password@127.0.0.1:5432/keila'
        export SECRET_KEY_BASE='<openssl rand -hex 48 output>'
        export MAILER_SMTP_HOST='smtp.example.com'
        export MAILER_SMTP_FROM_EMAIL='noreply@example.com'
        export MAILER_SMTP_PASSWORD='<smtp password>'
        keila eval "Keila.ReleaseTasks.init()"      # first install only
        keila eval "Keila.ReleaseTasks.migrate()"   # after upgrades

      The brew service sets PORT=18040 (upstream defaults to port
      4000 and a ./uploads directory relative to the working
      directory). The launcher defaults uploads to #{var}/keila/uploads
      for both direct runs and the service (an explicit
      USER_CONTENT_DIR overrides it), so uploads never land in the
      versioned keg. KEILA_VAR, when set to an absolute path,
      relocates the var root for both uploads and the cookie (the
      service no longer pins USER_CONTENT_DIR, so both move together). Each
      install gets its own Erlang distribution cookie at
      #{var}/keila/.erlang.cookie (mode
      600, generated by the launcher on first start; concurrent
      first starts converge on one cookie, and startup aborts if
      the cookie cannot be persisted; an explicit
      RELEASE_COOKIE (or ERLANG_COOKIE) overrides it) — no shared
      cookie ships in the bottle. The
      endpoint has no host knob upstream, so the port binds all
      interfaces rather than loopback: keep it behind your own TLS
      reverse proxy and firewall (upstream fronts the Docker image
      the same way). Set URL_HOST (and URL_PORT/URL_SCHEMA as
      needed) to the public hostname users open, and override PORT
      in the same service env file to change the bind. The first
      registered account is the workspace owner, so register it
      immediately through the proxied URL. Service logs are at
      #{var}/log/keila.log.
    EOS
  end

  service do
    run [opt_bin/"keila", "start"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, which the
    # launcher's `env bash` lookup needs.
    environment_variables PATH: std_service_path_env,
                          PORT: "18040",
                          HOME: var/"keila"
    log_path var/"log/keila.log"
    error_log_path var/"log/keila.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    if OS.linux?
      out = shell_output("ldd #{libexec}/keila-app/erts-*/bin/beam.smp 2>&1")
      refute_match(/not found/, out)
      out = shell_output("ldd #{libexec}/keila-app/lib/crypto-*/priv/lib/crypto.so 2>&1")
      refute_match(/not found/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{libexec}/keila-app/erts-*/bin/beam.smp")
      refute_match(/not found/, out)
    end

    # 2. Launcher behavior: --help/--version need no database and
    # create no state.
    assert_predicate bin/"keila", :executable?
    help = shell_output("#{bin}/keila --help")
    assert_match "Usage: keila", help
    assert_match "eval", help

    version_out = shell_output("#{bin}/keila --version")
    assert_match "keila #{version} (upstream pentacent/keila #{version})", version_out

    # 2b. The packaged upstream release: `version` passes through
    # to bin/keila and prints the release name/version. Brew test
    # runs inside a sandbox where the prefix var/ is not writable,
    # so point the launcher's var root at testpath (KEILA_VAR).
    release_version = shell_output(
      "KEILA_VAR=#{testpath}/var/keila #{bin}/keila version",
    )
    assert_match "keila #{version}", release_version
    test_cookie = testpath/"var/keila/.erlang.cookie"
    assert_path_exists test_cookie
    assert_equal 0600, test_cookie.stat.mode & 0777

    # 2c. Without DB_URL the release exits 1 in config/runtime.exs
    # naming the missing variable, whichever directory the launcher
    # is invoked from.
    assert_predicate libexec/"keila-app/bin/keila", :executable?
    output = shell_output(
      "cd #{testpath} && env -u DB_URL -u SECRET_KEY_BASE " \
      "-u MAILER_SMTP_HOST -u MAILER_SMTP_FROM_EMAIL " \
      "-u MAILER_SMTP_PASSWORD -u RELEASE_COOKIE -u ERLANG_COOKIE " \
      "KEILA_VAR=#{testpath}/var/keila #{bin}/keila start 2>&1",
      1,
    )
    assert_match "DB_URL", output

    # 2d. The keg carries the packaged release tree the launcher
    # execs (priv/static digest manifest included).
    assert_path_exists libexec/"keila-app/lib/keila-#{version}/priv/static/cache_manifest.json"
    refute_empty Dir[libexec/"keila-app/lib/keila-#{version}/priv/repo/migrations/*"]
    refute_empty Dir[libexec/"keila-app/lib/crypto-*/priv/lib/crypto.so"]

    # 2e. Service credentials are supplied via the `brew services`
    # env file documented in caveats, never via
    # environment_variables, and migrations are an explicit
    # documented step.
    assert_match "keila.env", caveats
    assert_match "chmod 600", caveats
    assert_match "generated systemd", caveats
    assert_match "DB_URL", caveats
    assert_match "Keila.ReleaseTasks.migrate()", caveats
    assert_match "Keila.ReleaseTasks.init()", caveats
    assert_match "skip_migrations", caveats
    assert_match "PORT=18040", caveats
    assert_match "KEILA_VAR", caveats

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
