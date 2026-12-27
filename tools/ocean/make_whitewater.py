"""usage: python3 tools/ocean/make_whitewater.py   bakes whitewater_atlas.bin: 2x2 variants, R puff opacity, G splash drops, BA puff normal."""
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
N = 512
rng = np.random.default_rng(5)
yy, xx = (np.mgrid[0:N, 0:N] + 0.5) / N * 2 - 1


def fbm(cells, octaves=5):
	out = np.zeros((N, N)); amp = 1.0; total = 0.0
	for o in range(octaves):
		c = cells * 2 ** o
		g = rng.random((c + 1, c + 1))
		u = np.arange(N) * c / N; i = u.astype(int); f = u - i; f = f * f * (3 - 2 * f)
		a = g[i] * (1 - f)[:, None] + g[i + 1] * f[:, None]
		out += amp * (a[:, i] * (1 - f) + a[:, i + 1] * f); total += amp; amp *= 0.55
	return out / total


def blur(a, s):
	f = np.fft.rfft2(a); ky = np.fft.fftfreq(N)[:, None]; kx = np.fft.rfftfreq(N)[None]
	return np.fft.irfft2(f * np.exp(-2 * (np.pi * s) ** 2 * (kx ** 2 + ky ** 2)), (N, N))


tiles = []
for _ in range(4):
	h = np.full((N, N), -1.0)
	for _ in range(260):
		a, d = rng.random() * 2 * np.pi, abs(rng.normal()) * 0.33
		r = rng.uniform(0.05, 0.2) * (1.15 - min(d, 0.8))
		x, y = np.cos(a) * d, np.sin(a) * d * 0.85
		q = r * r - (xx - x) ** 2 - (yy - y) ** 2
		h = np.maximum(h, np.where(q > 0, np.sqrt(np.maximum(q, 0)) + 0.35 * (1 - d) + rng.uniform(-0.05, 0.05), -1.0))
	mask = blur((h > -0.5).astype(float), 16)
	n = fbm(9, 5)
	n = (n - n.mean()) / n.std()
	fine = fbm(48, 3)
	fine = (fine - fine.mean()) / fine.std()
	fall = np.clip(1 - np.hypot(xx, yy) / 0.95, 0, 1)
	alpha = np.clip(fall * 1.25 + (mask - 0.5) * 0.25 * fall + n * 0.17 * np.sqrt(fall) + fine * 0.1 * np.sqrt(fall) - 0.12, 0, 1)
	alpha = alpha * alpha * (3 - 2 * alpha)
	hs = blur(np.maximum(h, 0), 11) + fbm(12, 4) * 0.13
	gy, gx = np.gradient(hs, 2 / N)
	gx, gy = np.clip(gx * 0.8, -1, 1), np.clip(gy * 0.8, -1, 1)
	splat = np.zeros((N, N))
	for _ in range(620):
		d = rng.random() ** 0.8 * 0.92; a = rng.normal() * 0.5 + rng.integers(0, 5) * 1.256
		x, y = np.cos(a) * d, np.sin(a) * d
		r = rng.uniform(0.006, 0.034) * (1.2 - d)
		i0, i1 = [int(np.clip((v - r * 2 + 1) / 2 * N, 0, N)) for v in (y, x)]
		j0, j1 = [int(np.clip((v + r * 2 + 1) / 2 * N + 1, 0, N)) for v in (y, x)]
		s = np.s_[i0:j0, i1:j1]
		splat[s] = np.maximum(splat[s], np.clip((r - np.hypot(xx[s] - x, yy[s] - y)) / (r * 0.6), 0, 1))
	core = np.clip(1.1 - np.hypot(xx, yy) * 2.6 + (fbm(10) - 0.5) * 1.6, 0, 1) * 0.5
	tiles.append(np.stack([alpha, np.maximum(splat, core), gx * 0.5 + 0.5, gy * 0.5 + 0.5], -1))
atlas = np.concatenate([np.concatenate(tiles[:2], 1), np.concatenate(tiles[2:], 1)], 0)
data = (np.clip(atlas, 0, 1) * 255 + 0.5).astype(np.uint8)
data.tofile(ROOT / "resources/ocean/whitewater_atlas.bin")
