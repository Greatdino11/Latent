"""Fits the scanner's film profile (scan.SCAN_PROFILE) on a ColorChecker, like a scanner maker profiling a film."""
import os, sys, numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scan as S
import checker as C
img = C.img; O = C.orig
A = S.lutA()
def patch_lab(out): return C.lab(C.patches(out))
def run(P):
    S.SCAN_PROFILE[:] = P
    lh = S.decLH(S.tri(A, S.encA(img)))
    n = np.clip(lh, S.TOE, S.SHOULDER)
    lh = lh - S.blur(n, 20 / 30) @ S.M_INTER.T
    return patch_lab(S.scan_curve(S.scan_density(lh), 'frontier'))
W = np.ones(18); W[[0, 1, 2, 5, 17, 7, 12, 15, 10]] = 2.5             # skin, sky, cyans, blues, yellows
def cost(p):
    P = np.array([[1 - p[0] - p[1], p[0], p[1]], [p[2], 1 - p[2] - p[3], p[3]], [p[4], p[5], 1 - p[4] - p[5]]])
    L = run(P)
    dh = (C.hue(L)[:18] - C.hue(O)[:18] + 180) % 360 - 180
    cr = np.log(C.chroma(L)[:18] / (1.1 * C.chroma(O)[:18]))
    w = W * np.clip(C.chroma(O)[:18] / 30, 0.3, 1.5)
    return np.sqrt(np.mean(w * (dh / 10) ** 2)) + 0.8 * np.sqrt(np.mean(w * cr ** 2)), dh, C.chroma(L)[:18] / C.chroma(O)[:18], P
p = np.zeros(6); best = cost(p)[0]; step = 0.1
print('start cost %.3f' % best)
while step > 0.002:
    improved = False
    for i in range(6):
        for d in (step, -step):
            q = p.copy(); q[i] += d; c = cost(q)[0]
            if c < best - 1e-5: p, best, improved = q, c, True
    if not improved: step /= 2
c, dh, cr, P = cost(p)
print('cost %.3f\nprofile\n' % c, P.round(3))
for k in range(18): print('  %-14s hue %+6.1f°  chroma x%.2f' % (C.NAMES[k], dh[k], cr[k]))
np.save(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data', 'scan_profile.npy'), P)
