class Magnitude < Formula
  desc "Local inference runtime and agent harness"
  homepage "https://github.com/magnitudedev/magnitude"
  license "Apache-2.0"
  version_scheme 1

  livecheck do
    url :stable
    regex(%r{^@magnitudedev/cli@v?(\d+(?:\.\d+)+)$}i)
    strategy :github_latest
  end

  bottle do
    root_url "https://ghcr.io/v2/heretek-ai/tap"
    rebuild 1
    manifest_sha256 "40ec60f24d1a98c61fe8dc714a7e4bdf69b4b0ab230cc5acd93e8f5fef15d777"
    sha256                               arm64_tahoe:  "692151bb7c08ff69e3f8d22455dbe3d4c6935e77409288ae11a71e5584e5e258"
    sha256 cellar: :any_skip_relocation, x86_64_linux: "34cc1cc5610b99a70e41bbf46630894b0d2be3d2157f35c0148d3ab66bd94622"
  end

  on_macos do
    on_arm do
      url "https://github.com/magnitudedev/magnitude/releases/download/%40magnitudedev%2Fcli%400.3.7/magnitude-cli-darwin-arm64.tar.gz#0.3.7"
      sha256 "b7bae9fa5efb3901aa8b514a5b56767568f1b4d188c5eb335db73d6b97792ce0"
    end

    on_intel do
      url "https://github.com/magnitudedev/magnitude/releases/download/%40magnitudedev%2Fcli%400.3.7/magnitude-cli-darwin-x64.tar.gz#0.3.7"
      sha256 "52b20adbe3db15ac3380aa0a0528d0d005cc709fa24809b4bc107c24bff4002c"
    end
  end

  on_linux do
    on_intel do
      url "https://github.com/magnitudedev/magnitude/releases/download/%40magnitudedev%2Fcli%400.3.7/magnitude-cli-linux-x64-gnu.tar.gz"
      sha256 "bc1f26d61fb691dcb53e8fe06a896a1e5fcf32ffb813049487a92a0278f63f11"
    end

    on_arm do
      url "https://github.com/magnitudedev/magnitude/releases/download/%40magnitudedev%2Fcli%400.3.7/magnitude-cli-linux-arm64-gnu.tar.gz"
      sha256 "4b49d80a89ca3d9cacb0fcf04cbfe7b6ab885eff613fe596e9a08446ae11a6d9"
    end
  end

  def install
    bin.install "magnitude-cli" => "magnitude"

    (pkgshare/"build-manifest.json").write JSON.pretty_generate(
      variant: OS.mac? ? "darwin" : "linux-gnu",
      version: version,
      arch:    Hardware::CPU.arch.to_s,
    )
  end

  def caveats
    <<~EOS
      The Magnitude CLI can run local models through `magnitude models` and
      start the foreground service with `magnitude serve`. Runtime state and
      downloaded models are stored under the invoking user's home directory.
    EOS
  end

  test do
    # 1. Dynamic Linker & ABI Audit
    if OS.linux?
      out = shell_output("ldd #{bin}/magnitude 2>&1")
      refute_match(/not found/, out)
    elsif OS.mac?
      out = shell_output("otool -L #{bin}/magnitude 2>&1")
      refute_match(/not found/, out)
    end

    # 2. CLI Introspection
    assert_match version.to_s, shell_output("#{bin}/magnitude --version")
    assert_match(/Usage: magnitude/i, shell_output("#{bin}/magnitude --help 2>&1"))

    # 3. Build Metadata
    manifest = JSON.parse((pkgshare/"build-manifest.json").read)
    assert_equal version.to_s, manifest["version"]
    assert_equal Hardware::CPU.arch.to_s, manifest["arch"]
  end
end
