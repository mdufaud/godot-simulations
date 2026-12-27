"""usage: python3 tools/ocean/make_billow.py   bakes resources/ocean/foam_billow.bin."""
from pathlib import Path

import numpy as np

SIZE = 1024
ROOT = Path(__file__).resolve().parents[2]
rng = np.random.default_rng(23)


def wrapped_noise(size, cells):
	grid = rng.random((cells, cells)).astype(np.float32)
	u = np.arange(size) * cells / size
	i = u.astype(int)
	f = (u - i).astype(np.float32)
	f = f * f * (3 - 2 * f)
	a = grid[i % cells] * (1 - f)[:, None] + grid[(i + 1) % cells] * f[:, None]
	return a[:, i % cells] * (1 - f) + a[:, (i + 1) % cells] * f


def window(size, x, y, reach):
	ix = np.arange(int(x) - reach, int(x) + reach + 2)
	iy = np.arange(int(y) - reach, int(y) + reach + 2)
	return np.ix_(iy % size, ix % size), np.hypot(ix - x, (iy - y)[:, None])


# Heaped spheres: rounded tops, creased hollows.
billow = np.zeros((SIZE, SIZE), np.float32)
for r_lo, r_hi, count in ((0.1, 0.19, 34), (0.05, 0.1, 110), (0.025, 0.05, 260)):
	for _ in range(count):
		x, y = rng.random(2) * SIZE
		radius = rng.uniform(r_lo, r_hi) * SIZE
		at, dist = window(SIZE, x, y, int(radius) + 1)
		dome = np.sqrt(np.clip(1 - (dist / radius) ** 2, 0, 1)) * (radius / (0.19 * SIZE)) ** 0.5
		billow[at] = np.maximum(billow[at], (dome * rng.uniform(0.75, 1.0)).astype(np.float32))
billow += (wrapped_noise(SIZE, 23) - 0.5) * 0.18
billow = np.clip((billow - np.quantile(billow, 0.02)) / (np.quantile(billow, 0.98) - np.quantile(billow, 0.02)), 0, 1)
(billow * 255 + 0.5).astype(np.uint8).tofile(ROOT / "resources/ocean/foam_billow.bin")
