"""usage: python3 tools/ocean/make_wave_profile.py   bakes wave_profile.bin: hand-keyed breaking-wave cross-section,
512 x 128 RGBA float32, x = undisturbed position in wave heights, y = age."""
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
WIDTH, HEIGHT = 512, 128
S_MIN, S_MAX = -20.0, 10.0

# --------------------------------------------------------------------------------------------------
# CONTROL POINTS, in wave heights. x: positive to the shore. y: above still water.
# S is the undisturbed position of each material point; every key has one (x, y, foam, roller) per S.
# --------------------------------------------------------------------------------------------------
NAMES = ["tail", "far", "back3", "back2", "back1", "shldr", "crestB", "crest", "brow", "tip",
         "under", "face", "low", "toe", "trough", "ahead", "end"]
S = [-20, -12, -7.0, -4.0, -2.2, -1.1, -0.35, 0.25, 0.75, 1.15, 1.5, 1.85, 2.2, 2.65, 3.6, 5.5, 10]
ENDS = [(-20, 0, 0, 0), (-12, 0, 0, 0)]
END = [(10, 0, 0, 0)]


def key(*pts):
    return ENDS + list(pts) + END


FLAT = [(s, 0, 0, 0) for s in S]
KEYS = {
    0.00: FLAT,
    # low round swell
    0.15: key((-7, 0.00, 0, 0), (-4.0, 0.03, 0, 0), (-2.4, 0.13, 0, 0), (-1.4, 0.25, 0, 0), (-0.7, 0.33, 0, 0),
              (-0.1, 0.36, 0, 0), (0.4, 0.33, 0, 0), (0.85, 0.27, 0, 0), (1.25, 0.19, 0, 0), (1.65, 0.11, 0, 0),
              (2.1, 0.04, 0, 0), (2.7, -0.015, 0, 0), (3.7, -0.035, 0, 0), (5.6, -0.01, 0, 0)),
    0.25: key((-7, 0.005, 0, 0), (-4.0, 0.05, 0, 0), (-2.2, 0.17, 0, 0), (-1.2, 0.34, 0, 0), (-0.55, 0.49, 0, 0),
              (-0.02, 0.56, 0, 0), (0.35, 0.52, 0, 0), (0.65, 0.43, 0, 0), (0.95, 0.32, 0, 0), (1.25, 0.20, 0, 0),
              (1.6, 0.09, 0, 0), (2.15, -0.02, 0, 0), (3.3, -0.065, 0, 0), (5.4, -0.02, 0, 0)),
    # peaked crest
    0.35: key((-7, 0.01, 0, 0), (-4.0, 0.07, 0, 0), (-2.1, 0.22, 0, 0), (-1.1, 0.44, 0, 0), (-0.45, 0.66, 0, 0),
              (0.06, 0.77, 0, 0), (0.34, 0.72, 0, 0), (0.52, 0.60, 0, 0), (0.70, 0.45, 0, 0), (0.90, 0.30, 0, 0),
              (1.15, 0.15, 0, 0), (1.60, 0.00, 0, 0), (2.7, -0.09, 0, 0), (5.2, -0.025, 0, 0)),
    0.43: key((-7, 0.01, 0, 0), (-4.0, 0.075, 0, 0), (-2.0, 0.24, 0, 0), (-1.0, 0.49, 0, 0), (-0.36, 0.76, 0, 0),
              (0.16, 0.90, 0, 0), (0.45, 0.87, 0, 0), (0.62, 0.73, 0, 0), (0.71, 0.56, 0, 0), (0.80, 0.37, 0, 0),
              (0.98, 0.18, 0, 0), (1.35, 0.00, 0, 0), (2.4, -0.11, 0, 0), (5.0, -0.03, 0, 0)),
    # near-vertical face, break onset
    0.50: key((-7, 0.01, 0, 0), (-4.0, 0.08, 0, 0), (-2.0, 0.25, 0, 0), (-0.95, 0.52, 0, 0), (-0.22, 0.83, 0.05, 0),
              (0.36, 0.97, 0.6, 0.1), (0.70, 0.95, 1.0, 0.3), (0.92, 0.82, 0.9, 0.2), (0.92, 0.65, 0.2, 0),
              (0.95, 0.44, 0, 0), (1.07, 0.21, 0, 0), (1.38, 0.00, 0, 0), (2.4, -0.115, 0, 0), (4.9, -0.035, 0, 0)),
    # crest thrown forward
    0.56: key((-7, 0.012, 0, 0), (-4.0, 0.085, 0, 0), (-1.9, 0.26, 0, 0), (-0.80, 0.54, 0, 0), (0.05, 0.83, 0.2, 0),
              (0.70, 0.96, 1.0, 0.5), (1.18, 0.90, 1.0, 0.8), (1.42, 0.69, 1.0, 0.8), (1.27, 0.64, 0.7, 0.3),
              (1.14, 0.46, 0.15, 0), (1.23, 0.22, 0, 0), (1.62, 0.00, 0, 0), (2.55, -0.11, 0, 0), (5.0, -0.035, 0, 0)),
    0.62: key((-7, 0.014, 0, 0), (-4.0, 0.09, 0, 0), (-1.75, 0.27, 0, 0), (-0.55, 0.54, 0.1, 0), (0.33, 0.78, 0.5, 0.15),
              (1.02, 0.89, 1.0, 0.8), (1.62, 0.73, 1.0, 1.0), (1.93, 0.48, 1.0, 1.0), (1.77, 0.34, 1.0, 0.8),
              (1.66, 0.24, 0.8, 0.4), (1.76, 0.11, 0.6, 0.2), (2.08, -0.005, 0.3, 0), (2.85, -0.10, 0, 0), (5.1, -0.033, 0, 0)),
    # tumbling roller
    0.70: key((-7, 0.018, 0, 0), (-3.9, 0.095, 0, 0), (-1.6, 0.27, 0.05, 0), (-0.30, 0.46, 0.35, 0), (0.60, 0.63, 0.9, 0.4),
              (1.25, 0.77, 1.0, 1.0), (1.80, 0.74, 1.0, 1.0), (2.18, 0.57, 1.0, 1.0), (2.32, 0.34, 1.0, 1.0),
              (2.33, 0.16, 1.0, 0.8), (2.45, 0.05, 0.9, 0.5), (2.72, -0.025, 0.3, 0.1), (3.6, -0.07, 0, 0), (5.6, -0.025, 0, 0)),
    0.77: key((-7, 0.02, 0, 0), (-3.8, 0.095, 0, 0), (-1.4, 0.24, 0.15, 0), (-0.02, 0.38, 0.55, 0), (0.98, 0.49, 0.9, 0.3),
              (1.62, 0.60, 1.0, 0.8), (2.18, 0.61, 1.0, 1.0), (2.55, 0.48, 1.0, 1.0), (2.72, 0.30, 1.0, 1.0),
              (2.78, 0.16, 1.0, 0.8), (2.88, 0.07, 0.9, 0.4), (3.18, -0.01, 0.3, 0.1), (4.0, -0.045, 0, 0), (5.9, -0.015, 0, 0)),
    # low foamy bore, back sloping away
    0.85: key((-6.6, 0.02, 0, 0), (-3.4, 0.085, 0.05, 0), (-0.9, 0.20, 0.35, 0), (0.55, 0.30, 0.6, 0), (1.55, 0.39, 0.8, 0.2),
              (2.16, 0.47, 0.95, 0.5), (2.62, 0.48, 1.0, 0.8), (2.92, 0.41, 1.0, 0.8), (3.08, 0.28, 1.0, 0.8),
              (3.16, 0.15, 1.0, 0.6), (3.26, 0.05, 0.9, 0.3), (3.50, -0.012, 0.3, 0), (4.4, -0.025, 0, 0), (6.2, -0.006, 0, 0)),
    # dying bore: material points drift back so the return to flat is slow
    0.92: key((-6.9, 0.009, 0, 0), (-3.7, 0.045, 0.02, 0), (-1.6, 0.10, 0.2, 0), (-0.35, 0.15, 0.35, 0), (0.55, 0.20, 0.45, 0),
              (1.25, 0.245, 0.55, 0.15), (1.80, 0.25, 0.6, 0.25), (2.20, 0.21, 0.6, 0.25), (2.48, 0.145, 0.6, 0.25),
              (2.70, 0.08, 0.55, 0.15), (2.93, 0.03, 0.45, 0.05), (3.30, -0.004, 0.15, 0), (4.2, -0.012, 0, 0), (5.8, -0.003, 0, 0)),
    1.00: FLAT,
}


def pchip(x, y, xi):
    """Monotone cubic (Fritsch-Carlson) along axis 0; y may be (n,) or (n, ...)."""
    x, y, xi = np.asarray(x, float), np.asarray(y, float), np.asarray(xi, float)
    y2 = y.reshape(len(x), -1)
    h = np.diff(x)[:, None]
    d = np.diff(y2, axis=0) / h
    m = np.zeros_like(y2)
    w1, w2 = 2 * h[1:] + h[:-1], h[1:] + 2 * h[:-1]
    with np.errstate(divide="ignore", invalid="ignore"):
        hm = (w1 + w2) / (w1 / d[:-1] + w2 / d[1:])
    m[1:-1] = np.where(d[:-1] * d[1:] > 0, hm, 0.0)
    m[0], m[-1] = d[0], d[-1]
    i = np.clip(np.searchsorted(x, xi, side="right") - 1, 0, len(x) - 2)
    hi = h[i]
    t = ((xi - x[i]) / hi[..., 0])[..., None]
    t2, t3 = t * t, t * t * t
    r = ((2 * t3 - 3 * t2 + 1) * y2[i] + (t3 - 2 * t2 + t) * hi * m[i]
         + (-2 * t3 + 3 * t2) * y2[i + 1] + (t3 - t2) * hi * m[i + 1])
    return r.reshape(xi.shape + y.shape[1:])


def catmull_rom(p, n=96):
    """Centripetal Catmull-Rom through p; returns dense points and the arc length at each knot."""
    q = np.vstack([2 * p[0] - p[1], p, 2 * p[-1] - p[-2]])
    out, knots = [p[:1]], [0]
    for i in range(1, len(q) - 2):
        p0, p1, p2, p3 = q[i - 1:i + 3]
        t1 = np.linalg.norm(p1 - p0) ** 0.5
        t2 = t1 + np.linalg.norm(p2 - p1) ** 0.5
        t3 = t2 + np.linalg.norm(p3 - p2) ** 0.5
        t = np.linspace(t1, t2, n)[1:, None]
        a1 = (t1 - t) / t1 * p0 + t / t1 * p1
        a2 = (t2 - t) / (t2 - t1) * p1 + (t - t1) / (t2 - t1) * p2
        a3 = (t3 - t) / (t3 - t2) * p2 + (t - t2) / (t3 - t2) * p3
        b1 = (t2 - t) / t2 * a1 + t / t2 * a2
        b2 = (t3 - t) / (t3 - t1) * a2 + (t - t1) / (t3 - t1) * a3
        c = (t2 - t) / (t2 - t1) * b1 + (t - t1) / (t2 - t1) * b2
        out.append(c)
        knots.append(knots[-1] + len(c))
    dense = np.vstack(out)
    length = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(dense, axis=0), axis=1))])
    return dense, length, length[knots]


def bake():
    ages = np.array(sorted(KEYS))
    table = np.array([KEYS[a] for a in ages], float)
    assert table.shape[1:] == (len(S), 4)
    cols = np.linspace(S_MIN, S_MAX, WIDTH)
    rows = np.linspace(0, 1, HEIGHT)
    ctrl = pchip(ages, table, rows)
    tex = np.zeros((HEIGHT, WIDTH, 4))
    for r in range(HEIGHT):
        dense, length, knot_len = catmull_rom(ctrl[r, :, :2])
        at = pchip(S, knot_len, cols)
        tex[r, :, 0] = np.interp(at, length, dense[:, 0]) - cols
        tex[r, :, 1] = np.interp(at, length, dense[:, 1])
        tex[r, :, 2:] = np.clip(pchip(S, ctrl[r, :, 2:], cols), 0, 1)
    # feather the outer 2 H so both ends and the flat rows are exactly zero
    edge = np.clip(np.minimum(cols - S_MIN, S_MAX - cols) / 2.0, 0, 1)
    tex *= (edge * edge * (3 - 2 * edge))[None, :, None]
    tex[[0, 1, -1]] = 0
    tex[:, [0, -1]] = 0
    tex[np.abs(tex) < 1e-7] = 0
    return tex.astype("<f4")


bake().tofile(ROOT / "resources/ocean/wave_profile.bin")
