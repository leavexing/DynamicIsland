#!/bin/bash
# 由公开源码构建独立的 MediaRemoteAdapter，不需要额外安装软件。
set -euo pipefail
app="$1"
vendor=Vendor/mediaremote-adapter
framework="$app/Contents/Frameworks/MediaRemoteAdapter.framework"
version="$framework/Versions/A"
mkdir -p "$version/Resources" "$app/Contents/Resources"
cp "$vendor/bin/mediaremote-adapter.pl" "$app/Contents/Resources/"
cp "$vendor/LICENSE" "$app/Contents/Resources/MediaRemoteAdapter-LICENSE.txt"
cp "$vendor/NOTICE.md" "$app/Contents/Resources/MediaRemoteAdapter-NOTICE.md"
cat > "$version/Resources/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.vandenbe.MediaRemoteAdapter</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleName</key><string>MediaRemoteAdapter</string>
<key>CFBundleExecutable</key><string>MediaRemoteAdapter</string>
<key>CFBundleVersion</key><string>0.1.0</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
</dict></plist>
PLIST
xcrun clang -Os -fobjc-arc -dynamiclib -mmacosx-version-min=12.0 -arch x86_64 -arch arm64 \
  -install_name @rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter \
  -I"$vendor/include" -I"$vendor/src" -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
  "$vendor"/src/{adapter,private,utility}/*.m -o "$version/MediaRemoteAdapter"
ln -sfn A "$framework/Versions/Current"
ln -sfn Versions/Current/MediaRemoteAdapter "$framework/MediaRemoteAdapter"
ln -sfn Versions/Current/Resources "$framework/Resources"
codesign --force --sign - "$framework"
