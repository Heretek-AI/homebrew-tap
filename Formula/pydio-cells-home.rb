class PydioCellsHome < Formula
  desc "Self-hosted document sharing and collaboration platform (Home Edition)"
  homepage "https://pydio.com/"
  url "https://download.pydio.com/pub/cells/release/4.4.19/linux-amd64/pydio-cells-4.4.19-linux-amd64.zip"
  version "4.4.19"
  sha256 "f40e0672967278ad4de8812ca41e58f75c6f521f83205ab5931fa0f6da98aa2d"
  license "AGPL-3.0-or-later"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # The pinned upstream release archive is the linux-amd64 zip from
  # download.pydio.com (the upstream GitHub releases carry no assets).
  # macOS builds exist on the same download server under darwin-* but
  # are not staged or verified by this tap formula.
  depends_on :linux

  # Upstream publishes the Cells Home Edition server as a self-contained
  # zip on download.pydio.com (no GitHub release assets): the static Go
  # `cells` binary plus the dynamically linked (glibc only) `cells-fuse`
  # snapshot-recovery helper and LICENSE. Install the verified release
  # verbatim; there is no source build to reproduce. The binary embeds
  # the web UI, the Caddy gateway and the database migrations, and
  # requires an external MySQL 5.7+ or MariaDB 10.3+ database (the
  # interactive `cells configure` wizard/schema installer is not run by
  # Homebrew; see caveats). Application state (pydio.json, vault key,
  # configs-versions.db, data/, logs/, services/) lives under the
  # operator-controlled CELLS_WORKING_DIR (the brew service points it at
  # var/cells so the Configure writes and the service read the same
  # tree).
  #
  # Site bind note: the tap registry reserves 127.0.0.1:18109 and the
  # service environment passes CELLS_SITE_BIND/CELLS_SITE_NO_TLS so the
  # configured site is always loopback plain HTTP on 18109 (upstream
  # defaults to 0.0.0.0:8080 with a self-signed certificate). Upstream's
  # Caddy adapter turns the site address into a host matcher and emits
  # `listen :18109` in the generated Caddy JSON (verified against
  # 4.4.19), so the gateway socket itself binds all interfaces even with
  # a 127.0.0.1 site bind: front it with a TLS reverse proxy and/or host
  # firewall, never expose it raw. The internal gRPC ports bind
  # 127.0.0.1 (upstream default bind_address).
  def install
    bin.install "cells", "cells-fuse"
    chmod 0755, bin/"cells"
    chmod 0755, bin/"cells-fuse"
    pkgshare.install "LICENSE"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      builder: "pinned upstream v#{version} binary release (download.pydio.com linux-amd64 zip)",
      config:  "env CELLS_WORKING_DIR=var/cells CELLS_SITE_BIND=127.0.0.1:18109 CELLS_SITE_NO_TLS=true",
    )
  end

  # pydio.json holds the database password and generated service secrets
  # (the vault key and configs-versions.db sit beside it), so the working
  # directory is owner-only. It is created empty here; the operator runs
  # `cells configure` before the service starts (the formula never runs
  # the interactive wizard or writes a placeholder database config).
  post_install_steps do
    mkdir_p "cells", base: :var
    set_permissions "cells", "0700", recursive: false, base: :var
  end

  def caveats
    <<~EOS
      Pydio Cells Home Edition (#{version}) is the self-hosted document
      sharing and collaboration platform (Go server, Caddy gateway and
      embedded web UI). This formula installs the pinned upstream
      linux-amd64 release binary `cells` plus the offline snapshot
      recovery helper `cells-fuse`; no database is bundled.

      A MySQL 5.7+ (except 8.0.22) or MariaDB 10.3+ database is required
      before the service can run. Prepare a database and user, then run
      the interactive configuration wizard as your user (not root) with
      the same working directory the brew service uses:
        export CELLS_WORKING_DIR="#{var}/cells"
        #{opt_bin}/cells configure --cli
      The browser wizard is also available (`cells configure`); either
      way supply the database connection and the administrator login and
      password when prompted. The wizard creates the schema, the default
      datasources and the configuration at:
        #{var}/cells/pydio.json
      along with the vault key and service state under the same directory.
      pydio.json contains the database password and generated service
      secrets; the directory is mode 0700 and you should chmod the
      generated vault/config files to 0600 and keep the whole tree
      private. The pristine upstream release archive ships no sample
      config, so nothing is seeded by Homebrew and no placeholder
      credentials exist. The service will not start until configure has
      written pydio.json.

      The brew service runs `cells start` with:
        CELLS_WORKING_DIR=#{var}/cells
        CELLS_SITE_BIND=127.0.0.1:18109
        CELLS_SITE_NO_TLS=true
      The tap registry port for this formula is 18109 (upstream default
      is all interfaces on 8080 with a self-signed TLS certificate).
      These environment overrides take precedence over any site entries
      saved by configure, so the service always serves plain HTTP on
      port 18109; put your own TLS reverse proxy in front for public or
      LAN use. Important honest bind limitation: upstream's Caddy
      adapter converts the site address into a host matcher and emits
      `listen :18109` in its generated Caddy configuration, so the
      gateway listener actually binds all interfaces despite the
      127.0.0.1 site bind (verified against 4.4.19). Restrict port 18109
      with a host firewall and/or run behind a TLS reverse proxy; do not
      expose it raw to the internet. Internal Cells gRPC traffic binds
      loopback (default bind_address 127.0.0.1).

      The upstream web UI wizard and the CLI `cells configure` are the
      supported first-run paths; this formula does not automate them.
      `cells configure --cli` also accepts the database details and an
      existing database without dropping data. After configure, manage
      the service with:
        brew services start heretek-ai/tap/pydio-cells-home
      The service log goes to #{var}/log/pydio-cells-home.log and the
      application logs under #{var}/cells/logs. The default working
      directory, datasource folder and embedded object storage all live
      under #{var}/cells (override CELLS_WORKING_DIR/CELLS_DATA_DIR/
      CELLS_LOG_DIR/CELLS_SERVICES_DIR in the per-service environment if
      needed); back up the MySQL/MariaDB database and the whole
      #{var}/cells tree together.

      The companion `cells-fuse` binary is upstream's offline recovery
      tool for mounting or looking up a flat datasource snapshot; it is
      not used by the service and mounting requires FUSE support on the
      host (`fusermount`). See `cells-fuse --help`.

      For the brew-managed service, additional environment overrides
      can be supplied through the per-service environment file that
      `brew services` reads on every (re)start (Homebrew 6.0.15+; it
      persists across upgrades):
        if [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
          config_home="$XDG_CONFIG_HOME/homebrew"
        elif [[ -n "${HOMEBREW_XDG_CONFIG_HOME:-}" ]]; then
          config_home="$HOMEBREW_XDG_CONFIG_HOME/homebrew"
        else
          config_home="$HOME/.homebrew"
        fi
        env_file="$config_home/services/pydio-cells-home.env"
        mkdir -p "$(dirname -- "$env_file")"
        touch "$env_file" && chmod 600 "$env_file"
        $EDITOR "$env_file"
      Do not put secrets in that file unless you understand Homebrew
      serializes it into the generated systemd unit; database credentials
      already live in #{var}/cells/pydio.json. Cells also reads
      CELLS_* variables (for example CELLS_BIND_ADDRESS/
      CELLS_GRPC_PORT/CELLS_LOG) if you need to tune internal binds.

      The standalone package (pkg/packages.json) ships the same `cells`
      and `cells-fuse` binaries with a $ORIGIN/../lib RPATH for root
      consumption inside LXCs; because the binaries are built upstream
      with no Homebrew-prefix paths, relocation only keeps the package
      layout. Set a writable CELLS_WORKING_DIR (for example
      <package>/var/cells), run `./bin/cells configure --cli` with that
      environment, then run `./bin/cells start` with
      CELLS_SITE_BIND=127.0.0.1:18109 CELLS_SITE_NO_TLS=true as root or
      an owner of that directory. `cells` is a static Go executable
      (no host libraries beyond the kernel); `cells-fuse` links only
      glibc. A reachable MySQL/MariaDB server is still required.

      Licence honesty (see pkgshare/LICENSE and the formula license line):
      the Home Edition binary is distributed under AGPL-3.0-or-later.
      Cells Connect and Cells Enterprise are separate paid editions
      whose binaries and licence keys are not packaged here; this formula
      installs only the free Home Edition build. The version banner
      reports "Pydio Cells Home Edition #{version}".
    EOS
  end

  service do
    run [opt_bin/"cells", "start"]
    keep_alive true
    working_dir var
    environment_variables CELLS_WORKING_DIR: var/"cells",
                          CELLS_SITE_BIND:   "127.0.0.1:18109",
                          CELLS_SITE_NO_TLS: "true"
    log_path var/"log/pydio-cells-home.log"
    error_log_path var/"log/pydio-cells-home.log"
  end

  test do
    # 1. CLI behaviour: `cells version`/`--help` work without a config.
    assert_predicate bin/"cells", :executable?
    assert_predicate bin/"cells-fuse", :executable?
    version_out = shell_output("#{bin}/cells version")
    assert_match(/Pydio Cells Home Edition/, version_out)
    assert_match(/Version:\s*#{Regexp.escape(version.to_s)}/, version_out)
    help_out = shell_output("#{bin}/cells --help 2>&1")
    cells_path = Regexp.escape((bin/"cells").to_s)
    assert_match(/Usage:\s+#{cells_path}\s+\[command\]/, help_out)
    assert_match(/configure/, help_out)
    assert_match(/start\s+Start one or more services/, help_out)
    fuse_help = shell_output("#{bin}/cells-fuse --help 2>&1")
    assert_match(/cells-fuse/, fuse_help)
    assert_match(/Available Commands/, fuse_help)
    assert_match(/mount/, fuse_help)

    # 2. The keg stages the upstream license and build metadata.
    assert_path_exists pkgshare/"LICENSE"
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]

    # 3. Caveats keep the external-database requirement, configure step,
    #    loopback site configuration, all-interfaces Caddy warning and
    #    AGPL/Home Edition licensing honest and visible.
    assert_match "MySQL 5.7+", caveats
    assert_match "MariaDB 10.3+", caveats
    assert_match "cells configure --cli", caveats
    assert_match "pydio.json", caveats
    assert_match "127.0.0.1:18109", caveats
    assert_match "listen :18109", caveats
    assert_match "binds all interfaces", caveats
    assert_match "AGPL-3.0-or-later", caveats
    assert_match "Enterprise", caveats
    assert_match "<package>/var/cells", caveats

    # 4. Dynamic linker audit: `cells` is a static Go executable (no
    #    PT_INTERP / DT_NEEDED) and `cells-fuse` links only glibc.
    if OS.linux?
      fuse_ldd = shell_output("ldd #{bin}/cells-fuse 2>&1")
      refute_match(/not found/, fuse_ldd)
      # `cells` is statically linked; ldd reports "not a dynamic executable".
      static_probe = shell_output("ldd #{bin}/cells 2>&1 || true")
      assert_match(/not a dynamic executable|statically linked/, static_probe)
    end
  end
end
