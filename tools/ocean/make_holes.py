"""usage: python3 tools/ocean/make_holes.py   bakes resources/ocean/foam_holes.bin: age at which a texel of foam becomes a hole."""
from pathlib import Path

import numpy as np

SIZE, TILE_M = 2048, 32.0
TEXEL = TILE_M / SIZE
ROOT = Path(__file__).resolve().parents[2]
rng = np.random.default_rng(11)

axis = np.arange(SIZE) * TEXEL
gx, gy = np.meshgrid(axis, axis)


def wrapped_noise(cells):
	grid = rng.random((cells, cells)).astype(np.float32)
	u = np.arange(SIZE) * cells / SIZE
	i = u.astype(int)
	f = (u - i).astype(np.float32)
	f = f * f * (3 - 2 * f)
	a = grid[i % cells] * (1 - f)[:, None] + grid[(i + 1) % cells] * f[:, None]
	return a[:, i % cells] * (1 - f) + a[:, (i + 1) % cells] * f


# Ragged outlines: the distance is measured from a slightly displaced texel.
warp_x = (wrapped_noise(160) - 0.5) * 0.09 + (wrapped_noise(420) - 0.5) * 0.03
warp_y = (wrapped_noise(160) - 0.5) * 0.09 + (wrapped_noise(420) - 0.5) * 0.03
birth = np.full((SIZE, SIZE), 9.0, np.float32)
# spacing m, final radius m, first and last birth age
for spacing, r_lo, r_hi, t_lo, t_hi in ((0.27, 0.05, 0.125, 0.0, 0.85), (1.05, 0.2, 0.45, 0.1, 0.75)):
	side = int(TILE_M / spacing)
	for cy in range(side):
		for cx in range(side):
			x, y = (np.array([cx, cy]) + rng.random(2)) * TILE_M / side
			t = rng.uniform(t_lo, t_hi)
			growth = rng.uniform(r_lo, r_hi) / (1.0 - t)
			reach = int(min(growth * 1.6, 1.0) / TEXEL) + 4
			ix = np.arange(int(x / TEXEL) - reach, int(x / TEXEL) + reach + 1)
			iy = np.arange(int(y / TEXEL) - reach, int(y / TEXEL) + reach + 1)
			window = np.ix_(iy % SIZE, ix % SIZE)
			dx = ix * TEXEL - x + warp_x[window]
			dy = (iy * TEXEL - y)[:, None] + warp_y[window]
			value = (t + np.sqrt(dx * dx + dy * dy) / growth).astype(np.float32)
			birth[window] = np.minimum(birth[window], value)
# Histogram equalised: the share of texels above a level L is then 1 - L.
order = np.argsort(birth, axis=None, kind="stable")
flat = np.empty(SIZE * SIZE, np.float32)
flat[order] = (np.arange(SIZE * SIZE) + 0.5) / (SIZE * SIZE)
field = flat.reshape(SIZE, SIZE)
# Second channel: how fast that age changes per metre, smoothed, to turn an age margin into a distance.
slope = np.hypot(np.roll(field, -3, 1) - np.roll(field, 3, 1), np.roll(field, -3, 0) - np.roll(field, 3, 0)) / (6 * TEXEL)
for axis_index in (0, 1):
	slope = sum(np.roll(slope, k, axis_index) for k in range(-8, 9)) / 17
np.stack([field, slope], -1).astype(np.float16).tofile(ROOT / "resources/ocean/foam_holes.bin")
