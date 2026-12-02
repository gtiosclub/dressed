"""Build studio-quality catalog cutouts from saved public Shopify feeds.

    python build.py FEEDS_DIR WORK_DIR --vision-tool PATH [--per-category 40]

FEEDS_DIR holds `<domain>.json` files saved from `https://<domain>/products.json?limit=250`.
For every candidate product this picks the gallery image that shows the product alone on a plain
studio backdrop (no face, body or hand; uniform border; whole product in frame), downloads it at
full size, masks it with Apple Vision, finishes it (finish.py) and records QC metrics.
Writes WORK_DIR/candidates.json and WORK_DIR/cutouts/<id>.png. Never writes to Firebase.
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import io
import json
import re
import subprocess
import sys
import threading
import urllib.request
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import finish  # noqa: E402
from retail_product import empty_offer, empty_product, photos  # noqa: E402

CATEGORIES = ('tops', 'pants', 'skirts', 'dresses', 'shoes', 'outerwear', 'accessories')

# Stores chosen for consistent flat-lay / ghost-mannequin / studio packshots, and the categories
# each is trusted for.
STORES = {
    'www.toteme-studio.com': ('toteme', 'Toteme', set(CATEGORIES)),
    'www.everlane.com': ('everlane', 'Everlane', {'tops', 'pants', 'dresses', 'outerwear', 'shoes', 'skirts'}),
    'www.cuyana.com': ('cuyana', 'Cuyana', {'accessories', 'skirts', 'pants', 'dresses', 'outerwear', 'tops'}),
    'www.aimeleondore.com': ('aime-leon-dore', 'Aimé Leon Dore', {'shoes', 'tops', 'outerwear', 'accessories', 'pants'}),
    'www.stussy.com': ('stussy', 'Stüssy', {'tops', 'outerwear', 'pants', 'accessories'}),
    'www.mansurgavriel.com': ('mansur-gavriel', 'Mansur Gavriel', {'accessories', 'shoes'}),
    'www.gorjana.com': ('gorjana', 'gorjana', {'accessories'}),
    'www.hillhousehome.com': ('hill-house', 'Hill House Home', {'skirts', 'dresses'}),
    'www.kith.com': ('kith', 'Kith', {'skirts', 'shoes'}),
    'www.outdoorvoices.com': ('outdoor-voices', 'Outdoor Voices', {'skirts'}),
    '3sixteen.com': ('3sixteen', '3sixteen', {'pants', 'tops'}),
    'leftfieldnyc.com': ('left-field', 'Left Field NYC', {'pants'}),
    'www.taylorstitch.com': ('taylor-stitch', 'Taylor Stitch', {'outerwear'}),  # shirts and pants are shot folded
    'corridornyc.com': ('corridor', 'Corridor', {'tops'}),
    'www.a-ma-maniere.com': ('a-ma-maniere', 'A Ma Maniere', {'shoes'}),
    'www.notre-shop.com': ('notre', 'Notre', {'shoes'}),
    'shoepalace.com': ('shoe-palace', 'Shoe Palace', {'shoes'}),
    'www.socialstatuspgh.com': ('social-status', 'Social Status', {'shoes'}),
}

EXCLUDE = re.compile(r'\b(test|kids?|baby|toddler|dog|pet|earrings?|\d+[- ]?pack|gift card|socks?|underwear|boxers?|briefs?|bras?|bralette|candle|mug|towel|sheet|pillow|'
                     r'blanket|duvet|robe|swim\w*|bikini|set of|bundle|kit|sample|charms?|rings?|keychain|'
                     r'key ring|pouch|case|insert|care|cleaner|lace|laces|pin|patch|sticker|poster|book|'
                     r'jumpsuits?|rompers?|playsuits?|onesie|pajamas?|pyjamas?|leggings|tights)\b', re.I)
PATTERNS = (
    ('accessories', r'\b(\w+ bag|tote|clutch|crossbody|wallet|backpack)\b'),
    ('outerwear', r'\b(capes?|ponchos?)\b'),
    ('shoes', r'\b(shoes?|boots?|heels?|flats|sandals?|sneakers?|loafers?|mules?|trainers?|slingbacks?|pumps?|'
              r'clogs?|ballet flats?|ballerinas?|derby)\b'),
    ('dresses', r'\b(dresses|dress|gown)\b'),
    ('skirts', r'\bskirts?\b'),
    ('outerwear', r'\b(jackets?|coats?|parkas?|puffers?|anoraks?|blazers?|trench|vests?|gilet|bomber|peacoat)\b'),
    ('pants', r'\b(pants?|trousers|jeans|shorts|joggers|chinos?|sweatpants?)\b'),
    ('tops', r'\b(tops?|tees?|shirts?|t-shirts?|sweaters?|sweatshirts?|hoodies?|cardigans?|jumpers?|henley|'
             r'crewneck|crew|tanks?|blouses?|polos?|knit|pullover|turtleneck|button[- ]down|camisole)\b'),
    ('accessories', r'\b(bags?|belts?|hats?|caps?|sunglasses|purses?|gloves|scarf|scarves|beanies?|necklace|'
                    r'bracelet|tote|wallet|backpack|clutch|crossbody|pendant|shoulder bag|hobo|bucket)\b'),
)
UA = {'User-Agent': 'Mozilla/5.0'}


def category(product: dict) -> str | None:
    title = product.get('title', '')
    if EXCLUDE.search(title) or EXCLUDE.search(product.get('product_type', '')):
        return None
    text = f"{title} {product.get('product_type', '')}".lower()
    return next((c for c, pat in PATTERNS if re.search(pat, text)), None)


def sized(url: str, width: int) -> str:
    return url + ('&' if '?' in url else '?') + f'width={width}'


def fetch(url: str) -> bytes:
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=40) as r:
        return r.read()


class Vision:
    def __init__(self, tool: Path):
        self.proc = subprocess.Popen([str(tool)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.lock = threading.Lock()

    def __call__(self, **request) -> dict:
        with self.lock:
            self.proc.stdin.write(json.dumps(request) + '\n')
            self.proc.stdin.flush()
            return json.loads(self.proc.stdout.readline())


def border_stats(image: Image.Image) -> dict:
    """Backdrop uniformity, brightness, and a rough product box from difference to the backdrop."""
    rgb = np.asarray(image.convert('RGB'), dtype=np.float32) / 255
    h, w, _ = rgb.shape
    b = max(3, int(min(h, w) * 0.03))
    border = np.concatenate([rgb[:b].reshape(-1, 3), rgb[-b:].reshape(-1, 3),
                             rgb[:, :b].reshape(-1, 3), rgb[:, -b:].reshape(-1, 3)])
    bg = np.median(border, axis=0)
    spread = float(np.percentile(np.abs(border - bg).max(axis=1), 90) * 255)
    diff = np.abs(rgb - bg).max(axis=2) > 0.08
    ys, xs = np.nonzero(diff)
    if len(ys) == 0:
        return dict(spread=spread, brightness=float(bg.mean() * 255), coverage=0, margin=0)
    margin = min(ys.min() / h, (h - 1 - ys.max()) / h, xs.min() / w, (w - 1 - xs.max()) / w)
    return dict(spread=spread, brightness=float(bg.mean() * 255), coverage=float(diff.mean()), margin=float(margin))


def choose_packshot(product: dict, work: Path, vision: Vision) -> tuple[int, dict] | None:
    """Earliest gallery image that is a clean, whole, person-free studio shot."""
    thumbs = work / 'thumbs'
    thumbs.mkdir(parents=True, exist_ok=True)
    for index, image in enumerate(product['images'][:10]):
        path = thumbs / f'{index}.jpg'
        if not path.exists():
            try:
                path.write_bytes(fetch(sized(image['src'], 500)))
            except Exception:
                continue
        try:
            stats = border_stats(Image.open(path))
        except Exception:
            continue
        if stats['spread'] > 10 or stats['brightness'] < 200 or stats['margin'] < 0.03 or not 0.04 < stats['coverage'] < 0.75:
            continue
        people = vision(op='analyze', path=str(path))
        if people.get('error') or people['faces'] or people['humans'] or people['hands']:
            continue
        return index, stats
    return None


def convert(raw: dict, domain: str, cat: str, observed: str) -> dict:
    source, merchant, _ = STORES[domain]
    base = 'https://' + domain
    url = f"{base}/products/{raw['handle']}"
    result = empty_product('shopify-public', f"{base}:{raw['id']}", url, observed)
    text = re.sub(r'<[^>]+>', ' ', raw.get('body_html') or '')
    result.update(productURL=url, title=raw['title'], brand=raw.get('vendor') or merchant,
                  description=' '.join(text.split()), sourceCategory=raw.get('product_type'),
                  identifiers={'shopifyProductId': str(raw['id'])})
    result['photos'] = photos([im['src'] for im in raw.get('images', []) if im.get('src', '').startswith('https://')], url)
    for v in raw.get('variants', [])[:20]:
        offer = empty_offer(observed)
        offer.update(merchant=merchant, productURL=f"{url}?variant={v['id']}", amount=v.get('price'),
                     currency='USD', availability='inStock' if v.get('available') else 'outOfStock')
        result['offers'].append(offer)
    result['warnings'].append('product_page_not_verified')
    return {'id': f"{source}-{raw['id']}", 'category': cat, 'retailer': merchant, 'productURL': url,
            'title': raw['title'], 'imageURL': result['photos'][0]['url'] if result['photos'] else None,
            'retailProduct': result, 'source': source, 'status': 'active'}


def candidates(feeds: Path, per_category: int) -> list[tuple[str, str, dict]]:
    buckets: dict[str, dict[str, list]] = defaultdict(lambda: defaultdict(list))
    for domain, (_, _, allowed) in STORES.items():
        path = feeds / f'{domain}.json'
        if not path.exists():
            continue
        seen = set()
        for raw in json.loads(path.read_text())['products']:
            cat = category(raw)
            if cat not in allowed or not raw.get('images'):
                continue
            if not any(v.get('available') for v in raw.get('variants', [])):
                continue
            key = ' '.join(re.split(r'\s+[-|–]\s+', raw['title'].lower())[0].split()[:2])
            if (cat, key) in seen:
                continue
            seen.add((cat, key))
            buckets[cat][domain].append(raw)
    picked = []
    for cat in CATEGORIES:
        stores = buckets[cat]
        count = 0
        while count < per_category and any(stores.values()):
            for domain in list(stores):
                if stores[domain] and count < per_category:
                    picked.append((cat, domain, stores[domain].pop(0)))
                    count += 1
    return picked


def process(cat: str, domain: str, raw: dict, work: Path, vision: Vision, observed: str) -> dict | None:
    record = convert(raw, domain, cat, observed)
    item_dir = work / 'items' / record['id']
    chosen = choose_packshot(raw, item_dir, vision)
    if chosen is None:
        return {'id': record['id'], 'category': cat, 'title': raw['title'], 'rejected': 'no studio packshot'}
    index, stats = chosen
    full = item_dir / 'source.jpg'
    if not full.exists():
        full.write_bytes(fetch(sized(raw['images'][index]['src'], 2000)))
    mask = item_dir / 'mask.png'
    reply = vision(op='mask', path=str(full), out=str(mask))
    if reply.get('error'):
        return {'id': record['id'], 'category': cat, 'title': raw['title'], 'rejected': 'mask failed'}
    cutout = work / 'cutouts' / f"{record['id']}.png"
    jewelry = bool(re.search(r'necklace|bracelet|chain|pendant', raw['title'], re.I))
    metrics = finish.finish(full, mask, cutout, keep_islands=jewelry)
    record['cutoutSource'] = {'imageIndex': index, 'imageURL': raw['images'][index]['src'],
                              'selection': stats, 'metrics': finish.metrics_dict(metrics), 'instances': reply['instances']}
    reasons = qc(metrics, jewelry)
    if reasons:
        record['rejected'] = '; '.join(reasons)
    return record


def qc(m: finish.Metrics, jewelry: bool) -> list[str]:
    reasons = []
    if max(m.width, m.height) < 1200: reasons.append(f'low resolution {m.width}x{m.height}')
    if m.edge_margin < 0.01: reasons.append('product touches frame')
    if m.background_spread > 6: reasons.append('backdrop not uniform')
    if m.components > (6 if jewelry else 2): reasons.append(f'{m.components} separate regions')
    if m.dropped_fraction > 0.04: reasons.append('large detached region removed')
    if m.residual_background > 0.25: reasons.append('backdrop left on edges')
    if m.coverage < 0.02: reasons.append('product too small')
    if m.skin_fraction > 0.2 and not jewelry: reasons.append('possible skin')
    return reasons


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('feeds', type=Path)
    parser.add_argument('work', type=Path)
    parser.add_argument('--vision-tool', type=Path, required=True)
    parser.add_argument('--per-category', type=int, default=40)
    args = parser.parse_args()
    args.work.mkdir(parents=True, exist_ok=True)
    vision = Vision(args.vision_tool)
    observed = datetime.now(timezone.utc).isoformat()
    jobs = candidates(args.feeds, args.per_category)
    print(f'{len(jobs)} candidates', flush=True)
    results = []
    with cf.ThreadPoolExecutor(6) as pool:
        futures = {pool.submit(process, c, d, r, args.work, vision, observed): r['title'] for c, d, r in jobs}
        for n, future in enumerate(cf.as_completed(futures), 1):
            try:
                result = future.result()
            except Exception as error:
                result = {'title': futures[future], 'rejected': f'error: {error}'}
            results.append(result)
            if n % 20 == 0:
                print(f'{n}/{len(jobs)}', flush=True)
    (args.work / 'candidates.json').write_text(json.dumps(results, indent=1, ensure_ascii=False))
    ok = defaultdict(int)
    for r in results:
        if not r.get('rejected'):
            ok[r['category']] += 1
    print(json.dumps({'passed': dict(ok), 'rejected': sum(1 for r in results if r.get('rejected'))}))


if __name__ == '__main__':
    main()
