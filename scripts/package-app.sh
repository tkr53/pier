#!/bin/bash
# dist/Pier.app を組み立てる。CLI(pier) を同梱し、MCP の登録先をアプリ内の固定パスにできるようにする。
set -euo pipefail

VERSION="${PIER_VERSION:-0.1.0}"
BUILD_NUMBER="${PIER_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Pier.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cd "$ROOT"
swift build -c release --product PierApp
swift build -c release --product pier
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/PierApp" "$APP/Contents/MacOS/Pier"
cp "$BIN/pier" "$APP/Contents/Helpers/pier"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Packaging/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" > /dev/null

swift scripts/make-icon.swift "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

# 配布用の署名は持たないためアドホック署名。内側（Helpers）から先に署名しないと外側の封印が壊れる
codesign --force --sign - --timestamp=none "$APP/Contents/Helpers/pier"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP"

echo "$APP"
