"""Turn a studio packshot plus a foreground mask into a finished catalog cutout, with QC metrics.

Steps: clean the soft mask, remove stray islands, unmix the studio background colour from edge
pixels (no light fringe), trim, pad onto a square canvas at a consistent product scale, export PNG.
Requires Pillow, NumPy and SciPy.
"""
from __future__ import annotations

from dataclasses import dataclass, asdict
from pathlib import Path

import numpy as np
from PIL import Image
from scipy import ndimage

CANVAS = 1024
FILL = 0.84            # product's long side as a fraction of the canvas
TILE = (0xF2, 0xF2, 0xF2)


@dataclass
class Metrics:
    width: int
    height: int
    background: tuple
    background_spread: float    # how uniform the studio backdrop is (0 = perfectly flat)
    coverage: float             # product area / image area
    components: int             # solid regions after cleanup
    dropped_fraction: float     # alpha mass removed as islands
    edge_margin: float          # min distance from product bbox to image edge, as a fraction
    soft_fraction: float        # semi-transparent pixels / product pixels (edge softness)
    residual_background: float  # opaque edge pixels still close to the backdrop colour
    skin_fraction: float        # opaque pixels in a skin-tone range (review flag)


def _background(rgb: np.ndarray, alpha: np.ndarray) -> tuple[np.ndarray, float]:
    h, w = alpha.shape
    b = max(4, int(min(h, w) * 0.03))
    border = np.zeros_like(alpha, bool)
    border[:b] = border[-b:] = True
    border[:, :b] = border[:, -b:] = True
    sample = rgb[border & (alpha < 0.05)]
    if len(sample) < 50:
        sample = rgb[border]
    return np.median(sample, axis=0), float(np.mean(np.abs(sample - np.median(sample, axis=0))))


def finish(image_path: Path, mask_path: Path, out_path: Path, *, keep_islands: bool = False) -> Metrics:
    rgb = np.asarray(Image.open(image_path).convert('RGB'), dtype=np.float32) / 255
    mask = np.asarray(Image.open(mask_path).convert('L').resize((rgb.shape[1], rgb.shape[0]), Image.LANCZOS),
                      dtype=np.float32) / 255
    h, w = mask.shape

    # 1. Vision's mask is computed at low resolution, so its upscaled edge is stepped. Re-fit it to
    #    the photo's real edges with a colour-guided filter, then choke slightly so no backdrop rim stays.
    alpha = np.clip((mask - 0.03) / 0.94, 0, 1)
    radius = max(2, round(min(h, w) / 400))
    alpha = np.clip(_guided_filter(rgb, alpha, radius, 1e-4), 0, 1)
    alpha = np.clip((alpha - 0.12) / 0.8, 0, 1)

    # 2. Keep the main solid regions; drop specks and detached shadow fragments.
    solid = alpha > 0.5
    labels, count = ndimage.label(solid)
    total = alpha.sum() or 1
    if count:
        sizes = ndimage.sum(solid, labels, range(1, count + 1))
        largest = sizes.max()
        threshold = largest * (0.002 if keep_islands else 0.03)
        keep_ids = [i + 1 for i, s in enumerate(sizes) if s >= threshold]
        keep = np.isin(labels, keep_ids)
        # Soft edges belong to the region they touch.
        near = ndimage.binary_dilation(keep, iterations=3)
        cleaned = np.where(near, alpha, 0)
        components = len(keep_ids)
    else:
        cleaned, components = alpha, 0
    dropped = float((alpha.sum() - cleaned.sum()) / total)
    alpha = cleaned
    alpha[alpha < 0.02] = 0

    # 3. Fade out any edge-band pixel that still looks like the backdrop (a light sliver along a hem
    #    or seam would show as a halo on dark tiles), then unmix the backdrop from the soft edge:
    #    C = a*F + (1-a)*B  =>  F = (C-(1-a)B)/a.
    bg, spread = _background(rgb, alpha)
    core = ndimage.binary_erosion(alpha > 0.5, iterations=2)
    band = (alpha > 0) & ~core
    likeness = np.abs(rgb - bg).max(axis=2)
    alpha = np.where(band, alpha * np.clip((likeness - 0.02) / 0.05, 0, 1), alpha)
    a = alpha[..., None]
    fg = np.where(a > 0.02, (rgb - (1 - a) * bg) / np.maximum(a, 1e-3), rgb)
    fg = np.clip(fg, 0, 1)
    # Fully opaque interior keeps its original pixels exactly.
    fg = np.where(a > 0.98, rgb, fg)

    # Metrics.
    ys, xs = np.nonzero(alpha > 0.05)
    if len(ys) == 0:
        raise ValueError('empty mask')
    top, bottom, left, right = ys.min(), ys.max(), xs.min(), xs.max()
    margin = min(top / h, (h - 1 - bottom) / h, left / w, (w - 1 - right) / w)
    product = alpha > 0.05
    soft = (alpha > 0.05) & (alpha < 0.95)
    opaque = alpha > 0.95
    edge = opaque & ~ndimage.binary_erosion(opaque, iterations=2)
    residual = float(np.mean(np.abs(rgb[edge] - bg).max(axis=1) < 0.035)) if edge.any() else 0.0
    r, g, b_ = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    y = 0.299 * r + 0.587 * g + 0.114 * b_
    cb = 0.5 + (b_ - y) * 0.564
    cr = 0.5 + (r - y) * 0.713
    skin = opaque & (cr > 0.53) & (cr < 0.68) & (cb > 0.30) & (cb < 0.50) & (y > 0.25) & (y < 0.92)

    metrics = Metrics(
        width=w, height=h, background=tuple(int(c * 255) for c in bg), background_spread=round(spread * 255, 2),
        coverage=round(float(product.mean()), 4), components=components, dropped_fraction=round(dropped, 4),
        edge_margin=round(float(margin), 4), soft_fraction=round(float(soft.sum() / max(product.sum(), 1)), 4),
        residual_background=round(residual, 4), skin_fraction=round(float(skin.sum() / max(opaque.sum(), 1)), 4),
    )

    # 4. Trim, scale and centre on a square transparent canvas.
    rgba = np.dstack([fg, alpha])[top:bottom + 1, left:right + 1]
    piece = Image.fromarray((rgba * 255 + 0.5).astype(np.uint8), 'RGBA')
    scale = CANVAS * FILL / max(piece.size)
    piece = _resize_premultiplied(piece, (max(1, round(piece.width * scale)), max(1, round(piece.height * scale))))
    canvas = Image.new('RGBA', (CANVAS, CANVAS), (0, 0, 0, 0))
    canvas.paste(piece, ((CANVAS - piece.width) // 2, (CANVAS - piece.height) // 2))
    out_path.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(out_path, optimize=True)
    return metrics


def _box(x: np.ndarray, r: int) -> np.ndarray:
    return ndimage.uniform_filter(x, size=2 * r + 1, mode='reflect')


def _guided_filter(rgb: np.ndarray, p: np.ndarray, r: int, eps: float) -> np.ndarray:
    """Colour guided filter (He et al. 2010): edge-aware refinement of p guided by rgb."""
    h, w = p.shape
    mean_i = np.dstack([_box(rgb[..., c], r) for c in range(3)])
    mean_p = _box(p, r)
    cov_ip = np.dstack([_box(rgb[..., c] * p, r) for c in range(3)]) - mean_i * mean_p[..., None]
    var = np.empty((h, w, 3, 3), np.float32)
    for i in range(3):
        for j in range(i, 3):
            v = _box(rgb[..., i] * rgb[..., j], r) - mean_i[..., i] * mean_i[..., j]
            var[..., i, j] = var[..., j, i] = v
    var += eps * np.eye(3, dtype=np.float32)
    a = np.linalg.solve(var, cov_ip[..., None])[..., 0]
    b = mean_p - (a * mean_i).sum(axis=2)
    mean_a = np.dstack([_box(a[..., c], r) for c in range(3)])
    return (mean_a * rgb).sum(axis=2) + _box(b, r)


def _resize_premultiplied(image: Image.Image, size: tuple[int, int]) -> Image.Image:
    """Resize without dark/light fringes: premultiply, resample, un-premultiply."""
    arr = np.asarray(image, dtype=np.float32) / 255
    pm = np.dstack([arr[..., :3] * arr[..., 3:], arr[..., 3]])
    channels = [Image.fromarray(pm[..., i], 'F').resize(size, Image.LANCZOS) for i in range(4)]
    out = np.dstack([np.asarray(c) for c in channels])
    out = np.clip(out, 0, 1)
    a = out[..., 3:]
    rgb = np.where(a > 1e-4, out[..., :3] / np.maximum(a, 1e-4), 0)
    return Image.fromarray((np.dstack([np.clip(rgb, 0, 1), a]) * 255 + 0.5).astype(np.uint8), 'RGBA')


def preview(cutout: Path, background=TILE, size=512) -> Image.Image:
    piece = Image.open(cutout).convert('RGBA').resize((size, size), Image.LANCZOS)
    base = Image.new('RGBA', piece.size, background + (255,))
    base.alpha_composite(piece)
    return base.convert('RGB')


def metrics_dict(m: Metrics) -> dict:
    return asdict(m)
