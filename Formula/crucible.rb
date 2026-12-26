class Crucible < Formula
  desc "Native C++/HIP and Rust EXL3/FP8 inference engine for AMD Strix Halo"
  homepage "https://github.com/jaedync/crucible-strix-halo"
  url "https://github.com/jaedync/crucible-strix-halo/archive/854d916d98483409eda6621d1a449eaf9c8cf954.tar.gz"
  version "0.51.1.20261226115307-git854d916"
  sha256 "51fb7839327d0b2c3f062c4d6fdaf15cd63572046a076c94f22f783cddcd0450"
  license "Apache-2.0"
  head "https://github.com/jaedync/crucible-strix-halo.git", branch: "main"

  livecheck do
    skip "Tracks upstream commit"
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    rebuild 1
    manifest_sha256 "84d86168ae0f7d2f4559fe842f98b336367336ec5d0533351246cb0740249f24"
    sha256 x86_64_linux: "fb948da63480855f50ca575d715c1f9e429a334e451f4246036965ff6760d96e"
  end

  depends_on "cmake" => :build
  depends_on "jpeg-turbo" => :build
  depends_on "ninja" => :build
  depends_on "patchelf" => :build
  depends_on "rust" => :build
  depends_on "webp" => :build
  depends_on "zlib-ng-compat" => :build
  depends_on arch: :x86_64
  depends_on "heretek-ai/tap/rocm-runtime"
  depends_on :linux

  # crates.io dependencies are prefetched in the fetch phase and the
  # install runs offline against the committed rust/Cargo.lock.
  deny_network_access!

  def fetch
    system "cargo", "fetch", "--manifest-path", "rust/Cargo.toml", *std_cargo_fetch_args
  end

  def rocm_root
    [ENV["HOMEBREW_ROCM_PATH"], ENV["ROCM_PATH"], "/opt/rocm-nightly", "/opt/rocm"]
      .compact.find { |p| File.exist?("#{p}/include/hip/hip_runtime.h") } ||
      odie("ROCm installation not found. Set HOMEBREW_ROCM_PATH to your ROCm SDK (ROCm 10.2+ / gfx1151).")
  end

  def install
    # Derive the upstream commit identity from the selected commit-archive
    # URL so update_upstream_commit_formula's URL/version bump keeps the
    # build manifest synchronized without a stale literal.
    upstream_commit = active_spec.url.to_s[%r{/archive/([0-9a-f]{40})\.tar\.gz\z}, 1]
    odie "cannot derive upstream_commit from source URL: #{active_spec.url}" if upstream_commit.nil?

    rocm = rocm_root
    hipcc = "#{rocm}/bin/hipcc"
    odie("hipcc not found at #{hipcc}") unless File.executable?(hipcc)
    ENV["ROCM_PATH"] = rocm
    ENV["HIP_PATH"] = rocm
    ENV.prepend_path "PATH", "#{rocm}/bin"
    ENV.prepend_path "PATH", "#{rocm}/lib/llvm/bin"
    ENV.prepend_path "PATH", "#{rocm}/llvm/bin"

    plugin_families = %w[qwen4 flashnext glm5next inkling2 deepseekv41 nemochonk]
    cmake_args = %W[
      -G Ninja
      -DROCM_PATH=#{rocm}
      -DHIPCC=#{hipcc}
      -DGPU_ARCH=gfx1151
      -DCRUCIBLE_EMBED_RPATH=OFF
    ]
    jobs = [ENV.make_jobs.to_i, 4].min
    jobs = 1 if jobs < 1

    # Mirror upstream's release/Dockerfile plugin build: qwen4 is built in its
    # own QWEN4_MODEL_TARGET=ON tree; the other four portable plugins share the
    # OFF tree. CRUCIBLE_EMBED_RPATH=OFF keeps hipcc from baking the build SDK
    # RUNPATH into the plugins before patchelf normalizes it below.
    system "cmake", "-S", ".", "-B", "build/qwen4", *std_cmake_args, *cmake_args,
           "-DQWEN4_MODEL_TARGET=ON"
    system "cmake", "--build", "build/qwen4", "--target", "crucible_plugin",
           "--parallel", jobs.to_s
    system "cmake", "-S", ".", "-B", "build/flashnext", *std_cmake_args, *cmake_args,
           "-DQWEN4_MODEL_TARGET=OFF"
    system "cmake", "--build", "build/flashnext", "--target", "crucible_plugin",
           "crucible_plugin_glm5next", "crucible_plugin_inkling2",
           "crucible_plugin_deepseekv41", "crucible_plugin_nemochonk",
           "--parallel", jobs.to_s

    lib.install "build/qwen4/lib/libcrucible_qwen4.so",
                "build/flashnext/lib/libcrucible_flashnext.so",
                "build/flashnext/lib/libcrucible_glm5next.so",
                "build/flashnext/lib/libcrucible_inkling2.so",
                "build/flashnext/lib/libcrucible_deepseekv41.so",
                "build/flashnext/lib/libcrucible_nemochonk.so"

    # Plugins are loaded both from lib/ and through upstream's
    # lib/crucible/ discovery symlinks. glibc expands $ORIGIN from the
    # directory of the path used to open the object, which is lib/crucible
    # for the symlink alias, so keep $ORIGIN/.. (lib/) as well as $ORIGIN
    # (the co-installed lib/ layout) in the plugin RPATH. The standalone
    # builder preserves $ORIGIN-relative entries during relocation.
    runtime_rpath = "$ORIGIN:$ORIGIN/..:#{formula_opt_lib("rocm-runtime")}:#{HOMEBREW_PREFIX}/lib"
    installed_plugins = plugin_families.map { |family| lib/"libcrucible_#{family}.so" }
    installed_plugins.each do |plugin|
      odie("crucible: built plugin missing: #{plugin}") unless plugin.exist?
      chmod 0755, plugin
      system "patchelf", "--set-rpath", runtime_rpath, plugin
    end

    # Upstream rust/crucible-server/src/cli/plugin_link.rs discovers
    # libcrucible_<family>.so in <exe_dir>/../lib/crucible/ before
    # <exe_dir>/lib/. Relative symlinks here keep auto-discovery working for
    # both the Homebrew keg and the standalone ProxmoxVE layout
    # (bin/crucible + lib/libcrucible_*.so under /opt/crucible/current)
    # without requiring CRUCIBLE_PLUGIN_DIR.
    (lib/"crucible").mkpath
    installed_plugins.each do |plugin|
      (lib/"crucible").install_symlink plugin
    end

    # Build the zero-Python Rust server with statically linked image codecs
    # (CRUCIBLE_STATIC_CODECS=1, the upstream release/Dockerfile path) against
    # Homebrew's static jpeg-turbo/webp/zlib archives so bin/crucible has no
    # distro-specific libjpeg/libwebp/libz SONAME dependency.
    static_codec_dir = buildpath/"static-codecs"
    static_codec_dir.mkpath
    {
      "libjpeg.a"      => formula_opt_lib("jpeg-turbo")/"libjpeg.a",
      "libz.a"         => formula_opt_lib("zlib-ng-compat")/"libz.a",
      "libwebp.a"      => formula_opt_lib("webp")/"libwebp.a",
      "libwebpdemux.a" => formula_opt_lib("webp")/"libwebpdemux.a",
      "libsharpyuv.a"  => formula_opt_lib("webp")/"libsharpyuv.a",
    }.each do |name, archive|
      odie("crucible: static codec archive missing: #{archive}") unless archive.file?
      ln_s archive, static_codec_dir/name
    end
    ENV["CRUCIBLE_STATIC_CODECS"] = "1"
    ENV["CRUCIBLE_STATIC_CODECS_DIR"] = static_codec_dir
    ENV.append "CFLAGS", "-I#{formula_opt_include("jpeg-turbo")}"
    ENV.append "CFLAGS", "-I#{formula_opt_include("webp")}"
    ENV.append "CFLAGS", "-I#{formula_opt_include("zlib-ng-compat")}"
    system "cargo", "install", *std_cargo_args(path: "rust/crucible-server"),
           "--bin", "crucible"
    chmod 0755, bin/"crucible"
    system "patchelf", "--set-rpath", runtime_rpath, bin/"crucible"

    (var/"crucible").mkpath
    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:         "rocm",
      version:         version.to_s,
      arch:            Hardware::CPU.arch.to_s,
      gpu_arch:        "gfx1151",
      upstream_commit: upstream_commit,
      rocm_root:       rocm,
      hipcc:           hipcc,
      plugins:         plugin_families.map { |family| "lib/libcrucible_#{family}.so" },
      plugin_dirs:     ["lib", "lib/crucible"],
      static_codecs:   true,
      cmake_args:      cmake_args,
      runtime_lib:     formula_opt_lib("rocm-runtime").to_s,
      rpath:           runtime_rpath,
    )
  end

  def caveats
    <<~EOS
      crucible is a native C++/HIP and Rust EXL3/FP8 inference engine for AMD
      Strix Halo (gfx1151, Ryzen AI Max+ 395) with 96 to 128 GB unified memory.
      It serves OpenAI and Anthropic APIs and loads its six model plugins
      (libcrucible_qwen4.so, libcrucible_flashnext.so, libcrucible_glm5next.so,
      libcrucible_inkling2.so, libcrucible_deepseekv41.so,
      libcrucible_nemochonk.so) from lib/ (the
      lib/crucible/ symlinks match upstream's auto-discovery path).

      Model weights are not included; download a checkpoint separately (for
      example ProCreations/Qwen4-35B-A3B-EXL3-5.05bpw) and point serve at it:
        crucible --version
        crucible --help
        crucible serve /path/to/checkpoint --host 127.0.0.1 --port 18159

      The brew service binds loopback 127.0.0.1:18159 (tap port registry;
      upstream default is 127.0.0.1:8790) and expects the checkpoint at
      #{var}/crucible/model (symlink or download a pack there) with
      CRUCIBLE_PLE_HOST=1; logs go to #{var}/log/crucible.log. Edit the service
      or manage it with:
        brew services start heretek-ai/tap/crucible

      The plugins link the shared keg-only ROCm runtime from
      heretek-ai/tap/rocm-runtime with patchelf; source builds need a full
      ROCm 10.2+ SDK (gfx1151) via HOMEBREW_ROCM_PATH. For a manual shell:
        export ROCM_PATH="#{formula_opt_prefix("rocm-runtime")}"
        export ROCM_KPACK_PATH="#{formula_opt_prefix("rocm-runtime")}/.kpack"

      The standalone package (pkg/packages.json, target ProxmoxVE tap-pkg)
      ships bin/crucible plus lib/libcrucible_*.so and lib/crucible/ symlinks
      with $ORIGIN/../lib / $ORIGIN RPATHs (the plugins keep $ORIGIN and
      $ORIGIN/.. so the lib/crucible/ discovery symlinks also resolve the
      co-installed rocm-runtime libraries in lib/), co-installed
      rocm-runtime libraries for root consumption inside LXCs, and no Homebrew prefix
      coupling. The ProxmoxVE installer mounts the model under
      /opt/crucible/models and runs crucible-serve with CRUCIBLE_PORT (default
      8790 upstream; set CRUCIBLE_PORT=18159 to match the tap port) and
      CRUCIBLE_API_KEY_FILE for non-loopback binds.
    EOS
  end

  service do
    run [opt_bin/"crucible", "serve", var/"crucible/model", "--host", "127.0.0.1",
         "--port", "18159", "--no-update-check"]
    keep_alive true
    working_dir var
    environment_variables CRUCIBLE_PLE_HOST: "1"
    log_path var/"log/crucible.log"
    error_log_path var/"log/crucible.log"
  end

  test do
    assert_predicate bin/"crucible", :executable?
    plugin_families = %w[qwen4 flashnext glm5next inkling2 deepseekv41 nemochonk]
    plugin_families.each do |family|
      assert_path_exists lib/"libcrucible_#{family}.so"
      assert_path_exists lib/"crucible/libcrucible_#{family}.so"
    end

    release_version = version.to_s.split(".").first(3).join(".")
    assert_match "crucible #{release_version}",
                 shell_output("#{bin}/crucible --version")
    help_out = shell_output("#{bin}/crucible --help")
    assert_match(/^usage: crucible/m, help_out)
    assert_match(/serve CHECKPOINT/, help_out)

    ldd_out = shell_output("ldd #{bin}/crucible 2>&1")
    refute_match(/not found/, ldd_out)
    plugin_ldd = shell_output("ldd #{lib}/libcrucible_qwen4.so 2>&1")
    refute_match(/not found/, plugin_ldd)
    assert_match(/libamdhip64/, plugin_ldd)

    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal "rocm", manifest["variant"]
    assert_equal "gfx1151", manifest["gpu_arch"]
    assert_equal active_spec.url.to_s[%r{/archive/([0-9a-f]{40})\.tar\.gz\z}, 1],
                 manifest["upstream_commit"]
    assert_equal plugin_families.map { |family| "lib/libcrucible_#{family}.so" },
                 manifest["plugins"]
  end
end
