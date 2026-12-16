"""Physical Gold 200, scanned: the look people know from lab scans, built on the same film model.
Adds what made the print model look digital:
  optics   - blur from the camera lens, light spreading inside each film layer (red, at the bottom, the most) and
             the scanner's optics, at their real sizes in microns;
  grain    - from the dye clouds, scaled to the pixel size, then the scanner's sharpening (which is what makes
             scanned grain visible and crisp);
  halation - strong enough to see around lights, as on consumer film;
  scanner  - the negative scanned through narrow RGB LEDs, inverted per channel with a scanner tone curve (lifted
             blacks, soft highlights) instead of printed on paper.
"""
import os, sys, numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from phone import *

# --- optics (microns, Gaussian sigma) ---
LENS_UM = 12.0                                # camera lens + film MTF beyond the phone's own: matched to edges in real
                                              # Gold 200 lab scans (10-90% rise ~25 um, overshoot ~9% after the scanner)
LAYER_UM = np.array([6.0, 4.5, 3.5])          # light spread in the red / green / blue layers (red is deepest)
SCANNER_UM = 5.0                              # scanner optics
SCAN_UM = 36000 / 3088                        # a Frontier 'large' scan: 3088 px across 36 mm (11.7 um)

# --- grain ---
GRAIN_CLOUD_UM = 4.0                          # dye-cloud size (sigma)
GRAIN_SHARED = 0.4                            # share of grain variance common to all three channels: the dye layers
                                              # grain on their own, giving real Gold's colour speckle (chroma/L grain ~0.9)
GRAIN_FLOOR = 0.02                            # base-fog grain (density units), so shadows keep grain
GRAIN_POWER = 0.5                             # how grain grows with density (0.5 = Selwyn; fitted to scans)
GRAIN_FADE = 0.05                             # density over which grain fades in above the bare film base
GRAIN_RMS = 0.021                             # density std at the scan pixel for D-Dmin = 1
SHARPEN = 1.1                                 # scanner unsharp mask amount, radius ~1 scan pixel
_gf = os.path.join(DATA, 'grain_fit.npy')
if os.path.exists(_gf):                        # fitted to real Gold 200 Noritsu scans (fit_grain.py)
    GRAIN_RMS, GRAIN_FLOOR, GRAIN_CLOUD_UM, SHARPEN, GRAIN_POWER = np.load(_gf).tolist()
    # the fit ran with 93% shared grain: keep its luminance grain now that the layers are more independent
    _lv = lambda s: s + 0.56 * (1 - s)
    GRAIN_RMS *= (_lv(0.93) / _lv(GRAIN_SHARED)) ** 0.5

# --- halation (visible, as on consumer film) ---
HAL2 = np.array([0.04, 0.01, 0.0])
HAL_UM = 250

# --- scanner: narrow LED bands (Frontier-like), density relative to the film base ---
def band(c, w): b = np.exp(-0.5 * ((WL - c) / w) ** 2); return b / b.sum()
SCAN_BANDS = np.stack([band(660, 15), band(540, 18), band(450, 15)])
BASE_T = 10 ** -FILM_DMIN

def scan_density(lh):
    """log exposure per layer -> scanner density per channel, relative to clear film base."""
    D = density(lh)
    T = 10 ** -(FILM_DMIN + film_amounts(D) @ FILM_DYES)
    return -np.log10(np.maximum((T @ SCAN_BANDS.T) / (BASE_T @ SCAN_BANDS.T), 1e-6))

D_GREY = scan_density(np.full((1, 3), LOGH_REF))[0]
_slope = (scan_density(np.full((1, 3), LOGH_REF + 0.15))[0] - scan_density(np.full((1, 3), LOGH_REF - 0.15))[0]) / 0.3
SCAN_GAMMA = _slope                           # scan density per unit log exposure, per channel, at grey

STYLES = {   # contrast vs scene, black (fraction of white), white point (scene light that reaches white), saturation,
             # grey balance (linear gains). Noritsu (and plain) are measured on real Gold 200 Noritsu scans.
    'frontier': dict(contrast=1.15, black=0.002, white=4.0, saturation=1.10, balance=(1.0, 1.0, 1.0), green=18.0),
    'noritsu':  dict(contrast=1.10, black=0.002, white=5.0, saturation=1.00, balance=(0.99, 1.0, 1.035), green=24.0),
    'plain':    dict(contrast=1.10, black=0.002, white=5.0, saturation=1.00, balance=(0.99, 1.0, 1.035), green=24.0),
}

# The scanner's profile for this film (as Frontier/Noritsu scanners carry per film): a 3x3 correction applied to
# the inverted channels, fitted on a ColorChecker (fit_scanner.py). Rows sum to 1, so greys stay grey.
_prof = os.path.join(DATA, 'scan_profile.npy')
SCAN_PROFILE = np.load(_prof) if os.path.exists(_prof) else np.eye(3)

def scan_curve(d, style='frontier', white=1.0):
    """Scanner software: invert each channel's density to light around the grey card, apply the film profile, then
    a tone curve with a soft shoulder up to the white point and a lifted black. `white`: the auto-level gain."""
    s = STYLES[style]
    def light(dd):
        x = s['contrast'] * (dd - D_GREY) / SCAN_GAMMA              # log10 exposure from grey, per channel
        return 0.18 * 1.25 * white * 10 ** (x @ SCAN_PROFILE.T)    # grey a touch brighter than 18%; auto level
    lin = light(d)
    # each channel's black point is the bare film base (scanner software does this per channel, which keeps the
    # shadows neutral even though the three layers' toes differ)
    base = light(np.zeros(3))
    lin = np.maximum(lin - base, 0) / np.maximum(1 - base, 1e-6)
    W = s['white']
    lin = lin * (1 + lin / (W * W)) / (1 + lin)                    # extended Reinhard: W maps to white
    lin = green_shift(lin, s.get('green', 0.0))
    lin = lin * np.array(s['balance'])
    lin = s['black'] + (1 - s['black']) * lin
    y = lin @ np.array([0.2126, 0.7152, 0.0722])
    lin = y[..., None] + s['saturation'] * (lin - y[..., None])
    return lin.clip(0, 1)

_M1 = np.array([[0.4122214708, 0.5363325363, 0.0514459929], [0.2119034982, 0.6806995451, 0.1073969566],
                [0.0883024619, 0.2817188376, 0.6299787005]])
_M2 = np.array([[0.2104542553, 0.7936177850, -0.0040720468], [1.9779984951, -2.4285922050, 0.4505937099],
                [0.0259040371, 0.7827717662, -0.8086757660]])

def green_shift(lin, degrees, centre=150.0, width=45.0):
    """The scanner's hue-selective correction: rotate foliage greens (Oklab hue ~150, i.e. CIELAB ~125) toward
    yellow by up to `degrees`, as lab scans of Gold show olive rather than blue-green foliage (strength set from the
    hue spread of foliage in real Gold 200 scans and the gold200-dataset's matched negatives). Greys untouched."""
    if not degrees: return lin
    lms = np.cbrt(np.maximum(lin, 0) @ _M1.T)
    lab = lms @ _M2.T
    h = np.degrees(np.arctan2(lab[..., 2], lab[..., 1]))
    C = np.hypot(lab[..., 1], lab[..., 2])
    w = np.exp(-0.5 * ((((h - centre) + 180) % 360 - 180) / width) ** 2) * np.clip(C / 0.03, 0, 1)
    r = np.radians(-degrees * w)
    a = lab[..., 1] * np.cos(r) - lab[..., 2] * np.sin(r)
    b = lab[..., 1] * np.sin(r) + lab[..., 2] * np.cos(r)
    lms = np.stack([lab[..., 0], a, b], -1) @ np.linalg.inv(_M2).T
    return np.maximum(lms ** 3 @ np.linalg.inv(_M1).T, 0)

def grain_amp(d, sd):
    """Density std of the grain at scanner density d (relative to the film base), for unit-strength sd. Grain is dye:
    it fades out toward the bare base (else noise there is clipped one way by the scanner's black and lifts it)."""
    d = np.maximum(d, 0)
    return sd * (d + GRAIN_FLOOR) ** GRAIN_POWER * d / (d + GRAIN_FADE)

def render_scan(scene, px_um, A, seed=1, grain=1.0, style='frontier', lab=True, optics=True):
    s = lambda um: um / px_um
    scene = (scene + 0.01 * scene.mean((0, 1), keepdims=True)) / 1.01            # lens flare
    if optics:
        scene = blur(scene, s(LENS_UM))
    spread = blur(scene[..., 0:1], s(HAL_UM))
    scene = (scene + HAL2 * spread) / (1 + HAL2)                                  # halation
    lh = decLH(tri(A, encA(scene)))
    if optics:                                                                      # light spread in each layer
        lh = np.stack([blur(lh[..., k:k + 1], s(LAYER_UM[k]))[..., 0] for k in range(3)], -1)
    n = np.clip(lh, TOE, SHOULDER)
    lh = lh - blur(n, s(20)) @ M_INTER.T - 0.25 * (blur(n, s(60)) - n)
    d = scan_density(lh)
    if grain:
        # Grain lives in the developed dye: zero-mean noise in the density the scanner reads (so its strength never
        # shifts brightness or colour), growing with density. Most of it is shared by the three channels (each dye
        # cloud also absorbs its neighbours' colours); a smaller part is each layer's own. Its size at this pixel
        # follows Selwyn's law from its value at the scan pixel.
        rng = np.random.default_rng(seed)
        def field():
            g = blur(rng.standard_normal(lh.shape), s(GRAIN_CLOUD_UM)); return g / max(g.std(), 1e-9)
        own, shared = field(), field()[..., 0:1]
        g = np.sqrt(GRAIN_SHARED) * shared + np.sqrt(1 - GRAIN_SHARED) * own
        sd = GRAIN_RMS * grain * (SCAN_UM / max(px_um, 1e-6))
        d = d + g * grain_amp(d, sd)
    if lab:
        f = lab_balance(density(lh[::8, ::8]))
        d = d - f
    if optics:
        d = blur(d, s(SCANNER_UM))
        d = d + SHARPEN * (d - blur(d, s(SCAN_UM)))                                # the scanner's unsharp mask
    out = scan_curve(d, style, auto_white(d, style))
    return auto_black(out)

BLACK_TARGET = 0.0025          # where the darkest 0.5% of the frame lands (linear), like a scanner's auto level

def auto_black(lin):
    """Scanners also set each frame's black from its darkest areas: the 0.5th percentile of brightness goes near
    black (never lifting it, and never pulling more than 6%)."""
    y = lin[::6, ::6] @ np.array([0.2126, 0.7152, 0.0722])
    lo = np.percentile(y, 0.5)
    b = float(np.clip(lo - BLACK_TARGET, 0, 0.06))
    return ((lin - b) / (1 - b)).clip(0, 1)

def shoulder_inverse(y, W):
    """x for which the extended-Reinhard shoulder gives y (y < 1)."""
    y = min(max(y, 1e-4), 0.999)
    # x(1 + x/W^2)/(1 + x) = y  ->  x^2/W^2 + x(1 - y) - y = 0
    a, b, c = 1 / (W * W), 1 - y, -y
    return (-b + np.sqrt(b * b - 4 * a * c)) / (2 * a)

def auto_white(d, style='frontier', target=0.97, percentile=99.0, iterations=3):
    """Scanners set each frame's white from its brightest areas: the 99th percentile of brightness goes to ~97%.
    Solved through the highlight shoulder (a few small re-measures), brightening up to 4x, never darkening."""
    W = STYLES[style]['white']
    gain = 1.0
    for _ in range(iterations):
        y = scan_curve(d[::6, ::6], style, gain) @ np.array([0.2126, 0.7152, 0.0722])
        hi = np.percentile(y, percentile)
        if hi >= target * 0.995: break
        gain *= shoulder_inverse(target, W) / shoulder_inverse(hi, W)
        gain = float(np.clip(gain, 1.0, 4.0))
    return gain


# --- tables for the phone -------------------------------------------------------------------------------------
D0, D1 = -0.7, 3.3                    # scanner density range the tables carry (room below 0 for auto-level gain)
def encD(d): return np.clip((d - D0) / (D1 - D0), 0, 1)
def decD(e): return D0 + e * (D1 - D0)
NS = 48; NC = 33

def lutS():
    """log exposure on the negative -> what the scanner reads (encoded density per channel)."""
    ax = np.linspace(0, 1, NS)
    g = np.stack(np.meshgrid(ax, ax, ax, indexing='ij'), -1)
    return encD(scan_density(decLH(g)))

def lutC(style):
    """scanner density -> the finished scan (linear sRGB), for one scanner style, auto-level gain 1."""
    ax = np.linspace(0, 1, NC)
    g = np.stack(np.meshgrid(ax, ax, ax, indexing='ij'), -1)
    return scan_curve(decD(g), style)

def white_bias(white, style):
    """The auto-level gain as an offset on scanner density (the profile's rows sum to 1, so it is exact)."""
    return np.log10(white) * SCAN_GAMMA / STYLES[style]['contrast']
