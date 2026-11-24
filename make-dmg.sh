#!/bin/bash
# 生成 MonitorGent 的拖拽安装 DMG。
#
#   ./make-dmg.sh            先构建再打包
#   ./make-dmg.sh --no-build 用现有的 MonitorGent.app 打包
#
# 产物：build/MonitorGent-<版本>.dmg
set -euo pipefail
cd "$(dirname "$0")"

APP="MonitorGent.app"
if [ "${1:-}" != "--no-build" ]; then
    ./build.sh
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
mkdir -p build

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/monitorgent-dmg.XXXXXX")"
trap 'rm -rf "$STAGE" 2>/dev/null || true' EXIT

echo "==> 准备安装目录"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

DMG="build/MonitorGent-${VERSION}.dmg"
echo "==> 打包 DMG"
rm -f "$DMG" 2>/dev/null || true
hdiutil create -volname "MonitorGent" \
               -srcfolder "$STAGE" \
               -ov -format UDZO \
               "$DMG" >/dev/null

echo "==> 完成: $(pwd)/$DMG ($(du -h "$DMG" | awk '{print $1}'))"
