class Pgbackweb < Formula
  desc "Effortless PostgreSQL backups with a user-friendly web interface"
  homepage "https://github.com/eduardolat/pgbackweb"
  url "https://github.com/eduardolat/pgbackweb/archive/refs/tags/v0.6.2.tar.gz"
  sha256 "30bf922877b94bb61f106de923c6d42f140e061431964cf73d4a2419f3afef02"
  license "AGPL-3.0-only"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "go" => :build
  depends_on "node" => :build
  depends_on "sqlc" => :build
  # Upstream RestoreZip execs wget and unzip by name
  # (internal/integration/postgres/postgres.go) and migrations are applied
  # with the goose CLI, so all three are runtime dependencies, not build-only.
  depends_on "goose"
  depends_on "unzip"
  depends_on "wget"

  # Upstream hardcodes Debian psql/pg_dump paths under /usr/lib/postgresql/
  # (internal/integration/postgres/postgres.go) with no PATH/env lookup, and
  # local backups under the fixed /backups directory
  # (internal/integration/storage/local.go). Neither path has an upstream
  # configuration knob, and upstream ships no release assets, so the Go
  # binary is built from the pinned source tarball. The brew postgresql
  # formulae install clients under the Homebrew prefix rather than the
  # Debian paths, so a depends_on would not resolve them; the caveats
  # document the honest Linux requirement and the macOS limitation. The
  # required PBW_ENCRYPTION_KEY / PBW_POSTGRES_CONN_STRING environment
  # variables are documented in caveats (supplied via the per-service
  # `brew services` env file, never committed here); the service block
  # only sets PATH and the loopback bind.

  def install
    # Upstream's build (Taskfile.yml: gen:db + build:static) generates the
    # sqlc Go bindings and the minified CSS/JS that are embedded into the
    # binary via //go:embed. Reproduce those two steps with the pinned
    # node/sqlc build dependencies instead of the upstream `task` runner.
    # npm fetch hardening (tap standard, see CONTRIBUTING.md): serialize
    # tarball fetches and retry with backoff. Mitigation for registry
    # egress flakes (fider/dasharr precedent), not a cure for runner
    # DNS/outages. Flags verified against brew-bundled npm 11.x.
    system "npm", "install", *std_npm_args(prefix: false),
           "--maxsockets", "1",
           "--fetch-retries=5",
           "--fetch-retry-mintimeout=20000",
           "--fetch-retry-maxtimeout=120000"
    system "node", "./scripts/sqlc-prebuild.ts"
    system "sqlc", "generate"
    system "npm", "run", "tailwindcss", "--", "--minify",
           "--config", "./tailwind.config.ts",
           "--input", "./internal/view/static/css/style.css",
           "--output", "./internal/view/static/build/style.min.css"
    system "node", "./scripts/build-js.ts"

    # Embed the release version (upstream scripts/set-version.sh writes
    # internal/config/version.go; the source tarball ships v0.0.0-dev).
    version_file = buildpath/"internal/config/version.go"
    version_file.unlink
    version_file.write <<~GO
      package config

      const Version = "v#{version}"
    GO

    system "go", "build", *std_go_args(output: bin/"pgbackweb"), "./cmd/app"
    system "go", "build", *std_go_args(output: libexec/"change-password"), "./cmd/changepw"

    # Upstream applies schema changes with an external goose invocation
    # (Taskfile.yml servem/goose tasks) against internal/database/migrations;
    # the app binary never reads that directory. Install the pinned SQL
    # migrations into the keg so users can run them with the declared
    # goose runtime dependency (see caveats) instead of needing a checkout.
    pkgshare.install "internal/database/migrations"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "go",
    )
  end

  # Local backups go to the fixed /backups directory (upstream
  # internal/integration/storage/local.go); there is no upstream env
  # knob to relocate it. Create the writable Homebrew target directory
  # here; on Linux the caveats document linking /backups to it, and on
  # macOS / is a sealed system volume so /backups cannot be created
  # there (see caveats).
  post_install_steps do
    mkdir_p "pgbackweb/backups", base: :var
  end

  def caveats
    <<~EOS
      PG Back Web stores its own data in PostgreSQL and shells out to
      versioned psql/pg_dump clients at the hardcoded Debian paths
      /usr/lib/postgresql/<major>/bin/{psql,pg_dump} (PostgreSQL 13-19,
      upstream internal/integration/postgres/postgres.go). There is no
      PATH or environment lookup: installing Homebrew's postgresql or
      postgresql@<major> formulae does NOT satisfy this, because their
      clients live under the Homebrew prefix (e.g.
      #{HOMEBREW_PREFIX}/opt/postgresql@17/bin), not the Debian paths.
      On Linux, install the matching postgresql-client-<major> packages
      for the servers you back up. On macOS the Debian paths do not
      exist and cannot be populated without privileged writes to roots
      outside the Homebrew prefix, so backups/restores cannot run
      against local clients until upstream adds a configurable client
      path; use the Linux bottle/service, or back up remote servers
      from there.

      Two environment variables are required before the service can start:
        PBW_ENCRYPTION_KEY         strong random key encrypting stored secrets
        PBW_POSTGRES_CONN_STRING   postgresql://user:pass@host:5432/pgbackweb?sslmode=disable

      For the brew-managed service, supply both variables through the
      per-service environment file that `brew services` reads on every
      (re)start (Homebrew 6.0.15+; it persists across upgrades). Never
      commit them to this formula's `environment_variables`. Resolve
      the config home the way brew does (XDG vars win over ~/.homebrew):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/pgbackweb.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Add one KEY=value line per variable (no quotes):
        PBW_ENCRYPTION_KEY=<strong random key>
        PBW_POSTGRES_CONN_STRING=postgresql://user:pass@host:5432/pgbackweb?sslmode=disable
      Then restart the (non-sudo) user service:
        brew services restart pgbackweb
      Homebrew skips the file if it is group- or world-writable (hence
      600 above) and ignores overrides for root/`sudo` services, so
      keep the default user service. On Homebrew < 6.0.15 the env file
      is ignored: upgrade Homebrew, or run `pgbackweb` directly with
      both variables set in your shell instead of via the service.

      Optional: PBW_LISTEN_HOST (default 0.0.0.0), PBW_LISTEN_PORT
      (default 8085), PBW_PATH_PREFIX, TZ. The brew service binds
      127.0.0.1:18015; override PBW_LISTEN_HOST/PBW_LISTEN_PORT in the
      same service env file to change it.

      Upgrading from v0.5.2: v0.6.2 rejects private webhook destinations
      by default, so a webhook to e.g. 192.168.1.10 stops delivering once
      the new service starts, and re-running migrations does not restore
      it. To reach a service on your own network, add its IP or CIDR to
      PBW_WEBHOOK_ALLOWED_CIDRS in the same service env file
      (comma-separated IPs or CIDRs, e.g. 10.50.0.25,172.20.0.0/24;
      allow only destinations you trust), then restart the service:
        brew services restart pgbackweb
      v0.6.2 also ignores forwarded client addresses by default, so
      clients behind a reverse proxy share the proxy's login rate limit.
      If a proxy forwards requests to the service, list it in
      PBW_TRUSTED_PROXIES in the same service env file (comma-separated
      IPs or CIDRs of proxies you control only), then restart the
      service the same way.

      Local ("local") backup destinations write to the fixed /backups
      directory (upstream internal/integration/storage/local.go); there
      is no environment variable to relocate it. On Linux, create the
      link once (the directory #{var}/pgbackweb/backups is created on
      install):
        sudo ln -s #{var}/pgbackweb/backups /backups
      On macOS /backups cannot be created on the sealed system volume,
      so either create it with sufficient privilege before scheduling
      local backups or use S3 destinations only.

      Apply the database migrations once, before first use. The pinned
      SQL lives in the keg at #{pkgshare}/migrations and goose is a
      runtime dependency of this formula. The brew service reads
      PBW_POSTGRES_CONN_STRING from its env file, but your shell does
      not, so set it in your shell first, single-quoted so shell
      operators such as `&` in the password are not interpreted. Do
      not source the service env file: its unquoted values are not
      safe to source.
        export PBW_POSTGRES_CONN_STRING='postgresql://user:pass@host:5432/pgbackweb?sslmode=disable'
        goose -dir #{pkgshare}/migrations postgres "$PBW_POSTGRES_CONN_STRING" up
      Re-run this command after every upgrade: new releases may ship
      additional migrations (v0.6.2 adds PostgreSQL 19 support), and
      the service never migrates on its own.

      Remote restores shell out to wget and unzip, which are declared
      runtime dependencies of this formula. Reset a forgotten password
      with (it requires the same PBW_ENCRYPTION_KEY and
      PBW_POSTGRES_CONN_STRING in your shell, set the same
      single-quoted way; the service env file alone is not enough):
        export PBW_ENCRYPTION_KEY='<strong random key>'
        export PBW_POSTGRES_CONN_STRING='postgresql://user:pass@host:5432/pgbackweb?sslmode=disable'
        #{libexec}/change-password
    EOS
  end

  service do
    run [opt_bin/"pgbackweb"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only the
    # specified env) has no PATH pointing at the prefix, so RestoreZip's
    # exec of wget/unzip by name (runtime deps in their own kegs) fails.
    environment_variables PATH:            std_service_path_env,
                          PBW_LISTEN_HOST: "127.0.0.1",
                          PBW_LISTEN_PORT: "18015"
    log_path var/"log/pgbackweb.log"
    error_log_path var/"log/pgbackweb.log"
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    if OS.linux?
      out = shell_output("ldd #{bin}/pgbackweb 2>&1")
      refute_match(/not found/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{bin}/pgbackweb")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: upstream has no --version/--help flags; with the
    # required environment unset the binary exits 1 naming both variables.
    assert_predicate bin/"pgbackweb", :executable?
    assert_predicate libexec/"change-password", :executable?
    # Service credentials are supplied via the `brew services` env file
    # documented in caveats, never via environment_variables.
    assert_match "pgbackweb.env", caveats
    assert_match "chmod 600", caveats
    # Migration/reset caveats must set credentials in the user's shell
    # (single-quoted) instead of assuming the service env file is sourced.
    assert_match "export PBW_POSTGRES_CONN_STRING='", caveats
    assert_match "export PBW_ENCRYPTION_KEY='", caveats
    # v0.6.2 supports PostgreSQL 19: caveats must name the expanded
    # 13-19 client range and tell existing installs to rerun migrations
    # after upgrading (the service never migrates on its own).
    assert_match "13-19", caveats
    assert_match "Re-run this command after every upgrade", caveats
    # v0.6.2 rejects private webhook destinations and ignores forwarded
    # client addresses by default: caveats must document both opt-ins.
    assert_match "PBW_WEBHOOK_ALLOWED_CIDRS", caveats
    assert_match "PBW_TRUSTED_PROXIES", caveats
    output = shell_output("#{bin}/pgbackweb 2>&1", 1)
    assert_match "PBW_ENCRYPTION_KEY", output
    assert_match "PBW_POSTGRES_CONN_STRING", output

    # 2b. Runtime dependencies: RestoreZip execs wget/unzip by name and
    # migrations are applied with goose (see caveats). They live in their
    # own kegs, so resolve them through the test PATH rather than bin/.
    assert_path_exists which("wget")
    assert_path_exists which("unzip")
    assert_path_exists which("goose")

    # 2c. Pinned goose migrations ship in the keg under pkgshare.
    assert_path_exists pkgshare/"migrations"
    assert_predicate pkgshare/"migrations", :directory?
    refute_empty Dir[pkgshare/"migrations/*.sql"]

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
