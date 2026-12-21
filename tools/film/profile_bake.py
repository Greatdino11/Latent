"""Fits Latent's digital colour profiles from Fujifilm's published F-Log2 data.

Fujifilm publishes, per film simulation, a 3D LUT from F-Log2 / F-Gamut camera data to the simulation's BT.709
image (GFX ETERNA 55 pack, Ver.1.10), and the F-Log2 data sheet (curve and primaries). Those are the measurements,
used here only on this Mac and never shipped (they live in tools/benchmark/fuji, which git ignores). From them this
fits Latent's own compact model, which is what the app carries:

  1. a tone curve per channel, read along the neutral axis (scene stops from 18% grey -> linear output), and
  2. a colour table: for 24 hues x 8 lightness levels (OKLab), the hue turn, chroma gain and lightness shift
     between that tone curve alone and the simulation.

Run: python3 -I tools/film/profile_bake.py   (writes Latent/Film/Profile/<stock>.json)
"""
import json, os
import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LUTS = os.path.join(ROOT, 'tools/benchmark/fuji/gfx/gfx-eterna-55-3d-lut-v110/65Grid/F-Log2')
OUT = os.path.join(ROOT, 'Latent/Film/Profile')
PROFILES = {'street': 'CLASSIC-CHROME', 'memory': 'CLASSIC-Neg.'}

# F-Log2 Data Sheet Ver.1.1, 2-3
A, B, C, D, E, F = 5.555556, 0.064829, 0.245281, 0.384316, 8.799461, 0.092864
def flog2(x):
    x = np.asarray(x, float)
    return np.where(x >= 0.000889, C * np.log10(np.maximum(A * x + B, 1e-9)) + D, E * x + F)

def primaries(P, W):
    xyz = lambda x, y: np.array([x / y, 1, (1 - x - y) / y])
    M = np.stack([xyz(*p) for p in P], 1)
    return M * np.linalg.solve(M, xyz(*W))
F_GAMUT = primaries([(0.708, 0.292), (0.170, 0.797), (0.131, 0.046)], (0.3127, 0.329))    # data sheet, 3
BT709 = primaries([(0.64, 0.33), (0.30, 0.60), (0.15, 0.06)], (0.3127, 0.329))
TO_FGAMUT = np.linalg.inv(F_GAMUT) @ BT709

def load_cube(path):
    vals = []
    for line in open(path):
        p = line.split()
        if len(p) == 3 and (p[0][0].isdigit() or p[0][0] == '-'):
            vals.append([float(t) for t in p])
    v = np.array(vals); n = round(len(v) ** (1 / 3))
    return v.reshape(n, n, n, 3)                                   # [b][g][r], red fastest

def lookup(T, x):
    n = T.shape[0]; p = np.clip(x, 0, 1) * (n - 1); i = np.minimum(p.astype(int), n - 2); t = p - i
    out = 0
    for db in (0, 1):
        for dg in (0, 1):
            for dr in (0, 1):
                w = (t[..., 2] if db else 1 - t[..., 2]) * (t[..., 1] if dg else 1 - t[..., 1]) * (t[..., 0] if dr else 1 - t[..., 0])
                out = out + w[..., None] * T[i[..., 2] + db, i[..., 1] + dg, i[..., 0] + dr]
    return out

def srgb_to_linear(v):
    v = np.clip(v, 0, 1); return np.where(v <= 0.04045, v / 12.92, ((v + 0.055) / 1.055) ** 2.4)

M1 = np.array([[0.4122214708, 0.5363325363, 0.0514459929], [0.2119034982, 0.6806995451, 0.1073969566],
               [0.0883024619, 0.2817188376, 0.6299787005]])
M2 = np.array([[0.2104542553, 0.7936177850, -0.0040720468], [1.9779984951, -2.4285922050, 0.4505937099],
               [0.0259040371, 0.7827717662, -0.8086757660]])
def oklab(rgb): return np.cbrt(np.maximum(rgb @ M1.T, 0)) @ M2.T
def lch(X): return X[:, 0], np.hypot(X[:, 1], X[:, 2]), np.arctan2(X[:, 2], X[:, 1])

STOPS = np.linspace(-8, 6.5, 59)
HUES, LEVELS = 24, 8

def simulate(T, rgb):                                               # BT.709 scene-linear -> simulation, linear
    return srgb_to_linear(lookup(T, flog2(rgb @ TO_FGAMUT.T)))

def tone(curve, rgb):
    s = np.log2(np.maximum(rgb, 1e-6) / 0.18)
    return np.stack([np.interp(s[..., k], STOPS, curve[:, k]) for k in range(3)], -1)

def correct(table, X):                                              # same as ProfileModel.apply in the app
    L, Cc, h = lch(X)
    u = (h % (2 * np.pi)) / (2 * np.pi) * HUES - 0.5; v = np.clip(L * LEVELS - 0.5, 0, LEVELS - 1)
    h0 = np.floor(u).astype(int); fu = u - h0; l0 = np.minimum(np.floor(v).astype(int), LEVELS - 2); fv = v - l0
    g = lambda l, hh: table[l, hh % HUES]
    t = (1 - fv)[:, None] * ((1 - fu)[:, None] * g(l0, h0) + fu[:, None] * g(l0, h0 + 1)) \
        + fv[:, None] * ((1 - fu)[:, None] * g(l0 + 1, h0) + fu[:, None] * g(l0 + 1, h0 + 1))
    w = np.clip(Cc / 0.02, 0, 1)
    h2 = h + t[:, 0] * w; C2 = Cc * (1 + (t[:, 1] - 1) * w); L2 = L + t[:, 2] * w
    return np.stack([L2, C2 * np.cos(h2), C2 * np.sin(h2)], 1)

def fit(T):
    curve = srgb_to_linear(lookup(T, np.repeat(flog2(0.18 * 2 ** STOPS)[:, None], 3, 1)))
    rng = np.random.default_rng(1); n = 120000
    base = rng.random((n, 3)) ** 1.5; base /= np.maximum(base @ [0.2126, 0.7152, 0.0722], 1e-6)[:, None]
    sat = rng.random(n) ** 0.8
    rgb = ((1 - sat[:, None]) + sat[:, None] * base) * (0.18 * 2 ** rng.uniform(-5, 4, n))[:, None]
    a = oklab(tone(curve, rgb)); b = oklab(simulate(T, rgb))
    La, Ca, ha = lch(a); Lb, Cb, hb = lch(b)
    hi = ((ha % (2 * np.pi)) / (2 * np.pi) * HUES).astype(int) % HUES; li = np.minimum((La * LEVELS).astype(int), LEVELS - 1)
    table = np.full((LEVELS, HUES, 3), np.nan)
    for l in range(LEVELS):
        for h in range(HUES):
            m = (Ca > 0.02) & (hi == h) & (li == l)
            if m.sum() < 40: continue
            w = Ca[m]
            table[l, h] = [np.average(np.angle(np.exp(1j * (hb[m] - ha[m]))), weights=w),
                           np.sum(Cb[m] * Ca[m]) / np.sum(Ca[m] ** 2), np.average(Lb[m] - La[m], weights=w)]
    for h in range(HUES):                                           # empty levels take the nearest filled one
        filled = [l for l in range(LEVELS) if not np.isnan(table[l, h, 0])]
        for l in range(LEVELS):
            if np.isnan(table[l, h, 0]):
                table[l, h] = table[min(filled, key=lambda k: abs(k - l)), h] if filled else [0, 1, 0]
    table = 0.25 * np.roll(table, 1, 1) + 0.5 * table + 0.25 * np.roll(table, -1, 1)   # smooth along hue
    e = np.linalg.norm(correct(table, a) - b, axis=1) * 100
    return curve, table, e

if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    for name, sim in PROFILES.items():
        T = load_cube(os.path.join(LUTS, f'FLog2_to_{sim}_65grid_V.1.00.cube'))
        curve, table, e = fit(T)
        json.dump({'stops': [round(x, 4) for x in STOPS.tolist()],
                   'curve': [[round(v, 6) for v in row] for row in curve.tolist()],
                   'hues': HUES, 'levels': LEVELS,
                   'table': [[[round(v, 5) for v in c] for c in row] for row in table.tolist()]},
                  open(os.path.join(OUT, f'{name}.json'), 'w'), separators=(',', ':'))
        print(f'{name}: fitted to {sim}, OKLab error x100 median {np.median(e):.2f}, p90 {np.percentile(e, 90):.2f}, '
              f'p99 {np.percentile(e, 99):.2f}')
