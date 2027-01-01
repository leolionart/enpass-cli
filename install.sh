#!/bin/sh
# Install or update enpass-cli from the latest release. No Go and no compiling.
#   curl -fsSL https://raw.githubusercontent.com/leolionart/enpass-cli/main/install.sh | sh
# VERSION=0.7.0 picks a release, BIN_DIR=/some/folder another place than /usr/local/bin.
set -eu

repo=https://github.com/leolionart/enpass-cli
bin_dir=${BIN_DIR:-/usr/local/bin}
os=$(uname -s | tr '[:upper:]' '[:lower:]')
case $(uname -m) in
x86_64 | amd64) arch=amd64 ;;
aarch64 | arm64) arch=arm64 ;;
arm*) arch=arm ;;
*) echo "unsupported processor: $(uname -m)" >&2; exit 1 ;;
esac

version=${VERSION:-$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$repo/releases/latest" | sed 's|.*/v||')}
name=enpass-cli_${version}_${os}_${arch}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
curl -fsSLO "$repo/releases/download/v$version/$name.zip"
curl -fsSLO "$repo/releases/download/v$version/checksums.txt"
grep " $name.zip\$" checksums.txt >expected
if command -v sha256sum >/dev/null; then sha256sum -c expected >/dev/null; else shasum -a 256 -c expected >/dev/null; fi
unzip -q "$name.zip"
mkdir -p "$bin_dir"
install -m 755 "$name/enpass-cli" "$bin_dir/enpass-cli"
"$bin_dir/enpass-cli" version
