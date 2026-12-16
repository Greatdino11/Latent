import sys, numpy as np
import os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from film import *
CC = np.array([[115,82,68],[194,150,130],[98,122,157],[87,108,67],[133,128,177],[103,189,170],[214,126,44],[80,91,166],
 [193,90,99],[94,60,108],[157,188,64],[224,163,46],[56,61,150],[70,148,73],[175,54,60],[231,199,31],[187,86,149],[8,133,161],
 [243,243,242],[200,200,200],[160,160,160],[122,122,121],[85,85,85],[52,52,52]]) / 255.0
NAMES = ['dark skin','light skin','blue sky','foliage','blue flower','bluish green','orange','purplish blue','moderate red',
 'purple','yellow green','orange yellow','blue','green','red','yellow','magenta','cyan','white','n8','n6.5','n5','n3.5','black']
lin = np.where(CC <= 0.04045, CC / 12.92, ((CC + 0.055) / 1.055) ** 2.4) * (0.18 / 0.1946)
img = np.repeat(np.repeat(lin.reshape(4, 6, 3), 24, 0), 24, 1)            # 24-px patches
def lab(rgb):
    xyz = rgb @ SRGB2XYZ.T; w = np.array([0.9505, 1.0, 1.089])
    f = lambda t: np.where(t > 0.008856, np.cbrt(t), 7.787 * t + 16 / 116)
    fx, fy, fz = [f(xyz[..., i] / w[i]) for i in range(3)]
    return np.stack([116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)], -1)
def patches(out): return out.reshape(4, 24, 6, 24, 3)[:, 8:16, :, 8:16].mean((1, 3)).reshape(24, 3)
D = develop(img, 30, grain=0, halation=0)
ref = lab(patches(print_simple(D)))
orig = lab(lin * (0.24 / 0.18))
def chroma(L): return np.hypot(L[:, 1], L[:, 2])
def hue(L): return np.degrees(np.arctan2(L[:, 2], L[:, 1]))

BASE = FILM_DYES.copy(); PEAKS = WL[BASE.argmax(1)]
def set_spread(b):
    global FILM_DYES, MF, PRINTER, SLOPE
    FILM_DYES = np.stack([np.interp(PEAKS[c] + (WL - PEAKS[c]) / b, WL, BASE[c]) for c in range(3)])
    MF = np.array([[np.interp(x, WL, FILM_DYES[c]) for c in range(3)] for x in STATUS_M])
    rebuild_layers(); SLOPE = np.ones(3); PRINTER = solve_printer(D_REF); calibrate_slope()

if __name__ == '__main__':
    print('spread  median chroma ratio  cyan  blue-sky  skin-hue-shift  max neutral tint')
    for b in (1.0, 1.2, 1.4, 1.6, 1.8, 2.0):
        set_spread(b)
        L = lab(patches(print_paper(D)))
        r = chroma(L[:18]) / np.maximum(chroma(ref[:18]), 1e-3)
        tint = chroma(L[18:]).max()
        print('%.1f     %.2f                 %.2f  %.2f      %+5.1f°          %.1f' % (b, np.median(r), r[17], r[2],
              (hue(L)[1] - hue(ref)[1] + 180) % 360 - 180, tint))
