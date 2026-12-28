# After each release tag, update url and sha256: see "Homebrew" in macos/README.md.
class EnpassCli < Formula
  desc "Read and manage a local Enpass vault from the command-line"
  homepage "https://github.com/leolionart/enpass-cli"
  url "https://github.com/leolionart/enpass-cli/archive/refs/tags/v0.6.0.tar.gz"
  sha256 "e2129975e2828e70779c972a74d93173eed927df2ac4f7467b74a51765a1f4b4"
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
