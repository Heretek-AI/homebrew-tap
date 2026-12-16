class ChandraOcr < Formula
  desc "OCR model converting images and PDFs into structured Markdown, HTML, and JSON"
  homepage "https://github.com/datalab-to/chandra"
  url "https://github.com/datalab-to/chandra/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "6ec8ecf764fbeb815793209190bd402d274f85967af89bd750fa0d348a731a1b"
  license "Apache-2.0"

  LAUNCHERS = %w[chandra chandra_app chandra_vllm].freeze

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
  end

  # Honest assessment, verified against the pinned v0.3.0 tarball:
  # upstream publishes no release binary assets (only source, PyPI wheels
  # and Docker images), so this formula builds the Python package from the
  # pinned source tag. It mirrors the upstream base install (`pip install
  # chandra-ocr`, the vLLM client + zero-extra-dependency web viewer):
  #   * `uv export --frozen --no-dev` reads the lockfile shipped in the
  #     pinned tarball and exports the base dependency closure (no `hf`
  #     extra); the `-e .` self-reference is filtered out because the
  #     package sources are staged directly under libexec.
  #   * wheels only (`uv pip install --target --only-binary :all:`) for
  #     python@3.12, upstream's tested minor: pydantic-core, Pillow, jiter
  #     and pypdfium2 ship cp312 extension wheels.
  #   * the upstream `chandra/` package tree is staged under
  #     libexec/src/chandra (the launcher names occupy libexec/ itself) and
  #     imported through PYTHONPATH, exactly as pyproject's console scripts
  #     (`chandra`, `chandra_app`, `chandra_vllm`) expect.
  #   * Pillow's vendored wheels NEED libz.so.1 (and its pillow.libs/*
  #     siblings ride $ORIGIN), so the zlib NEEDs are pointed at the
  #     brewed zlib-ng-compat (lightrag pattern) for brew linkage; the
  #     standalone package relies on the host's libz.so.1.
  #
  # Three self-locating text launchers are installed:
  #   * `chandra`      upstream CLI (OCR conversion + --install-skill)
  #   * `chandra_app`  upstream web viewer (stdlib http.server, no extra
  #                    deps), bound to the tap loopback port 18147 by
  #                    default (upstream default 127.0.0.1:8000). It has
  #                    NO authentication, so the loopback bind is the safe
  #                    default and public use requires a TLS reverse proxy.
  #   * `chandra_vllm` upstream helper that shells out to Docker/Podman
  #                    with an NVIDIA GPU. Not usable in an unprivileged
  #                    LXC; packaged only for hosts that provide a
  #                    container runtime and GPU.
  # All three launchers source an optional operator env file
  # (CHANDRA_ENV_FILE, default var/chandra-ocr/chandra-ocr.env, mode 600)
  # so VLLM_API_BASE/VLLM_API_KEY/VLLM_MODEL_NAME and CHANDRA_HOST/PORT
  # live outside the read-only keg. The pristine sample is pkgshare only.
  #
  # Inference is external and NOT bundled:
  #   * the default `vllm` method requires a reachable OpenAI-compatible
  #     vLLM server serving datalab-to/chandra-ocr-2 (upstream recommends
  #     the vllm/vllm-openai:v0.17.0 container on an NVIDIA GPU host); no
  #     server and no 10.6 GB of model weights are packaged;
  #   * the `hf` extra (torch, torchvision, transformers, accelerate,
  #     multi-GB CUDA wheels on PyPI) is deliberately unbundled; use the
  #     external vLLM server or upstream's full environment;
  #   * the viewer's GET /info route answers local liveness probes without
  #     a backend, but OCR uploads fail until vLLM is configured.
  #
  # Licence honesty: the repository code (pyproject) is Apache-2.0, but the
  # model weights are under the modified AI Pubs OpenRAIL-M licence
  # (MODEL_LICENSE in the tarball) with use restrictions, attribution and
  # share-alike terms, and upstream's README states commercial self-hosting
  # requires a licence. Review those terms before production use.
  depends_on "patchelf" => :build
  depends_on "uv" => :build
  depends_on arch: :x86_64
  depends_on :linux
  depends_on "python@3.12"
  depends_on "zlib-ng-compat"

  def python_bin
    formula_opt_bin("python@3.12")/"python3.12"
  end

  def uv_bin
    formula_opt_bin("uv")/"uv"
  end

  def patchelf_bin
    formula_opt_bin("patchelf")/"patchelf"
  end

  def install
    # Isolate HOME and the uv cache inside the build directory so the
    # sandbox never reads credential rc files and caches stay local.
    isolated_home = buildpath/".home"
    isolated_home.mkpath
    ENV["HOME"] = isolated_home.to_s
    ENV["UV_CACHE_DIR"] = (buildpath/".uv-cache").to_s

    # --- Base Python dependency closure (uv.lock-pinned, no hf extra) ---
    requirements = buildpath/"chandra-requirements.txt"
    system uv_bin.to_s, "export",
           "--frozen", "--no-dev", "--no-hashes",
           "--format", "requirements-txt",
           "--output-file", requirements.to_s
    filtered = requirements.read.lines.reject { |line| line.strip == "-e ." }
    # Homebrew's Pathname#write refuses to overwrite the file uv just
    # created, so unlink it first (lightrag/pgbackweb pattern).
    requirements.unlink
    requirements.write(filtered.join)

    site_packages = libexec/"site-packages"
    system uv_bin.to_s, "pip", "install",
           "--target", site_packages.to_s,
           "--python", python_bin.to_s,
           "--only-binary", ":all:",
           "-r", requirements.to_s

    # Vendored ELF fixes (lightrag pattern): point every libz.so.1 NEED
    # at the brewed zlib-ng-compat lib dir, and give pillow.libs/* its own
    # $ORIGIN RPATH so hashed sibling sonames resolve when the loader scans
    # those files directly.
    zlib_lib = formula_opt_lib("zlib-ng-compat").to_s
    Dir[site_packages/"**/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      needed = Utils.safe_popen_read(patchelf_bin.to_s, "--print-needed", path)
      next unless needed.match?(/^libz\.so\.1$/)

      system patchelf_bin.to_s, "--add-rpath", zlib_lib, path
    end
    Dir[site_packages/"pillow.libs/*.so*"].each do |path|
      next if File.directory?(path) || File.symlink?(path)
      next if File.binread(path, 4) != "\x7FELF"

      rpath = Utils.safe_popen_read(patchelf_bin.to_s, "--print-rpath", path)
      next if rpath.include?("$ORIGIN")

      system patchelf_bin.to_s, "--add-rpath", "$ORIGIN", path
    end

    # --- Upstream Python package sources ------------------------------
    # The chandra/ tree carries the package, its scripts modules and the
    # bundled SKILL.md; stage it under libexec/src so the launchers named
    # chandra/chandra_app/chandra_vllm can occupy libexec/ directly, and
    # put libexec/src on PYTHONPATH so the upstream
    # `python -m chandra.scripts.*` entry points resolve from the keg.
    src = libexec/"src"
    src.mkpath
    cp_r buildpath/"chandra", src

    # Pristine env sample for the operator's var/chandra-ocr env file;
    # never copied into place automatically.
    pkgshare.mkpath
    (pkgshare/"chandra-ocr.env.example").write <<~ENV
      # Chandra OCR runtime environment (sample).
      # Copy to var/chandra-ocr/chandra-ocr.env, chmod 600, and edit.
      # The launchers source this file when it exists. Values here
      # override the process environment; remove or edit lines as needed.
      CHANDRA_HOST=127.0.0.1
      CHANDRA_PORT=18147
      # External OpenAI-compatible vLLM server (datalab-to/chandra-ocr-2).
      # No server and no model weights are bundled with this package.
      VLLM_API_BASE=http://127.0.0.1:8000/v1
      VLLM_API_KEY=EMPTY
      VLLM_MODEL_NAME=chandra
      MODEL_CHECKPOINT=datalab-to/chandra-ocr-2
      MAX_OUTPUT_TOKENS=12384
      # IMAGE_DPI=192
      # TORCH_DEVICE=cpu
    ENV

    # --- Launchers ----------------------------------------------------
    # Each launcher is self-locating: libexec is derived from its own real
    # path, so the same script works from the Homebrew keg (bin/ symlink)
    # and from the standalone package. Only CHANDRA_PYTHON and
    # CHANDRA_VAR_DEFAULT are baked below; standalone relocation rewrites
    # exactly those two lines in every launcher.
    chandra_guard = <<~'GUARD'
      CHANDRA_LIBEXEC="$(cd "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd -P)"
      CHANDRA_VAR="${CHANDRA_VAR:-$CHANDRA_VAR_DEFAULT}"
      CHANDRA_ENV_FILE="${CHANDRA_ENV_FILE:-$CHANDRA_VAR/chandra-ocr.env}"

      chandra_python_version="$("$CHANDRA_PYTHON" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")' 2>/dev/null || true)"
      if [[ "$chandra_python_version" != "3.12" ]]; then
        printf 'chandra: error: requires CPython 3.12 (the packaged wheels are cp312 builds); found %s (%s).\n' \
          "${chandra_python_version:-none}" "$CHANDRA_PYTHON" >&2
        exit 1
      fi

      if [[ -f "$CHANDRA_ENV_FILE" ]]; then
        set -a
        # shellcheck disable=SC1090
        source "$CHANDRA_ENV_FILE"
        set +a
      fi

      export PYTHONPATH="$CHANDRA_LIBEXEC/site-packages:$CHANDRA_LIBEXEC/src${PYTHONPATH:+:$PYTHONPATH}"
      export HF_HOME="${HF_HOME:-$CHANDRA_VAR/huggingface}"
      export TORCH_HOME="${TORCH_HOME:-$CHANDRA_VAR/torch}"
      mkdir -p "$CHANDRA_VAR"
    GUARD

    (libexec/"chandra").write <<~EOS
      #!/usr/bin/env bash
      # Generated by the chandra-ocr Homebrew formula. Do not edit.
      set -euo pipefail

      CHANDRA_VERSION="__VERSION__"
      CHANDRA_PYTHON="__PYTHON__"
      CHANDRA_VAR_DEFAULT="__VAR__"

      chandra_usage() {
        cat <<'USAGE'
      Usage: chandra [OPTIONS] INPUT_PATH OUTPUT_PATH
             chandra --stdout INPUT_PATH
             chandra --install-skill

      Chandra OCR CLI (upstream datalab-to/chandra) converts images and PDFs
      into Markdown, HTML, JSON layout chunks and extracted images.

      The default vllm method talks to an external OpenAI-compatible vLLM
      server (VLLM_API_BASE/VLLM_API_KEY/VLLM_MODEL_NAME, defaults
      http://127.0.0.1:8000/v1, EMPTY and chandra). No vLLM server and no
      model weights are bundled. The upstream hf method needs torch and
      transformers, which are not part of this package.

      Configuration is read from the environment and from the optional
      operator env file var/chandra-ocr/chandra-ocr.env (sourced by this
      launcher when present). Run the upstream CLI for the full option list.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          chandra_usage
          exit 0
          ;;
        --version)
          printf 'chandra-ocr, version %s\\n' "$CHANDRA_VERSION"
          exit 0
          ;;
      esac

      #{chandra_guard}

      exec "$CHANDRA_PYTHON" -m chandra.scripts.cli "$@"
    EOS

    (libexec/"chandra_app").write <<~EOS
      #!/usr/bin/env bash
      # Generated by the chandra-ocr Homebrew formula. Do not edit.
      set -euo pipefail

      CHANDRA_VERSION="__VERSION__"
      CHANDRA_PYTHON="__PYTHON__"
      CHANDRA_VAR_DEFAULT="__VAR__"
      CHANDRA_HOST_DEFAULT="127.0.0.1"
      CHANDRA_PORT_DEFAULT="18147"

      chandra_app_usage() {
        cat <<'USAGE'
      Usage: chandra_app [--host HOST] [--port PORT] [viewer options]

      Chandra OCR interactive web viewer (upstream datalab-to/chandra): a
      zero-extra-dependency local web UI to upload PDFs/images, run OCR and
      inspect Markdown, HTML, layout blocks, raw tokens and JSON.

      The viewer binds CHANDRA_HOST/CHANDRA_PORT (defaults 127.0.0.1:18147,
      the tap loopback port; upstream default is 127.0.0.1:8000). It has NO
      authentication: keep it on loopback or front it with your own TLS
      reverse proxy.

      OCR uses an external OpenAI-compatible vLLM server configured with
      VLLM_API_BASE/VLLM_API_KEY/VLLM_MODEL_NAME in the environment or the
      optional var/chandra-ocr/chandra-ocr.env file (sourced by this
      launcher when present). No vLLM server and no model weights are
      bundled; the hf method needs the unbundled torch/transformers extra.
      GET /info provides a backend-free local liveness probe.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          chandra_app_usage
          exit 0
          ;;
        --version)
          printf 'chandra-ocr, version %s\\n' "$CHANDRA_VERSION"
          exit 0
          ;;
      esac

      #{chandra_guard}

      chandra_host="${CHANDRA_HOST:-$CHANDRA_HOST_DEFAULT}"
      chandra_port="${CHANDRA_PORT:-$CHANDRA_PORT_DEFAULT}"
      exec "$CHANDRA_PYTHON" -m chandra.scripts.viewer --host "$chandra_host" --port "$chandra_port" "$@"
    EOS

    (libexec/"chandra_vllm").write <<~EOS
      #!/usr/bin/env bash
      # Generated by the chandra-ocr Homebrew formula. Do not edit.
      set -euo pipefail

      CHANDRA_VERSION="__VERSION__"
      CHANDRA_PYTHON="__PYTHON__"
      CHANDRA_VAR_DEFAULT="__VAR__"

      chandra_vllm_usage() {
        cat <<'USAGE'
      Usage: chandra_vllm [--gpu TYPE] [--host HOST] [--port PORT] [--runtime RUNTIME] [--sudo] [--mtp]

      Upstream helper (datalab-to/chandra) that launches the
      vllm/vllm-openai:v0.17.0 container serving datalab-to/chandra-ocr-2
      with GPU-aware settings (upstream default GPU profile h100, bind
      127.0.0.1:8000). It needs Docker or Podman plus an NVIDIA GPU on the
      host and is not usable inside an unprivileged LXC. No container
      runtime and no model weights are bundled; the first run pulls the
      image and about 10.6 GB of weights into ~/.cache/huggingface.
      USAGE
      }

      case "${1:-}" in
        -h|--help)
          chandra_vllm_usage
          exit 0
          ;;
        --version)
          printf 'chandra-ocr, version %s\\n' "$CHANDRA_VERSION"
          exit 0
          ;;
      esac

      #{chandra_guard}

      exec "$CHANDRA_PYTHON" -m chandra.scripts.vllm "$@"
    EOS

    LAUNCHERS.each do |launcher|
      (libexec/launcher).chmod 0755
    end

    {
      "__VERSION__" => version.to_s,
      "__PYTHON__"  => python_bin.to_s,
      "__VAR__"     => (var/"chandra-ocr").to_s,
    }.each do |placeholder, value|
      escaped = value.gsub(/["\\$`]/) { |char| "\\#{char}" }
      LAUNCHERS.each do |launcher|
        inreplace libexec/launcher, placeholder, escaped
      end
    end

    bin.install_symlink libexec/"chandra"
    bin.install_symlink libexec/"chandra_app"
    bin.install_symlink libexec/"chandra_vllm"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: "cpu",
      version: version.to_s,
      arch:    Hardware::CPU.arch.to_s,
      runtime: "python",
    )
  end

  # The launchers create the runtime tree under var/chandra-ocr on first
  # start; create it at install time so the first service start needs no
  # privileged paths.
  post_install_steps do
    mkdir_p "chandra-ocr", base: :var
  end

  def caveats
    <<~EOS
      Chandra OCR is an OCR model client and local web viewer: the
      packaged build contains the upstream Python package (base install,
      no hf extra) and three commands:
        chandra        CLI converter
        chandra_app    interactive web viewer, bound to 127.0.0.1:18147
        chandra_vllm   upstream Docker/Podman vLLM launcher helper

      The brew service runs chandra_app on 127.0.0.1:18147 (the tap port
      registry assignment; upstream's viewer default is 127.0.0.1:8000).
      The viewer has NO authentication, exposes document upload and OCR,
      and speaks plain HTTP. Keep it on loopback and front public or LAN
      use with your own TLS reverse proxy; do not expose it raw. Change
      CHANDRA_HOST/CHANDRA_PORT in the env file below only with that in
      mind.

      Inference is EXTERNAL and no model weights are bundled. The default
      vllm method requires a reachable OpenAI-compatible vLLM server
      (upstream tests vllm/vllm-openai:v0.17.0 serving
      datalab-to/chandra-ocr-2; first load pulls about 10.6 GB of
      weights on that server). Configure the endpoint in an env file
      under the runtime directory (sourced by all three launchers when
      present; environment values are overridden by the file), restrict
      it to mode 600, and edit it:
        cp #{pkgshare}/chandra-ocr.env.example #{var}/chandra-ocr/chandra-ocr.env
        chmod 600 #{var}/chandra-ocr/chandra-ocr.env
        $EDITOR #{var}/chandra-ocr/chandra-ocr.env
      Set at least:
        VLLM_API_BASE=http://<your-vllm-host>:8000/v1
        VLLM_API_KEY=EMPTY          # or the server's key
        VLLM_MODEL_NAME=chandra
      Keep any real API key in that mode-600 file, not in the
      brew-services environment file (Homebrew merges it into the
      generated systemd unit mode 0644). The viewer's GET /info route
      answers local liveness probes without a backend, but document OCR
      fails until a reachable vLLM server is configured.

      Honest scope: the upstream `hf` extra (torch, torchvision,
      transformers, accelerate; multi-GB, CUDA wheels on PyPI) is NOT
      bundled, so the local `chandra --method hf` backend is unavailable
      in this build: use an external vLLM server as above or upstream's
      full environment/Docker image. `chandra_vllm` is only the upstream
      Docker/Podman launcher; it requires docker or podman plus an NVIDIA
      GPU on the host and does not work inside an unprivileged LXC.
      Model weights, the vLLM server, and extracted OCR output storage
      are not included; the launchers default HF_HOME to
      #{var}/chandra-ocr/huggingface for any operator-driven downloads.

      The standalone package (pkg/packages.json) ships the same
      launchers, Python sources, and pinned cp312 wheels. Its relocation
      (relocate_chandra in pkg/build-standalone.sh) rewrites the baked
      python path to python3.12 from PATH, defaults its var tree to
      <package>/var/chandra-ocr (CHANDRA_VAR still overrides), and leaves
      the host to provide CPython 3.12 and libz.so.1 (standard on
      Debian/Ubuntu; Pillow/pypdfium2 NEED it and the formula points it
      at brewed zlib-ng-compat for bottle linkage). Run
      bin/chandra_app from the extracted package and apply the same env
      file configuration above.

      Licence: the upstream code is Apache-2.0, but the
      datalab-to/chandra-ocr-2 model weights are under the modified AI
      Pubs OpenRAIL-M licence (MODEL_LICENSE in the source tarball) with
      use restrictions plus attribution and share-alike conditions, and
      upstream's README states commercial self-hosting requires a
      licence. Review those terms before production or commercial use.
    EOS
  end

  service do
    run [opt_bin/"chandra_app"]
    keep_alive true
    working_dir var
    # Without std_service_path_env the generated systemd unit has no
    # PATH pointing at the prefix; the launcher defaults are repeated
    # here so the unit itself carries the loopback tap bind. The env
    # file can override these when an operator edits it deliberately.
    environment_variables PATH:         std_service_path_env,
                          CHANDRA_VAR:  (var/"chandra-ocr").to_s,
                          CHANDRA_HOST: "127.0.0.1",
                          CHANDRA_PORT: "18147"
    log_path var/"log/chandra-ocr.log"
    error_log_path var/"log/chandra-ocr.log"
  end

  test do
    env = "CHANDRA_VAR=#{testpath}/var"

    help = shell_output("#{env} #{bin}/chandra --help")
    assert_match "Usage: chandra", help
    version_out = shell_output("#{env} #{bin}/chandra --version")
    assert_match "chandra-ocr, version #{version}", version_out

    app_help = shell_output("#{env} #{bin}/chandra_app --help")
    assert_match "Usage: chandra_app", app_help
    app_version = shell_output("#{env} #{bin}/chandra_app --version")
    assert_match "chandra-ocr, version #{version}", app_version

    vllm_help = shell_output("#{env} #{bin}/chandra_vllm --help")
    assert_match "Usage: chandra_vllm", vllm_help

    assert_predicate bin/"chandra_app", :executable?
    shell_output("bash -n #{libexec}/chandra")
    shell_output("bash -n #{libexec}/chandra_app")
    shell_output("bash -n #{libexec}/chandra_vllm")

    # Dynamic linker audit (Linux-only formula): the vendored wheel
    # extension modules must not reference missing libraries.
    if OS.linux?
      extensions = [
        libexec/"site-packages/PIL/_imaging.cpython-312-x86_64-linux-gnu.so",
        libexec/"site-packages/pypdfium2_raw/libpdfium.so",
      ]
      extensions.each { |ext| assert_path_exists ext }
      out = shell_output("ldd #{extensions.join(" ")} 2>&1")
      refute_match(/not found/, out)
    end

    # Keg layout: staged package sources, pristine env sample, launchers.
    assert_path_exists libexec/"src/chandra/scripts/viewer.py"
    assert_path_exists libexec/"src/chandra/scripts/cli.py"
    assert_path_exists libexec/"src/chandra/scripts/vllm.py"
    assert_path_exists pkgshare/"chandra-ocr.env.example"
    refute_empty Dir[libexec/"site-packages/bs4/__init__.py"]
    assert_path_exists libexec/"site-packages/pydantic_core/__init__.py"

    # Runtime wiring: imports resolve against the vendored site-packages
    # without network, torch or a model; the launcher defaults the
    # loopback tap bind; caveats document external vLLM, unbundled hf
    # extra, and the model licence.
    python = formula_opt_bin("python@3.12")/"python3.12"
    pythonpath = [libexec/"site-packages", libexec/"src"].join(":")
    probe = shell_output(
      "PYTHONPATH=#{pythonpath} #{python} -c 'import chandra, PIL, pypdfium2; " \
      "print(chandra.__version__)'",
    )
    assert_match version.to_s, probe
    launcher = (libexec/"chandra_app").read
    assert_match "18147", launcher
    assert_match "127.0.0.1", launcher
    assert_match "VLLM_API_BASE", caveats
    assert_match "OpenRAIL-M", caveats
    assert_match "chmod 600", caveats
    assert_match "0644", caveats
    assert_match(/NOT\s+bundled/, caveats)

    # Generated unit carries only the loopback bind, PATH and var path;
    # no provider key is baked into it (keys live in the mode-600 env
    # file documented in caveats).
    generated = service.to_systemd_unit
    assert_match "18147", generated
    assert_match "127.0.0.1", generated
    refute_match(/API_KEY=[^\\s]/, generated)
    refute_match(/VLLM_/, generated)

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "cpu", manifest["variant"]
  end
end
