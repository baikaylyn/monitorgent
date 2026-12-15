#!/bin/zsh
# build-tour.sh —— 出 MonitorGent 功能导览片（227.5 s / 1080p60 + 720p30）
#   1) 配乐  2) 无头 Edge 逐帧抓图  3) H.264 编码  4) 混音  5) 720p 分享版
# 依赖：macOS 自带 clang / AVFoundation、Node 22、Microsoft Edge、python3 + numpy。无 ffmpeg。
set -e
cd "$(dirname "$0")"

FPS=${FPS:-60}
BITRATE=${BITRATE:-12000000}
PORT=${PORT:-9711}

echo "== 0/5 编译工具 =="
[ -x ./encode ] || clang -fobjc-arc -O2 -framework Foundation -framework AppKit \
  -framework AVFoundation -framework CoreMedia -framework CoreVideo -o encode encode.m
[ -x ./mux ] || clang -fobjc-arc -O2 -framework Foundation -framework AppKit \
  -framework AVFoundation -framework CoreMedia -o mux mux.m
[ -x ./sheet ] || clang -fobjc-arc -O2 -framework Foundation -framework AppKit \
  -framework AVFoundation -framework CoreMedia -o sheet sheet.m

echo "== 1/5 配乐 =="
[ -f score.wav ] || python3 make_score.py

echo "== 2/5 抓帧 ($FPS fps) =="
rm -rf /tmp/mg-tour-frames
node capture.mjs --page index-tour.html --port "$PORT" --all --fps "$FPS" --out /tmp/mg-tour-frames

echo "== 3/5 编码 =="
./encode /tmp/mg-tour-frames "$FPS" /tmp/mg-tour-silent.mp4 1920 1080 "$BITRATE"

echo "== 4/5 混音 =="
./mux /tmp/mg-tour-silent.mp4 score.wav MonitorGent-tour-1080p.mp4

echo "== 5/5 720p30 分享版 =="
rm -rf /tmp/mg-tour-720 && mkdir -p /tmp/mg-tour-720
i=0
for f in $(ls /tmp/mg-tour-frames/*.jpg | awk 'NR%2==1'); do
  ln -s "$f" "/tmp/mg-tour-720/$(printf 's%05d.jpg' $i)"; i=$((i+1))
done
./encode /tmp/mg-tour-720 30 /tmp/mg-tour-720-silent.mp4 1280 720 5000000
./mux /tmp/mg-tour-720-silent.mp4 score.wav MonitorGent-tour-720p30.mp4

echo "完成：$(pwd)/MonitorGent-tour-1080p.mp4"
