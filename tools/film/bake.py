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
    # Good daylight (Swift only): a stopped-down lens. 12 um and full glows from every bright surface left daylight edges
    # 3.3 px wide at 960 px against 2.65 in 11 real scans, with a haze over twigs and bark; lamp-lit frames matched.
    # 366 more scans agree (edges 2.25 px in daylight, 3.1 under lamps, at 1024 px). A softer 14 matched the finest texture of trees better
    # but lost blind on zoomed crops, 5-10, and its edges came out too wide.
    # lampSurfaceGlow: how much lit walls and desks join the glows under a lamp.
    'sunLensMicrons': 6.0, 'sunGlow': 0.3, 'lampSurfaceGlow': 0.6,
    'lensMicrons': S.LENS_UM, 'layerMicrons': S.LAYER_UM.tolist(), 'scannerMicrons': S.SCANNER_UM,
    # S.SHARPEN (2.0) was fitted to make computed grain crisp. Grain now comes from real scans, already sharpened, so all it did was etch the
    # picture: finest texture 1.37 of the coarse in daylight (scans .96, usual range .70-1.50). At 1.0: edges and texture on the scans.
    # At .4 it lost blind on close-ups, 2-10. grainScanGain below keeps the fitted value.
    'scanPixelMicrons': S.SCAN_UM, 'sharpen': 1.0,
    'grainRMS': S.GRAIN_RMS, 'grainCloudMicrons': S.GRAIN_CLOUD_UM,
    'grainShared': S.GRAIN_SHARED, 'grainFloor': S.GRAIN_FLOOR, 'grainPower': S.GRAIN_POWER, 'grainFade': S.GRAIN_FADE,
    'grainScanGain': [[px, grain_scan_gain(px)] for px in GRAIN_PX],
    'grainTextureGain': 0.76,              # real-grain strength, fitted to 20 real scans at 960 px (L* sd 1.3 at L* 25-45, 1.1 at 45-65); was 0.6
                                           # while the app measured its own texture 10-30% too weak
    'grainTextureMicrons': 36000 / 6774,   # gold200-grain.png: cut from 6774 px-wide 35 mm lab scans (grain_texture.py)
    # Grain strength by the print's L* (Swift only): fitted so flat areas match 20 real scans at 960 px, which hold it in
    # the mid-tones and lose it toward black and white; the model alone kept it nearly even.
    # Grain character (Swift only), from flat patches of 20 scans: colour speckle runs green-yellow to magenta-blue (a-b
    # correlation -.4 to -.6, the texture alone gave -.1), strength wanders ~20-30% from place to place, and paper white keeps
    # a trace of grain. More colour in the darks matched the averages but printed red specks: keep it near 2.
    # (0.2 measured nearer the scans but showed as blotches in skies and walls once the grain was turned up.)
    'grainColourAxes': [1.5, 0.5], 'grainUneven': [0.1, 350], 'whiteGrain': 0.24,
    # grainTone and grainColourLight (colour in the grain [under a lamp, in daylight]) refitted to the 366 scans.
    'grainTone': [[0, 0.4], [16, 0.8], [30, 0.78], [42, 0.8], [55, 0.98], [75, 0.7], [90, 0.85], [100, 0.85]],
    'grainColourLight': [1.35, 0.6],
    # midFloor .2 -> .25, measured on the whole frame and its middle alike: 11 daylight scans have a median L* of 56 (middle
    # 55), Latent printed 50 (middle 48).
    # Highlights (Swift only): the brightest 2% sit near L* 94 in daylight scans and 89 indoors, never under 80; steady gain and
    # skyCap left dull frames at 61-87, while others clipped to a flat 100 that scans (top 95-97) hardly ever show.
    'highlightTarget': 97, 'highlightRaise': 1.0, 'lampHighlight': [88, 0.7], 'paperWhite': 97,
    # Lamp light (Swift only): the print hit paper white at 4-6x mid grey while the negative holds tone to 16x, so lit walls and desks
    # burnt out flat. Past 1x, light under a lamp now grows as its 0.35 power. At 0.2 the whites went dingy, at 0.5 little changed.
    'lampRolloff': [1.0, 0.35],
    # Strong reds (Swift only): darker, and leaning to orange as they lighten. 11 real scans hold them at L* 20-45, chroma
    # 35-50; the model printed berries at L* 45-60, chroma 70-90, turning pink. lampWhites: under a lamp, white things lose
    # part of their yellow and light oranges lean to gold, not salmon.
    'redDensity': 1.0, 'lampWhites': 0.3,
    # Under a lamp (Swift only): pale warm things at L* 25-60 held a third to a half as much red as yellow, indoor scans about as much,
    # so they read olive. Same-photo pairs, 4 blind judges: 20 for this (with the outline fix), 8 against, 4 the same.
    'lampRed': 0.65,
    # Colour in the grain by the print's L* (Swift only), 1 = as cut from the scans: the print squeezes colour out of shadows
    # and highlights, where 20 real scans keep it. Fitted at 960 px with 4:4:4 JPEGs (4:2:0 hides most of it).
    'grainColour': [[0, 1.8], [16, 2.0], [30, 1.7], [55, 0.95], [75, 1.2], [92, 1.0]],
    'whiteTarget': 0.92, 'whitePercentile': 99.0, 'blackTarget': 0.003, 'blackPercentile': 0.5,   # darkest 1% near L* 3-4, as in real Gold 200 lab scans
    'labAmount': 0.5,
    # A printer keeps part of a warm lamp's glow; removing all of its red-blue cast left lamp-lit frames olive.
    'labKeepWarm': S.LAB_KEEP_WARM,
    # A backlit, sunny or overcast frame's median is lifted to ~L* 52 (20 real daylight scans: 53-75), as a lab prints for the subject (the phone
    # exposes such frames for the sky). Lifting with exposure burnt overcast skies flat white.
    # The lift fades out below liftToe, so deep shadows stay down: lifting them too looked like phone HDR.
    # An overcast scene the phone gave 1-3 stops more light printed at L* 40 where its neighbours were 55 (the lift stopped at 4), with
    # greys at b* -5 against +3. Up to 6 now (past 9.5 the lift curve bends back), and denseWarm evens the greys. Blind: 16-0, nicer 14-2.
    'midLiftMax': 6, 'denseWarm': 6,
    # Blue outlines on twigs against a white sky: 15-20% of the pale tones there were bluer than the sky, 1-3% in 223 scans. Now 1-2%.
    'skyFringe': 0.95,
    # The clean-up turned the sky near branches one fixed cream (b* +2), 3-7 warmer than the open sky (12 scans 0.7), and faded out deep
    # in tree-lines, leaving blue haze. Now it takes the nearby open sky's own tint and reaches 4 mm of film from it.
    'skyMatch': 1, 'fringeReach': 4000,
    # Clouds: white skies held local light and dark of L* 0.58 (111 scans 0.93) and topped out at L* 93 (96.6). Now 0.83 and 96.5.
    'skyTone': 1.2,
    # Broken cloud against blue needs no more contrast (it burnt the whites and hardened the edges): at most 1.2% of white, either way.
    'skyToneMost': 0.012,
    # Backlit frames (Swift only): the subject's lift took the dark parts of the sky from L* 64 to 76, electric blue and pale grey beside
    # white cloud. Where the surroundings are bright, 70% of the lift is left out, as a lab scanner evens a frame by area.
    'skyHold': 0.7,
    # Blue fades as a sky gets lighter: strongest tenth at chroma 19 at L* 75 and 16 at 85 in 90 scans, 32 and 27 in backlit frames here.
    'skyPale': 0.65,
    # Sun glints on cars got the full lamp boost and an orange blob each; in good daylight they get this share of it.
    'sunBoost': 0.15,
    # Neutral concrete printed at a* -3 (a cool roll drift, then vibrance nearly doubled it): a green tinge in a near-grey is eased instead.
    'greyGreen': 0.65,
    # Blind, 1.5 grain beat 1.0 on film everywhere but on plain mid-dark walls (0-4 there): those take this much less of the first half step past 1.
    'plainHold': 0.8,
    # Thin branches against white sky: darkest tenth L* 44 below the sky, 50 in the scans; now 47.
    'twigDepth': 10,
    # leafTurn: yellowish leaves toward green (hue 113 at L* 35-50, 118 in the scans). skinTurn/skinCalm: daylight faces sat at hue 30-45
    # and chroma 34-44, 31 faces in the scans at 54 and 24 (mostly fair skin; the darker faces 28-44, so the colour is only eased).
    # pineTurn: daylight yellow-greens under that (pines, lawns: hue 90-102 here, 102-120 to the camera), blind 13-2; reeds stay below it.
    'leafTurn': 8, 'pineTurn': 12, 'skinTurn': 15, 'skinCalm': 0.25,
    'midFloor': 0.25, 'liftToe': 0.06,
    # Contrast through the mid-tones, around each frame's own middle: matches the scans' local contrast (L* sd at
    # 5-25 px of a 960 px print: 6.8 real, 6.1 without).
    'midContrast': 0.35, 'lampContrast': 1.0,
    # The print's colour finish (Swift only), against the same 20 scans. Daylight: near-greys at L* 55-97 read b* -2.6
    # where the scans read about 0 to +1.5, and muted colours were weaker. Lamplight: dark near-greys read b* +4 to +8
    # beside warm things where the scans hold about -1.
    'vibrance': 0.5, 'highlightWarmth': 3.0, 'castFade': 0.25,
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
    # Warm colour left in the deepest shadows (fading in from L* 45 down to 12): real Gold 200 scans go near neutral there.
    # .45 and dayShadowCool 2.5 left daylight tones at L* 3-20 with two thirds of the scans' colour (3.4/6.2, scans 5.2/9.1);
    # .75 and 5 give 5.1/9.0. lampContrast 1: a quarter of a lamp-lit frame lies under L* 13 (scans 12), not 16.
    'shadowWarmth': 0.75,
    # Under a lamp the scans keep far more: chroma 7/12/18/26 at L* 8-14/14-20/20-28/28-38 at night (13/18/30/33 indoors), where .45
    # with castFade .6 left 4/5/10/23, grey-mauve shadows beside orange light. Now 9/13/18/28. Same-photo pairs, 4 blind judges: 29-0.
    # .95 after the 366 scans: chroma 19/29 at L* 10-20/20-32 under lamps.
    'lampShadowWarmth': 0.95,
    # Colour by brightness (Swift only), 366 scans. Warm things turn from red-brown to orange to gold as they brighten, pumpkins in
    # daylight as much as lamp-lit walls: lampGold/dayGold pull that way, lampGoldTop adds to it in the brightest lamp light, lampUmber
    # is the red-brown end. lampGlow: strong yellow before lamp light burns out. skyTurn: blues hue 248, the model 260 (violet).
    # skyWeakTurn: pale skies turn further; weak blues sit at hue 244 in 136 scans, strong ones at 250-257.
    # greenTurn/greenCalm: foliage greener and calmer. dayShadowCool: daylight shadow greys b* 3, the model 6.
    # Same-photo pairs against the look before all this, blind, votes for "more like the scans": lamps 16-0, daylight 11-4. Calming
    # greens further (chroma nearer the scans' median) went grey-olive and lost 6-10.
    # lampOrangeDensity: strong oranges deeper, L* 44 as in the scans, not 47.
    'lampGold': 0.6, 'lampGoldTop': 0.25, 'lampUmber': 0.8, 'dayGold': 0.35, 'lampGlow': 0.3, 'lampOrangeDensity': 0.8,
    # twigBlue: share of a pale blue sky's colour taken off darker things against it (branches kept 45% of it, 31% in the scans).
    'twigBlue': 0.6,
    'skyTurn': 9, 'skyWeakTurn': 6, 'greenTurn': 7, 'greenCalm': 0.5, 'dayShadowCool': 5,
    # Thin negatives scan grainier: at 2 stops under, shadow grain doubles (real Gold night scans: 2-3x a full exposure).
    'underGrainGain': 0.5,
    # Together with a high grain setting that made 8x: stop at 4x, and hold the colour speckle at its 2x level (it turned to confetti).
    'grainMost': 4, 'grainColourMost': 2,
    # Along the roll the lab's correction drifts (density, +/- amber-blue, green-magenta), a new point every ten minutes: neighbours match.
    'rollVariation': [0.03, 0.02],
    'scanGamma': S.SCAN_GAMMA.tolist(), 'styles': {k: {'contrast': v['contrast'], 'white': v['white']} for k, v in S.STYLES.items()},
    'curveLogH': LH.tolist(), 'curveDensity': curves.T.tolist(),
    'tests': ref,
}
json.dump(consts, open(os.path.join(OUT, 'gold200.json'), 'w'), indent=1)
print('wrote gold200.json; grey scans to', np.round(ref[0]['print'], 4))
