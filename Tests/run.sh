#!/bin/bash
# 本地合成数据测试。不会向实际播放器发送指令。中间文件仅写入临时目录。
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
inputs=()
for path in Sources/*.swift; do
    name="$(basename "$path" .swift)"
    case "$name" in
        main) continue ;;
        IslandController|NowPlayingService|AudioSpectrumTap)
            cat "$path" "Tests/$name.inc" > "$temp/$name.swift"
            inputs+=("$temp/$name.swift") ;;
        *) inputs+=("$path") ;;
    esac
done
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx12.0" "${inputs[@]}" Tests/*.swift -o "$temp/playback-checks"
"$temp/playback-checks"
