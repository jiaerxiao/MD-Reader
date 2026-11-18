#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --arch arm64
BIN=$(swift build -c release --arch arm64 --show-bin-path)
APP="$PWD/dist/MD Reader.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MDReader" "$APP/Contents/MacOS/"
cp Assets/AppIcon-v6.icns "$APP/Contents/Resources/AppIcon-v6.icns"
for bundle in "$BIN/"*.bundle; do
  [ ! -d "$bundle" ] || cp -R "$bundle" "$APP/Contents/Resources/"
done
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MDReader</string>
<key>CFBundleIdentifier</key><string>local.mdreader.app</string>
<key>CFBundleName</key><string>MD Reader</string>
<key>CFBundleIconFile</key><string>AppIcon-v6</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.2.3</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeName</key><string>Markdown</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSHandlerRank</key><string>Alternate</string><key>CFBundleTypeExtensions</key><array><string>md</string><string>markdown</string></array></dict></array>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP"
echo "$APP"
