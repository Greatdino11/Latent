"""Prototype: C-41 colour development as reaction and diffusion, in place of the fitted cross-talk matrix.

Emulsion, top to bottom: blue-, green- and red-sensitive records, each a fast, medium and slow emulsion, with two
inert interlayers. Through 3:15 in the developer, in each emulsion:
  latent image  f = Phi((log H - mu) / s)         share of silver-halide grains that light made developable
  development   dx/dt = KD (1 - x) / (1 + I)      share of those reduced to silver, held back by inhibitor I
  dye           oxidised developer meets coupler; dye = Q f x
  inhibitor     released with the dye by DIR couplers (rho per record); diffuses through the gelatin, sideways and
                between layers, and washes out through the surface into the bath
Known: Kodak's neutral curves (E-7022), C-41 time. Typical textbook values, not Gold's: layer thickness, diffusion,
KD. Not published, and not recoverable from neutral curves alone: rho.

Tested 2026-12-21 on the gold200-dataset's three real negatives (fit on two scenes, predict the third; every model
given its own best 3x3 scanner matrix and light balance): colour error 0.049 density at rho = 100 against 0.054 for
the shipped cross-talk matrix, 0.053 with no cross-talk. Real (100 image tiles, 95% interval excludes zero) but about
2% of light, too small to see, and rho anywhere from 30 to 300 does about as well. So the app does not use this."""
import os, sys, numpy as np
from math import erf
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

T_DEV = 195.0; DT = 2.5; KD = 0.012       # s, s, 1/s
DIFF = 10.0; H_UM = 1.8                    # inhibitor diffusion in wet gelatin (um^2/s), sublayer thickness
NODE = [8, 9, 10, 4, 5, 6, 0, 1, 2]        # node of (R fast, mid, slow, G .., B ..); 3 and 7 are interlayers
NN = 11
_e = np.vectorize(erf); PHI = lambda z: 0.5 * (1 + _e(z / np.sqrt(2)))

def z_operator(extra=0.0, dt=DT):
    """One implicit step of diffusion through the thickness: open surface (bath), sealed base."""
    k = DIFF / H_UM ** 2; L = np.zeros((NN, NN))
    for i in range(NN):
        if i > 0: L[i, i - 1] += k; L[i, i] -= k
        else: L[i, i] -= 2 * k
        if i < NN - 1: L[i, i + 1] += k; L[i, i] -= k
    return np.linalg.inv(np.eye(NN) - dt * (L - extra * np.eye(NN)))

def latent(lh, P):
    """lh (N,3) -> developable share per sublayer (N,9). P: (9,3) = mu, s, Q."""
    return PHI((np.repeat(lh, 3, 1) - P[:, 0]) / P[:, 1])

def develop(lh, P, rho, time=T_DEV, lateral=None, full=False):
    """lh (N,3) log exposure (R,G,B records) -> dye per record (N,3). lateral: um per sample along N (else uniform)."""
    f = latent(lh, P); x = np.zeros_like(f); I = np.zeros((len(lh), NN)); Z = z_operator()
    rh = np.repeat(rho, 3); Q = P[:, 2]
    if lateral:
        w = 2 * np.pi * np.fft.rfftfreq(len(lh), lateral); G = 1 / (1 + DT * DIFF * w ** 2)
    for _ in range(int(round(time / DT))):
        dx = (1 - x) * (1 - np.exp(-DT * KD / (1 + I[:, NODE])))
        x += dx
        I[:, NODE] += rh * Q * f * dx
        I = I @ Z.T
        if lateral: I = np.fft.irfft(np.fft.rfft(I, axis=0) * G[:, None], len(lh), axis=0)
    dye = (Q * f * x).reshape(-1, 3, 3).sum(2)
    return (dye, f, x) if full else dye

def fit_neutral(LH, target, rho, P=None, iters=40):
    """Emulsion speeds, spreads and coupler loads that give the measured neutral curves at this inhibitor strength."""
    n = np.repeat(LH[:, None], 3, 1); top = target.max(0)
    if P is None:
        P = np.zeros((9, 3))
        for r in range(3):
            a = np.interp([0.12, 0.4, 0.8], target[:, r] / top[r], LH)
            P[3 * r:3 * r + 3] = np.stack([a, [0.35] * 3, [top[r] * 0.45] * 3], 1)
    enc = lambda P: np.concatenate([P[:, 0], np.log(P[:, 1]), np.log(P[:, 2])])
    dec = lambda q: np.stack([q[:9], np.exp(np.clip(q[9:18], -2.3, 0.3)), np.exp(np.clip(q[18:], -6, 3))], 1)
    q0 = q = enc(P); lam = 1e-2
    res = lambda q: np.concatenate([(develop(n, dec(q), rho) - target).ravel(), 0.01 * (q - q0)])
    r = res(q)
    for _ in range(iters):
        J = np.stack([(res(q + 1e-3 * e) - r) / 1e-3 for e in np.eye(27)], 1)
        s = np.linalg.solve(J.T @ J + lam * np.eye(27), -J.T @ r); r2 = res(q + s)
        if r2 @ r2 < r @ r:
            done = r @ r - r2 @ r2 < 1e-7; q, r, lam = q + s, r2, lam / 3
            if done: break
        else: lam *= 5
    P = dec(q); return P, develop(n, P, rho) - target

def crosstalk(P, rho, level, d=0.1):
    """Local interimage matrix at a grey of log exposure `level`, in the current model's units: log exposure lost by
    layer i (row) per unit log exposure added to layer j (column)."""
    g = np.full((1, 3), level)
    slope = (develop(g + d, P, rho) - develop(g - d, P, rho))[0] / (2 * d)
    M = np.zeros((3, 3))
    for j in range(3):
        e = np.zeros(3); e[j] = d
        M[:, j] = -(develop(g + e, P, rho) - develop(g - e, P, rho))[0] / (2 * d) / np.maximum(slope, 1e-6)
    return M

if __name__ == '__main__':
    import film as F, time as clock
    t0 = clock.time(); np.set_printoptions(precision=3, suppress=True, linewidth=150)
    LH = np.linspace(-3.6, 1.0, 60)
    target = np.stack([np.interp(LH, F._LH, F.FILM_LAYER[:, k]) for k in range(3)], 1).clip(0)
    print('dye at top of curve', target.max(0)); fits = {}
    P = None
    for name, s in (('none', 0.0), ('weak', 40.0), ('medium', 120.0), ('strong', 300.0)):
        rho = np.full(3, s); P, err = fit_neutral(LH, target, rho, P); fits[name] = (P, rho)
        print('\n%s inhibitor: neutral curves fit to rms %.4f, worst %.4f density' % (name, np.sqrt((err ** 2).mean()), np.abs(err).max()))
        for st in (-2, 0, 3):
            M = crosstalk(P, rho, F.LOGH_REF + st * 0.301); np.fill_diagonal(M, 0); print('  cross-talk at %+d stops' % st, M.round(3).tolist())
    print('\ncurrent fitted matrix', F.INTERIMAGE.tolist())
    P, rho = fits['medium']
    # an edge: 1 stop step, uniform light otherwise
    px = 2.0; n = 512; x = (np.arange(n) - n / 4) * px; lh = np.full((n, 3), F.LOGH_REF); lh[(np.arange(n) >= n // 4) & (np.arange(n) < 3 * n // 4)] += 0.301
    d = develop(lh, P, rho, lateral=px); lo, hi = d[0], d[n // 2]; edge = d[n // 4:n // 2] - hi
    print('\nedge, 1 stop: overshoot %s of the step; falls to 1/e in %s um' % ((edge[0] / (hi - lo)).round(3), [float(px * np.argmax(edge[:, k] < edge[0, k] / np.e)) for k in range(3)]))
    # pushing: same exposure, longer in the developer
    g = np.full((3, 3), F.LOGH_REF) + np.array([[-.301], [0], [.301]])
    for name, sec in (('normal 3:15', 195), ('push 1 3:45', 225), ('push 2 4:15', 255)):
        a = develop(g, P, rho, time=sec); print('%-12s grey dye' % name, a[1], ' contrast', (a[2] - a[0]) / .602)
    # grain: binomial count of developed grains; grain volume ~ 1/speed, so its dye ~ 1/speed too
    lv = F.LOGH_REF + np.arange(-3, 6) * .301; dye, f, xx = develop(np.repeat(lv[:, None], 3, 1), P, rho, full=True)
    p = f * xx; big = 10 ** -(P[:, 0] - P[:, 0].reshape(3, 3).min(1).repeat(3))
    var = (P[:, 2] * big * p * (1 - p)).reshape(-1, 3, 3).sum(2); sd = np.sqrt(var)
    print('\nstops ', np.arange(-3, 6)); print('dye G ', dye[:, 1]); print('grain G (chemistry, grey = 1)', sd[:, 1] / sd[3, 1])
    import scan as S
    print('grain G (current, grey = 1)  ', (lambda v: v / v[3])(S.grain_amp(S.scan_density(np.repeat(lv[:, None], 3, 1))[:, 1], 1.0)))
    # a colour chart through both developments and the same scanner, at several exposures
    import io, contextlib
    with contextlib.redirect_stdout(io.StringIO()): import checker as C
    def finish(A):
        T = 10 ** -(F.FILM_DMIN + A @ F.FILM_DYES); return -np.log10(np.maximum((T @ S.SCAN_BANDS.T) / (S.BASE_T @ S.SCAN_BANDS.T), 1e-6))
    def new(lh, P, rho): return finish(develop(lh, P, rho))
    def old(lh): n = np.clip(lh, S.TOE, S.SHOULDER); return S.scan_density(lh - n @ S.M_INTER.T)
    def look(d, gain): return C.lab(S.scan_curve(d, 'noritsu', gain))
    print('\nchart: median chroma (18 colours), and dE from the current model')
    print('stops        ' + ''.join('%14d' % st for st in (-2, -1, 0, 2, 3)))
    rows = {'current': [look(old(np.log10(F.exposure(C.lin * 2.0 ** st))), 2.0 ** -st) for st in (-2, -1, 0, 2, 3)]}
    for k, (P, rho) in fits.items(): rows[k] = [look(new(np.log10(F.exposure(C.lin * 2.0 ** st)), P, rho), 2.0 ** -st) for st in (-2, -1, 0, 2, 3)]
    for k, r in rows.items():
        print('%-12s' % k + ''.join('%7.1f (%4.1f)' % (np.median(C.chroma(L[:18])), np.median(np.linalg.norm(L - c, axis=1))) for L, c in zip(r, rows['current'])))
    print('%.0f s' % (clock.time() - t0))
