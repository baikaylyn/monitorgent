#!/bin/zsh
# render-assets.sh —— 重新生成导览片全部素材（面板 / 状态 / 菜单栏 / 弹窗 / manifest）
#   前提：先跑 ./tools/build-renderer.sh 生成 /tmp/mg-render/MonitorGent.app
#   用法：./tools/render-assets.sh
# 产物：assets/panels/p0..p5.png、assets/states/*.png、assets/cards/*.json、
#       assets/menu/status_b*_ring*.png（8x）、assets/menu/toast_dark_3x.png（3x）、assets/manifest.js
# 全部由 App 自己的绘制代码离屏渲染，数据走固定 fixture（基准日 2026-12-09 23:00），不编造界面。
set -e
cd "$(dirname "$0")/.."
TOUR=$(pwd)
BIN=/tmp/mg-render/MonitorGent.app/Contents/MacOS/MonitorGent
[ -x "$BIN" ] || { echo "缺渲染器，请先跑 ./tools/build-renderer.sh"; exit 1; }

mkdir -p assets/panels assets/states assets/menu assets/cards
export MG_RENDER_SCALE=3

echo "== 面板 6 页（3x）+ 卡片矩形 =="
for p in 0 1 2 3 4 5; do
  MG_DUMP_CARDS="assets/cards/p$p.json" "$BIN" --render-fixture "assets/panels/p$p.png" $p >/dev/null 2>&1
  echo "  p$p"
done

S=assets/states; C=assets/cards
r(){ # r <名字> <页> <环境变量...>
  local name=$1; shift; local page=$1; shift
  env "$@" MG_DUMP_CARDS="$C/${name}.json" "$BIN" --render-fixture "$S/${name}.png" $page >/dev/null 2>&1
  echo "  $name"
}

echo "== 历史页状态 =="
r p5_range0 5 MG_RENDER_RANGE=0
r p5_range1 5 MG_RENDER_RANGE=1
r p5_range2 5 MG_RENDER_RANGE=2
r p5_cmp_off 5 MG_RENDER_RANGE=2 MG_RENDER_COMPARE=0
r p5_procwatch 5 MG_RENDER_PROCWATCH=WorkGent,82,3.4,4,2,6.8
for i in 0 1 2 3 4 5; do r p5_hover_chart$i 5 MG_RENDER_HOVER=$i; done
for i in 0 2 4; do r p5_heat$i 5 MG_RENDER_HEAT=$i; done

echo "== 各页卡片悬停展开 =="
for k in ov.power ov.temp ov.cpu ov.gpu ov.cpu.procs; do r "p0_hover_$k" 0 MG_HOVER_CARD=$k; done
for k in mem.main mem.procs; do r "p1_hover_$k" 1 MG_HOVER_CARD=$k; done
for k in bat.rings bat.power bat.cap bat.elec bat.adapter; do r "p2_hover_$k" 2 MG_HOVER_CARD=$k; done
for k in io.net io.disk io.storage; do r "p3_hover_$k" 3 MG_HOVER_CARD=$k; done
for k in sen.temp sen.each; do r "p4_hover_$k" 4 MG_HOVER_CARD=$k; done

echo "== 玻璃材质 =="
r p0_glass 0 MG_RENDER_GLASS=1

echo "== 页签自定义（0.22.0）：关掉「电池」页后的五页签 =="
r p0_5tabs 0 MG_FIXTURE_HIDDEN=2

echo "== 菜单栏单项（8x）与异常弹窗（3x）=="
M=assets/menu
for b in 0 1 2; do
  for rg in 0 1; do "$BIN" --render-status-one "$M/status_b${b}_ring${rg}.png" 8 1 $b $rg >/dev/null 2>&1; done
done
MG_RENDER_SCALE=3 "$BIN" --render-toast "$M/toast_dark_3x.png" >/dev/null 2>&1

echo "== 1x 原始对照图（不进成片，留档）=="
"$BIN" --render-status "$M/status_pill.png" >/dev/null 2>&1
"$BIN" --render-status "$M/status_ring.png" ring >/dev/null 2>&1
"$BIN" --render-toast "$M/toast_dark.png" >/dev/null 2>&1
"$BIN" --render-icons "$M/icons_pill.png" >/dev/null 2>&1

echo "== manifest.js =="
python3 - <<'PY'
import json, glob, os
from PIL import Image
ROOT = os.getcwd()
A = {}
for jf in sorted(glob.glob(f'{ROOT}/assets/cards/*.json')):
    name = os.path.basename(jf)[:-5]
    d = json.load(open(jf))
    src = f'assets/panels/{name}.png' if os.path.exists(f'{ROOT}/assets/panels/{name}.png') else f'assets/states/{name}.png'
    A[name] = {'src': src, 'w': d['w'], 'h': d['h'], 'cards': d['cards']}
for f in sorted(glob.glob(f'{ROOT}/assets/menu/status_b*.png')):
    name = os.path.basename(f)[:-4]
    im = Image.open(f)
    A[name] = {'src': f'assets/menu/{name}.png', 'w': im.width / 8, 'h': im.height / 8, 'cards': {}}
im = Image.open(f'{ROOT}/assets/menu/toast_dark_3x.png')
A['toast'] = {'src': 'assets/menu/toast_dark_3x.png', 'w': im.width / 3, 'h': im.height / 3, 'cards': {}}
open(f'{ROOT}/assets/manifest.js', 'w', encoding='utf-8').write(
    'window.ASSETS=' + json.dumps(A, ensure_ascii=False, indent=1) + ';\n')
print('  assets:', len(A))
PY

echo "完成：$TOUR/assets  （重出成片跑 ./build-tour.sh）"
