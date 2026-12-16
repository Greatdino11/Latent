"""Whole-image tone and colour statistics, for comparing renders with real scans."""
import numpy as np
M = np.array([[0.4124, 0.3576, 0.1805], [0.2126, 0.7152, 0.0722], [0.0193, 0.1192, 0.9505]])
def lab(srgb):
    lin = np.where(srgb <= 0.04045, srgb / 12.92, ((srgb + 0.055) / 1.055) ** 2.4)
    xyz = lin @ M.T / np.array([0.9505, 1.0, 1.089])
    f = np.where(xyz > 0.008856, np.cbrt(xyz), 7.787 * xyz + 16 / 116)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], -1)
def stats(srgb):
    L = lab(srgb.reshape(-1, 3)[::7])
    C = np.hypot(L[:, 1], L[:, 2]); h = np.degrees(np.arctan2(L[:, 2], L[:, 1])) % 360
    out = {'L1': np.percentile(L[:, 0], 1), 'L5': np.percentile(L[:, 0], 5), 'L50': np.percentile(L[:, 0], 50),
           'L95': np.percentile(L[:, 0], 95), 'L99': np.percentile(L[:, 0], 99)}
    for lo, hi in ((10, 35), (35, 65), (65, 90)):
        m = (L[:, 0] >= lo) & (L[:, 0] < hi)
        out['C%d' % lo] = np.median(C[m]) if m.sum() > 50 else np.nan
    g = (h > 95) & (h < 150) & (C > 15)                 # foliage
    out['greenHue'] = np.median(h[g]) if g.sum() > 100 else np.nan
    out['greenC'] = np.median(C[g]) if g.sum() > 100 else np.nan
    sky = (L[:, 0] > 70) & (h > 200) & (h < 320)
    out['skyHue'] = np.median(h[sky]) if sky.sum() > 100 else np.nan
    out['skyC'] = np.median(C[sky]) if sky.sum() > 100 else np.nan
    neutral = C < 8
    out['neutral_ab'] = (np.median(L[neutral, 1]), np.median(L[neutral, 2])) if neutral.sum() > 100 else (np.nan, np.nan)
    return out
def fmt(o):
    return ('L1 %4.1f L5 %4.1f L50 %4.1f L95 %4.1f L99 %4.1f | C shadow %4.1f mid %4.1f hi %4.1f | green h %5.1f C %4.1f | '
            'sky h %5.1f C %4.1f | neutral a,b %+.1f %+.1f') % (o['L1'], o['L5'], o['L50'], o['L95'], o['L99'], o['C10'], o['C35'],
            o['C65'], o['greenHue'], o['greenC'], o['skyHue'], o['skyC'], *o['neutral_ab'])
