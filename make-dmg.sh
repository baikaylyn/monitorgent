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

# 未做 Apple 公证，首次打开会被 Gatekeeper 拦，说明随包分发
cat > "$STAGE/安装说明.txt" <<EOF
MonitorGent ${VERSION}

安装
1. 把 MonitorGent.app 拖进 Applications 文件夹
2. 首次打开：在「应用程序」里右键 MonitorGent.app → 打开 → 再点「打开」
   直接双击会被提示「无法验证开发者」，这是本包未做 Apple 公证的正常现象

如果右键「打开」仍然打不开，在终端执行一次：
   xattr -dr com.apple.quarantine /Applications/MonitorGent.app

说明
- 本包为本机自签证书签名，系统只会在第一次打开时拦一次
- 应用只读本机传感器与系统计数器；公网 IP 显示会访问 ipinfo.io 查询出口 IP，不上传本机数据
- Wi-Fi 名称（SSID）只在本机读取；若系统弹出定位授权，可拒绝，面板会显示「—」

卸载
- 退出应用（菜单栏图标 → 退出）后，把 MonitorGent.app 拖进废纸篓
EOF

DMG="build/MonitorGent-${VERSION}.dmg"
echo "==> 打包 DMG"
rm -f "$DMG" 2>/dev/null || true
hdiutil create -volname "MonitorGent" \
               -srcfolder "$STAGE" \
               -ov -format UDZO \
               "$DMG" >/dev/null

echo "==> 完成: $(pwd)/$DMG ($(du -h "$DMG" | awk '{print $1}'))"
