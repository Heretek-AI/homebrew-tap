class Pgbackweb < Formula
  desc "Effortless PostgreSQL backups with a user-friendly web interface"
  homepage "https://github.com/eduardolat/pgbackweb"
  url "https://github.com/eduardolat/pgbackweb/archive/refs/tags/v0.5.2.tar.gz"
  sha256 "904e502cae3de444cde7ad21e7b3f87cf8f18b27d6efe4729547dbc31d9a3d15"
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

  # Upstream hardcodes Debian psql/pg_dump paths under /usr/lib/postgresql/
  # (internal/integration/postgres/postgres.go) and ships no release assets,
  # so the Go binary is built from the pinned source tarball. The required
  # PBW_ENCRYPTION_KEY / PBW_POSTGRES_CONN_STRING environment variables are
  # documented in caveats; the service block only sets the loopback bind.

  def install
    # Upstream's build (Taskfile.yml: gen:db + build:static) generates the
    # sqlc Go bindings and the minified CSS/JS that are embedded into the
    # binary via //go:embed. Reproduce those two steps with the pinned
    # node/sqlc build dependencies instead of the upstream `task` runner.
    system "npm", "install", *std_npm_args(prefix: false)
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

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "go",
    )
  end

  def caveats
    <<~EOS
      PG Back Web stores its own data in PostgreSQL and shells out to
      versioned psql/pg_dump clients at the Debian paths
      /usr/lib/postgresql/<major>/bin/{psql,pg_dump} (PostgreSQL 13-18).
      On Linux, install the matching postgresql-client packages for the
      servers you back up; on macOS, point those paths at a local
      PostgreSQL installation before scheduling backups.

      Two environment variables are required before the service can start:
        PBW_ENCRYPTION_KEY         strong random key encrypting stored secrets
        PBW_POSTGRES_CONN_STRING   postgresql://user:pass@host:5432/pgbackweb?sslmode=disable

      Optional: PBW_LISTEN_HOST (default 0.0.0.0), PBW_LISTEN_PORT
      (default 8085), PBW_PATH_PREFIX, TZ. The brew service binds
      127.0.0.1:18015; override PBW_LISTEN_HOST/PBW_LISTEN_PORT in the
      service environment to change it. Run the database migrations
      (goose up against internal/database/migrations) before first use,
      and reset a forgotten password with:
        #{libexec}/change-password
    EOS
  end

  service do
    run [opt_bin/"pgbackweb"]
    keep_alive true
    working_dir var
    environment_variables PBW_LISTEN_HOST: "127.0.0.1", PBW_LISTEN_PORT: "18015"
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
    output = shell_output("#{bin}/pgbackweb 2>&1", 1)
    assert_match "PBW_ENCRYPTION_KEY", output
    assert_match "PBW_POSTGRES_CONN_STRING", output

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
