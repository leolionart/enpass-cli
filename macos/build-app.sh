#!/bin/bash
# Builds build/EnpassCompanion.app with the Go helper inside. Needs Go and the Command Line Tools.
# macOS ties the Accessibility permission to the signature, so sign with a certificate when
# there is one (override with CODESIGN_IDENTITY). Pass --install to copy into /Applications.
# With app.provisionprofile and autofill.provisionprofile in profiles/ (override with PROFILE_DIR),
# the AutoFill extension is added; without them the app is built as before. See README.md.
set -euo pipefail
cd "$(dirname "$0")"

app=build/EnpassCompanion.app
bundle_id=com.github.leolionart.enpass-companion
version=0.8.0
profiles="${PROFILE_DIR:-profiles}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { echo "error: $*" >&2; exit 1; }

# Decodes a profile, checks that it is the right one and still valid, and prints its team.
read_profile() { # file, bundle id, decoded copy
  security cms -D -i "$1" -o "$3" 2>/dev/null || fail "$1 is not a provisioning profile"
  local team app
  team="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$3")"
  app="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$3" 2>/dev/null)" ||
    fail "$1 is not a macOS profile"
  [[ "$app" == "$team.$2" ]] || fail "$1 is for $app, not $team.$2"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.authentication-services.autofill-credential-provider' "$3" 2>/dev/null)" == true ]] ||
    fail "$1 does not include the AutoFill Credential Provider capability"
  python3 -I - "$3" <<'PY' || fail "$1 has expired"
import datetime, plistlib, sys
expires = plistlib.load(open(sys.argv[1], "rb"))["ExpirationDate"]
sys.exit(expires <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None))
PY
  echo "$team"
}

# The SHA-1 of an identity in the keychain that both profiles allow.
profile_identity() {
  python3 -I - "$work/app.plist" "$work/autofill.plist" <<'PY'
import hashlib, plistlib, subprocess, sys
allowed = [{hashlib.sha1(c).hexdigest().upper() for c in plistlib.load(open(p, "rb"))["DeveloperCertificates"]} for p in sys.argv[1:]]
found = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"], capture_output=True, text=True).stdout
for line in found.splitlines():
    parts = line.split()
    if len(parts) > 1 and all(parts[1] in a for a in allowed):
        print(parts[1])
        sys.exit()
sys.exit(1)
PY
}

write_entitlements() { # bundle id, file, extra keys
  cat > "$2" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.application-identifier</key><string>$team.$1</string>
  <key>com.apple.developer.team-identifier</key><string>$team</string>
  <key>com.apple.developer.authentication-services.autofill-credential-provider</key><true/>
  <key>com.apple.security.application-groups</key><array><string>$group</string></array>
  $3
</dict></plist>
PLIST
}

autofill=""
if [[ -f "$profiles/app.provisionprofile" && -f "$profiles/autofill.provisionprofile" ]]; then
  autofill=yes
  team="$(read_profile "$profiles/app.provisionprofile" "$bundle_id" "$work/app.plist")"
  [[ "$(read_profile "$profiles/autofill.provisionprofile" "$bundle_id.autofill" "$work/autofill.plist")" == "$team" ]] ||
    fail "the two profiles belong to different teams"
  group="$team.$bundle_id"
  CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-$(profile_identity)}" || fail "no certificate in the keychain matches both profiles"
elif [[ -f "$profiles/app.provisionprofile" || -f "$profiles/autofill.provisionprofile" ]]; then
  fail "AutoFill needs both app.provisionprofile and autofill.provisionprofile in $profiles"
fi

identity="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/"/{print $2; exit}')}"
identity="${identity:--}"

swift build -c release
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp -R ../extension "$app/Contents/Resources/ChromeExtension"
cp "$(swift build -c release --show-bin-path)/EnpassCompanion" "$app/Contents/MacOS/"
strip -S "$app/Contents/MacOS/EnpassCompanion" # debug records name local build paths
(cd .. && go build -trimpath -ldflags "-X main.version=v$version" -o "macos/$app/Contents/MacOS/enpass-helper" ./cmd/enpass-cli)

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>EnpassCompanion</string>
  <key>CFBundleDisplayName</key><string>Enpass Companion</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>EnpassCompanion</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>$bundle_id</string>
    <key>CFBundleURLSchemes</key><array><string>enpass-companion</string></array>
  </dict></array>
</dict></plist>
PLIST

codesign --force --sign "$identity" "$app/Contents/MacOS/enpass-helper"
if [[ -n "$autofill" ]]; then
  appex="$app/Contents/PlugIns/EnpassAutoFill.appex"
  mkdir -p "$appex/Contents/MacOS"
  cp "$(swift build -c release --show-bin-path)/EnpassAutoFill" "$appex/Contents/MacOS/"
  strip -S "$appex/Contents/MacOS/EnpassAutoFill"
  cp "$profiles/app.provisionprofile" "$app/Contents/embedded.provisionprofile"
  cp "$profiles/autofill.provisionprofile" "$appex/Contents/embedded.provisionprofile"
  plutil -insert AutoFillGroup -string "$group" "$app/Contents/Info.plist"
  cat > "$appex/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$bundle_id.autofill</string>
  <key>CFBundleName</key><string>EnpassAutoFill</string>
  <key>CFBundleDisplayName</key><string>Enpass Companion</string>
  <key>CFBundleExecutable</key><string>EnpassAutoFill</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>AutoFillGroup</key><string>$group</string>
  <key>NSExtension</key><dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.authentication-services-credential-provider-ui</string>
    <key>NSExtensionPrincipalClass</key><string>CredentialProviderViewController</string>
    <key>NSExtensionAttributes</key><dict>
      <key>ASCredentialProviderExtensionCapabilities</key><dict>
        <key>ProvidesPasswords</key><true/>
        <key>ProvidesOneTimeCodes</key><true/>
      </dict>
    </dict>
  </dict>
</dict></plist>
PLIST
  write_entitlements "$bundle_id" "$work/app.entitlements" ""
  write_entitlements "$bundle_id.autofill" "$work/autofill.entitlements" "<key>com.apple.security.app-sandbox</key><true/>"
  codesign --force --sign "$identity" --entitlements "$work/autofill.entitlements" "$appex"
  codesign --force --sign "$identity" --entitlements "$work/app.entitlements" "$app"
else
  codesign --force --sign "$identity" "$app"
fi
codesign --verify --strict --deep "$app"
"$app/Contents/MacOS/EnpassCompanion" --check || fail "macOS refuses to run this build; the installed app was not touched"
echo "Built $PWD/$app (signed with: $identity)"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x EnpassCompanion || true
  rm -rf /Applications/EnpassCompanion.app
  ditto "$app" /Applications/EnpassCompanion.app
  if [[ -n "$autofill" ]]; then pluginkit -a /Applications/EnpassCompanion.app/Contents/PlugIns/EnpassAutoFill.appex; fi
  echo "Installed /Applications/EnpassCompanion.app"
  # a short command for agents, only where the name is free or already ours
  helper=/Applications/EnpassCompanion.app/Contents/MacOS/enpass-helper
  for bin in /opt/homebrew/bin /usr/local/bin; do
    [[ -d "$bin" && -w "$bin" ]] || continue
    linked=
    for name in enpass-agent enpass-cli; do
      link="$bin/$name"
      if { [[ ! -e "$link" && ! -L "$link" ]] || [[ "$(readlink "$link")" == "$helper" ]]; }; then
        ln -sfn "$helper" "$link"
        echo "Linked $link"
        linked=1
      fi
    done
    [[ -z "$linked" ]] || break
  done
fi
