#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MonitorGent 功能导览配乐（235.5 s）：A 小调明亮和声垫 + 稀疏拨弦 + 章节钟声。

纯 numpy 合成，44.1 kHz 16 bit 立体声。和弦切换对齐章节边界：
  4.5 菜单栏 / 29.5 概览 / 86.0 内存 / 106.5 电池 / 133.0 I/O / 147.5 传感器 /
  161.5 历史 / 215.5 后台异常 / 229.0 结尾

改分镜（增删镜头 / 改时长）后必须同步本文件的 DUR / CHORDS / TRANS，
脚本启动时会解析 index-tour.html 校验，不一致直接报错，避免配乐与画面错位。
"""
import math, os, re, wave
import numpy as np


SR = 44100
DUR = 235.5
N = int(SR * DUR)
t = np.arange(N) / SR

NAMES = {"C":0,"C#":1,"D":2,"D#":3,"E":4,"F":5,"F#":6,"G":7,"G#":8,"A":9,"A#":10,"B":11}

def note(name):
    n = name[:-1]; octv = int(name[-1])
    midi = 12 * (octv + 1) + NAMES[n]
    return 440.0 * 2 ** ((midi - 69) / 12)

CHORDS = [
    (0.0,   ["A2","A3","C4","E4","G4","B4"], 0.00),
    (4.5,   ["F2","F3","A3","C4","E4","G4"], 0.06),
    (13.0,  ["C2","C3","G3","C4","E4","G4"], 0.05),
    (21.5,  ["G2","G3","B3","D4","G4","A4"], 0.07),
    (29.5,  ["A2","A3","C4","E4","G4","B4"], 0.04),
    (37.5,  ["A2","A3","C4","E4","A4","C5"], 0.05),
    (45.0,  ["F2","F3","A3","C4","E4","A4"], 0.06),
    (53.5,  ["C2","C3","G3","C4","E4","G4"], 0.05),
    (62.0,  ["G2","G3","B3","D4","G4","B4"], 0.07),
    (70.5,  ["A2","A3","C4","E4","G4","B4"], 0.04),
    (78.5,  ["F2","F3","A3","C4","E4","G4"], 0.06),
    (86.0,  ["C2","C3","G3","C4","E4","G4"], 0.05),
    (96.0,  ["G2","G3","B3","D4","G4","A4"], 0.07),
    (106.5, ["A2","A3","C4","E4","G4","B4"], 0.04),
    (115.5, ["F2","F3","A3","C4","E4","G4"], 0.06),
    (124.0, ["C2","C3","G3","C4","E4","G4"], 0.05),
    (133.0, ["G2","G3","B3","D4","G4","B4"], 0.07),
    (140.5, ["A2","A3","C4","E4","G4","B4"], 0.04),
    (147.5, ["F2","F3","A3","C4","E4","G4"], 0.06),
    (154.5, ["C2","C3","G3","C4","E4","G4"], 0.05),
    (161.5, ["G2","G3","B3","D4","G4","A4"], 0.07),
    (169.5, ["A2","A3","C4","E4","G4","B4"], 0.04),
    (178.5, ["F2","F3","A3","C4","E4","G4"], 0.06),
    (186.5, ["C2","C3","G3","C4","E4","G4"], 0.05),
    (194.5, ["G2","G3","B3","D4","G4","B4"], 0.07),
    (202.5, ["A2","A3","C4","E4","G4","B4"], 0.04),
    (209.0, ["F2","F3","A3","C4","E4","G4"], 0.06),
    (215.5, ["C2","C3","G3","C4","E4","G4"], 0.05),
    (222.5, ["G2","G3","B3","D4","G4","A4"], 0.07),
    (229.0, ["A2","A3","C4","E4","A4","C5"], 0.02),
]
XFADE = 2.6
TRANS = [4.5, 29.5, 86.0, 106.5, 133.0, 147.5, 161.5, 215.5, 229.0]

# ---------- 与分镜对齐校验 ----------
def _timeline():
    """从 index-tour.html 解析总时长与章节起点（含结尾卡）。"""
    here = os.path.dirname(os.path.abspath(__file__))
    src = open(os.path.join(here, "index-tour.html"), encoding="utf-8").read()
    i = src.find("const S=[];"); j = src.find("window.__duration")
    body = src[i:j]
    t = 0.0; starts = []; seen = set(); end_t = None
    for sid, rest in re.findall(r"add\(\{id:'([^']+)'(.*?)\}\);", body, re.S):
        d = float(re.search(r"dur:([\d.]+)", rest).group(1))
        m = re.search(r"chap:'([^']*)'", rest)
        if m and m.group(1) not in seen:
            seen.add(m.group(1)); starts.append(t)
        if sid == "end":
            end_t = t
        t += d
    if end_t is not None:
        starts.append(end_t)
    return t, starts

_tl_dur, _tl_starts = _timeline()
if abs(_tl_dur - DUR) > 0.05:
    raise SystemExit(f"配乐时长 {DUR}s 与分镜 {_tl_dur}s 不一致：请同步 make_score.py 的 DUR / CHORDS / TRANS")
if [round(x, 2) for x in _tl_starts] != [round(x, 2) for x in TRANS]:
    raise SystemExit(f"章节边界不一致：分镜 {_tl_starts} vs 配乐 {TRANS}")

rng = np.random.default_rng(23)
L = np.zeros(N); R = np.zeros(N)

def chord_at(tt):
    cur = CHORDS[0]
    for c in CHORDS:
        if c[0] <= tt + 1e-6: cur = c
        else: break
    return cur

# ---------- 和声垫 ----------
for ci, (start, notes, amp) in enumerate(CHORDS):
    nxt = CHORDS[ci + 1][0] if ci + 1 < len(CHORDS) else None
    a = np.clip((t - (start - XFADE * 0.5)) / XFADE, 0, 1)
    b = np.ones(N) if nxt is None else 1 - np.clip((t - (nxt - XFADE * 0.5)) / XFADE, 0, 1)
    env = a * b
    if not env.any():
        continue
    for ni, nm in enumerate(notes):
        f = note(nm)
        base = 0.17 if f < 90 else (0.12 if f < 175 else 0.07)
        wob = 0.86 + 0.14 * np.sin(2 * np.pi * 0.052 * t + ni * 2.1)
        v = (np.sin(2 * np.pi * f * t)
             + 0.30 * np.sin(2 * np.pi * f * 2 * t + 0.7)
             + 0.10 * np.sin(2 * np.pi * f * 3 * t + 1.9))
        pan = 0.5 + 0.32 * math.sin(ni * 1.7 + ci * 0.6)
        sig = base * env * wob * v * (1 + amp)
        L += sig * (1 - pan)
        R += sig * pan

# ---------- 稀疏拨弦 ----------
step = 1.25
tt = 1.6
while tt < DUR - 3.0:
    notes = chord_at(tt)[1]
    nm = notes[int(rng.integers(2, len(notes)))]
    f = note(nm) * (2 if rng.random() < 0.35 else 1)
    amp = 0.030 if tt < 229 else 0.018
    dur = 1.6
    n = int(dur * SR)
    i0 = int(tt * SR)
    if i0 + n >= N: break
    lt = np.arange(n) / SR
    env = np.exp(-lt * 3.4) * np.clip(lt / 0.006, 0, 1)
    v = (np.sin(2 * np.pi * f * lt)
         + 0.42 * np.sin(2 * np.pi * f * 2 * lt) * np.exp(-lt * 6)
         + 0.18 * np.sin(2 * np.pi * f * 3 * lt) * np.exp(-lt * 9))
    pan = float(rng.uniform(0.25, 0.75))
    L[i0:i0+n] += amp * env * v * (1 - pan)
    R[i0:i0+n] += amp * env * v * pan
    tt += step * float(rng.uniform(0.85, 1.2))

# ---------- 章节钟声 ----------
for tt in TRANS:
    f = note("E5")
    dur = 2.6
    n = int(dur * SR)
    i0 = max(0, int((tt - 0.05) * SR))
    if i0 + n >= N: n = N - i0
    lt = np.arange(n) / SR
    env = np.exp(-lt * 2.1) * np.clip(lt / 0.004, 0, 1)
    v = (np.sin(2 * np.pi * f * lt)
         + 0.55 * np.sin(2 * np.pi * f * 2.76 * lt) * np.exp(-lt * 3.2)
         + 0.28 * np.sin(2 * np.pi * f * 5.40 * lt) * np.exp(-lt * 5.5))
    amp = 0.085
    L[i0:i0+n] += amp * env * v * 0.55
    R[i0:i0+n] += amp * env * v * 0.45

# ---------- 母带 ----------
fade = np.clip(t / 1.6, 0, 1) * np.clip((DUR - t) / 3.4, 0, 1)
L *= fade; R *= fade
peak = max(np.abs(L).max(), np.abs(R).max())
gain = 0.70 / peak
L *= gain; R *= gain

with wave.open("score.wav", "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR)
    buf = np.empty(N * 2, dtype=np.int16)
    buf[0::2] = np.clip(L * 32767, -32768, 32767).astype(np.int16)
    buf[1::2] = np.clip(R * 32767, -32768, 32767).astype(np.int16)
    w.writeframes(buf.tobytes())

print(f"score.wav  {DUR:.1f}s  peak {peak:.3f} -> gain {gain:.2f}")
