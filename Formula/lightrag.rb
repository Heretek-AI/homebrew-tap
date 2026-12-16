class Lightrag < Formula
  desc "Simple and fast retrieval-augmented generation server with WebUI"
  homepage "https://github.com/HKUDS/LightRAG"
  url "https://github.com/HKUDS/LightRAG/archive/refs/tags/v1.5.8.tar.gz"
  sha256 "957cf58a08f321e67900828c8c0b7293829c7db191f0b25c5b8137709e45d8c4"
  license "MIT"

  livecheck do
    # Upstream marks release candidates as full GitHub releases
    # (v1.5.9rc2 is the current GitHub "latest") but publishes only
    # stable releases to PyPI, so the bottleable pin stays on the
    # last stable release instead of tracking rc tags.
    skip "Tracks pinned stable upstream release; upstream marks release candidates as full GitHub releases"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  depends_on "bun" => :build
  depends_on "patchelf" => :build
  depends_on "uv" => :build
  # libcairo is dlopen()ed by cairocffi at runtime for cairosvg's
  # SVG-to-PNG rasterization; the launcher puts this keg's lib dir
  # on LD_LIBRARY_PATH (see caveats for the degradation without it).
  depends_on "cairo"
  depends_on :linux
  depends_on "python@3.12"
  # numpy's and Pillow's vendored libraries NEED libz.so.1 with
  # only $ORIGIN RPATH, so they resolve against the host system
  # zlib that `brew linkage --test` flags. The install step points
  # each such ELF at the brewed zlib-ng-compat lib dir (nutify
  # pattern).
  depends_on "zlib-ng-compat"

  # LightRAG (HKUDS/LightRAG) is a Python RAG server with a React
  # WebUI, a knowledge-graph store, and an Ollama-compatible API
  # surface. Upstream publishes no binary release assets for the
  # server (only source, a PyPI wheel with a prebuilt WebUI, and
  # Docker images), so this formula builds from the pinned v1.5.8
  # source tarball mirroring upstream's `Dockerfile.lite` (the
  # smallest server image: the `api` extra, local file storage):
  #   * frontend: `bun install --frozen-lockfile` + `bun run build`
  #     in lightrag_webui/ (upstream's bun-based build), which
  #     writes the static site into lightrag/api/webui/ in the
  #     source tree; that tree is then staged into the keg.
  #   * backend: the dependency closure of the `api` extra, exported
  #     from the pinned upstream uv.lock at build time
  #     (`uv export --frozen --extra api`) and installed as wheels
  #     with `uv pip install --target` for python@3.12 (upstream's
  #     Dockerfile pin; the launcher refuses other CPython minors
  #     because the extension wheels are cp312 builds). One pin is
  #     added beyond the api export: ollama==0.6.3, the version the
  #     same uv.lock pins for the `offline-llm` extra, because the
  #     ollama LLM/embedding bindings import the `ollama` SDK and
  #     upstream would otherwise pipmaster-install it, unpinned,
  #     into the user site-packages at server startup.
  #   * vendored ELF fixes: wheels shipping libz.so.1 NEEDs get the
  #     brewed zlib-ng-compat lib dir on their RPATH (above), and
  #     Pillow's auditwheel-vendored pillow.libs/*.so* get $ORIGIN
  #     so their hashed-soname siblings resolve without the PIL
  #     modules' own RPATH.
  #
  # Scope (see caveats for the full text): the default local
  # file-based storage (JsonKVStorage / NanoVectorDBStorage /
  # NetworkXStorage / JsonDocStatusStorage under the working dir)
  # needs no database and is what is packaged. The external storage
  # backends (PostgreSQL, Neo4j, Milvus, MongoDB, Qdrant, Redis,
  # OpenSearch) and the bedrock/voyageai bindings are NOT bundled:
  # upstream pipmaster-installs their drivers at runtime when they
  # are selected, which a read-only keg service must not do; use
  # the upstream full Docker image for those. LLM and embedding
  # inference are always external (an operator-configured
  # OpenAI-compatible, Ollama, Gemini, or Azure endpoint): the
  # server refuses to index or answer without one, and its API
  # keys are operator-supplied via a .env file under var/ (see
  # caveats), never baked into this formula.
  OLLAMA_PIN = "ollama==0.6.3".freeze

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def install
    # Isolate HOME inside the build directory: the build sandbox
    # denies reads of credential rc files such as ~/.npmrc, and
    # bun/uv caches must stay sandbox-local (nutify pattern).
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    (isolated_home/".npmrc").write ""
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # --- Frontend (upstream Dockerfile.lite frontend-builder) -----
    (buildpath/"lightrag_webui").cd do
      system "bun", "install", "--frozen-lockfile"
      system "bun", "run", "build"
    end
    webui = buildpath/"lightrag/api/webui"
    odie "LightRAG WebUI build produced no index.html" unless (webui/"index.html").file?
    odie "LightRAG WebUI build produced no workspace.html" unless (webui/"workspace.html").file?

    # --- Backend dependencies (uv.lock-pinned api closure) -------
    # Export the locked closure from the pinned source tree instead
    # of carrying a second hand-maintained pin list in this formula:
    # the export is generated from the same uv.lock the tarball
    # sha256 pins, and the `-e .` self-reference is filtered out
    # (the project itself is staged as Python sources below).
    requirements = buildpath/"lightrag-api-requirements.txt"
    system "uv", "export",
           "--frozen", "--extra", "api", "--no-dev", "--no-hashes",
           "--format", "requirements-txt",
           "--output-file", requirements.to_s
    filtered = requirements.read.lines.reject { |line| line.strip == "-e ." }
    filtered << "#{OLLAMA_PIN}\n" unless filtered.join.include?("ollama==")
    # Homebrew's Pathname#write refuses to overwrite the file uv
    # export just created, so unlink it first (pgbackweb pattern).
    requirements.unlink
    requirements.write(filtered.join)

    # Wheels only: numpy/pandas/spacy/cryptography and friends
    # ship cp312 manylinux wheels, and --only-binary keeps a
    # missing wheel a loud build failure instead of a silent
    # source build.
    site_packages = libexec/"site-packages"
    system "uv", "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           "-r", requirements.to_s

    # Vendored ELF fixes (see the header comment): point every
    # libz.so.1 NEED at the brewed zlib-ng-compat lib dir, and
    # give pillow.libs/* its own $ORIGIN RPATH so hashed sibling
    # sonames resolve when the loader scans those files directly.
    zlib_lib = formula_opt_lib("zlib-ng-compat").to_s
    Dir[site_packages/"**/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read("patchelf", "--print-needed", path)
      next unless needed.match?(/^libz\.so\.1$/)

      system "patchelf", "--add-rpath", zlib_lib, path
    end
    Dir[site_packages/"pillow.libs/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      rpath = Utils.safe_popen_read("patchelf", "--print-rpath", path)
      next if rpath.include?("$ORIGIN")

      system "patchelf", "--add-rpath", "$ORIGIN", path
    end

    # --- Python sources (the tree the Docker images copy) --------
    # lightrag/api/webui/ inside this tree carries the frontend
    # built above, exactly as the upstream Dockerfiles assemble it.
    libexec.mkpath
    cp_r buildpath/"lightrag", libexec

    # The pristine upstream env template, packaged as a sample for
    # the operator's var/lightrag/.env (see caveats). It contains
    # placeholder keys and a 0.0.0.0 HOST default; it is never
    # copied into place automatically.
    pkgshare.mkpath
    pkgshare.install buildpath/"env.example"

    # --- Launcher ---------------------------------------------------
    # One self-locating launcher (nutify pattern): libexec is
    # derived from the script's own real path, so the same script
    # works from the keg (bin/ symlink) and from the standalone
    # package. Only the tool paths (python/cairo) and the var
    # default are baked below; the standalone relocation rewrites
    # exactly those three lines.
    (libexec/"lightrag-server").write <<~'EOS'
      #!/usr/bin/env bash
      # Generated by the lightrag Homebrew formula. Do not edit.
      set -euo pipefail

      LIGHTRAG_VERSION="__VERSION__"
      LIGHTRAG_PYTHON="__PYTHON__"
      LIGHTRAG_CAIRO_LIB="__CAIRO_LIB__"
      LIGHTRAG_VAR_DEFAULT="__VAR__"

      lightrag_usage() {
        cat <<'USAGE'
      Usage: lightrag-server [server options]

        (no options)  run the LightRAG API server and WebUI
                      (extra arguments are passed to
                      `python -m lightrag.api.lightrag_server`)

      The server binds HOST/PORT (defaults 127.0.0.1/18055 via this
      launcher and the brew service; upstream default is
      0.0.0.0:9621). A reachable external LLM and embedding
      endpoint must be configured first (see the formula caveats:
      `brew info heretek-ai/tap/lightrag`); the indexer and query
      paths cannot work without one. Configuration is read from
      the environment and from a .env file in the runtime
      directory (var/lightrag/.env by default).
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          lightrag_usage
          exit 0
          ;;
        --version)
          printf 'lightrag-server %s\n' "$LIGHTRAG_VERSION"
          exit 0
          ;;
      esac

      # Self-locating so the same launcher works from the Homebrew
      # keg (bin/ symlink) and from the standalone package.
      LIGHTRAG_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      LIGHTRAG_VAR="${LIGHTRAG_VAR:-$LIGHTRAG_VAR_DEFAULT}"

      # The vendored wheels are CPython 3.12 builds (upstream's
      # Dockerfile pin), so refuse other minors up front instead
      # of dying on the extension-module import.
      LIGHTRAG_PYTHON_VERSION="$("$LIGHTRAG_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$LIGHTRAG_PYTHON_VERSION" != "3.12" ]]; then
        printf 'lightrag-server: error: requires CPython 3.12 (the packaged wheels are built for it); found %s (%s).\n' \
          "${LIGHTRAG_PYTHON_VERSION:-none}" "$LIGHTRAG_PYTHON" >&2
        exit 1
      fi

      export PYTHONPATH="$LIGHTRAG_LIBEXEC/site-packages:$LIGHTRAG_LIBEXEC${PYTHONPATH:+:$PYTHONPATH}"
      # Loopback tap bind by default (service environment wins over
      # the .env file: python-dotenv is loaded with override off).
      # DATA layout: RAG storage, input documents, and the tiktoken
      # BPE cache all live under the runtime var tree.
      export HOST="${HOST:-127.0.0.1}"
      export PORT="${PORT:-18055}"
      export WORKING_DIR="${WORKING_DIR:-$LIGHTRAG_VAR/rag_storage}"
      export INPUT_DIR="${INPUT_DIR:-$LIGHTRAG_VAR/inputs}"
      export TIKTOKEN_CACHE_DIR="${TIKTOKEN_CACHE_DIR:-$LIGHTRAG_VAR/tiktoken}"
      mkdir -p "$WORKING_DIR" "$INPUT_DIR" "$TIKTOKEN_CACHE_DIR"
      # cairosvg dlopen()s libcairo at runtime; the brew cairo keg
      # is not on the default loader path. The standalone package
      # bakes an empty lib dir here and relies on the host's
      # libcairo2 (see caveats).
      if [[ -n "$LIGHTRAG_CAIRO_LIB" && -d "$LIGHTRAG_CAIRO_LIB" ]]; then
        export LD_LIBRARY_PATH="$LIGHTRAG_CAIRO_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      fi
      # Upstream reads .env from the current directory and defaults
      # WORKING_DIR/INPUT_DIR relative to it, so run from the
      # runtime tree where the operator's .env lives.
      cd "$LIGHTRAG_VAR"
      exec "$LIGHTRAG_PYTHON" -m lightrag.api.lightrag_server "$@"
    EOS
    (libexec/"lightrag-server").chmod 0755
    {
      "__VERSION__"   => version.to_s,
      "__PYTHON__"    => python_bin.to_s,
      "__CAIRO_LIB__" => formula_opt_lib("cairo").to_s,
      "__VAR__"       => (var/"lightrag").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      inreplace libexec/"lightrag-server", placeholder, escaped
    end

    bin.install_symlink libexec/"lightrag-server"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # The launcher creates the runtime trees under var/lightrag on
  # first start; create them at install time so the first service
  # start needs no privileged paths and the tiktoken cache dir
  # exists before upstream tries to populate it.
  post_install_steps do
    mkdir_p "lightrag/rag_storage", base: :var
    mkdir_p "lightrag/inputs", base: :var
    mkdir_p "lightrag/tiktoken", base: :var
  end

  def caveats
    <<~EOS
      LightRAG is a retrieval-augmented generation server (WebUI,
      knowledge graph, document indexing, and an Ollama-compatible
      API). This formula runs the server only, on the upstream
      `api` dependency set with the default local file-based
      storage. The brew service binds 127.0.0.1:18055 (tap port
      registry: 18055 is the next free sequential tap-facing port
      after photoview 18054 on main; 18055 is held by error-pages
      PR #222 as earliest pushed, 18044 kanidm and 18045
      prefetcharr are on main, and 18046 whisper-asr PR #223,
      18047 soularr PR #224, 18048 gamehub-backlog (renumber in
      flight), 18049 stremio PR #229, 18050 itop PR #228, 18051
      get-iplayer PR #227 and 18052 redmine PR #230 claim the
      rest of the chain to 18054; 18022, 18031, and 18037/18038
      are internal ports of openregex/dasharr/rybbit). Upstream's own default is 0.0.0.0:9621 with
      authentication OFF, which would expose document upload,
      query, and deletion to the whole network; do not change
      HOST to a non-loopback address without first setting
      LIGHTRAG_API_KEY, or AUTH_ACCOUNTS together with a strong
      TOKEN_SECRET (see var/lightrag/.env below). Front public
      deployments with your own TLS reverse proxy instead.

      An external LLM and embedding endpoint are REQUIRED. The
      server cannot index documents or answer queries without a
      reachable provider for both, and this formula bundles no
      model and no provider key. Configure them in a .env file in
      the runtime directory (the server reads ./.env from its
      working directory, which the launcher sets to the var tree).
      Start from the packaged pristine sample, restrict it to
      mode 600, and edit it:
        cp #{pkgshare}/env.example #{var}/lightrag/.env
        chmod 600 #{var}/lightrag/.env
        $EDITOR #{var}/lightrag/.env
      Set at least HOST=127.0.0.1 plus, for OpenAI (or any
      OpenAI-compatible gateway):
        LLM_BINDING=openai
        LLM_BINDING_HOST=https://api.openai.com/v1
        LLM_BINDING_API_KEY=<your key>
        LLM_MODEL=<chat model>
        EMBEDDING_BINDING=openai
        EMBEDDING_BINDING_HOST=https://api.openai.com/v1
        EMBEDDING_BINDING_API_KEY=<your key>
        EMBEDDING_MODEL=<embedding model>
        EMBEDDING_DIM=<that model's output dimension>
      EMBEDDING_DIM must equal the embedding model's dimension,
      and the embedding model must be chosen before the first
      document upload: changing it later requires re-indexing
      every document. For a local Ollama, either use the bundled
      ollama SDK (LLM_BINDING=ollama / EMBEDDING_BINDING=ollama
      with *_BINDING_HOST=http://127.0.0.1:11434 and your local
      model names), or point the openai bindings at Ollama's
      OpenAI-compatible API (http://127.0.0.1:11434/v1). Gemini
      and Azure OpenAI bindings use the bundled google-genai /
      openai SDKs the same way (see the sample file for their
      variable names).

      Keep provider keys in that mode-600 .env file. Do NOT put
      them in the brew-services environment file instead:
      Homebrew merges that file into the generated systemd unit
      mode 0644 on Linux, so the keys would become readable by
      other local users who can traverse your home directory.
      (Non-secret overrides such as HOST/PORT are safe there;
      environment values win over the .env file.) Without a
      working provider the WebUI loads but indexing and queries
      fail upstream-side, and the Ollama-compatible /api/* routes
      stay unauthenticated when LIGHTRAG_API_KEY is unset, so
      keep the loopback bind.

      Not bundled (honest scope): external storage backends
      (PostgreSQL, Neo4j, Milvus, MongoDB, Qdrant, Redis,
      OpenSearch) and their drivers, the bedrock (aioboto3) and
      voyageai bindings and their SDKs, and the spaCy model
      wheels (en/zh_core_web_sm) that the full upstream Docker
      image installs for the docx smart-heading engine. Upstream
      pipmaster-installs those drivers unpinned at runtime when
      they are selected, which this read-only keg service must
      not do; the packaged scope is the default local file
      storage under #{var}/lightrag/rag_storage (JsonKV /
      NanoVectorDB / NetworkX / JsonDocStatus) plus the openai,
      openai_responses, azure_openai, gemini, ollama, jina, and
      lollms bindings. For the unbundled backends use upstream's
      full Docker image. SVG diagram rasterization in the native
      markdown parser uses cairosvg over the brewed cairo
      library (the launcher adds its lib dir to LD_LIBRARY_PATH);
      without a libcairo the server logs a warning and skips
      those images. The tiktoken BPE cache downloads on first
      use into #{var}/lightrag/tiktoken if empty.

      Runtime data (rag_storage/, inputs/, tiktoken/, .env) lives
      under #{var}/lightrag; back it up as one tree. `brew
      uninstall lightrag` does not delete it. Verify while
      running (loopback only; with auth disabled /health reports
      the liveness/config summary upstream exposes to anonymous
      callers):
        curl http://127.0.0.1:18055/health
        open http://127.0.0.1:18055/webui/

      The standalone package (pkg/packages.json) ships the same
      launcher, Python sources, pinned wheels, and built WebUI.
      Its relocation rewrites the baked python path to python3.12
      from PATH, empties the cairo lib path (the host must
      provide a system libcairo), and defaults its var tree to
      <package>/var/lightrag (LIGHTRAG_VAR still overrides), so
      no Homebrew prefix is needed at runtime; run
      bin/lightrag-server from the extracted package and apply
      the same .env/provider configuration above.
    EOS
  end

  service do
    run [opt_bin/"lightrag-server"]
    keep_alive true
    working_dir var
    # std_service_path_env = "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin".
    # Without it the generated systemd unit (Homebrew 6+ emits only
    # the specified env) has no PATH pointing at the prefix.
    environment_variables PATH: std_service_path_env,
                          HOST: "127.0.0.1",
                          PORT: "18055"
    log_path var/"log/lightrag.log"
    error_log_path var/"log/lightrag.log"
  end

  test do
    # 1. Dynamic linker audit (Linux-only formula): the vendored
    # wheels' extension modules must not reference missing libs.
    if OS.linux?
      extensions = [libexec/"site-packages/numpy/_core/_multiarray_umath.cpython-312-x86_64-linux-gnu.so",
                    libexec/"site-packages/PIL/_imaging.cpython-312-x86_64-linux-gnu.so"]
      extensions.each { |ext| assert_path_exists ext }
      out = shell_output("ldd #{extensions.join(" ")} 2>&1")
      refute_match(/not found/, out)
    end

    # 2. CLI behaviour: --help/--version are read-only and must
    # not need a .env file, a provider, or a writable var tree.
    assert_predicate bin/"lightrag-server", :executable?
    shell_output("bash -n #{libexec}/lightrag-server")
    help = shell_output("#{bin}/lightrag-server --help")
    assert_match "Usage: lightrag-server", help
    version_out = shell_output("#{bin}/lightrag-server --version")
    assert_match "lightrag-server #{version}", version_out

    # 3. Keg layout: staged Python sources, vendored wheels, built
    # WebUI (both entries), pristine env sample.
    assert_path_exists libexec/"lightrag/api/lightrag_server.py"
    assert_path_exists libexec/"lightrag/api/webui/index.html"
    assert_path_exists libexec/"lightrag/api/webui/workspace.html"
    refute_empty Dir[libexec/"lightrag/api/webui/assets/*.js"]
    assert_path_exists pkgshare/"env.example"
    refute_empty Dir[libexec/"site-packages/fastapi/__init__.py"]
    assert_path_exists libexec/"site-packages/ollama/__init__.py"

    # 4. Runtime wiring: imports resolve against the vendored
    # site-packages (no network, no provider, and no server
    # start, so no .env or embedding call is needed); the
    # launcher defaults the loopback tap bind and refuses other
    # CPython minors; caveats document the external provider
    # requirement and the unbundled backends.
    python = formula_opt_bin("python@3.12")/"python3.12"
    pythonpath = [libexec/"site-packages", libexec].join(":")
    probe = shell_output(
      "PYTHONPATH=#{pythonpath} #{python} -c 'import lightrag, fastapi, ollama; " \
      "print(lightrag.__version__); print(fastapi.__version__)'",
    )
    assert_match version.to_s, probe
    launcher = (libexec/"lightrag-server").read
    assert_match "18055", launcher
    assert_match "3.12", launcher
    assert_match "LLM_BINDING_API_KEY", caveats
    assert_match "EMBEDDING_DIM", caveats
    assert_match "chmod 600", caveats
    assert_match "0644", caveats
    assert_match "Not bundled", caveats

    # 5. Generated unit carries only the loopback bind and PATH;
    # no provider secret is baked into it (keys live in the
    # mode-600 var .env documented in caveats).
    generated = service.to_systemd_unit
    assert_match "18055", generated
    assert_match "127.0.0.1", generated
    refute_match(/API_KEY=[^\\s]/, generated)
    refute_match(/LLM_BINDING/, generated)

    # 6. Build metadata.
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
