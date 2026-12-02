"""Prepare a versioned Google Product Search import from approved catalog cutouts.

Local files only; this command never uploads or mutates Google resources. Install Pillow.
The input must be an authoritative catalog snapshot, not the bundled membership cache.
"""
from __future__ import annotations
import argparse
import csv
import hashlib
import json
import re
from pathlib import Path

ID = re.compile(r'^[A-Za-z0-9_-]{1,128}$')
CATEGORIES = {'tops', 'pants', 'skirts', 'dresses', 'shoes', 'outerwear', 'accessories', 'other'}


def export(products, pack: Path, output: Path, bucket: str, product_set: str):
    from PIL import Image, ImageOps
    if not re.fullmatch(r'[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]', bucket) or not ID.fullmatch(product_set):
        raise ValueError('invalid bucket or product-set ID')
    if output.exists():
        raise ValueError('use a new output directory so an earlier reviewed export is not overwritten')
    prepared, skipped, seen = [], [], set()
    for product in products:
        pid = product.get('id', '')
        if not isinstance(pid, str) or not ID.fullmatch(pid) or pid in seen:
            raise ValueError('catalog IDs must be unique safe identifiers')
        seen.add(pid)
        if product.get('status') != 'active':
            skipped.append({'id': pid, 'reason': 'not active'})
            continue
        category = product.get('category')
        if category not in CATEGORIES:
            raise ValueError('invalid category')
        path = product.get('cutoutImageURL')
        if path not in (f'cutouts/{pid}.png', f'cutouts/{pid}.webp'):
            skipped.append({'id': pid, 'reason': 'requires explicitly staged local approved cutout'})
            continue
        file = (pack / path).resolve()
        if not file.is_relative_to(pack.resolve()) or not file.is_file():
            raise ValueError(f'missing or escaping cutout: {pid}')
        prepared.append((product, file))
    if not prepared:
        raise ValueError('no approved local reference images')
    output.mkdir(parents=True)
    images = output / 'images'
    images.mkdir()
    rows, mapping = [], []
    for product, file in prepared:
        with Image.open(file) as original:
            rgba = ImageOps.exif_transpose(original).convert('RGBA')
            # Same white-square/92% fit as iOS; keep up to 1024px of garment detail.
            scale = min(942 / rgba.width, 942 / rgba.height)
            rgba = rgba.resize((max(1, round(rgba.width * scale)), max(1, round(rgba.height * scale))), Image.Resampling.LANCZOS)
            canvas = Image.new('RGB', (1024, 1024), 'white')
            canvas.paste(rgba, ((1024 - rgba.width) // 2, (1024 - rgba.height) // 2), rgba)
            import io
            buffer = io.BytesIO()
            canvas.save(buffer, format='JPEG', quality=95)
        content = buffer.getvalue()
        digest = hashlib.sha256(content).hexdigest()[:20]
        image_id = f"{product['id']}-{digest}"
        filename = image_id + '.jpg'
        (images / filename).write_bytes(content)
        uri = f'gs://{bucket}/product-search/{product_set}/images/{filename}'
        # Explicit whole-cutout polygon prevents an inferred reference box dropping garment parts.
        rows.append([uri, image_id, product_set, product['id'], 'apparel-v2',
                     product.get('title', product['id'])[:200], f"category={product['category']}",
                     '0.0,0.0,1.0,0.0,1.0,1.0,0.0,1.0'])
        mapping.append({'id': product['id'], 'imageId': image_id, 'sourceSHA256': hashlib.sha256(file.read_bytes()).hexdigest()})
    with (output / 'import.csv').open('w', newline='') as stream:
        writer = csv.writer(stream)
        writer.writerows(rows)
    report = {'productSet': product_set, 'bucket': bucket, 'products': len(rows),
              'images': len(rows), 'skipped': skipped, 'mapping': mapping,
              'cloudWrites': 0, 'source': 'authoritative active catalog snapshot'}
    (output / 'manifest.json').write_text(json.dumps(report, indent=2))
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--catalog', type=Path, required=True)
    parser.add_argument('--pack', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--bucket', required=True)
    parser.add_argument('--product-set', required=True)
    args = parser.parse_args()
    report = export(json.loads(args.catalog.read_text()), args.pack, args.output, args.bucket, args.product_set)
    print(json.dumps({k: v for k, v in report.items() if k != 'mapping'}, indent=2))

if __name__ == '__main__':
    main()
