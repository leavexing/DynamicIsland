#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
APP_NAME="DynamicIsland"
DMG_NAME="${APP_NAME}-${VERSION}.dmg"
STAGE="build/dmg-stage"

./build.sh

echo "▸ 准备 DMG 内容…"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "build/$APP_NAME.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "build/$DMG_NAME"
hdiutil create \
    -volname "灵动岛" \
    -srcfolder "$STAGE" \
    -fs HFS+ \
    -format UDZO \
    -ov \
    "build/$DMG_NAME" >/dev/null

rm -rf "$STAGE"

echo "✅ DMG 已生成：build/$DMG_NAME"
echo "   双击打开后，把「灵动岛」拖进 Applications 即可。"
