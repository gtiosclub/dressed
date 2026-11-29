"""Contact sheets for reviewing cutouts: one JPEG per category, each cutout on the app's grey tile
and on black (black exposes light halos), labelled with a short number for review notes.

    python sheet.py WORK_DIR [--include-flagged] [--zoom]
Writes WORK_DIR/sheets/<category>.jpg and WORK_DIR/sheets/labels.json ({number: product id}).
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

from PIL import Image, ImageDraw

TILE = (0xF2, 0xF2, 0xF2)
CELL = 300


def tile(cutout: Path, background, size=CELL) -> Image.Image:
    piece = Image.open(cutout).convert('RGBA').resize((size, size), Image.LANCZOS)
    base = Image.new('RGBA', piece.size, background + (255,))
    base.alpha_composite(piece)
    return base.convert('RGB')


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument('work', type=Path)
    parser.add_argument('--include-flagged', action='store_true', help='also show "possible skin" rejects')
    parser.add_argument('--ids', type=Path, help='JSON list of ids to show instead of the QC pass list')
    args = parser.parse_args()
    records = json.loads((args.work / 'candidates.json').read_text())
    wanted = set(json.loads(args.ids.read_text())) if args.ids else None
    out = args.work / 'sheets'
    out.mkdir(exist_ok=True)
    labels, number = {}, 0
    by_cat: dict[str, list] = {}
    for r in records:
        if 'id' not in r or not (args.work / 'cutouts' / f"{r['id']}.png").exists():
            continue
        if wanted is not None:
            if r['id'] not in wanted: continue
        elif r.get('rejected') and not (args.include_flagged and r['rejected'] == 'possible skin'):
            continue
        by_cat.setdefault(r['category'], []).append(r)
    for cat, items in sorted(by_cat.items()):
        cols = 6
        rows = (len(items) + cols - 1) // cols
        sheet = Image.new('RGB', (cols * CELL, rows * (CELL * 2 + 24)), 'white')
        draw = ImageDraw.Draw(sheet)
        for i, r in enumerate(sorted(items, key=lambda r: r['id'])):
            number += 1
            labels[number] = r['id']
            x, y = (i % cols) * CELL, (i // cols) * (CELL * 2 + 24)
            path = args.work / 'cutouts' / f"{r['id']}.png"
            sheet.paste(tile(path, TILE), (x, y + 24))
            sheet.paste(tile(path, (0, 0, 0)), (x, y + 24 + CELL))
            flag = ' !' if r.get('rejected') else ''
            draw.text((x + 4, y + 4), f"{number}{flag} {r['title'][:34]}", fill='black')
        sheet.save(out / f'{cat}.jpg', quality=85)
        print(cat, len(items))
    (out / 'labels.json').write_text(json.dumps(labels, indent=1))


if __name__ == '__main__':
    main()
