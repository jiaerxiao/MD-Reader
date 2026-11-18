#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build-app.sh
APP="$PWD/dist/MD Reader.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/mdreader-dmg.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/MD Reader.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/安装说明.txt" <<'INFO'
MD Reader — Apple Silicon / macOS 15+

将 MD Reader.app 拖入 Applications 文件夹，然后从“应用程序”打开。
升级前请退出旧版本。文档与本地图片不会随升级删除。

此包使用本地 ad-hoc 签名，尚未经过 Developer ID 签名及 Apple 公证。
它不是已公证的公开分发版本；从网络下载后可能被 macOS 拦截。

软件使用的开源依赖许可见“开源许可”目录。
INFO
mkdir -p "$STAGE/开源许可"
for package in swift-markdown-ui swift-cmark NetworkImage; do
  for license in ".build/checkouts/$package/"LICENSE* ".build/checkouts/$package/"COPYING*; do
    [ ! -f "$license" ] || cp "$license" "$STAGE/开源许可/${package}-$(basename "$license")"
  done
done
OUT="$PWD/dist/MD-Reader-${VERSION}-arm64.dmg"
hdiutil create -volname "MD Reader" -srcfolder "$STAGE" -format UDZO -ov "$OUT"
hdiutil verify "$OUT"
(cd dist && shasum -a 256 "$(basename "$OUT")" > "$(basename "$OUT").sha256")
echo "$OUT"
