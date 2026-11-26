#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
MonitorGent 图标生成器

风格：深色 squircle 底板 + 一条青色脉冲线 + 末端橙色亮点。
对应面板里的「功率曲线 + 告警色」，16px 下仍能认出是一条波线。

用法：
    python3 tools/make-icon.py     # 生成 Resources/AppIcon.icns
"""

import math
import os
import shutil
import subprocess

from PIL import Image, ImageDraw

S = 1024          # 原始画布，最后缩到各档尺寸
SS = 4            # 超采样倍数（先大后缩，边缘更干净）

BG_TOP = (24, 33, 45)
BG_BOTTOM = (10, 14, 20)
PULSE = (79, 195, 217)
PULSE_DIM = (79, 195, 217, 70)
ACCENT = (247, 158, 51)
GRID = (255, 255, 255, 14)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICONSET = os.path.join(ROOT, "build", "AppIcon.iconset")
OUT = os.path.join(ROOT, "Resources", "AppIcon.icns")


BOX = (100, 100, 924, 924)   # Apple 标准网格：1024 画布、824 板面


def rounded_mask(size, radius, box=BOX):
    mask = Image.new("L", (size * SS, size * SS), 0)
    d = ImageDraw.Draw(mask)
    d.rounded_rectangle(
        (box[0] * SS, box[1] * SS, box[2] * SS - 1, box[3] * SS - 1),
        radius=radius * SS, fill=255,
    )
    return mask.resize((size, size), Image.LANCZOS)


def vertical_gradient(size, top, bottom):
    img = Image.new("RGB", (1, size))
    for y in range(size):
        k = y / max(size - 1, 1)
        img.putpixel(
            (0, y),
            (
                int(top[0] + (bottom[0] - top[0]) * k),
                int(top[1] + (bottom[1] - top[1]) * k),
                int(top[2] + (bottom[2] - top[2]) * k),
            ),
        )
    return img.resize((size, size), Image.BILINEAR)


def build():
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    # 底板
    bg = vertical_gradient(S, BG_TOP, BG_BOTTOM).convert("RGBA")
    canvas.paste(bg, (0, 0), rounded_mask(S, 185))

    layer = Image.new("RGBA", (S * SS, S * SS), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)

    # 淡网格：三条横线，暗示“仪表刻度”
    for gy in (0.34, 0.5, 0.66):
        y = S * SS * gy
        d.line(
            [(S * SS * 0.16, y), (S * SS * 0.84, y)],
            fill=GRID,
            width=int(S * SS * 0.006),
        )

    # 脉冲线：两段平缓 + 中间一个尖峰，读作“心电图/功率曲线”
    w, h = S * SS, S * SS
    pts = []
    x0, x1 = 0.17, 0.83
    steps = 220
    for i in range(steps + 1):
        t = i / steps
        x = w * (x0 + (x1 - x0) * t)
        # 基线轻微波动
        base = math.sin(t * math.pi * 2.6) * 0.022
        # 中部尖峰
        peak = 0.0
        if 0.34 < t < 0.56:
            u = (t - 0.45) / 0.11
            peak = 0.155 * math.exp(-(u * u) * 3.0)
        pts.append((x, h * (0.535 - base - peak)))

    # 先画一层柔光，再加实线
    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.line(pts, fill=PULSE_DIM, width=int(w * 0.042), joint="curve")
    layer = Image.alpha_composite(layer, glow)

    d = ImageDraw.Draw(layer)
    d.line(pts, fill=PULSE + (255,), width=int(w * 0.019), joint="curve")

    # 末端亮点
    ex, ey = pts[-1]
    r = w * 0.021
    d.ellipse((ex - r, ey - r, ex + r, ey + r), fill=ACCENT + (255,))

    layer = layer.resize((S, S), Image.LANCZOS)

    # 只保留 squircle 范围内的内容
    clipped = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    clipped.paste(layer, (0, 0), rounded_mask(S, 185))
    canvas = Image.alpha_composite(canvas, clipped)

    # 内描边，让底板在浅色 Finder 背景上也有边界
    stroke = Image.new("RGBA", (S * SS, S * SS), (0, 0, 0, 0))
    sd = ImageDraw.Draw(stroke)
    sd.rounded_rectangle(
        (BOX[0] * SS + int(w * 0.004), BOX[1] * SS + int(w * 0.004),
         BOX[2] * SS - int(w * 0.004), BOX[3] * SS - int(w * 0.004)),
        radius=int(185 * SS * 0.99),
        outline=(255, 255, 255, 26),
        width=int(w * 0.005),
    )
    canvas = Image.alpha_composite(canvas, stroke.resize((S, S), Image.LANCZOS))

    return canvas


def write_iconset(base):
    sizes = [
        (16, "icon_16x16.png"),
        (32, "icon_16x16@2x.png"),
        (32, "icon_32x32.png"),
        (64, "icon_32x32@2x.png"),
        (128, "icon_128x128.png"),
        (256, "icon_128x128@2x.png"),
        (256, "icon_256x256.png"),
        (512, "icon_256x256@2x.png"),
        (512, "icon_512x512.png"),
        (1024, "icon_512x512@2x.png"),
    ]
    if os.path.isdir(ICONSET):
        shutil.rmtree(ICONSET)
    os.makedirs(ICONSET)
    for px, name in sizes:
        base.resize((px, px), Image.LANCZOS).save(os.path.join(ICONSET, name))
    return ICONSET


def main():
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    iconset = write_iconset(build())
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", OUT], check=True)
    print("已生成 %s (%d 字节)" % (OUT, os.path.getsize(OUT)))


if __name__ == "__main__":
    main()
