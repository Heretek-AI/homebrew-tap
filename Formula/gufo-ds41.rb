class GufoDs41 < Formula
  desc "Gufo Strix Halo engine with DeepSeek-V4.1-Flash (763B) extension"
  homepage "https://github.com/franzmoca/ds41-gufo-extension"
  url "https://github.com/gufo-org/gufo/archive/f816a9bfb13f959ef7a533f5d0dcf1b67ca36f21.tar.gz"
  version "0.7.0-gufof816a9b"
  sha256 "18360d43019c3eb954e17af7b0a9d933be979c09d7fe7b1efe7265ef45232a02"
  license "MIT"

  livecheck do
    skip "Tracks ds41-gufo-extension release and its flake-pinned Gufo revision"
  end

  option "with-tools", "Build and install developer tools (simple_chat, bench_q8_1, tune_hipblaslt)"
  option "with-znver4", "Compile host code with -march=znver4 + AVX-512 instead of -march=znver5"
  option "with-npu", "Require the XRT-based NPU backend (fails if Xilinx XRT is not installed)"

  depends_on "cmake" => :build
  depends_on "ninja" => :build
  depends_on "pkgconf" => :build
  depends_on "rust" => :build
  depends_on "curl"
  depends_on "ffmpeg"
  depends_on "giflib"
  depends_on "heretek-ai/tap/rocm-runtime"
  depends_on "icu4c@79"
  depends_on "jpeg-turbo"
  depends_on "libpng"
  depends_on "libsndfile"
  depends_on "libsoxr"
  depends_on :linux
  depends_on "openssl@4"
  depends_on "opus"
  depends_on "webp"
  depends_on "zlib-ng-compat"

  resource "ds41-gufo-extension" do
    url "https://github.com/franzmoca/ds41-gufo-extension/archive/refs/tags/v0.7.0.tar.gz"
    sha256 "8f300f1821de34e980c1fd1084cbd1d3509947487241005be1acfbb420b11eaf"
  end

  def rocm_root
    [ENV["HOMEBREW_ROCM_PATH"], ENV["ROCM_PATH"], "/opt/rocm-nightly", "/opt/rocm"]
      .compact.find { |p| File.exist?("#{p}/include/hip/hip_runtime.h") } ||
      odie("ROCm installation not found. Set HOMEBREW_ROCM_PATH to your ROCm SDK (ROCm 7+ / 10.1+).")
  end

  def install
    ext_dir = buildpath/"extensions/ds41-gufo-extension"
    resource("ds41-gufo-extension").stage ext_dir

    rocm_path = rocm_root
    hipcub_dir = ["#{rocm_path}/include/hipccl", "#{rocm_path}/include"].find do |path|
      File.exist?("#{path}/hip/std/version") || File.exist?("#{path}/cuda/std/version")
    end
    ENV["ROCM_PATH"] = rocm_path
    ENV["HIP_PATH"] = rocm_path
    ENV.prepend_path "PATH", "#{rocm_path}/bin"
    ENV.prepend_path "PATH", "#{rocm_path}/lib/llvm/bin"
    ENV.prepend_path "PATH", "#{rocm_path}/llvm/bin"

    hip_compiler = [
      "#{rocm_path}/lib/llvm/bin/clang++",
      "#{rocm_path}/llvm/bin/clang++",
      "#{rocm_path}/bin/amdclang++",
      "#{rocm_path}/bin/clang++",
    ].find { |c| File.executable?(c) }

    ["src/models/embedding_gemma2/CMakeLists.txt", "src/models/embedding_gemma2/extension.cmake"].each do |f|
      next unless File.exist?(f)

      content = File.read(f)
      if content.include?('file(REAL_PATH "${_resolved}" _soname)')
        inreplace f, 'file(REAL_PATH "${_resolved}" _soname)', 'set(_soname "${_resolved}")'
      elsif content.include?('file(REAL_PATH "${GUFO_${upper}_LIBRARY}" runtime)')
        inreplace f, 'file(REAL_PATH "${GUFO_${upper}_LIBRARY}" runtime)', 'set(runtime "${GUFO_${upper}_LIBRARY}")'
      end
    end

    if File.exist?("tools/tune_hipblaslt.cpp") &&
       File.read("tools/tune_hipblaslt.cpp").include?('GUFO_SOURCE_DIR "/share/gufo/hipblaslt_tuning.txt"')
      inreplace "tools/tune_hipblaslt.cpp",
                'GUFO_SOURCE_DIR "/share/gufo/hipblaslt_tuning.txt"',
                "\"#{pkgshare}/hipblaslt_tuning.txt\""
    end

    # Make the optional dlopen'd NPU XRT module conditional when Xilinx XRT is
    # not installed on the build host (gufo-ds41 executes on HIP gfx1151).
    xrt_path = [
      ENV.fetch("XILINX_XRT", nil),
      "/opt/xilinx/xrt",
      *Dir.glob("/opt/xilinx/xrt*"),
      HOMEBREW_PREFIX,
      "/usr/local",
      "/usr",
    ].compact.find { |path| File.exist?("#{path}/include/xrt/xrt_bo.h") }
    if build.with?("npu") && !xrt_path
      odie <<~EOS
        gufo-ds41: --with-npu requires Xilinx XRT, but no XRT installation was found.
        Install XRT (providing include/xrt/xrt_bo.h and libxrt_coreutil.so), or
        point XILINX_XRT at the XRT prefix, then retry.
      EOS
    end
    unless xrt_path
      top_level = "CMakeLists.txt"
      npu_level = if File.exist?("src/platform/npu/CMakeLists.txt")
        "src/platform/npu/CMakeLists.txt"
      else
        "src/core/npu/CMakeLists.txt"
      end
      upstream_xrt = <<~CMAKE
        find_path(GUFO_XRT_INCLUDE_DIR NAMES xrt/xrt_bo.h
          HINTS ${_GUFO_XRT_PREFIXES} PATH_SUFFIXES include REQUIRED)
        if(WIN32)
          find_library(GUFO_XRT_COREUTIL_LIBRARY NAMES xrt_coreutil
            HINTS ${_GUFO_XRT_PREFIXES} PATH_SUFFIXES lib lib64 REQUIRED)
          add_library(XRT::xrt_coreutil UNKNOWN IMPORTED)
        else()
          # Production XRT is dynamically linked; do not fall back to a static archive.
          set(_GUFO_SAVED_FIND_LIBRARY_SUFFIXES "${CMAKE_FIND_LIBRARY_SUFFIXES}")
          set(CMAKE_FIND_LIBRARY_SUFFIXES .so)
          find_library(GUFO_XRT_COREUTIL_LIBRARY NAMES xrt_coreutil
            HINTS ${_GUFO_XRT_PREFIXES} PATH_SUFFIXES lib lib64 REQUIRED)
          set(CMAKE_FIND_LIBRARY_SUFFIXES "${_GUFO_SAVED_FIND_LIBRARY_SUFFIXES}")
          unset(_GUFO_SAVED_FIND_LIBRARY_SUFFIXES)
          add_library(XRT::xrt_coreutil SHARED IMPORTED)
        endif()
        set_target_properties(XRT::xrt_coreutil PROPERTIES
          IMPORTED_LOCATION "${GUFO_XRT_COREUTIL_LIBRARY}"
          INTERFACE_INCLUDE_DIRECTORIES "${GUFO_XRT_INCLUDE_DIR}")
        if(NOT WIN32)
          set_property(TARGET XRT::xrt_coreutil PROPERTY INTERFACE_LINK_LIBRARIES uuid)
        endif()
      CMAKE
      optional_xrt = <<~CMAKE
        find_path(GUFO_XRT_INCLUDE_DIR NAMES xrt/xrt_bo.h
          HINTS ${_GUFO_XRT_PREFIXES} PATH_SUFFIXES include)
        if(GUFO_XRT_INCLUDE_DIR)
          if(WIN32)
            find_library(GUFO_XRT_COREUTIL_LIBRARY NAMES xrt_coreutil
              HINTS ${_GUFO_XRT_PREFIXES} PATH_SUFFIXES lib lib64)
          else()
            # Production XRT is dynamically linked; do not fall back to a static archive.
            set(_GUFO_SAVED_FIND_LIBRARY_SUFFIXES "${CMAKE_FIND_LIBRARY_SUFFIXES}")
            set(CMAKE_FIND_LIBRARY_SUFFIXES .so)
            find_library(GUFO_XRT_COREUTIL_LIBRARY NAMES xrt_coreutil
              HINTS ${_GUFO_XRT_PREFIXES} PATH_SUFFIXES lib lib64)
            set(CMAKE_FIND_LIBRARY_SUFFIXES "${_GUFO_SAVED_FIND_LIBRARY_SUFFIXES}")
            unset(_GUFO_SAVED_FIND_LIBRARY_SUFFIXES)
          endif()
          if(GUFO_XRT_COREUTIL_LIBRARY)
            if(WIN32)
              add_library(XRT::xrt_coreutil UNKNOWN IMPORTED)
            else()
              add_library(XRT::xrt_coreutil SHARED IMPORTED)
            endif()
            set_target_properties(XRT::xrt_coreutil PROPERTIES
              IMPORTED_LOCATION "${GUFO_XRT_COREUTIL_LIBRARY}"
              INTERFACE_INCLUDE_DIRECTORIES "${GUFO_XRT_INCLUDE_DIR}")
            if(NOT WIN32)
              set_property(TARGET XRT::xrt_coreutil PROPERTY INTERFACE_LINK_LIBRARIES uuid)
            endif()
          endif()
        endif()
      CMAKE

      upstream_module = <<~CMAKE
        if(WIN32)
          # Use the xrt_coreutil.dll the NPU driver installs in System32; a copy
      CMAKE
      guarded_module = <<~CMAKE
        if(GUFO_XRT_INCLUDE_DIR AND GUFO_XRT_COREUTIL_LIBRARY)
        if(WIN32)
          # Use the xrt_coreutil.dll the NPU driver installs in System32; a copy
      CMAKE
      upstream_end = <<~CMAKE
        endif()
        # Host operators: AVX2 + FMA (every Strix Halo and development x86 CPU).
      CMAKE
      guarded_end = <<~CMAKE
        endif()
        endif()
        # Host operators: AVX2 + FMA (every Strix Halo and development x86 CPU).
      CMAKE

      { top_level => [[upstream_xrt, optional_xrt]],
        npu_level => [[upstream_module, guarded_module], [upstream_end, guarded_end]] }.each do |path, edits|
        content = File.read(path)
        edits.each do |before, after|
          unless content.include?(before)
            raise "gufo-ds41: unexpected upstream CMake in #{path}; refusing to disable the XRT backend"
          end

          inreplace path, before, after
        end
      end
    end
    ENV["XILINX_XRT"] = xrt_path if xrt_path

    if (build.bottle? || build.with?("znver4")) &&
       File.read("CMakeLists.txt").include?('set(GUFO_MARCH_FLAG "-march=znver5")')
      inreplace "CMakeLists.txt",
                'set(GUFO_MARCH_FLAG "-march=znver5")',
                'set(GUFO_MARCH_FLAG "-march=znver4 -mavx512f -mavx512bf16 -mavx512bw -mavx512dq -mavx512vl")'
    end

    ENV.prepend_path "PKG_CONFIG_PATH", formula_opt_lib("icu4c@79")/"pkgconfig"
    ENV.prepend_path "PKG_CONFIG_PATH", formula_opt_lib("openssl@4")/"pkgconfig"

    enable_tools = build.with?("tools")
    tools_flag = enable_tools ? "ON" : "OFF"
    args = %W[
      -G Ninja
      -DCMAKE_BUILD_TYPE=Release
      -DCMAKE_HIP_ARCHITECTURES=gfx1151
      -DCMAKE_HIP_COMPILER_ROCM_ROOT=#{rocm_path}
      -DHIP_ROOT_DIR=#{rocm_path}
      -DHIP_PATH=#{rocm_path}
      -DGUFO_EXTENSION_DIRS=#{ext_dir}
      -DGUFO_FFMPEG_LIBDIR=#{formula_opt_lib("ffmpeg")}
      -DGUFO_BUILD_TESTS=OFF
      -DGUFO_BUILD_EVAL=OFF
      -DGUFO_WERROR=OFF
      -DGUFO_ENABLE_SANITIZERS=OFF
      -DGUFO_BUILD_TOOLS=#{tools_flag}
      -DCMAKE_INSTALL_RPATH=#{formula_opt_lib("rocm-runtime")};#{HOMEBREW_PREFIX}/lib
      -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON
    ]
    args << "-DCMAKE_HIP_COMPILER=#{hip_compiler}" if hip_compiler
    args << "-DHIPCUB_INCLUDE_DIR=#{hipcub_dir}" if hipcub_dir
    if (sccache = ENV["HOMEBREW_SCCACHE_PATH"]) && File.executable?(sccache)
      ENV["SCCACHE_DIR"] = ENV["HOMEBREW_SCCACHE_DIR"] if ENV["HOMEBREW_SCCACHE_DIR"]
      %w[C CXX HIP].each { |lang| args << "-DCMAKE_#{lang}_COMPILER_LAUNCHER=#{sccache}" }
    end

    prefix_paths = [
      rocm_path,
      HOMEBREW_PREFIX,
      formula_opt_prefix("icu4c@79"),
      formula_opt_prefix("openssl@4"),
    ].join(";")

    system "cmake", "-S", ".", "-B", "build", *std_cmake_args, *args,
           "-DCMAKE_PREFIX_PATH=#{prefix_paths}"
    system "cmake", "--build", "build"
    system "cmake", "--install", "build"

    # Remove build-time extension SDK metadata that records Homebrew shim paths.
    rm_r lib/"gufo/sdk" if (lib/"gufo/sdk").exist?

    # Expose binaries only under the gufo-ds41 namespace so it installs alongside gufo.
    rm bin/"gufo-server" if (bin/"gufo-server").exist?
    mv bin/"gufo", bin/"gufo-ds41"
    bin.install_symlink bin/"gufo-ds41" => "gufo-ds41-server"
    mv bin/"gufo-kernel-bench", bin/"gufo-ds41-kernel-bench" if (bin/"gufo-kernel-bench").exist?

    if enable_tools
      mv bin/"tune_hipblaslt", bin/"gufo-ds41-tune-hipblaslt" if (bin/"tune_hipblaslt").exist?
      bin.install "build/tools/bench_q8_1" => "gufo-ds41-bench-q8-1" if File.exist?("build/tools/bench_q8_1")
      bin.install "build/examples/simple_chat" => "gufo-ds41-simple-chat" if File.exist?("build/examples/simple_chat")
    elsif (bin/"tune_hipblaslt").exist?
      rm bin/"tune_hipblaslt"
    end

    pkgshare.install ext_dir/"tools/ds41/engram_split.py" if (ext_dir/"tools/ds41/engram_split.py").exist?

    ds41_ver = resource("ds41-gufo-extension").version
    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:      "rocm",
      extension:    "ds41-gufo-extension@v#{ds41_ver}",
      rocm_root:    rocm_path,
      hip_compiler: hip_compiler,
      npu_xrt:      xrt_path,
      cmake_args:   args,
    )
  end

  def caveats
    ds41_ver = resource("ds41-gufo-extension").version
    <<~EOS
      gufo-ds41 builds upstream Gufo with franzmoca/ds41-gufo-extension (v#{ds41_ver})
      for DeepSeek-V4.1-Flash-1017 (763B) on AMD Strix Halo (gfx1151, 128 GB unified memory).

      Start the OpenAI/Anthropic-compatible server on port 18003:
        gufo-ds41 serve llm \\
          -m /path/to/DeepSeek-V4.1-Flash-1017-UD-IQ1_M-00001-of-00005.gguf \\
          --stream-experts --speculative dspark \\
          --dspark-model /path/to/DeepSeek-V4.1-Flash-1017-DSpark-draft-Q2K-Q4K.gguf \\
          --host 127.0.0.1 --port 18003

      For brew services, place or symlink your default GGUF at:
        #{var}/gufo-ds41/model.gguf

      gufo-ds41 installs alongside gufo without binary collisions.
    EOS
  end

  service do
    run [
      opt_bin/"gufo-ds41", "serve", "llm",
      "--model", var/"gufo-ds41/model.gguf",
      "--stream-experts",
      "--host", "127.0.0.1",
      "--port", "18003",
    ]
    keep_alive true
    working_dir var
    log_path var/"log/gufo-ds41.log"
    error_log_path var/"log/gufo-ds41.log"
  end

  test do
    out = shell_output("ldd #{bin}/gufo-ds41")
    refute_match(/not found/, out)
    assert_match(/libamdhip64\.so/, out)

    assert_match "gufo version", shell_output("#{bin}/gufo-ds41 --version")
    assert_match(/Usage: .*gufo/, shell_output("#{bin}/gufo-ds41 --help"))
  end
end
