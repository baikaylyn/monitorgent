#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MonitorGent 功能导览配乐（227.5 s）：A 小调明亮和声垫 + 稀疏拨弦 + 章节钟声。

纯 numpy 合成，44.1 kHz 16 bit 立体声。和弦切换对齐章节边界：
  4.5 菜单栏 / 29.5 概览 / 79.0 内存 / 99.5 电池 / 126.0 I/O / 140.5 传感器 /
  154.5 历史 / 207.5 后台异常 / 221.0 结尾
"""
import math, wave
import numpy as np

SR = 44100
DUR = 227.5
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
    (38.0,  ["F2","F3","A3","C4","E4","A4"], 0.06),
    (46.5,  ["C2","C3","G3","C4","E4","G4"], 0.05),
    (55.0,  ["G2","G3","B3","D4","G4","B4"], 0.07),
    (63.5,  ["A2","A3","C4","E4","G4","B4"], 0.04),
    (71.5,  ["F2","F3","A3","C4","E4","G4"], 0.06),
    (79.0,  ["C2","C3","G3","C4","E4","G4"], 0.05),
    (89.0,  ["G2","G3","B3","D4","G4","A4"], 0.07),
    (99.5,  ["A2","A3","C4","E4","G4","B4"], 0.04),
    (108.5, ["F2","F3","A3","C4","E4","G4"], 0.06),
    (117.0, ["C2","C3","G3","C4","E4","G4"], 0.05),
    (126.0, ["G2","G3","B3","D4","G4","B4"], 0.07),
    (133.5, ["A2","A3","C4","E4","G4","B4"], 0.04),
    (140.5, ["F2","F3","A3","C4","E4","G4"], 0.06),
    (147.5, ["C2","C3","G3","C4","E4","G4"], 0.05),
    (154.5, ["G2","G3","B3","D4","G4","A4"], 0.07),
    (162.5, ["A2","A3","C4","E4","G4","B4"], 0.04),
    (170.5, ["F2","F3","A3","C4","E4","G4"], 0.06),
    (178.5, ["C2","C3","G3","C4","E4","G4"], 0.05),
    (186.5, ["G2","G3","B3","D4","G4","B4"], 0.07),
    (194.5, ["A2","A3","C4","E4","G4","B4"], 0.04),
    (201.0, ["F2","F3","A3","C4","E4","G4"], 0.06),
    (207.5, ["C2","C3","G3","C4","E4","G4"], 0.05),
    (214.5, ["G2","G3","B3","D4","G4","A4"], 0.07),
    (221.0, ["A2","A3","C4","E4","A4","C5"], 0.02),
]
XFADE = 2.6
TRANS = [4.5, 29.5, 79.0, 99.5, 126.0, 140.5, 154.5, 207.5, 221.0]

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
    amp = 0.030 if tt < 219 else 0.018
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
