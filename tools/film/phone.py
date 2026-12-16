"""The phone's version of the physical film model, in numpy: only operations Core Image's built-in filters can do
(two 3D lookup tables, Gaussian blurs, colour matrices, a power curve, noise) plus a small CPU measurement.
bake() writes the tables; render() mirrors the Swift pipeline so it can be checked against film.develop/print."""
import sys, json, numpy as np
import os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from film import *

NA = NB = 48
SCENE_MAX = 16.0                     # LUT A input: (scene / 16) ^ 0.25, like Latent's negatives
LH0, LH1 = -4.5, 1.5                 # log exposure range the tables carry
TOE, SHOULDER = -2.8, 0.9            # where development really happens (cross-talk works in this range)

def encA(scene): return (np.clip(scene / SCENE_MAX, 0, 1)) ** 0.25
def encLH(lh): return np.clip((lh - LH0) / (LH1 - LH0), 0, 1)
def decLH(e): return LH0 + e * (LH1 - LH0)

def lutA():
    ax = np.linspace(0, 1, NA)
    g = np.stack(np.meshgrid(ax, ax, ax, indexing='ij'), -1)            # [r][g][b]
    E = exposure(SCENE_MAX * g ** 4)
    return encLH(np.log10(np.maximum(E, 1e-9)))

PE0, PE1 = -4.0, 1.0                 # paper log exposure range the tables carry
def encPE(pe): return np.clip((pe - PE0) / (PE1 - PE0), 0, 1)
def decPE(e): return PE0 + e * (PE1 - PE0)

def paper_exposure(D):
    """Negative densities -> log exposure each paper layer receives, after the printer's set-up (slope, balance)."""
    T = 10 ** -(FILM_DMIN + film_amounts(D) @ FILM_DYES)
    logE = np.log10(np.maximum((T * LAMP) @ PS.T, 1e-12)) + PRINTER
    return LOGE_PIVOT + (logE - LOGE_PIVOT) * SLOPE

def print_from_paper(logE):
    a = paper_amounts(logE)
    refl = 10 ** -(a.clip(0) @ PAPER_DYES_S) + SURFACE
    return ((refl * D65) @ CMF.T / WHITE[1]) @ np.linalg.inv(SRGB2XYZ).T

def lutB1():
    """Log exposure on the negative -> (encoded) log exposure reaching each paper layer."""
    ax = np.linspace(0, 1, NB)
    g = np.stack(np.meshgrid(ax, ax, ax, indexing='ij'), -1)
    return encPE(paper_exposure(density(decLH(g))))

def lutB2():
    """Paper layer exposures -> the print in linear sRGB. Printer filtration goes in between. (Linear, not encoded:
    the phone reads it with the plain cube filter, since its input is exposure, not colour.)"""
    ax = np.linspace(0, 1, NB)
    g = np.stack(np.meshgrid(ax, ax, ax, indexing='ij'), -1)
    return print_from_paper(decPE(g)).clip(0, 1)

def tri(T, p):
    n = T.shape[0]; q = p.clip(0, 1) * (n - 1); i = np.floor(q).astype(int).clip(0, n - 2); f = q - i; out = 0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = (f[..., 0] if dx else 1 - f[..., 0]) * (f[..., 1] if dy else 1 - f[..., 1]) * (f[..., 2] if dz else 1 - f[..., 2])
                out = out + w[..., None] * T[i[..., 0] + dx, i[..., 1] + dy, i[..., 2] + dz]
    return out

HAL = np.array([0.04, 0.008, 0.0]) * 0.6
GRAIN_K = 0.045 * 0.6
# cross-talk as one colour matrix on blurred, clipped log exposure: inter = M @ n
M_INTER = np.zeros((3, 3))
for i in range(3):
    for j in range(3):
        if i != j: M_INTER[i, j] += INTERIMAGE[i, j]; M_INTER[i, i] -= INTERIMAGE[i, j]

def lab_filtration(lh_small, amount=0.5):
    """The lab's colour correction, measured on a small copy (density units per channel)."""
    return lab_balance(density(lh_small), amount)

def render(scene, px_um, A, B, seed=1, grain=1.0):
    # flare and halation in scene light
    scene = (scene + 0.01 * scene.mean((0, 1), keepdims=True)) / 1.01
    spread = blur(scene[..., 0:1], 200 / px_um)
    scene = (scene + HAL * spread) / (1 + HAL)
    lh = decLH(tri(A, encA(scene)))
    n = np.clip(lh, TOE, SHOULDER)
    lh = lh - blur(n, 20 / px_um) @ M_INTER.T - 0.25 * (blur(n, 60 / px_um) - n)
    if grain:
        rng = np.random.default_rng(seed); s = max(0.5, 12 / px_um)
        noise = blur(rng.standard_normal(lh.shape), s) * np.sqrt(s) * 1.6
        amp = GRAIN_K * grain * np.sqrt(GAMMA * np.maximum(n - TOE, 0) + 0.02) / GAMMA
        lh = lh + noise * amp
    small = lh[::8, ::8]
    f = lab_filtration(small)
    pe = decPE(tri(B[0], encLH(lh))) + f * SLOPE                 # the printer's colour filtration
    return tri(B[1], encPE(pe))

