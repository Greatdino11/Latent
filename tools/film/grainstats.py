"""Grain measurement used to calibrate against real scans: high-pass std per channel (sRGB), colour part, and
neighbour correlation."""
import numpy as np
def box(x, r):
    k = np.ones(2 * r + 1) / (2 * r + 1)
    x = np.apply_along_axis(lambda v: np.convolve(np.pad(v, r, mode='edge'), k, 'valid'), 0, x)
    return np.apply_along_axis(lambda v: np.convolve(np.pad(v, r, mode='edge'), k, 'valid'), 1, x)
def grain_stats(a):
    hp = np.stack([a[..., c] - box(a[..., c], 7) for c in range(3)], -1)[8:-8, 8:-8]
    g = hp.mean(-1)
    lum = hp @ np.array([0.2126, 0.7152, 0.0722])
    return dict(std=hp.std((0, 1)), colour=float(np.sqrt((hp - lum[..., None]).var())),
                lag1=float((g[:, 1:] * g[:, :-1]).mean() / g.var()), lag2=float((g[:, 2:] * g[:, :-2]).mean() / g.var()),
                mean=a.mean((0, 1)))
