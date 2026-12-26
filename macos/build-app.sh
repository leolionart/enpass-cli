#!/bin/bash
# Builds build/EnpassCompanion.app with the Go helper inside. Needs Go and the Command Line Tools.
# macOS ties the Accessibility permission to the signature, so sign with a certificate when
# there is one (override with CODESIGN_IDENTITY). Pass --install to copy into /Applications.
set -euo pipefail
cd "$(dirname "$0")"

app=build/EnpassCompanion.app
identity="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/"/{print $2; exit}')}"
identity="${identity:--}"

swift build -c release
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp -R ../extension "$app/Contents/Resources/ChromeExtension"
cp "$(swift build -c release --show-bin-path)/EnpassCompanion" "$app/Contents/MacOS/"
strip -S "$app/Contents/MacOS/EnpassCompanion" # debug records name local build paths
(cd .. && go build -trimpath -o "macos/$app/Contents/MacOS/enpass-helper" ./cmd/enpass-cli)

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.github.leolionart.enpass-companion</string>
  <key>CFBundleName</key><string>EnpassCompanion</string>
  <key>CFBundleDisplayName</key><string>Enpass Companion</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>EnpassCompanion</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST

codesign --force --sign "$identity" "$app/Contents/MacOS/enpass-helper"
codesign --force --sign "$identity" "$app"
echo "Built $PWD/$app (signed with: $identity)"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x EnpassCompanion || true
  rm -rf /Applications/EnpassCompanion.app
  ditto "$app" /Applications/EnpassCompanion.app
  echo "Installed /Applications/EnpassCompanion.app"
  # a short command for agents, only where the name is free or already ours
  helper=/Applications/EnpassCompanion.app/Contents/MacOS/enpass-helper
  for bin in /opt/homebrew/bin /usr/local/bin; do
    link="$bin/enpass-agent"
    if [[ -d "$bin" && -w "$bin" ]] && { [[ ! -e "$link" && ! -L "$link" ]] || [[ "$(readlink "$link")" == "$helper" ]]; }; then
      ln -sfn "$helper" "$link"
      echo "Linked $link"
      break
    fi
  done
fi
