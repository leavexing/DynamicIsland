#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="DynamicIsland"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
LOG="$BUILD_DIR/build.log"

if ! command -v swiftc >/dev/null 2>&1; then
    echo "✗ 没有找到 swiftc。请先安装 Xcode 或命令行工具：xcode-select --install"
    exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$BUILD_DIR"

echo "▸ 编译 Swift 源码…"
ARCH="$(uname -m)"
if ! swiftc \
    -O \
    -swift-version 5 \
    -target "${ARCH}-apple-macosx12.0" \
    -framework AppKit \
    -framework QuartzCore \
    -framework CoreAudio \
    -framework AudioToolbox \
    -framework Accelerate \
    -framework ImageIO \
    Sources/*.swift \
    -o "$APP_DIR/Contents/MacOS/$APP_NAME" >"$LOG" 2>&1; then
    echo "✗ 编译失败，错误如下（完整日志在 ${LOG}）："
    echo "------------------------------------------------------------"
    tail -n 60 "$LOG"
    echo "------------------------------------------------------------"
    exit 1
fi

cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"

if [ ! -f Resources/AppIcon.icns ] && [ -f Resources/icon-1024.png ]; then
    echo "▸ 生成应用图标…"
    ICONSET="$BUILD_DIR/AppIcon.iconset"
    rm -rf "$ICONSET"
    mkdir -p "$ICONSET"
    SRC="Resources/icon-1024.png"
    sips -z 16 16     "$SRC" --out "$ICONSET/icon_16x16.png"      >/dev/null
    sips -z 32 32     "$SRC" --out "$ICONSET/icon_16x16@2x.png"   >/dev/null
    sips -z 32 32     "$SRC" --out "$ICONSET/icon_32x32.png"      >/dev/null
    sips -z 64 64     "$SRC" --out "$ICONSET/icon_32x32@2x.png"   >/dev/null
    sips -z 128 128   "$SRC" --out "$ICONSET/icon_128x128.png"    >/dev/null
    sips -z 256 256   "$SRC" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
    sips -z 256 256   "$SRC" --out "$ICONSET/icon_256x256.png"    >/dev/null
    sips -z 512 512   "$SRC" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
    sips -z 512 512   "$SRC" --out "$ICONSET/icon_512x512.png"    >/dev/null
    cp "$SRC" "$ICONSET/icon_512x512@2x.png"
    iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
fi

if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

./build-adapter.sh "$APP_DIR"
codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist 2>/dev/null || echo "?")"
echo "✅ 构建完成：${APP_DIR}（版本 ${VERSION}）"

if [ "${1:-}" = "--install" ]; then
    echo "▸ 安装到 /Applications…"
    pkill -x "$APP_NAME" >/dev/null 2>&1 || true
    pkill -f "Contents/MacOS/$APP_NAME" >/dev/null 2>&1 || true
    sleep 0.6
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP_DIR" "/Applications/$APP_NAME.app"

    INSTALLED="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "/Applications/$APP_NAME.app/Contents/Info.plist" 2>/dev/null || echo "?")"
    if [ "$INSTALLED" != "$VERSION" ]; then
        echo "✗ 安装后的版本是 ${INSTALLED}，和刚构建的 ${VERSION} 不一致，请检查 /Applications 权限。"
        exit 1
    fi

    open "/Applications/$APP_NAME.app"
    echo "✅ 已安装并启动，版本 ${INSTALLED}"
fi
