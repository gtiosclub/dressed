"""Assemble the approved cutouts into the app's catalog pack.

    python pack.py WORK_DIR OUTPUT_DIR --vision-tool PATH [--curation curation.json]

Approved = passed QC (or flagged only as "possible skin", which review checks by eye) and not
rejected in curation.json. Writes OUTPUT_DIR/index.json, vectors.bin and cutouts/<id>.webp in the
layout CatalogIndex.swift reads, plus OUTPUT_DIR/../catalog-manifest.json for Firestore.
"""
from __future__ import annotations

import argparse
import html
import json
import re
import shutil
import struct
import subprocess
from collections import Counter
from pathlib import Path

import numpy as np
from PIL import Image

MODEL = 'apple-featureprint-2'
SIDE = 1024
QUALITY = 90


def lab_color(path: Path) -> list[float]:
    """Median CIELAB colour of the product's opaque pixels (D65, sRGB). Mirrors GarmentColor.swift."""
    a = np.asarray(Image.open(path).convert('RGBA').resize((64, 64), Image.BILINEAR), dtype=np.float64) / 255
    rgb = a[..., :3][a[..., 3] > 0.5]
    rgb = np.where(rgb > 0.04045, ((rgb + 0.055) / 1.055) ** 2.4, rgb / 12.92)
    xyz = rgb @ np.array([[0.4124, 0.3576, 0.1805], [0.2126, 0.7152, 0.0722], [0.0193, 0.1192, 0.9505]]).T
    xyz /= np.array([0.95047, 1.0, 1.08883])
    f = np.where(xyz > 0.008856, np.cbrt(xyz), 7.787 * xyz + 16 / 116)
    lab = np.stack([116 * f[:, 1] - 16, 500 * (f[:, 0] - f[:, 1]), 200 * (f[:, 1] - f[:, 2])], -1)
    return [round(float(v), 2) for v in np.median(lab, axis=0)]


CUT_MARKERS = re.compile(r'\b(SIZE|Size (?:chart|guide)|Model is|Model wears|The model|All orders|Shipping|Returns?|'
                         r'Care:|Fit:|Measurements|Free shipping|This item ships)\b')


def clean_description(text: str | None) -> str | None:
    """Readable product copy: decode entities, drop size tables and shipping boilerplate, keep ~3 sentences."""
    if not text:
        return text
    text = ' '.join(html.unescape(html.unescape(text)).replace('\u2022', '·').split())
    marker = CUT_MARKERS.search(text)
    if marker and marker.start() > 40:
        text = text[:marker.start()]
    if len(text) > 320:
        cut = max(text.rfind('. ', 0, 320), text.rfind(' · ', 0, 320))
        text = text[:cut + 1] if cut > 80 else text[:320].rsplit(' ', 1)[0] + '…'
    return text.strip(' ·') or None


def approved(work: Path, curation: dict) -> list[dict]:
    records = json.loads((work / 'candidates.json').read_text())
    result = []
    for r in records:
        if 'id' not in r or r['id'] in curation.get('reject', {}):
            continue
        if r.get('rejected') not in (None, 'possible skin'):
            continue
        if not (work / 'cutouts' / f"{r['id']}.png").exists():
            continue
        r = dict(r)
        r['category'] = curation.get('category', {}).get(r['id'], r['category'])
        result.append(r)
    return sorted(result, key=lambda r: (r['category'], r['retailer'], r['title']))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('work', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--vision-tool', type=Path, required=True)
    parser.add_argument('--curation', type=Path, default=Path(__file__).with_name('curation.json'))
    args = parser.parse_args()
    curation = json.loads(args.curation.read_text()) if args.curation.exists() else {}
    products = approved(args.work, curation)
    shutil.rmtree(args.output, ignore_errors=True)
    (args.output / 'cutouts').mkdir(parents=True)
    tool = subprocess.Popen([str(args.vision_tool)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    index, vectors, sources, colors = [], [], [], []
    for r in products:
        source = args.work / 'cutouts' / f"{r['id']}.png"
        tool.stdin.write(json.dumps({'op': 'embed', 'path': str(source)}) + '\n')
        tool.stdin.flush()
        reply = json.loads(tool.stdout.readline())
        if 'vector' not in reply or reply.get('model') != MODEL:
            raise SystemExit(f"embedding failed for {r['id']}: {reply.get('error')}")
        target = args.output / 'cutouts' / f"{r['id']}.webp"
        Image.open(source).convert('RGBA').resize((SIDE, SIDE), Image.LANCZOS).save(
            target, 'WEBP', quality=QUALITY, alpha_quality=100, method=6, exact=False)
        sources.append({'id': r['id'], **r.pop('cutoutSource')})
        r.pop('rejected', None)
        # The store is the brand shown under every product (feeds report values like "Toteme - INT").
        r['retailProduct']['brand'] = r['retailer']
        r['retailProduct']['description'] = clean_description(r['retailProduct'].get('description'))
        colors.append(lab_color(source))
        r['cutoutImageURL'] = f"cutouts/{r['id']}.webp"
        index.append(r)
        vectors.append(reply['vector'])
    tool.stdin.close()
    tool.wait()
    dimension = len(vectors[0])
    with (args.output / 'vectors.bin').open('wb') as out:
        for vector in vectors:
            out.write(struct.pack(f'<{dimension}f', *vector))
    (args.output / 'index.json').write_text(json.dumps({'model': MODEL, 'dimension': dimension, 'products': index,
                                                        'colors': colors},
                                                       ensure_ascii=False, separators=(',', ':')))
    (args.output.parent / 'catalog-manifest.json').write_text(json.dumps(index, indent=1, ensure_ascii=False))
    (args.output.parent / 'catalog-sources.json').write_text(json.dumps(sources, indent=1))
    summary = {'products': len(index), 'categories': dict(Counter(p['category'] for p in index)),
               'retailers': dict(Counter(p['retailer'] for p in index)),
               'bytes': sum(p.stat().st_size for p in (args.output / 'cutouts').iterdir())}
    print(json.dumps(summary, indent=1))


if __name__ == '__main__':
    main()
