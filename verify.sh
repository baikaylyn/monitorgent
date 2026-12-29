#!/bin/bash
# MonitorGent 回归验收：一条命令判生死
#
#   ./verify.sh            用现有 build/MonitorGent 跑验收
#   ./verify.sh --build    先 ./build.sh 再验收
#
# 退出码：0 全绿；1 有失败项；2 缺少二进制。
# 金标说明见 tests/golden/README.md。
set -uo pipefail
cd "$(dirname "$0")"

BIN="build/MonitorGent"
GOLDEN="tests/golden"
OUT="tests/out"
FAIL=0

if [ "${1:-}" = "--build" ]; then
    echo "== 先构建 =="
    ./build.sh || exit 2
fi

if [ ! -x "$BIN" ]; then
    echo "缺少 $BIN，先运行 ./build.sh"
    exit 2
fi
mkdir -p "$OUT"

has_arch() {
    case " $1 " in
        *" $2 "*) return 0 ;;
        *) return 1 ;;
    esac
}

echo "⓪ 通用二进制 / 版本单一来源 / schema / 清单一致"
for target in "build/MonitorGent" "MonitorGent.app/Contents/MacOS/MonitorGent" "MonitorGent.app/Contents/Resources/MGFanHelper"; do
    if [ ! -f "$target" ]; then
        echo "   ✗ 缺少 $target"
        FAIL=1
        continue
    fi
    ARCHS="$(lipo -archs "$target" 2>/dev/null || true)"
    if has_arch "$ARCHS" arm64 && has_arch "$ARCHS" x86_64; then
        echo "   $target: $ARCHS"
    else
        echo "   ✗ $target 不是通用二进制（当前: ${ARCHS:-未知}，需要 arm64 + x86_64）"
        FAIL=1
    fi
done
APP_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' MonitorGent.app/Contents/Info.plist 2>/dev/null || true)"
APP_BLD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' MonitorGent.app/Contents/Info.plist 2>/dev/null || true)"
SRC_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist 2>/dev/null || true)"
SRC_BLD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist 2>/dev/null || true)"
if [ "$APP_VER" = "$SRC_VER" ] && [ "$APP_BLD" = "$SRC_BLD" ]; then
    echo "   App 内 Info.plist: $APP_VER (build $APP_BLD)"
else
    echo "   ✗ App 内 Info.plist 与 Resources/Info.plist 不一致（先重新构建）"
    FAIL=1
fi

VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist 2>/dev/null || true)"
BLD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist 2>/dev/null || true)"
if [ -z "$VER" ] || [ -z "$BLD" ]; then
    echo "   ✗ Info.plist 缺少 CFBundleShortVersionString / CFBundleVersion"
    FAIL=1
else
    if grep -Fq "version-${VER}-blue" README.md; then echo "   README 徽章: $VER"; else echo "   ✗ README 徽章版本与 Info.plist 不一致（应为 $VER）"; FAIL=1; fi
    if grep -Fq "当前版本 **${VER}（build ${BLD}）**" README.md; then echo "   README 当前版本: $VER (build $BLD)"; else echo "   ✗ README「当前版本」与 Info.plist 不一致（应为 $VER build $BLD）"; FAIL=1; fi
    if grep -q "^## ${VER} " CHANGELOG.md; then echo "   CHANGELOG 顶部: $VER"; else echo "   ✗ CHANGELOG 顶部缺少 ## ${VER} 条目"; FAIL=1; fi
    if grep -Eq "\"version\"[[:space:]]*:[[:space:]]*\"${VER}\"" updates/latest.json &&
       grep -Eq "\"tag\"[[:space:]]*:[[:space:]]*\"v${VER}\"" updates/latest.json &&
       grep -Eq "\"build\"[[:space:]]*:[[:space:]]*${BLD}([^0-9]|$)" updates/latest.json &&
       grep -Eq "\"dmg\"[[:space:]]*:[[:space:]]*\"MonitorGent-${VER}\.dmg\"" updates/latest.json; then
        echo "   updates/latest.json: $VER (build $BLD)"
    else
        echo "   ✗ updates/latest.json 的 version/tag/build/dmg 与 Info.plist 不一致"
        FAIL=1
    fi
    DMG="build/MonitorGent-${VER}.dmg"
    if [ -f "$DMG" ]; then
        GOT_SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"
        EXP_SHA="$(sed -n 's/.*"sha256"[[:space:]]*:[[:space:]]*"\([0-9a-f][0-9a-f]*\)".*/\1/p' updates/latest.json | head -1)"
        GOT_SIZE="$(stat -f%z "$DMG" 2>/dev/null || wc -c < "$DMG" | tr -d ' ')"
        EXP_SIZE="$(sed -n 's/.*"size"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' updates/latest.json | head -1)"
        if [ "$GOT_SHA" = "$EXP_SHA" ]; then echo "   DMG sha256 与 latest.json 一致"; else echo "   ✗ $DMG sha256 与 latest.json 不一致"; FAIL=1; fi
        if [ "$GOT_SIZE" = "$EXP_SIZE" ]; then echo "   DMG size 与 latest.json 一致"; else echo "   ✗ $DMG size 与 latest.json 不一致（$GOT_SIZE vs $EXP_SIZE）"; FAIL=1; fi
    fi
fi

SCHEMA_SRC="$(sed -n 's/^static const NSInteger kMGHistorySchemaVersion = \([0-9][0-9]*\);$/\1/p' src/MGHistory.m | head -1)"
SCHEMA_PLIST="$(/usr/libexec/PlistBuddy -c 'Print :MGHistorySchemaVersion' Resources/Info.plist 2>/dev/null || true)"
if [ -n "$SCHEMA_SRC" ] && [ "$SCHEMA_SRC" = "$SCHEMA_PLIST" ]; then
    echo "   历史库 schema 版本: $SCHEMA_SRC"
else
    echo "   ✗ 历史库 schema 版本不一致（源码: ${SCHEMA_SRC:-缺失}，Info.plist: ${SCHEMA_PLIST:-缺失}）"
    FAIL=1
fi

echo "① 自检冒烟（--selftest）"
if "$BIN" --selftest >"$OUT/selftest.txt" 2>&1; then
    echo "   exit=0"
else
    echo "   ✗ 自检退出码非 0"
    FAIL=1
fi
for sec in "功率" "温度 °C" "CPU" "内存" "电池" "网络 / 磁盘" "系统 / 存储" "进程 Top 5（内存）"; do
    if ! grep -q "\[$sec\]" "$OUT/selftest.txt"; then
        echo "   ✗ 自检输出缺少 [$sec] 段"
        FAIL=1
    fi
done
if grep -qE "失败|错误|ERROR|Error" "$OUT/selftest.txt"; then
    echo "   ✗ 自检输出含错误字样"
    FAIL=1
fi

echo "② 金标比对（全部页面 × 深浅，固定 fixture 渲染）"
for page in 0 1 2 3 4 5 7 8; do
    if "$BIN" --render-fixture "$OUT/panel-$page-dark.png" "$page" >/dev/null 2>&1 &&
       "$BIN" --render-fixture-light "$OUT/panel-$page-light.png" "$page" >/dev/null 2>&1; then
        for mode in dark light; do
            if cmp -s "$GOLDEN/panel-$page-$mode.png" "$OUT/panel-$page-$mode.png"; then
                echo "   第 $page 页 $mode OK"
            else
                echo "   ✗ 第 $page 页 $mode 与金标不一致（新图: $OUT/panel-$page-$mode.png）"
                FAIL=1
            fi
        done
    else
        echo "   ✗ 第 $page 页渲染失败"
        FAIL=1
    fi
done

echo "③ 历史 / 降频 / 告警模块自检（--history-selftest）"
if "$BIN" --history-selftest >"$OUT/history-selftest.txt" 2>&1; then
    echo "   exit=0"
else
    echo "   ✗ 模块自检失败"
    cat "$OUT/history-selftest.txt"
    FAIL=1
fi
if grep -q "✗" "$OUT/history-selftest.txt"; then
    echo "   ✗ 模块自检输出含失败标记"
    FAIL=1
fi

echo "④ 签名"
if codesign --verify --deep --strict MonitorGent.app 2>/dev/null; then
    echo "   PASS"
else
    echo "   ✗ codesign 校验失败"
    FAIL=1
fi

echo
if [ "$FAIL" -eq 0 ]; then
    echo "== 全部通过 =="
else
    echo "== 存在失败项，先别继续改代码 =="
fi
exit "$FAIL"
