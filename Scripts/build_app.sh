#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release
bin=$(swift build -c release --show-bin-path)
app="$PWD/.build/AppTunnel.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/ChromeBridge" "$bin/AppTunnel" "$bin/AppTunnelProbe" "$app/Contents/MacOS/"
cp Scripts/routes.sh "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AppTunnel</string>
<key>CFBundleName</key><string>AppTunnel</string>
<key>CFBundleIdentifier</key><string>local.apptunnel.menu</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/MacOS/ChromeBridge"
codesign --force --sign - "$app/Contents/MacOS/AppTunnelProbe"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
echo "$app"
