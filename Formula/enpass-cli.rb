# After each release tag, update url and sha256: see "Homebrew" in macos/README.md.
class EnpassCli < Formula
  desc "Read and manage a local Enpass vault from the command-line"
  homepage "https://github.com/leolionart/enpass-cli"
  url "https://github.com/leolionart/enpass-cli/archive/refs/tags/v0.7.0.tar.gz"
  sha256 "f7f8ebf1e50e53d30e3e961b3c6c67ad672013a3a6f26a0fc0a723ba12cfd7c4"
  license "MIT"

  depends_on "go" => :build

  def install
    ENV["CGO_ENABLED"] = "1"
    system "go", "build", *std_go_args(ldflags: "-s -w -X main.version=v#{version}"), "./cmd/enpass-cli"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/enpass-cli version 2>&1")
  end
end
