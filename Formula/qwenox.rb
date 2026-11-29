class Qwenox < Formula
  desc "High-performance Qwen runtime and kernel primitives for Strix Halo"
  homepage "https://github.com/IIIIIllllIIIIIlllll/Qwenox"
  url "https://github.com/IIIIIllllIIIIIlllll/Qwenox/archive/dedb058b1ca7d9c1cffbdb44b51defb2d496a692.tar.gz"
  version "0.1.0-gitdedb058"
  sha256 "43a1e8c4d88092c0440587eb02c74b98ded31dbd6b1e3eb313c01a47ab8eabbb"
  license "AGPL-3.0-only"
  head "https://github.com/IIIIIllllIIIIIlllll/Qwenox.git", branch: "main"

  livecheck do
    skip "Tracks upstream commit"
  end

  depends_on "patchelf" => :build
  depends_on "heretek-ai/tap/rocm-runtime"
  depends_on "jpeg-turbo"
  depends_on "libpng"
  depends_on :linux
  depends_on "webp"

  def rocm_root
    [ENV["HOMEBREW_ROCM_PATH"], ENV["ROCM_PATH"], "/opt/rocm-nightly", "/opt/rocm"]
      .compact.find { |p| File.exist?("#{p}/include/hip/hip_runtime.h") } ||
      odie("ROCm installation not found. Set HOMEBREW_ROCM_PATH to your ROCm SDK.")
  end

  # ROCm SDK tarballs (TheRock) do not always use the /opt/rocm layout, so try
  # the known locations and then fall back to a glob bounded to the SDK root.
  def rocm_compiler(rocm)
    compiler = [
      "#{rocm}/bin/hipcc",
      "#{rocm}/llvm/bin/clang++",
      "#{rocm}/lib/llvm/bin/clang++",
      "#{rocm}/bin/clang++",
      "#{rocm}/bin/amdclang++",
    ].find { |candidate| File.executable?(candidate) }
    return compiler if compiler

    Pathname.glob("#{rocm}/**/bin/clang++").find(&:executable?)&.to_s
  end

  def install
    rocm = rocm_root
    ENV["ROCM_PATH"] = rocm
    ENV["HIP_PATH"] = rocm
    ENV.prepend_path "PATH", "#{rocm}/bin"
    ENV.prepend_path "PATH", "#{rocm}/lib/llvm/bin"
    ENV.prepend_path "PATH", "#{rocm}/llvm/bin"

    hipcc = rocm_compiler(rocm) ||
            odie("ROCm compiler not found under #{rocm}. Set HOMEBREW_ROCM_PATH to a complete ROCm SDK.")

    # build.sh drives its GPU compiles as `"$HIPCC" ... --offload-arch=...
    # <source>` with no `-x` flag, relying on the hipcc shim to select HIP
    # language mode and the SDK include/lib dirs. When the SDK ships no
    # hipcc shim, route those commands through a HIPCC-only wrapper so a
    # raw clang++ still compiles the HIP sources (host compiles via CXX
    # are untouched, and the hipcc path above is unchanged).
    hipcc_real = hipcc
    if File.basename(hipcc) != "hipcc"
      wrapper = buildpath/"hipcc-homebrew-wrap"
      wrapper.write <<~EOS
        #!/bin/bash
        exec "#{hipcc}" -x hip -I"#{rocm}/include" -L"#{rocm}/lib" "$@"
      EOS
      wrapper.chmod 0755
      hipcc = wrapper.to_s
    end
    ENV["HIPCC"] = hipcc
    ENV["CXX"] = hipcc_real
    ENV.prepend_path "PATH", File.dirname(hipcc)

    ENV["GPU_ARCH"] = "gfx1151"
    ENV.prepend_path "LD_LIBRARY_PATH", "#{rocm}/lib"
    ENV.prepend "LDFLAGS", "-Wl,-rpath,#{formula_opt_lib("rocm-runtime")}"

    # build.sh aborts when pgrep finds a running engine/API, but its pattern
    # `(^|/)(qwenox...)` also matches Homebrew's own
    # `build.rb .../Formula/qwenox.rb --build-bottle` invocation, so every
    # bottled build self-aborts. Exclude the Homebrew wrapper processes; a
    # real engine/server match (non-empty after filtering) still aborts.
    old_guard = "if processes=\"$(pgrep -af '(^|/)(qwenox[^/[:space:]]*|" \
                "flash_serve|serve_api\\.py)([[:space:]]|$)')\"; then"
    new_guard = "if processes=\"$(pgrep -af '(^|/)(qwenox[^/[:space:]]*|" \
                "flash_serve|serve_api\\.py)([[:space:]]|$)' " \
                "| grep -v -e 'build\\.rb' -e 'qwenox\\.rb' || true)\"; " \
                "[[ -n \"$processes\" ]]; then"
    inreplace "build.sh", old_guard, new_guard

    # build.sh (pinned at dedb058) does
    # `exec 8>"${XDG_RUNTIME_DIR:-/run/user/$UID}/hgn-work.lock"` with no
    # mkdir. In the ROCm bottle container neither XDG_RUNTIME_DIR nor
    # /run/user/$UID exists, so bash aborts with
    # `/run/user/1000/hgn-work.lock: No such file or directory`.
    # Redirect XDG_RUNTIME_DIR at a writable staged dir and patch
    # build.sh to fall back to build/ when the runtime dir is missing
    # or read-only (mirrors upstream main).
    runtime_dir = buildpath/"homebrew-runtime"
    runtime_dir.mkpath
    ENV["XDG_RUNTIME_DIR"] = runtime_dir.to_s
    old_lock = 'exec 8>"${XDG_RUNTIME_DIR:-/run/user/$UID}/hgn-work.lock"'
    new_lock = <<~EOS.strip
      RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$UID}"
      if [[ ! -d "$RUNTIME_DIR" || ! -w "$RUNTIME_DIR" ]]; then
        RUNTIME_DIR="$ROOT/build"
      fi
      mkdir -p "$RUNTIME_DIR"
      exec 8>"$RUNTIME_DIR/hgn-work.lock"
    EOS
    inreplace "build.sh", old_lock, new_lock

    # Pinned build.sh calls tools/run_capped.sh which unconditionally uses
    # `systemd-run --user --scope`. The brew-rocm container has no systemd,
    # so the build aborts with `systemd-run: command not found` (seen in
    # 46202839566). Upstream main already falls back to direct exec when
    # systemd is absent; backport that guard to the pinned script.
    inreplace "tools/run_capped.sh", 'UNIT="capped-$$"',
              <<~EOS.strip
                if ! command -v systemd-run >/dev/null 2>&1; then
                  exec "$@"
                fi
                UNIT="capped-$$"
              EOS

    # Compile engine, bench, and API server tools
    system "bash", "build.sh", "all"

    bin.install "build/qwenox-engine" => "qwenox-engine"
    bin.install "build/qwenox-bench" => "qwenox-bench"
    bin.install "build/qwenox-api" => "qwenox-server"
    bin.install_symlink bin/"qwenox-engine" => "qwenox"

    %w[tok_cli tpl_cli eng_cli].each do |cli|
      bin.install "build/#{cli}" => "qwenox-#{cli.tr("_", "-")}" if File.exist?("build/#{cli}")
    end

    runtime_rpath = "#{formula_opt_lib("rocm-runtime")}:#{HOMEBREW_PREFIX}/lib"
    Dir[bin/"qwenox-*"].each do |path|
      next if File.symlink?(path)

      system "patchelf", "--set-rpath", runtime_rpath, path
    end

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:          "rocm",
      gpu_arch:         "gfx1151",
      rocm_root:        rocm,
      hipcc:            hipcc,
      hipcc_real:       hipcc_real,
      cxx:              ENV.cxx,
      runtime_lib:      formula_opt_lib("rocm-runtime").to_s,
      rpath_limitation: "build.sh does not forward LDFLAGS; installed ELF RPATH is normalized with patchelf",
      commit:           "dedb058b1ca7d9c1cffbdb44b51defb2d496a692",
    )
  end

  def caveats
    <<~EOS
      Qwenox targets the AMD Ryzen AI Max+ 395 ("Strix Halo", gfx1151) APU.
      It links the shared runtime from heretek-ai/tap/rocm-runtime. The upstream
      build.sh does not forward LDFLAGS, so the installed ELF RPATH is normalized
      to the shared runtime with patchelf after build.
      Start the inference daemon:
        qwenox-engine --help
      Start the OpenAI-compatible HTTP API server:
        qwenox-server --help
    EOS
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    out = shell_output("ldd #{bin}/qwenox-engine")
    refute_match(/not found/, out)
    assert_match(/libamdhip64\.so/, out)

    # 2. CLI Introspection
    assert_match(/qwenox|usage|engine/i, shell_output("#{bin}/qwenox-engine --help 2>&1"))
    assert_match(/usage|api|server/i, shell_output("#{bin}/qwenox-server --help 2>&1"))

    # 3. Device Discovery Smoke Test
    probe = shell_output("#{bin}/qwenox-engine --info 2>&1", nil)
    assert $CHILD_STATUS.exitstatus < 128, "Device probe crashed: #{probe}"
  end
end
