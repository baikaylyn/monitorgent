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

echo "② 金标比对（六页 × 深浅，固定 fixture 渲染）"
for page in 0 1 2 3 4 5; do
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
