class Peergos < Formula
  desc "Peer-to-peer encrypted file storage server and social network"
  homepage "https://peergos.org/"
  url "https://github.com/Peergos/web-ui/releases/download/v1.46.0/Peergos.jar"
  sha256 "35be6854eac1282b9e057967b45c6eff44ddeb1e1ec0cd508fc566e49efe5bb4"
  license "AGPL-3.0-or-later"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "openjdk@25"

  # Upstream Peergos/Peergos publishes no GitHub releases or tags; its
  # official server distribution is the fat Peergos.jar built by the
  # Peergos/web-ui project and attached to that project's releases (the
  # same jar upstream's Docker image runs, see the Peergos/web-ui
  # Dockerfile). The jar is built with Java 25 and upstream requires
  # Java >= 25 at runtime; it carries the web UI, native TweetNaCl and
  # SQLite libraries, and the thumbnailer for every platform inside, so
  # the formula installs the pinned jar verbatim under pkgshare and
  # launches it through a small wrapper pinned to the openjdk@25 keg
  # (keg-only, so the wrapper names its java binary explicitly).
  def install
    pkgshare.install "Peergos.jar"

    # Self-locating launcher: resolve the keg/package root from the
    # wrapper's own real path so the same script works in the Homebrew
    # keg (bin/../share/peergos) and in the standalone package. Only
    # the java default is keg-specific; relocate_peergos in
    # pkg/build-standalone.sh rewrites that one line to PATH-resolved
    # java for standalone hosts (which must provide Java >= 25).
    (bin/"peergos").write <<~EOS
      #!/bin/bash
      PEERGOS_JAVA="${PEERGOS_JAVA:-#{formula_opt_bin("openjdk@25")}/java}"
      PEERGOS_ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")/.." && pwd -P)"
      exec "$PEERGOS_JAVA" --enable-native-access=ALL-UNNAMED -jar "$PEERGOS_ROOT/share/peergos/Peergos.jar" "$@"
    EOS
    (bin/"peergos").chmod 0755

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "java",
      jar:     "Peergos.jar (Peergos/web-ui v#{version} release asset)",
    )
  end

  # The daemon creates its data directory and its generated config
  # file (PEERGOS_PATH/config, SQLite stores, tokens, local
  # blockstore) on first start, and this formula deliberately seeds
  # no sample config: the generated identity in that config is tied
  # to keys the daemon generates itself. Create the var root here so
  # the service working directory always exists.
  post_install_steps do
    mkdir_p "peergos", base: :var
  end

  def caveats
    <<~EOS
      Peergos (#{version}) is a peer-to-peer, end-to-end encrypted
      file storage server with its web interface. This formula
      installs upstream's pinned release jar (built by Peergos/web-ui,
      the same artifact upstream's Docker image runs) and runs it on
      the openjdk@25 runtime dependency (Java 25, upstream's minimum).
      The wrapper at #{bin}/peergos passes every command through to
      the jar, e.g. `peergos daemon`, `peergos shell`, and
      `peergos quota token create`. Set PEERGOS_JAVA to override the
      java binary the wrapper uses.

      Data and configuration live under #{var}/peergos (the service
      sets PEERGOS_PATH there; upstream defaults to ~/.peergos). The
      daemon creates that directory and its generated `config` file,
      SQLite stores, tokens, and local blockstore on first start --
      nothing is seeded by this formula, and the generated config
      and identity must be backed up together with the directory.
      Command-line arguments take precedence over the config file, so
      the service's fixed `-port`/`-listen-host`/`-useIPFS` flags win
      over edits to those keys in `config`; stop the service and run
      `peergos daemon ...` manually to use different values.

      The brew service binds loopback only -- upstream's `localhost`
      on the tap-reserved port 18023 (upstream default 8000) -- and
      serves the web interface at http://localhost:18023/. Use the
      `localhost` name: upstream's web handler treats an IP-literal
      listen host (127.0.0.1) as a domain name and serves the web UI
      from a sandbox subpath that 404s at the root (verified against
      this release). The service also passes `-useIPFS false`, so
      blocks go to the local disk blockstore under
      #{var}/peergos/.ipfs instead of an external IPFS node
      (upstream's default expects an IPFS API at 127.0.0.1:5001; run
      `peergos daemon` manually without `-useIPFS false` to use your
      own IPFS node).

      First sign-up needs a single-use token. The service passes
      `-generate-token true`, so each start prints a signup URL with
      a fresh token to #{var}/log/peergos.log; mint additional tokens
      against the service data directory with:
        PEERGOS_PATH=#{var}/peergos peergos quota token create
      New users get the upstream default 1 GiB quota (`peergos quota
      set` to change it). For public use, keep the loopback bind and
      put a TLS reverse proxy in front of http://localhost:18023/,
      adding `-public-domain <domain> -public-server true` to a
      manual run (upstream's nginx example proxies port 8000; use
      18023 here).

      Manage the service with:
        brew services start heretek-ai/tap/peergos
      Logs go to #{var}/log/peergos.log. Read-only commands such as
      `peergos version` and `peergos -help` write no config or data
      files (upstream may still create an empty ~/.peergos directory
      under the passwd home).

      The standalone package (pkg/packages.json) ships the same jar
      and wrapper with the java default relocated to `java` on PATH:
      the host must provide Java >= 25, and data defaults to
      ~/.peergos unless PEERGOS_PATH is set, e.g.
        PEERGOS_PATH=./data peergos daemon -port 18023 \\
          -listen-host localhost -useIPFS false -generate-token true
    EOS
  end

  service do
    run [opt_bin/"peergos", "daemon",
         "-port", "18023",
         "-listen-host", "localhost",
         "-useIPFS", "false",
         "-generate-token", "true"]
    keep_alive true
    working_dir var
    environment_variables PEERGOS_PATH: var/"peergos"
    log_path var/"log/peergos.log"
    error_log_path var/"log/peergos.log"
  end

  test do
    assert_predicate bin/"peergos", :executable?
    assert_path_exists pkgshare/"Peergos.jar"

    # CLI behaviour: `version` and `-help` write no config or data
    # files and run on the openjdk@25 runtime dependency through
    # the wrapper.
    assert_match(/Version: #{version}/, shell_output("#{bin}/peergos version"))
    help_out = shell_output("#{bin}/peergos -help 2>&1")
    assert_match(/daemon: The user facing Peergos server/, help_out)
    assert_match(/quota: Manage quota/, help_out)

    # Caveats must keep the data location, loopback/localhost
    # binding, local-blockstore choice, and first-signup token flow
    # visible to service users.
    assert_match(/PEERGOS_PATH/, caveats)
    assert_match(/localhost:18023/, caveats)
    assert_match(/useIPFS false/, caveats)
    assert_match(/quota token create/, caveats)
    assert_match(/Java >= 25/, caveats)

    # Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
