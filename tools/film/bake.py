"""Bakes physical Kodak Gold 200, scanned, into the files Latent loads (Latent/Film/Physical):
  gold200.lutA            scene light ((scene/16)^0.25) -> log exposure of each film layer (encoded 0-1)
  gold200.lutS            log exposure on the negative -> what the scanner reads (encoded density)
  gold200-frontier.lutC   scanner density -> the finished scan, linear sRGB (one per scanner style)
  gold200-noritsu.lutC, gold200-plain.lutC
  gold200.json            constants for the steps in between (optics, cross-talk, grain, halation, lab correction,
                          auto level, sharpening) and test values
Tables are float32 RGBA, red varying fastest, as CIColorCube wants. Run: python3 tools/film/bake.py"""
import os, sys, json, glob, numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scan as S

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'Latent', 'Film', 'Physical')
os.makedirs(OUT, exist_ok=True)
for old in glob.glob(os.path.join(OUT, 'gold200*')):
    if not old.endswith('-grain.png'): os.remove(old)          # the grain texture comes from grain_texture.py

def write_cube(name, T):                      # T indexed [r][g][b][3]
    rgba = np.concatenate([T, np.ones(T.shape[:3] + (1,))], -1).astype('<f4')
    np.transpose(rgba, (2, 1, 0, 3)).reshape(-1).tofile(os.path.join(OUT, name))
    print('wrote', name, T.shape[0], 'cubed')

write_cube('gold200.lutA', S.lutA())
write_cube('gold200.lutS', S.lutS())
for style in S.STYLES: write_cube('gold200-%s.lutC' % style, S.lutC(style))

LH = np.linspace(S.LH0, S.LH1, 241)
curves = S.density(np.repeat(LH[:, None], 3, 1))

# reference values: uniform patches through the scan, no lab correction, auto level 1 (spatial effects are no-ops)
patches = np.array([[0.18, 0.18, 0.18], [0.045, 0.045, 0.045], [0.72, 0.72, 0.72], [0.40, 0.12, 0.06],
                    [0.08, 0.30, 0.45], [0.10, 0.25, 0.08], [0.55, 0.40, 0.30]])
ref = []
for p in patches:
    img = np.tile(p, (8, 8, 1))
    sc = (img + 0.01 * img.mean((0, 1), keepdims=True)) / 1.01
    lh = np.log10(np.maximum(S.exposure(sc), 1e-9))
    lh = lh - np.clip(lh, S.TOE, S.SHOULDER) @ S.M_INTER.T         # cross-talk (uniform: no edge effects)
    ref.append({'scene': p.tolist(), 'print': S.scan_curve(S.scan_density(lh), 'frontier')[4, 4].tolist()})

def grain_scan_gain(px, seed=1):
    """How much the scanner's blur and sharpening change unit grain at this pixel size (microns)."""
    r = np.random.default_rng(seed); s = lambda um: um / px
    g = S.blur(r.standard_normal((300, 300, 1)), s(S.GRAIN_CLOUD_UM)); g = g / g.std()
    d = S.blur(g, s(S.SCANNER_UM)); d = d + S.SHARPEN * (d - S.blur(d, s(S.SCAN_UM)))
    return float(d[20:-20, 20:-20].std())
GRAIN_PX = [3.0, 4.5, 6.0, 7.5, 9.0, 10.5, 12.0, 15.0, 20.0, 30.0, 45.0]

consts = {
    'film': 'Kodak Gold 200, developed and scanned (physical model, tools/film)',
    'lutDimension': S.NA, 'scanDimension': S.NS, 'curveDimension': S.NC, 'sceneMax': S.SCENE_MAX,
    'logH': [S.LH0, S.LH1], 'scanDensity': [S.D0, S.D1], 'toe': S.TOE, 'shoulder': S.SHOULDER,
    'gamma': S.GAMMA.tolist(), 'dmin': S.DMIN.tolist(), 'dRef': S.D_REF.tolist(),
    'interimage': S.M_INTER.tolist(), 'interimageReachMicrons': 20, 'adjacencyReachMicrons': 60, 'adjacency': S.ADJACENCY,
    'halation': S.HAL2.tolist(), 'halationReachMicrons': S.HAL_UM, 'lensFlare': 0.01,
    # Old-lens glow (Swift only, applied to scene light): fitted to 48 lights in real Gold 200 night scans together
    # with the clipped-light boost, which stands in for the brightness the phone's capture clips away.
    # The boost was fitted at 30, but in dim frames a lamp-lit fingertip clips just like a small light and got a bulb's
    # halo; 8 keeps lights blooming softly and leaves lit skin alone.
    'lensGlow': 0.03, 'lensGlowMicrons': 60, 'highlightBoost': 8,
    'lensMicrons': S.LENS_UM, 'layerMicrons': S.LAYER_UM.tolist(), 'scannerMicrons': S.SCANNER_UM,
    'scanPixelMicrons': S.SCAN_UM, 'sharpen': S.SHARPEN,
    'grainRMS': S.GRAIN_RMS, 'grainCloudMicrons': S.GRAIN_CLOUD_UM,
    'grainShared': S.GRAIN_SHARED, 'grainFloor': S.GRAIN_FLOOR, 'grainPower': S.GRAIN_POWER, 'grainFade': S.GRAIN_FADE,
    'grainScanGain': [[px, grain_scan_gain(px)] for px in GRAIN_PX],
    'grainTextureGain': 0.6,               # real-grain strength = the fitted model's at slider 1 (L* grain ~1.8 at 9 um/px; real scans 1.3-1.8)
    'grainTextureMicrons': 36000 / 6774,   # gold200-grain.png: cut from 6774 px-wide 35 mm lab scans (grain_texture.py)
    'whiteTarget': 0.92, 'whitePercentile': 99.0, 'blackTarget': 0.003, 'blackPercentile': 0.5,   # darkest 1% near L* 3-4, as in real Gold 200 lab scans
    'labAmount': 0.5,
    # A printer keeps part of a warm lamp's glow; removing all of its red-blue cast left lamp-lit frames olive.
    'labKeepWarm': S.LAB_KEEP_WARM,
    # A backlit, sunny or overcast frame's median is lifted to ~L* 42, as a lab prints for the subject (the phone
    # exposes such frames for the sky). Lifting with exposure burnt overcast skies flat white.
    'midFloor': 0.125,
    # a big bright area (overcast sky, snow) holds at ~L* 92 with its tone, instead of the white point pinning it
    # flat white; the mid floor then lifts mids only (a highlight-protected curve, not exposure)
    'skyCap': 0.80,
    # A lab prints a roll at one setting: the scan gain for a normally exposed frame (raised for a thin negative),
    # which the frame's own white point may move by printLatitude stops at most. Solved per frame from the white
    # point alone, daylight frames the camera exposed alike swung 3.7 stops (median L* sd 11 -> 7 anchored).
    'printGain': 1.4, 'printLatitude': 0.33,
    # The lab's colour correction is held within this (density) of what a grey card under the light needs.
    'labLatitude': 0.03,
    # Swift only (needs the shot's underexposure): thin negatives scan muddier; fitted to real Gold night scans.
    'underSaturationLoss': 0.12,
    # under warm lamplight even a full exposure starves the blue layer: a well-exposed lamp-lit frame lost too little
    # colour (chroma ~52 vs <= 41 in real scans). Applied as the larger of this and the underexposure loss.
    'warmSaturationLoss': 0.2,
    # Thin negatives scan grainier: at 2 stops under, shadow grain doubles (real Gold night scans: 2-3x a full exposure).
    'underGrainGain': 0.5,
    # Each frame's lab correction lands a little differently, as on a real roll (density, +/- amber-blue, green-magenta).
    'rollVariation': [0.03, 0.02],
    'scanGamma': S.SCAN_GAMMA.tolist(), 'styles': {k: {'contrast': v['contrast'], 'white': v['white']} for k, v in S.STYLES.items()},
    'curveLogH': LH.tolist(), 'curveDensity': curves.T.tolist(),
    'tests': ref,
}
json.dump(consts, open(os.path.join(OUT, 'gold200.json'), 'w'), indent=1)
print('wrote gold200.json; grey scans to', np.round(ref[0]['print'], 4))
