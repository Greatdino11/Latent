"""Real Gold 200 grain, cut from flat sky in lab scans and quilted into a seamless texture for the app.

    python3 -I tools/film/grain_texture.py <35mm scan.jpg> [...]
    python3 -I tools/film/grain_texture.py --coarse    (put back the coarse clumping in the existing texture)
    python3 -I tools/film/grain_texture.py --even      (re-even the existing texture's grain strength)

The scans are full-frame 35 mm lab scans (long side = 36 mm). Grain is taken as what's left of log light after
removing the picture (a small blur), sign-flipped so it reads as density like the app's grain, and each patch is
scaled to unit strength: the app keeps the fitted amplitude model (how grain grows with density) and takes only the
texture from here - its clumping, shape and the way the three colours speckle together.

Writes Latent/Film/Physical/gold200-grain.png (8-bit RGB, value = 128 + 32 x grain, unit std per channel) and
prints the pixel size to put in gold200.json as grainTextureMicrons.
"""
import json, os, sys, numpy as np
from PIL import Image

Image.MAX_IMAGE_PIXELS = None
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', '..', 'Latent', 'Film', 'Physical', 'gold200-grain.png')
SIZE, PATCH = 1024, 96                         # texture side; patches overlap by half
HOP = PATCH // 2


def gauss(a, s):
    """Separable Gaussian blur (reflect edges), last axis = channels."""
    r = int(3 * s) + 1; x = np.arange(-r, r + 1); k = np.exp(-0.5 * (x / s) ** 2); k /= k.sum()
    p = np.pad(a, ((r, r), (0, 0), (0, 0)), mode='reflect')
    a = sum(k[i] * p[i:i + a.shape[0]] for i in range(2 * r + 1))
    p = np.pad(a, ((0, 0), (r, r), (0, 0)), mode='reflect')
    return sum(k[i] * p[:, i:i + a.shape[1]] for i in range(2 * r + 1))


def patches(path, rng, want=400):
    img = Image.open(path).convert('RGB')
    a = np.asarray(img, np.float32) / 255
    lin = np.where(a <= 0.04045, a / 12.92, ((a + 0.055) / 1.055) ** 2.4)
    logv = np.log10(np.maximum(lin, 1e-4))
    grain = -(logv - gauss(logv, 6.0))                         # density-like: darker = positive
    y = lin @ np.array([0.2126, 0.7152, 0.0722], np.float32)
    # flat, bright areas (sky): little picture structure left after a wide blur, and no outliers in the grain
    low = gauss(logv, 6.0).mean(2)
    gy, gx = np.gradient(low)
    structure = gauss(np.hypot(gx, gy)[..., None], 8)[..., 0]
    energy = gauss((grain.mean(2) ** 2)[..., None], 12)[..., 0] ** 0.5
    ok = (y > 0.25) & (y < 0.9) & (structure < 0.0015)
    if ok.sum() < PATCH * PATCH: return []
    med = np.median(energy[ok])
    ok &= (energy > 0.7 * med) & (energy < 1.4 * med)
    # a patch qualifies if all of it is flat
    okf = gauss(ok[..., None].astype(np.float32), PATCH / 4)[..., 0]
    ys, xs = np.nonzero(okf > 0.995)
    keep = (ys > PATCH) & (ys < ok.shape[0] - PATCH) & (xs > PATCH) & (xs < ok.shape[1] - PATCH)
    ys, xs = ys[keep], xs[keep]
    out = []
    for i in rng.permutation(len(ys))[:want * 4]:
        y0, x0 = ys[i] - PATCH // 2, xs[i] - PATCH // 2
        if not ok[y0:y0 + PATCH, x0:x0 + PATCH].all(): continue
        p = grain[y0:y0 + PATCH, x0:x0 + PATCH].copy()
        p -= p.mean((0, 1))
        p /= (p @ np.array([0.2126, 0.7152, 0.0722], np.float32)).std() + 1e-9   # unit luminance grain
        out.append(p)
        if len(out) >= want: break
    print('%s: %d patches' % (os.path.basename(path), len(out)))
    return out


def quilt(ps, rng):
    """Overlapping patches on a torus with sine windows (their squares sum to one), so strength stays even and the
    texture tiles without seams. Each patch is used in a random flip/rotation."""
    w1 = np.sin(np.pi * (np.arange(PATCH) + 0.5) / PATCH)
    w = (w1[:, None] * w1[None, :])[..., None]
    tex = np.zeros((SIZE, SIZE, 3), np.float64)
    for gy in range(0, SIZE, HOP):
        for gx in range(0, SIZE, HOP):
            p = ps[rng.integers(len(ps))]
            p = np.rot90(p, rng.integers(4))
            if rng.integers(2): p = p[:, ::-1]
            yy = (np.arange(PATCH) + gy) % SIZE; xx = (np.arange(PATCH) + gx) % SIZE
            tex[np.ix_(yy, xx)] += w * p
    tex = even(tex)
    tex -= tex.mean((0, 1))
    return tex / tex.std((0, 1))                                # unit std per channel


def window_power():
    """Sum of squared windows at each texel. SIZE isn't a multiple of HOP, so the last row and column of patches wrap
    over the first and that band gets a third window: stronger grain in one row and one column, which every repeat of
    the texture in the app carried, drawing a faint grid at high grain."""
    w1 = np.sin(np.pi * (np.arange(PATCH) + 0.5) / PATCH) ** 2
    line = np.zeros(SIZE)
    for g in range(0, SIZE, HOP):
        line[(np.arange(PATCH) + g) % SIZE] += w1
    return line[:, None] * line[None, :]


def even(tex):
    """Divide out the uneven window power so grain strength is the same everywhere."""
    return tex / np.sqrt(window_power() / window_power().mean())[..., None]


COARSE_SHARED = 0.67                           # colour channels' common share of coarse grain (lab scans at 48 um)


def coarse(tex, um, rng):
    """Put back the clumping that removing the picture (gauss 6 px) took out with it. Grain is random, so its power is
    flat toward low frequencies: real Gold 200 negatives hold it flat down to the largest size measured (72 um), while
    this texture fell to 4% below 3 cycles/mm. Adds noise that fills the gap up to the texture's own 12-25 cycles/mm
    level, so running it twice changes nothing much."""
    n = tex.shape[0]; f = np.hypot(*np.meshgrid(np.fft.fftfreq(n, um / 1000), np.fft.fftfreq(n, um / 1000)))
    ring = np.minimum((f / 1.0).astype(int), 40); shared = np.fft.fft2(rng.standard_normal((n, n))); out = tex.copy()
    for c in range(3):
        F = np.fft.fft2(tex[..., c]); P = np.abs(F) ** 2 / n / n
        rad = np.bincount(ring.ravel(), P.ravel()) / np.bincount(ring.ravel()); level = P[(f > 12) & (f < 25)].mean()
        gap = np.maximum(level - np.interp(f, np.arange(41) + 0.5, rad), 0) * (f < 14)
        own = np.fft.fft2(rng.standard_normal((n, n)))
        noise = np.sqrt(COARSE_SHARED) * shared + np.sqrt(1 - COARSE_SHARED) * own
        out[..., c] += np.fft.ifft2(noise * np.sqrt(gap)).real
    out -= out.mean((0, 1))
    return out / out.std((0, 1))


if __name__ == '__main__':
    if sys.argv[1:] == ['--coarse']:
        t = (np.asarray(Image.open(OUT), np.float64) - 128) / 32
        um = json.load(open(os.path.join(os.path.dirname(OUT), 'gold200.json')))['grainTextureMicrons']
        t = coarse(t, um, np.random.default_rng(11))
        Image.fromarray(np.clip(np.round(128 + 32 * t), 0, 255).astype(np.uint8)).save(OUT, optimize=True)
        sys.exit('coarse grain added to %s' % os.path.relpath(OUT))
    if sys.argv[1:] == ['--even']:                              # fix an already-written texture in place
        t = (np.asarray(Image.open(OUT), np.float64) - 128) / 32
        t = even(t); t -= t.mean((0, 1)); t /= t.std((0, 1))
        Image.fromarray(np.clip(np.round(128 + 32 * t), 0, 255).astype(np.uint8)).save(OUT, optimize=True)
        sys.exit('evened %s' % os.path.relpath(OUT))
    rng = np.random.default_rng(7)
    ps = [p for path in sys.argv[1:] for p in patches(path, rng)]
    if len(ps) < 50: sys.exit('not enough flat sky found (%d patches)' % len(ps))
    tex = coarse(quilt(ps, rng), 36000 / max(Image.open(sys.argv[1]).size), rng)
    c = np.corrcoef(tex.reshape(-1, 3).T)
    print('patches %d; channel correlation r-g %.2f g-b %.2f r-b %.2f' % (len(ps), c[0, 1], c[1, 2], c[0, 2]))
    Image.fromarray(np.clip(np.round(128 + 32 * tex), 0, 255).astype(np.uint8)).save(OUT, optimize=True)
    w, h = Image.open(sys.argv[1]).size
    print('wrote %s; grainTextureMicrons = %.3f' % (os.path.relpath(OUT), 36000 / max(w, h)))
