class Kyojin < Formula
  desc "Strix Halo (gfx1151) & RDNA4 EXL3/GGUF inference engine with 5 model servers"
  homepage "https://github.com/Yamz-Labs/kyojin"
  url "https://github.com/Yamz-Labs/kyojin/archive/116a883ff213a842619bf633089b7e0083aa86ff.tar.gz"
  version "1.8.7.20261123155549-git116a883"
  sha256 "5185d15b659c3ceabee6f6423118232197dcdfe54377c6cf0572b1da9f64c661"
  license "MIT"
  head "https://github.com/Yamz-Labs/kyojin.git", branch: "main"

  livecheck do
    skip "Tracks upstream commit"
  end

  option "with-rdna4", "Include RDNA4 (gfx1200;gfx1201) and RDNA3.5 (gfx1150) alongside gfx1151"
  option "with-cuda", "Build for NVIDIA CUDA (sm_80+) instead of AMD ROCm"

  depends_on "ninja" => :build
  depends_on "patchelf" => :build
  depends_on "pkgconf" => :build
  depends_on "heretek-ai/tap/rocm-runtime"
  depends_on "jpeg-turbo"
  depends_on "libpng"
  depends_on :linux
  depends_on "python@3.12"

  def install
    python3 = formula_opt_bin("python@3.12")/"python3.12"
    runtime_prefix = formula_opt_prefix("rocm-runtime")

    system python3, "-m", "venv", libexec/"venv"
    pip = libexec/"venv/bin/pip"
    system pip, "install", "--upgrade", "pip", "setuptools", "wheel", "ninja"

    rocm_include = ""
    if build.with?("cuda")
      ENV["TORCH_CUDA_ARCH_LIST"] = "8.0;8.6;8.9;9.0;12.0"
      system pip, "install", "torch", "torchvision"
    else
      rocm_path = [
        ENV["HOMEBREW_ROCM_PATH"],
        ENV["ROCM_PATH"],
        "/opt/rocm-nightly",
        "/opt/rocm",
      ].compact.find { |p| File.exist?("#{p}/include/hip/hip_runtime.h") } ||
                  odie("ROCm installation not found. Set HOMEBREW_ROCM_PATH to your ROCm SDK.")
      ENV["ROCM_PATH"] = rocm_path
      ENV["ROCM_HOME"] = rocm_path
      ENV["HIP_PATH"] = rocm_path

      # torch's HIPExtension compiles .cu sources with $ROCM_HOME/bin/hipcc.
      # Expose the same compiler to setup.py and any nested build helper.
      hipcc = [
        "#{rocm_path}/bin/hipcc",
        "#{rocm_path}/llvm/bin/clang++",
        "#{rocm_path}/bin/clang++",
      ].find { |c| File.executable?(c) } || "#{rocm_path}/bin/hipcc"
      ENV["HIPCC"] = hipcc
      ENV["HIP_PLATFORM"] = "amd"

      # ROCm >= 8 installs libhipcxx under include/hipccl. rocThrust (pulled in
      # by torch's HIP headers) #errors out with "Could not find libhipcxx!"
      # unless <hip/std/version> is reachable, and hipcc does not search that
      # subtree by default.
      hip_include_dirs = [
        "#{rocm_path}/include",
        "#{rocm_path}/include/hipccl",
        *Dir.glob("#{rocm_path}/**/libhipcxx*/include"),
      ].select { |dir| File.directory?(dir) }.uniq
      hip_include_dirs.each { |dir| ENV.append_path "CPATH", dir }
      rocm_include = hip_include_dirs.map { |dir| " -I#{dir}" }.join

      ENV["PYTORCH_ROCM_ARCH"] = build.with?("rdna4") ? "gfx1151;gfx1150;gfx1200;gfx1201" : "gfx1151"
      ENV.prepend_path "PATH", "#{rocm_path}/bin"
      ENV.prepend_path "PATH", "#{rocm_path}/lib/llvm/bin"
      ENV.prepend_path "PATH", "#{rocm_path}/llvm/bin"
      ENV.append "LDFLAGS", "-L#{rocm_path}/lib"

      # Upstream (doc/install.md) installs torch from AMD's gfx1151 nightly
      # index with `pip install --pre torch rocm-sdk-devel --index-url
      # https://rocm.nightlies.amd.com/v2/gfx1151/` after sourcing
      # tools/strix_halo/env.sh. Follow the index (its wheels link against a
      # matching libhsa) and install the rocm-sdk-devel pip metadata, but
      # deliberately do NOT run `rocm-sdk init` here: it expands ~12GB and
      # would exhaust CI disk. The build keeps driving hipcc via the existing
      # CPATH / hip_include_dirs / HIPCC logic against HOMEBREW_ROCM_PATH.
      default_torch_index = if build.with?("rdna4")
        # The gfx1151 index ships APU-only wheels; RDNA4 needs the multi-arch
        # index that carries gfx1200/gfx1201 kernels.
        "https://rocm.nightlies.amd.com/whl-multi-arch/"
      else
        "https://rocm.nightlies.amd.com/v2/gfx1151/"
      end
      torch_index = ENV.fetch("KYOJIN_TORCH_INDEX_URL", default_torch_index)
      system pip, "install", "--pre", "torch", "torchvision", "pytorch-triton-rocm", "rocm-sdk-devel",
                   "--index-url", torch_index
    end

    # Install runtime and undocumented server dependencies (aiohttp, jinja2)
    system pip, "install",
           "safetensors>=0.4.2",
           "tokenizers>=0.21.1",
           "numpy>=2.1.0",
           "rich>=13.7.1",
           "pillow>=10.3.0",
           "typing_extensions>=4.11.0",
           "marisa_trie>=1.2.1",
           "kbnf>=0.4.2",
           "formatron>=0.5.0",
           "aiohttp>=3.9.0",
           "jinja2>=3.1.0"

    # Enable AVX2/FMA/F16C SIMD kernels in cpu_IQ1_M.cpp and quantize_row_q8_K
    ENV["CFLAGS"] = "-O3 -mavx2 -mfma -mf16c#{rocm_include}"
    ENV["CXXFLAGS"] = "-O3 -mavx2 -mfma -mf16c#{rocm_include}"
    ENV["MAX_JOBS"] = ENV.make_jobs.to_s

    # AOT-compile exllamav3_ext C++/HIP extension into libexec/venv
    system pip, "install", "--no-build-isolation", "--no-deps", "."

    # Bottled-linkage fix (`brew linkage --test`): torch wheels ship
    # extension modules with no RPATH, so the AOT-built exllamav3_ext cannot
    # find libtorch*.so (or the ROCm libs) at load time. Stamp an RPATH
    # covering the venv torch lib dir, the shared rocm-runtime libs, and
    # $ORIGIN (sibling .so files) onto the built extension — plus any other
    # venv .so whose NEEDED entries reference libtorch.
    torch_lib = Dir["#{libexec}/venv/lib/python*/site-packages/torch/lib"].first
    if torch_lib
      wanted_entries = [torch_lib, formula_opt_lib("rocm-runtime").to_s, "$ORIGIN"]
      ext_targets = Dir["#{libexec}/venv/**/exllamav3_ext*.so"]
      odie "exllamav3_ext*.so not found under libexec/venv" if ext_targets.empty?
      Dir["#{libexec}/venv/**/*.so"].each do |candidate|
        next unless File.file?(candidate)

        # patchelf is already a build dependency; readelf/binutils is not.
        needed = Utils.safe_popen_read("patchelf", "--print-needed", candidate, err: File::NULL)
      rescue ErrorDuringExecution
        # Linker scripts and other non-ELF payloads are not loadable objects.
        next
      else
        ext_targets << candidate if needed.include?("libtorch")
      end
      ext_targets.uniq.each do |target|
        rpath = Utils.safe_popen_read("patchelf", "--print-rpath", target, err: File::NULL)
        current = rpath.strip.split(":").reject(&:empty?)
        system "patchelf", "--set-rpath", (wanted_entries + current).uniq.join(":"), target
      end
    end

    # Preserve repo scripts and tools/ hierarchy in libexec
    libexec.install "tools", "examples", "convert.py", "eval"
    pkgshare.install "triton-3.7.0-gfx1151.tar.xz" if File.exist?("triton-3.7.0-gfx1151.tar.xz")

    # Write Strix Halo-safe environment launcher helper
    (libexec/"kyojin-env.sh").write <<~EOS
      #!/usr/bin/env bash
      set -e
      export ROCM_PATH="${ROCM_PATH:-#{runtime_prefix}}"
      export ROCM_KPACK_PATH="${ROCM_KPACK_PATH:-#{runtime_prefix}/.kpack}"
      export EXL3_ROCM_SDK="${EXL3_ROCM_SDK:-${ROCM_PATH}}"
      unset HSA_OVERRIDE_GFX_VERSION
      if [ -f "${ROCM_PATH}/lib/libhsa-runtime64.so.1" ]; then
        export LD_PRELOAD="${ROCM_PATH}/lib/libhsa-runtime64.so.1${LD_PRELOAD:+:$LD_PRELOAD}"
      fi
      if [ ! -d "${HOME}/.triton/cache" ] && [ -f "#{pkgshare}/triton-3.7.0-gfx1151.tar.xz" ]; then
        mkdir -p "${HOME}/.triton"
        tar -xJf "#{pkgshare}/triton-3.7.0-gfx1151.tar.xz" -C "${HOME}/.triton" 2>/dev/null || true
      fi
    EOS
    chmod 0755, libexec/"kyojin-env.sh"

    # Multi-engine server dispatcher: kyojin-serve <qwen|glm|mimo|ds41|flint> [args...]
    (bin/"kyojin-serve").write <<~EOS
      #!/usr/bin/env bash
      source "#{libexec}/kyojin-env.sh"
      ENGINE="${1:-qwen}"
      case "${ENGINE}" in
        qwen|glm|mimo|ds41|flint)
          shift
          exec "#{libexec}/venv/bin/python" "#{libexec}/tools/${ENGINE}/serve.py" "$@"
          ;;
        -h|--help)
          echo "Usage: kyojin-serve <qwen|glm|mimo|ds41|flint> [serve.py options]"
          echo "Engines:"
          echo "  qwen  : Qwen3.8-35B-A3B / 27B / 122B / 9B / 4B (MTP speculative decoding)"
          echo "  glm   : GLM-4.7-Flash / GLM-5.3-Flash (draft model or n-gram speculative)"
          echo "  mimo  : MiMo-V2-Flash (hybrid SWA + global MLA + n-gram speculative)"
          echo "  ds41  : DeepSeek-V4.1-Flash 763B GGUF (GPU MLA + DSpark + AVX2 CPU IQ1_M experts)"
          echo "  flint : Gemma 4 26B-A4B MoE & 31B Dense"
          exit 0
          ;;
        *)
          exec "#{libexec}/venv/bin/python" "#{libexec}/tools/qwen/serve.py" "$@"
          ;;
      esac
    EOS
    chmod 0755, bin/"kyojin-serve"

    (bin/"kyojin-bench").write <<~EOS
      #!/usr/bin/env bash
      source "#{libexec}/kyojin-env.sh"
      exec "#{libexec}/venv/bin/python" "#{libexec}/tools/bench.py" "$@"
    EOS
    chmod 0755, bin/"kyojin-bench"

    (bin/"kyojin-convert").write <<~EOS
      #!/usr/bin/env bash
      source "#{libexec}/kyojin-env.sh"
      exec "#{libexec}/venv/bin/python" "#{libexec}/convert.py" "$@"
    EOS
    chmod 0755, bin/"kyojin-convert"

    (bin/"kyojin-chat").write <<~EOS
      #!/usr/bin/env bash
      source "#{libexec}/kyojin-env.sh"
      exec "#{libexec}/venv/bin/python" "#{libexec}/examples/chat.py" "$@"
    EOS
    chmod 0755, bin/"kyojin-chat"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: build.with?("cuda") ? "cuda" : "rocm",
      python:  python3,
      commit:  "f52fb101598d93f5134ab7fb09a1aec8d8a9d918",
    )
  end

  def caveats
    <<~EOS
      Kyojin wrappers automatically configure Strix Halo ROCm environment variables:
        - Sets ROCM_PATH to the shared heretek-ai/tap/rocm-runtime prefix
        - Sets ROCM_KPACK_PATH to the runtime's .kpack kernel packs
        - Sets LD_PRELOAD to ${ROCM_PATH}/lib/libhsa-runtime64.so.1
        - Unsets HSA_OVERRIDE_GFX_VERSION
        - Seeds ~/.triton/cache from #{pkgshare}/triton-3.7.0-gfx1151.tar.xz on first run

      Start an OpenAI-compatible server (port 18010):
        kyojin-serve qwen -m /path/to/Qwen3.8-35B-A3B-EXL3 --mtp --port 18010
        kyojin-serve ds41 -m /path/to/DeepSeek-V4.1-Flash-GGUF --ngram --port 18010
    EOS
  end

  service do
    run [opt_bin/"kyojin-serve", "qwen", "--host", "127.0.0.1", "--port", "18010"]
    keep_alive true
    working_dir var
    log_path var/"log/kyojin.log"
    error_log_path var/"log/kyojin.log"
  end

  test do
    # 1. CLI Introspection (tolerate nonzero help exits; fail only on crash)
    serve_help = pipe_output("#{bin}/kyojin-serve --help 2>&1")
    assert $CHILD_STATUS.exitstatus < 128, "kyojin-serve --help crashed: #{serve_help}"
    assert_match "Usage: kyojin-serve", serve_help
    bench_help = pipe_output("#{bin}/kyojin-bench --help 2>&1")
    assert $CHILD_STATUS.exitstatus < 128, "kyojin-bench --help crashed: #{bench_help}"
    assert_match(/bench|kyojin/i, bench_help)

    # 2. Device Discovery Smoke Test (tolerate missing GPU; fail only on crash)
    probe = pipe_output("#{bin}/kyojin-serve --list-devices 2>&1")
    assert $CHILD_STATUS.exitstatus < 128, "Device probe crashed: #{probe}"
  end
end
