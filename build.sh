#!/bin/bash
# Builds ClankBar.app and installs it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/ClankBar.app
if [ -d build ]; then trash build; fi
mkdir -p "$APP/Contents/MacOS"

# Builds for this Mac's architecture (arm64 or x86_64).
swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  -o "$APP/Contents/MacOS/ClankBar" Sources/*.swift

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.clankbar</string>
  <key>CFBundleName</key><string>ClankBar</string>
  <key>CFBundleDisplayName</key><string>ClankBar</string>
  <key>CFBundleExecutable</key><string>ClankBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

# An "Apple Development" identity keeps the app's identity stable across rebuilds, so Keychain
# access and firewall rules (LuLu, Little Snitch) stick. Without one, sign ad hoc.
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/"Apple Development/ {print $2; exit}')
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Signed with: ${IDENTITY:-ad hoc}"

pkill -x ClankBar 2>/dev/null || true
if [ -d /Applications/ClankBar.app ]; then trash /Applications/ClankBar.app; fi
cp -R "$APP" /Applications/
open /Applications/ClankBar.app
echo "Installed /Applications/ClankBar.app"
