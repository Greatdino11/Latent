import runpy, numpy as np, time
import os
g = runpy.run_path(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'checker.py'), run_name='lib')['print_spectral'].__globals__
lab, patches, chroma, hue, O, img = g['lab'], g['patches'], g['chroma'], g['hue'], g['orig'], g['img']
lut = g['print_lut'](g['PRINTER'])
def render(K):
    g['INTERIMAGE'][:] = K
    D = g['develop'](img, 30, grain=0, halation=0)
    p = np.stack([(D[..., k] - g['DGRID'][k][0]) / (g['DGRID'][k][-1] - g['DGRID'][k][0]) for k in range(3)], -1)
    return lab(patches(g['trilinear_n'](lut, p)))
W = np.ones(18); W[[0, 1, 2, 5, 17, 7, 12]] = 2.5           # skin, sky, blue-greens, cyan, blues matter most
def cost(K):
    L = render(K)
    dh = (hue(L)[:18] - hue(O)[:18] + 180) % 360 - 180
    cr = np.log(chroma(L)[:18] / (1.1 * chroma(O)[:18]))
    w = W * np.clip(chroma(O)[:18] / 30, 0.3, 1.5)          # hue matters more for clearly coloured patches
    return np.sqrt(np.mean(w * (dh / 10) ** 2)) + 0.6 * np.sqrt(np.mean(w * cr ** 2)), dh, chroma(L)[:18] / chroma(O)[:18]
K = np.full((3, 3), 0.04) * (1 - np.eye(3))
best, dh, cr = cost(K); print('start cost %.3f  cyan %+.1f° skin %+.1f° sky %+.1f°' % (best, dh[17], dh[1], dh[2]))
idx = [(i, j) for i in range(3) for j in range(3) if i != j]
step = 0.08; t0 = time.time()
while step > 0.004:
    improved = False
    for (i, j) in idx:
        for d in (step, -step):
            T = K.copy(); T[i, j] = np.clip(T[i, j] + d, -0.15, 0.6)
            c, *_ = cost(T)
            if c < best - 1e-4: K, best, improved = T, c, True
    if not improved: step /= 2
c, dh, cr = cost(K)
print('fitted in %.0fs, cost %.3f' % (time.time() - t0, c))
print('interimage (rows: layer held back R,G,B; cols: by R,G,B)\n', K.round(3))
names = g['NAMES']
for k in range(18): print('  %-14s hue %+6.1f°  chroma x%.2f' % (names[k], dh[k], cr[k]))
np.save('interimage.npy', K)
