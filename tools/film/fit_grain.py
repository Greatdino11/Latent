"""Fits the grain to measured real Gold 200 scans (Noritsu, 8 um/px): strength in bright, mid and dark areas,
how colourless it is, and its size."""
import os, sys, numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scan as S
from grainstats import grain_stats
A = S.lutA()
srgb = lambda l: np.where(l <= 0.0031308, 12.92 * l, 1.055 * np.clip(l, 0, None) ** (1 / 2.4) - 0.055)
# targets from the scans: (scene level giving a similar sRGB tone, target grain std)
TARGETS = [(0.75, 0.034), (0.12, 0.052), (0.045, 0.056)]
TARGET_COLOUR = 0.25          # colour part / total, from the sky (0.006/0.034) and mid/dark (~0.4)
TARGET_LAG1 = 0.30
def measure(p):
    S.GRAIN_RMS, S.GRAIN_FLOOR, S.GRAIN_CLOUD_UM, S.SHARPEN, S.GRAIN_POWER = p
    out = []
    for lvl, _ in TARGETS:
        st = grain_stats(srgb(S.render_scan(np.full((200, 200, 3), lvl), 8.0, A, grain=1, lab=False, seed=5)))
        out.append(st)
    return out
def cost(p):
    st = measure(p)
    c = sum((np.log(s['std'].mean() / t)) ** 2 for s, (_, t) in zip(st, TARGETS))
    c += 0.5 * (st[0]['lag1'] - TARGET_LAG1) ** 2 * 10
    return c, st
p = np.array([0.03, 0.1, 1.5, 2.0, 0.5]); best, st = cost(p)
lo = np.array([0.003, 0.01, 1.0, 0.3, -1.0]); hi = np.array([0.15, 1.5, 8.0, 2.5, 1.5]); step = np.array([0.006, 0.1, 0.5, 0.3, 0.2])
for _ in range(10):
    improved = False
    for i in range(5):
        for d in (step[i], -step[i]):
            q = p.copy(); q[i] = np.clip(q[i] + d, lo[i], hi[i]); c, s2 = cost(q)
            if c < best: p, best, st, improved = q, c, s2, True
    if not improved: step /= 2
print('GRAIN_RMS %.4f  GRAIN_FLOOR %.3f  GRAIN_CLOUD_UM %.2f  SHARPEN %.2f  GRAIN_POWER %.2f  cost %.4f' % (*p, best))
np.save(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data', 'grain_fit.npy'), p)
for (lvl, t), s in zip(TARGETS, st):
    print('  scene %.3f: sRGB %.3f  grain %.4f (target %.3f)  colour share %.2f  lag1 %.2f lag2 %.2f' % (
        lvl, s['mean'].mean(), s['std'].mean(), t, s['colour'] / s['std'].mean(), s['lag1'], s['lag2']))
