#!/bin/zsh
# build-renderer.sh —— 生成导览片素材用的「高倍率离屏渲染器」（不改仓库）
#   从 MonitorGent 的某个提交导出干净快照 → 打补丁 → 编译成 /tmp/mg-render/MonitorGent.app
# 用法：./tools/build-renderer.sh [提交，默认 HEAD]
set -e
cd "$(dirname "$0")/.."
REPO=$(cd .. && pwd)
REV=${1:-HEAD}
SNAP=/tmp/mg-head
OUT=/tmp/mg-render

rm -rf "$SNAP" "$OUT"
mkdir -p "$SNAP" "$OUT/MonitorGent.app/Contents/MacOS" "$OUT/MonitorGent.app/Contents/Resources"
git -C "$REPO" archive "$REV" | tar -x -C "$SNAP"
python3 tools/patch_renderer.py "$SNAP/src"

cp "$SNAP/Resources/AppIcon.icns" "$OUT/MonitorGent.app/Contents/Resources/"
cp "$SNAP/Resources/Info.plist" "$OUT/MonitorGent.app/Contents/"

SDK="$(xcrun --show-sdk-path)"
clang -fobjc-arc -O2 -Wno-deprecated-declarations -mmacosx-version-min=13.0 -isysroot "$SDK" \
  -I "$SNAP/src" \
  -framework Cocoa -framework IOKit -framework CoreFoundation -framework QuartzCore \
  -framework ServiceManagement -framework CoreWLAN -framework UserNotifications -lsqlite3 \
  "$SNAP"/src/*.m -o "$OUT/MonitorGent.app/Contents/MacOS/MonitorGent"

echo "渲染器就绪：$OUT/MonitorGent.app/Contents/MacOS/MonitorGent （快照 $REV）"
/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$OUT/MonitorGent.app/Contents/Info.plist"
