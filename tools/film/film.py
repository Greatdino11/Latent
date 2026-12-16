"""Physical colour-negative model, prototype. Scene light -> spectra -> film layers (Kodak Gold 200 datasheet:
spectral sensitivity, characteristic curves) -> development with interlayer (DIR) and adjacency inhibition ->
grain from the developed dye -> halation from light reflected by the base -> printed on a colour paper curve."""
import json, sys, numpy as np

WL = np.arange(380, 731, 5.0)

def g(l, mu, s1, s2):
    s = np.where(l < mu, s1, s2); return np.exp(-0.5 * ((l - mu) / s) ** 2)

# CIE 1931 colour matching functions (Wyman, Sloan & Shirley 2013 multi-lobe fit)
XB = 1.056 * g(WL, 599.8, 37.9, 31.0) + 0.362 * g(WL, 442.0, 16.0, 26.7) - 0.065 * g(WL, 501.1, 20.4, 26.2)
YB = 0.821 * g(WL, 568.8, 46.9, 40.5) + 0.286 * g(WL, 530.9, 16.3, 31.1)
ZB = 1.217 * g(WL, 437.0, 11.8, 36.0) + 0.681 * g(WL, 459.0, 26.0, 13.8)
CMF = np.stack([XB, YB, ZB])

def planck(l, T):
    l = l * 1e-9; return 1 / (l ** 5 * (np.exp(1.4388e-2 / (l * T)) - 1))
D65 = planck(WL, 6504); D65 /= D65.max()      # daylight, approximated by a 6504 K body
SRGB2XYZ = np.array([[0.4124, 0.3576, 0.1805], [0.2126, 0.7152, 0.0722], [0.0193, 0.1192, 0.9505]])
WHITE = CMF @ D65

def xyz_of(refl):          # reflectance spectra (..., n) under D65 -> XYZ normalised so white Y = 1
    return (refl * D65) @ CMF.T / WHITE[1]

# --- spectral upsampling (Jakob & Hanika 2019): reflectance = sigmoid(quadratic in wavelength) -----------------
LN = (WL - 380) / 350.0
def sigmoid(x): return 0.5 + x / (2 * np.sqrt(1 + x * x))
def spectra(c): return sigmoid(c[..., :1] * LN ** 2 + c[..., 1:2] * LN + c[..., 2:3])

def fit_coeffs(rgb, iters=60):
    """Least-squares fit of sigmoid-quadratic reflectances to linear-sRGB targets (vectorised Gauss-Newton)."""
    target = rgb @ SRGB2XYZ.T
    c = np.zeros(rgb.shape[:-1] + (3,))
    m = rgb.mean(-1, keepdims=True).clip(1e-3, 0.999)
    c[..., 2:3] = (2 * m - 1) / np.sqrt(1 - (2 * m - 1) ** 2 + 1e-9)
    eps = 1e-4
    for _ in range(iters):
        f0 = xyz_of(spectra(c))
        r = f0 - target
        J = np.empty(rgb.shape[:-1] + (3, 3))
        for k in range(3):
            d = np.zeros(3); d[k] = eps
            J[..., :, k] = (xyz_of(spectra(c + d)) - f0) / eps
        JT = np.swapaxes(J, -1, -2)
        step = np.linalg.solve(JT @ J + 1e-6 * np.eye(3), (JT @ r[..., None]))[..., 0]
        c = c - np.clip(step, -20, 20)
    return c

# --- film data -------------------------------------------------------------------------------------------------
import os
DATA = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'data')
F = json.load(open(os.path.join(DATA, 'gold200.json')))
def sens_curve(pts):
    pts = sorted(pts); x = np.array([p[0] for p in pts]); y = np.array([p[1] for p in pts])
    out = np.interp(WL, x, y, left=-9, right=-9); return np.where(out < -8, 0.0, 10 ** out)
S = np.stack([sens_curve(F['sensitivity']['cyan'] + F['sensitivity']['cyan_blue']),   # red-sensitive  -> cyan dye
              sens_curve(F['sensitivity']['magenta']),                                # green-sensitive -> magenta
              sens_curve(F['sensitivity']['yellow'])])                                # blue-sensitive -> yellow
# (cyan's blue response and its red lobe don't overlap in wavelength, so summing the two pieces is exact)
LOGH_REF = F['logHRef']
GREY_E = (0.18 * D65) @ S.T                    # a grey card's exposure in each layer
K = 10 ** LOGH_REF / GREY_E                    # film speed: grey lands on the datasheet's reference exposure

curves = [np.array(F['characteristic'][c]) for c in ('R', 'G', 'B')]   # R,G,B status-M density = cyan, magenta, yellow
DMIN = np.array([c[:, 1].min() for c in curves])
def density(logH):
    out = np.empty_like(logH)
    for i, c in enumerate(curves):
        x, y = c[:, 0], c[:, 1]
        lh = logH[..., i]
        d = np.interp(lh, x, y)
        s_end = (y[-1] - y[-8]) / (x[-1] - x[-8])
        over = lh > x[-1]                                  # shoulder past the datasheet: slope fades over ~1.5
        d = np.where(over, y[-1] + s_end * 1.2 * (1 - np.exp(-(lh - x[-1]) / 1.2)), d)
        d = np.where(lh < x[0], DMIN[i], d)                # below the toe: base + fog
        out[..., i] = np.maximum(d, DMIN[i])
    return out
GAMMA = np.array([(c[-6, 1] - c[len(c) // 3, 1]) / (c[-6, 0] - c[len(c) // 3, 0]) for c in curves])

# --- exposure lookup: linear sRGB -> layer exposures, via a fitted-spectrum grid -------------------------------
def trilinear_once(T, p):
    n = T.shape[0]; q = p * (n - 1); i = np.floor(q).astype(int).clip(0, n - 2); f = q - i; out = 0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = (f[0] if dx else 1 - f[0]) * (f[1] if dy else 1 - f[1]) * (f[2] if dz else 1 - f[2])
                out = out + w * T[i[0] + dx, i[1] + dy, i[2] + dz]
    return out

N = 24
ax = np.linspace(0, 1, N)
grid = np.stack(np.meshgrid(ax, ax, ax, indexing='ij'), -1)
coeff = fit_coeffs(grid.reshape(-1, 3)).reshape(N, N, N, 3)
EXPO = (spectra(coeff) * D65) @ S.T * K                # (N,N,N,3) exposures for reflectances <= 1
# balance on the estimated grey itself, so a grey card lands exactly on the reference exposure in all layers
LEVEL = 0.5          # exposure() reads every colour at this brightness (well inside the fit, away from 0 and 1)
EXPO = EXPO * (10 ** LOGH_REF / (0.18 / LEVEL * trilinear_once(EXPO, np.full(3, LEVEL))))
err = np.abs(xyz_of(spectra(coeff)) - grid @ SRGB2XYZ.T).max()
print('spectral fit max XYZ error %.4f' % err)

def trilinear(T, p):
    p = p.clip(0, 1) * (N - 1); i = np.floor(p).astype(int).clip(0, N - 2); f = p - i
    out = 0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = (f[..., 0] if dx else 1 - f[..., 0]) * (f[..., 1] if dy else 1 - f[..., 1]) * (f[..., 2] if dz else 1 - f[..., 2])
                out = out + w[..., None] * T[i[..., 0] + dx, i[..., 1] + dy, i[..., 2] + dz]
    return out

def exposure(rgb):
    # Light of one colour at any level has the same spectrum, scaled: look the colour up at full brightness and scale
    # the result. (Reading dark colours inside the grid's first cell blends saturated corners whose spectra don't
    # sum to grey, which gave each layer a different false floor and turned shadows magenta.)
    m = rgb.max(-1, keepdims=True); scale = np.maximum(m, 1e-9) / LEVEL
    return trilinear(EXPO, rgb / scale) * scale

# Interimage effects: how strongly development in layer j (column) holds back layer i (row). Rows/cols: the red-,
# green- and blue-sensitive layers. Film makers tune these per pair to correct the colour errors their spectral
# sensitivities cause; fitted on a ColorChecker (fit_interimage.py).
INTERIMAGE = np.array([[ 0.   ,  0.035, -0.045], [ 0.505,  0.   ,  0.6  ], [-0.02 ,  0.39 ,  0.   ]])

# --- image-space helpers ---------------------------------------------------------------------------------------
def blur(img, sigma):
    if sigma <= 0: return img
    r = int(3 * sigma) + 1; x = np.arange(-r, r + 1); k = np.exp(-0.5 * (x / sigma) ** 2); k /= k.sum()
    out = img
    for axis in (0, 1):
        pad = [(0, 0)] * img.ndim; pad[axis] = (r, r)
        p = np.pad(out, pad, mode='edge'); acc = 0
        for j, w in enumerate(k):
            sl = [slice(None)] * img.ndim; sl[axis] = slice(j, j + out.shape[axis]); acc = acc + w * p[tuple(sl)]
        out = acc
    return out

def develop(rgb, px_um=30.0, seed=1, grain=0.6, halation=0.6, dir_inter=None, dir_adj=0.5):
    """rgb: scene-linear sRGB (H,W,3), grey card = 0.18. px_um: microns of 35 mm film per pixel."""
    E = exposure(rgb)                                            # layer exposures, (cyan, magenta, yellow) layers
    # Veiling flare: light scattered inside the lens lifts the whole frame by ~1% of the average exposure, so no
    # layer ever sits at true zero in the shadows (the lab's grey balance removes the even lift from mid-grey).
    flare_k = 0.01
    E = (E + flare_k * E.mean((0, 1), keepdims=True)) / (1 + flare_k)
    # Halation: light that passes the emulsion reflects off the back of the base and comes back through the red
    # layer (nearest the base) first. Mostly red light gets that far; spread ~0.2 mm.
    if halation:
        spread = blur(E[..., 0:1], 200 / px_um)
        k = np.array([0.04, 0.008, 0.0]) * halation
        E = (E + k * spread) / (1 + k)        # the lab's grey balance takes out the even veil; the glows remain
    logH = np.log10(np.maximum(E, 1e-6))
    D0 = density(logH)
    # Development inhibitors (DIR couplers) released where a layer develops diffuse into the others and hold them
    # back: interlayer = more saturated colour; within a layer, the halo it leaves at edges = sharper edges.
    # Inhibitor is released where dye actually develops, so it's measured in development (density above base,
    # per unit of the layer's contrast). Layer j holds layer i back by how much more j developed than it would
    # have at i's exposure: zero for any grey, and small in the toe where little develops.
    dev = (D0 - DMIN) / GAMMA
    devb = blur(dev, 20 / px_um)                                  # inhibitor reach ~20 um
    lhb = blur(logH, 20 / px_um)
    inter = np.zeros_like(dev)
    K = INTERIMAGE if dir_inter is None else np.full((3, 3), dir_inter / 0.08 * 0.5 * 0.08) * (1 - np.eye(3))
    for i in range(3):
        for j in range(3):
            if i == j or K[i, j] == 0: continue
            same = lhb.copy(); same[..., j] = lhb[..., i]           # layer j as if exposed like layer i
            inter[..., i] += K[i, j] * (devb[..., j] - (density(same)[..., j] - DMIN[j]) / GAMMA[j])
    # within a layer: development nearby holds a pixel back (adjacency): edges sharpen, small details pop
    adj = blur(dev, 60 / px_um) - dev
    D = density(logH - inter - dir_adj * adj * 0.5)
    # Grain: each layer's dye forms in clouds around developed silver grains; the noise grows with the square
    # root of the density (Selwyn), independent per layer -> colour grain. Sized for Print Grain Index ~44.
    if grain:
        rng = np.random.default_rng(seed)
        sigma_px = max(0.5, 12 / px_um)
        noise = blur(rng.standard_normal(D.shape), sigma_px) * np.sqrt(sigma_px) * 1.6
        D = D + grain * 0.045 * noise * np.sqrt(np.maximum(D - DMIN, 0) + 0.02)
    return D

# --- printing on colour paper -----------------------------------------------------------------------------------
PAPER_DMIN, PAPER_DMAX, PAPER_GAMMA = 0.08, 2.3, 2.4
# rows: density seen in red, green, blue light; columns: cyan, magenta, yellow dye amounts
PAPER_DYES = np.array([[1.00, 0.10, 0.02],
                       [0.20, 1.00, 0.12],
                       [0.06, 0.30, 1.00]])
PAPER_DYES = PAPER_DYES / PAPER_DYES.sum(1, keepdims=True) * PAPER_DYES.diagonal()[:, None] ** 0  # rows sum to 1: a neutral stays neutral
D_REF = density(np.full((1, 3), LOGH_REF))[0]                   # the grey card's negative densities
def lab_balance(D, amount=0.5):
    """What a minilab's auto-printer does: measure the negative's average colour (large-area, over the mid-tones)
    and filter the print to pull it part-way toward grey. Real labs correct casts only partly, so a scene's own
    light (golden hour, a lamp) keeps some of its colour."""
    dev = D - D_REF
    mid = np.abs(dev).max(-1) < 0.6                       # ignore clipped highlights and deep shadows
    # like better lab printers, only near-neutral areas vote, so a red hat or pink drapes aren't "corrected" away
    spread = dev.max(-1) - dev.min(-1)
    neutral = mid & (spread < np.percentile(spread[mid], 40) if mid.sum() > 100 else mid)
    avg = np.median(dev[neutral], 0) if neutral.sum() > 100 else np.median(dev.reshape(-1, 3), 0)
    cast = avg - avg.mean()                                 # colour of the average, density units
    return cast * amount

def print_simple(D, exposure_stops=0.0, filtration=0.0):
    # printer exposure on each paper layer falls as the negative gets denser; per-channel filtration so the grey
    # card prints neutral at paper density 0.75 (an 18% grey print)
    x = -(D - D_REF - filtration) + exposure_stops * 0.3
    mid = 0.52
    x0 = np.log10((PAPER_DMAX - PAPER_DMIN) / (mid - PAPER_DMIN) - 1) / PAPER_GAMMA
    P = PAPER_DMIN + (PAPER_DMAX - PAPER_DMIN) / (1 + 10 ** (-PAPER_GAMMA * (x - x0)))
    # P is how much cyan, magenta and yellow dye each paper layer forms. Real paper dyes also absorb outside their
    # own band (typical chromogenic-paper side absorptions): cyan dye takes some green, magenta some blue, yellow
    # a little green. That greys strong colours, blues and purples most, the way prints do.
    dye = P - PAPER_DMIN
    seen = dye @ PAPER_DYES.T + PAPER_DMIN
    refl = 10 ** (-seen) / 10 ** (-PAPER_DMIN)                    # relative to paper white
    return refl


# --- physical print: Kodak Endura Premier (E-4070) through Gold 200's own dyes --------------------------------
PAPER = json.load(open(os.path.join(DATA, 'endura.json')))
def spec(pts): pts = sorted(pts); return np.interp(WL, [p[0] for p in pts], [p[1] for p in pts], left=0, right=0)
FILM_DYES = np.stack([spec(F['dyes'][k]) for k in ('cyan', 'magenta', 'yellow')])          # per unit peak
FILM_DMIN = np.interp(WL, *zip(*sorted(F['dyeDensity']['dmin'])))
STATUS_M = [650, 540, 445]                                     # band centres the film densities were read at
MF = np.array([[np.interp(b, WL, FILM_DYES[c]) for c in range(3)] for b in STATUS_M])
PS = np.stack([np.where(spec(PAPER['sensitivity'][k]) != 0, 10 ** spec(PAPER['sensitivity'][k]), 0)
               for k in ('cyan', 'magenta', 'yellow')])        # paper layers: red-, green-, blue-sensitive
PAPER_DYES_S = np.stack([spec(PAPER['dyes'][k]) for k in ('d15', 'd16', 'd17')])            # cyan, magenta, yellow
STATUS_A = [650, 550, 440]
MP = np.array([[np.interp(b, WL, PAPER_DYES_S[c]) for c in range(3)] for b in STATUS_A])
PCURVES = [np.array(PAPER['characteristic'][k]) for k in ('a', 'b', 'c')]                   # R, G, B status A
P_DMIN = np.array([c[:, 1].min() for c in PCURVES])
LAMP = planck(WL, 3200); LAMP /= LAMP.max()                    # tungsten-halogen printer lamp
_PE = np.linspace(-3.5, 0.5, 241)
FILM_LAYER = None; PAPER_LAYER = None

# Kodak's curves are integral densities of GREYS (all three dyes read together). Un-mix them once, along the grey
# scale, into each layer's own dye-amount curve; a coloured exposure then runs each layer through its own curve.
_LH = np.linspace(-4.5, 2.5, 281)
def _film_layer_curves():
    Dn = density(np.repeat(_LH[:, None], 3, 1))
    return (Dn - DMIN) @ np.linalg.inv(MF).T                       # (n,3) dye amount per layer vs log exposure
def film_amounts(Dfilm):
    """Per-layer dye amounts from the film's status-M densities: each channel's density is mapped back to its
    layer's log exposure on the grey curve, then to that layer's own dye amount."""
    out = np.empty_like(Dfilm)
    for k, c in enumerate(curves):
        grey_D = density(np.repeat(_LH[:, None], 3, 1))[:, k]
        lh = np.interp(Dfilm[..., k], grey_D, _LH)                # back to log exposure (curves are monotonic)
        out[..., k] = np.interp(lh, _LH, FILM_LAYER[:, k])
    return out
def paper_amounts(logE):
    out = np.empty_like(logE)
    for k in range(3):
        out[..., k] = np.interp(logE[..., k], _PE, PAPER_LAYER[:, k])
    return out

def paper_density(logE):
    out = np.empty_like(logE)
    for k, c in enumerate(PCURVES):
        out[..., k] = np.interp(logE[..., k], c[:, 0], c[:, 1])
    return out

def print_spectral(Dfilm, log_gain):
    """Film status-M densities (..., 3) -> print reflectance as linear sRGB, fully spectral."""
    A = film_amounts(Dfilm)                                        # dye amounts in the negative
    T = 10 ** -(FILM_DMIN + A @ FILM_DYES)                         # negative transmittance per wavelength
    E = (T * LAMP) @ PS.T                                          # light each paper layer receives
    logE = np.log10(np.maximum(E, 1e-12)) + log_gain
    logE = LOGE_PIVOT + (logE - LOGE_PIVOT) * SLOPE               # printer slope set-up per layer
    a = paper_amounts(logE)                                        # paper dye amounts, each layer on its own curve
    refl = 10 ** -(a.clip(0) @ PAPER_DYES_S)                       # print reflectance per wavelength (re paper white)
    refl = refl + SURFACE                                          # light reflected off the print's surface
    xyz = (refl * D65) @ CMF.T / WHITE[1]
    return xyz @ np.linalg.inv(SRGB2XYZ).T

SLOPE = np.ones(3); LOGE_PIVOT = np.zeros(3); SURFACE = 0.02   # room light reflecting off a glossy print
PRINT_GREY = 0.24                                                 # a grey card prints at ~24% of paper white
def solve_printer(Dref):
    """Printer set-up: per-layer exposure so the grey card's negative prints neutral at PRINT_GREY."""
    lg = np.zeros(3) - np.log10(np.maximum(((10 ** -(FILM_DMIN + film_amounts(Dref) @ FILM_DYES)) * LAMP) @ PS.T, 1e-12)) - 1.2
    for _ in range(40):
        f0 = print_spectral(Dref, lg)
        r = np.log10(np.maximum(f0, 1e-6)) - np.log10(PRINT_GREY)
        J = np.empty((3, 3))
        for k in range(3):
            d = np.zeros(3); d[k] = 1e-3
            J[:, k] = (np.log10(np.maximum(print_spectral(Dref, lg + d), 1e-6)) - np.log10(np.maximum(f0, 1e-6))) / 1e-3
        lg = lg - np.linalg.solve(J, r)
    return lg
def rebuild_layers():
    global FILM_LAYER, PAPER_LAYER
    FILM_LAYER = _film_layer_curves()
    Pn = paper_density(np.repeat(_PE[:, None], 3, 1))
    PAPER_LAYER = (Pn - P_DMIN) @ np.linalg.inv(MP).T
rebuild_layers()
PRINTER = solve_printer(D_REF)

def calibrate_slope():
    """Printer slope set-up (as the paper datasheet tells labs to do with control negatives): scale each paper
    layer's exposure range so a grey scale from 2 stops under to 2 over prints neutral, not just mid-grey."""
    global SLOPE, LOGE_PIVOT, PRINTER
    A = film_amounts(D_REF)
    LOGE_PIVOT = np.log10(((10 ** -(FILM_DMIN + A @ FILM_DYES)) * LAMP) @ PS.T) + PRINTER
    scale = [density(np.full((1, 3), LOGH_REF + st * 0.301))[0] for st in (-2, -1, 1, 2)]
    for _ in range(30):
        err = []
        for Dn in scale:
            c = print_spectral(Dn, PRINTER); y = c.mean(); err.append(np.log10(np.maximum(c, 1e-6) / max(y, 1e-6)))
        err = np.array(err)                                       # log colour error at each step (4,3)
        steps = np.array([-2, -1, 1, 2])[:, None] * 0.301
        # least-squares slope change per layer that removes the error growing with distance from grey
        dslope = -(err * steps).sum(0) / (steps ** 2).sum() / 2.4
        dslope -= dslope.mean()
        SLOPE = SLOPE * (1 + 0.6 * dslope)
        PRINTER = solve_printer(D_REF)
    return SLOPE
calibrate_slope()

NP = 33
DGRID = [np.linspace(DMIN[k] - 0.05, DMIN[k] + 3.2, NP) for k in range(3)]
def print_lut(log_gain):
    g = np.stack(np.meshgrid(*DGRID, indexing='ij'), -1)
    return print_spectral(g, log_gain)

def print_paper(D, exposure_stops=0.0, filtration=0.0):
    """Physical print of film densities D. exposure_stops/filtration: the lab's printer corrections
    (filtration in negative density units, per channel)."""
    lg = PRINTER - (exposure_stops * 0.3) * GAMMA.mean() / GAMMA.mean() + np.asarray(filtration) * 0 \
         + 0 if False else PRINTER + np.asarray(filtration) + exposure_stops * 0.3 * GAMMA.mean() * 0
    lg = PRINTER + np.asarray(filtration, float) + exposure_stops * GAMMA.mean() * 0.301
    lut = print_lut(lg)
    p = np.stack([(D[..., k] - DGRID[k][0]) / (DGRID[k][-1] - DGRID[k][0]) for k in range(3)], -1)
    out = trilinear_n(lut, p)
    return out.clip(0, None)

def trilinear_n(T, p):
    n = T.shape[0]; p = p.clip(0, 1) * (n - 1); i = np.floor(p).astype(int).clip(0, n - 2); f = p - i; out = 0
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                w = (f[..., 0] if dx else 1 - f[..., 0]) * (f[..., 1] if dy else 1 - f[..., 1]) * (f[..., 2] if dz else 1 - f[..., 2])
                out = out + w[..., None] * T[i[..., 0] + dx, i[..., 1] + dy, i[..., 2] + dz]
    return out

def to_srgb8(lin):
    lin = lin.clip(0, 1); v = np.where(lin <= 0.0031308, 12.92 * lin, 1.055 * lin ** (1 / 2.4) - 0.055)
    return (v * 255 + 0.5).astype(np.uint8)

