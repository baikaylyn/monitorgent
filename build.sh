#!/bin/bash
# 一键构建 MonitorGent.app
#
#   ./build.sh              编译 + 组装 bundle
#   ./build.sh --selftest   编译后直接跑命令行自检（不开窗口）
set -euo pipefail
cd "$(dirname "$0")"

APP="MonitorGent.app"
SDK="$(xcrun --show-sdk-path)"
# 下面这个证书名是作者本机的自签证书；你的机器上没有它时会自动回退 ad-hoc。
# 想用固定身份：export MONSIGN_ID="你自己的证书名"
SIGN_ID="${MONSIGN_ID:-AgentDeck Local Signing}"

echo "== 清理 =="
# 原地覆盖，不 rm -rf 整个 bundle：安全删除机制会把删掉的 app 挪进废纸篓留残影
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build

echo "== 编译 =="
# 主程序：排除特权组件的 main（MGFanHelperMain.m 单独编译）
MAIN_SRC="$(ls src/*.m | grep -v 'MGFanHelperMain.m')"
clang -fobjc-arc -O2 -Wall \
      -arch arm64 -arch x86_64 \
      -Wno-deprecated-declarations \
      -mmacosx-version-min=13.0 \
      -isysroot "$SDK" \
      -framework Cocoa \
      -framework IOKit \
      -framework CoreFoundation \
      -framework QuartzCore \
      -framework ServiceManagement \
      -framework CoreWLAN \
      -framework IOBluetooth \
      -framework CoreBluetooth \
      -framework UserNotifications \
      -lsqlite3 \
      $MAIN_SRC \
      -o build/MonitorGent
echo "   build/MonitorGent"

# 特权组件：root LaunchDaemon，只做写 SMC（F*Md / F*Tg）与交还系统
clang -fobjc-arc -O2 -Wall \
      -arch arm64 -arch x86_64 \
      -Wno-deprecated-declarations \
      -mmacosx-version-min=13.0 \
      -isysroot "$SDK" \
      -framework Foundation \
      -framework IOKit \
      src/MGFanHelperMain.m src/MGSMC.m \
      -o build/MGFanHelper
echo "   build/MGFanHelper"

echo "== 组装 bundle =="
cp build/MonitorGent "$APP/Contents/MacOS/MonitorGent"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [ ! -f Resources/AppIcon.icns ]; then
    echo "   ✗ 缺少 Resources/AppIcon.icns（已入库的定稿图标，不再依赖 Python 现场生成）" >&2
    exit 1
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

chmod +x "$APP/Contents/MacOS/MonitorGent"
cp build/MGFanHelper "$APP/Contents/Resources/MGFanHelper"
chmod +x "$APP/Contents/Resources/MGFanHelper"

echo "== 签名 =="
if security find-identity -v -p codesigning 2>/dev/null | grep -qF "$SIGN_ID"; then
    codesign --force --deep --sign "$SIGN_ID" "$APP"
    echo "   身份: ${SIGN_ID}"
else
    codesign --force --deep --sign - "$APP" 2>/dev/null || echo "   (ad-hoc 签名跳过)"
    echo "   ad-hoc 签名（本机自用足够；分发需要开发者证书 + 公证）"
fi

echo "== 完成: $(pwd)/$APP =="

if [ "${1:-}" = "--selftest" ]; then
    echo
    echo "== 自检 =="
    ./build/MonitorGent --selftest
fi
