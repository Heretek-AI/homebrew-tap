class Snowllm < Formula
  include Language::Python::Virtualenv

  desc "Hand-written HIP kernels and embedded LLM runner for AMD Ryzen AI Max"
  homepage "https://github.com/snowllm/snowllm"
  url "https://github.com/snowllm/snowllm/archive/52b4bac0914d202fd2877f576c4db462b21815a7.tar.gz"
  version "0.3.22.dev3-git52b4bac"
  sha256 "a1af00cb7cede70ca2f5a1ce192bd5d8cccb1b37fc0db31096a1cffdb4ba3f21"
  license "Apache-2.0"
  head "https://github.com/snowllm/snowllm.git", branch: "main"

  livecheck do
    skip "Tracks upstream commit"
  end

  depends_on "heretek-ai/tap/rocm-runtime"
  depends_on :linux
  depends_on "python@3.12"

  # snowllm imports httpx from snowllm.telemetry on every CLI entry point, but
  # Homebrew installs Python packages with `pip --no-deps`, so the httpx
  # runtime closure has to be declared (and pinned) explicitly.
  resource "anyio" do
    url "https://files.pythonhosted.org/packages/a1/98/7e457a3b014976887a050561955c0b76e1e7e2d6e27b78ecef2ef80518f2/anyio-4.16.0.tar.gz"
    sha256 "59bb03251907983d1603d27c3087ddb1e93299ea2163adcdba37899a4fb12ffb"
  end

  resource "certifi" do
    url "https://files.pythonhosted.org/packages/51/33/4cd27639502f010084bcef7a2036391dd637439901341ce1a530f36f6e51/certifi-2026.11.20.tar.gz"
    sha256 "af1cb240a8133f105aa52684a3a3258339d7f2fd0bd4e2812698ff5cf5588c4e"
  end

  resource "h11" do
    url "https://files.pythonhosted.org/packages/01/ee/02a2c011bdab74c6fb3c75474d40b3052059d95df7e73351460c8588d963/h11-0.16.0.tar.gz"
    sha256 "4e35b956cf45792e4caa5885e69fba00bdbc6ffafbfa020300e549b208ee5ff1"
  end

  resource "httpcore" do
    url "https://files.pythonhosted.org/packages/06/94/82699a10bca87a5556c9c59b5963f2d039dbd239f25bc2a63907a05a14cb/httpcore-1.0.9.tar.gz"
    sha256 "6e34463af53fd2ab5d807f399a9b45ea31c3dfa2276f15a2c3f00afff6e176e8"
  end

  resource "httpx" do
    url "https://files.pythonhosted.org/packages/9a/d5/b4d2c4d397b7c0222635cd069098f232fb5cba31f6749e77b339e263b52c/httpx-0.29.0.tar.gz"
    sha256 "700928ee6c1f4213795e67c47eba8f8553639069fea89199f71d654e38edc593"
  end

  resource "idna" do
    url "https://files.pythonhosted.org/packages/f5/08/8eea9d4b8302028f3abb2c0813953f7aec26d33b7a8960ed760e65ff29fa/idna-3.20.tar.gz"
    sha256 "a7db850025b95ded1eae8a46181a1a6c56c92c96f0e2b005d9ff8dc0210cab44"
  end

  resource "sniffio" do
    url "https://files.pythonhosted.org/packages/a2/87/a6771e1546d97e7e041b6ae58d80074f81b7d5121207425c964ddf5cfdbd/sniffio-1.3.1.tar.gz"
    sha256 "f4324edc670a0f49750a81b895f35c3adb843cca46f0530f79fc1babb23789dc"
  end

  resource "typing-extensions" do
    url "https://files.pythonhosted.org/packages/f6/cc/6253133b5bb138fc3306cebfbda2c520f545d36b5be2c7255cc528bb45d6/typing_extensions-4.16.0.tar.gz"
    sha256 "dc983d19a509c94dba722ee6abd33940f7c05a89e243c47e907eb4db6f1a43e5"
  end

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
    ENV.prepend_path "PATH", "#{rocm}/llvm/bin"

    venv = virtualenv_create(libexec, "python3.12")
    ENV.prepend "LDFLAGS", "-Wl,-rpath,#{formula_opt_lib("rocm-runtime")}"
    venv.pip_install_and_link buildpath

    venv.pip_install resource("httpx")
    venv.pip_install resource("httpcore")
    venv.pip_install resource("h11")
    venv.pip_install resource("anyio")
    venv.pip_install resource("sniffio")
    venv.pip_install resource("idna")
    venv.pip_install resource("certifi")
    venv.pip_install resource("typing-extensions")

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant:          "rocm",
      rocm_root:        rocm,
      python:           formula_opt_bin("python@3.12")/"python3.12",
      runtime_lib:      formula_opt_lib("rocm-runtime").to_s,
      rpath_limitation: "kernels come from the prebuilt snowllm-kernels wheel; pip does not relink it",
      commit:           "52b4bac0914d202fd2877f576c4db462b21815a7",
    )
  end

  def caveats
    <<~EOS
      SnowLLM depends on the prebuilt snowllm-kernels wheel, so pip does not
      relink the HIP kernels. The LDFLAGS RPATH for
      heretek-ai/tap/rocm-runtime therefore cannot be embedded at install time;
      the wheel keeps the RUNPATH chosen by its manylinux build.
    EOS
  end

  test do
    assert_match(/snowllm|usage|options/i, shell_output("#{bin}/snowllm --help 2>&1"))
  end
end
