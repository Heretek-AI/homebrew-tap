class CrucibleStrixHalo < Formula
  desc "AMD Strix Halo (gfx1151) kernel harness and memory allocator tuners"
  homepage "https://github.com/jaedync/crucible-strix-halo"
  url "https://github.com/jaedync/crucible-strix-halo/archive/98e9870a8efb96f1a7f026764ccd6309f1fde465.tar.gz"
  version "0.33.1.20261126084636-git98e9870"
  sha256 "597dd9aba9c036c37dc085ef384456a33281bf6c02e5440cff223d69871ff4e9"
  license "Apache-2.0"
  head "https://github.com/jaedync/crucible-strix-halo.git", branch: "main"

  livecheck do
    skip "Tracks upstream commit"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    rebuild 1
    manifest_sha256 "03cfa2f0eafbda574d4ca8e147dcddfd6a1666ec4f642bab049b123cf1c58183"
    sha256 x86_64_linux: "c55e35916f40fd4e491b5643a6947f243d4a9c2493466d41a046f17e2c993e42"
  end

  depends_on "patchelf" => :build
  depends_on "heretek-ai/tap/rocm-runtime"
  depends_on :linux
  depends_on "openssl@3"
  depends_on "python@3.12"

  def rocm_root
    [ENV["HOMEBREW_ROCM_PATH"], ENV["ROCM_PATH"], "/opt/rocm-nightly", "/opt/rocm"]
      .compact.find { |p| File.exist?("#{p}/include/hip/hip_runtime.h") } ||
      odie("ROCm installation not found. Set HOMEBREW_ROCM_PATH to your ROCm SDK.")
  end

  def install
    rocm = rocm_root
    ENV["ROCM_PATH"] = rocm
    ENV["HIP_PATH"] = rocm
    ENV.prepend_path "PATH", "#{rocm}/bin"
    ENV.prepend_path "PATH", "#{rocm}/lib/llvm/bin"
    ENV.prepend_path "PATH", "#{rocm}/llvm/bin"

    hipcc = [
      "#{rocm}/bin/hipcc",
      "#{rocm}/lib/llvm/bin/clang++",
      "#{rocm}/llvm/bin/clang++",
      "#{rocm}/bin/amdclang++",
    ].find { |c| File.executable?(c) } || "#{rocm}/bin/hipcc"

    ENV["HIPCC"] = hipcc
    ENV["GPU_ARCH"] = "gfx1151"

    # Disable split kernel compilation in CI to use direct hipcc compilation
    runtime_ldflags = "-Wl,-rpath,#{formula_opt_lib("rocm-runtime")}"
    system "make", "engine", "SPLIT=0", "ROCM_PATH=#{rocm}", "HIPCC=#{hipcc}", "GPU_ARCH=gfx1151",
           "LDFLAGS=#{runtime_ldflags}"

    bin.install "build/engine/crucible" => "crucible-strix-halo"

    if File.exist?("server/server.py")
      (libexec/"server").install Dir["server/*"]
      (bin/"crucible-strix-halo-server").write <<~SH
        #!/bin/bash
        exec "#{formula_opt_bin("python@3.12")}/python3" "#{libexec}/server/server.py" "$@"
      SH
      chmod 0755, bin/"crucible-strix-halo-server"
    end

    runtime_rpath = "#{formula_opt_lib("rocm-runtime")}:#{HOMEBREW_PREFIX}/lib"
    system "patchelf", "--set-rpath", runtime_rpath, bin/"crucible-strix-halo"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:          "rocm",
      gpu_arch:         "gfx1151",
      rocm_root:        rocm,
      hipcc:            hipcc,
      ldflags:          runtime_ldflags,
      rpath_limitation: "upstream flags may leave the SDK RUNPATH; installed ELF RPATH is normalized with patchelf",
      commit:           "98e9870a8efb96f1a7f026764ccd6309f1fde465",
    )
  end

  def caveats
    <<~EOS
      crucible-strix-halo is compiled natively for AMD Strix Halo (gfx1151).
      The installed binary RPATH is normalized to the shared
      heretek-ai/tap/rocm-runtime with patchelf, even if the upstream Makefile
      leaves the ROCm SDK RUNPATH in place.
      Run the engine verification harness:
        crucible-strix-halo --help
    EOS
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    out = shell_output("ldd #{bin}/crucible-strix-halo")
    refute_match(/not found/, out)
    assert_match(/libamdhip64\.so/, out)

    # 2. CLI Introspection
    assert_match(/crucible|usage/i, pipe_output("#{bin}/crucible-strix-halo --help 2>&1"))

    # 3. Device Discovery Smoke Test
    probe = pipe_output("#{bin}/crucible-strix-halo --list-devices 2>&1")
    assert $CHILD_STATUS.exitstatus < 128, "Device probe crashed: #{probe}"
  end
end
