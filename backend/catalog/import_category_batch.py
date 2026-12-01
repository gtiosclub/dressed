"""Bounded, replayable category discovery. Stages review candidates only; never fetches retailers."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
from urllib.parse import urlsplit

from import_cli import load_serpapi_key
from import_pipeline import ImportStore, canonical_url
from import_quality import quality_report
from retail_product import empty_product, empty_offer, photos
from seed_retail_catalog import category_for
from shopping_experiment import SerpApiClient, ProviderError, public_url

TARGETS = {'tops': 20, 'pants': 20, 'outerwear': 15, 'dresses': 15,
           'skirts': 10, 'shoes': 10, 'accessories': 10}
TERMS = {'tops': 'shirt', 'pants': 'jeans', 'outerwear': 'jacket', 'dresses': 'dress',
         'skirts': 'skirt', 'shoes': 'shoes', 'accessories': 'hat'}


def suggested(product):
    return category_for({'title': product.get('title') or '', 'product_type': 'mens'})


def product_path(url):
    """Conservative known-retailer product paths, excluding collections and editorial pages."""
    p = urlsplit(url)
    if p.hostname in ('pacsun.com', 'www.pacsun.com'):
        return bool(re.fullmatch(r'/[^/]+/[^/]+-\d{10,}\.html', p.path))
    if p.hostname in ('hollisterco.com', 'www.hollisterco.com'):
        return bool(re.fullmatch(r'/shop/us/p/[^/]+-\d+', p.path))
    return False


def normalize_image(row, observed):
    if not isinstance(row, dict):
        return None
    url, image = public_url(row.get('link')), public_url(row.get('original'))
    title = row.get('title')
    if not url or not product_path(url) or not image or not isinstance(title, str) or not title.strip():
        return None
    url = canonical_url(url)
    title = re.sub(r'\s*\|\s*(Pacsun|Hollister.*)$', '', title, flags=re.I).strip()[:1000]
    product = empty_product('serpapi.google_images', url, url, observed)
    product.update(productURL=url, title=title, photos=photos([image], url))
    retailer = 'PacSun' if 'pacsun.com' == urlsplit(url).hostname.removeprefix('www.') else 'Hollister'
    product['offers'] = [dict(empty_offer(observed), merchant=retailer, productURL=url)]
    product['evidence'] = {key: {'method': 'serpapi.google_images', 'sourceURL': url}
                           for key in ('title', 'photos', 'productURL')}
    product['warnings'] = ['search_result_only', 'price_and_stock_unverified', 'category_requires_review']
    return product


def stage_category(store, response, observed, category, target):
    rows = store.candidates()
    count = sum(suggested(row['product']) == category for row in rows)
    # Do not grow coverage by adding alternate query-string variants of an existing page.
    seen = {(urlsplit(row['url']).hostname.removeprefix('www.'), urlsplit(row['url']).path) for row in rows}
    added = []
    for raw in response.get('images_results', []):
        if count >= target:
            break
        product = normalize_image(raw, observed)
        if not product or suggested(product) != category:
            continue
        url = product['productURL']; parts = urlsplit(url)
        key = (parts.hostname.removeprefix('www.'), parts.path)
        if key in seen:
            continue
        added.append(store.stage(product, url, 'serpapi.google_images'))
        seen.add(key); count += 1
    return added


def run_batch(store, client=None, max_requests=0):
    if not 0 <= max_requests <= 20:
        raise ValueError('max_requests must be 0..20')
    cached = {row['input']: row for row in store.responses('images')}
    requests, added, errors = 0, [], []
    for category, target in TARGETS.items():
        # Balance retailers where both carry the category; footwear comes from PacSun.
        domains = ['hollisterco.com', 'pacsun.com'] if category != 'shoes' else ['pacsun.com']
        for index, domain in enumerate(domains):
            count = sum(suggested(row['product']) == category for row in store.candidates())
            if count >= target:
                break
            quota = max(count, target // 2) if index == 0 and len(domains) > 1 else target
            query = f'site:{domain} {TERMS[category]}'
            entry = cached.get(query)
            if entry is None:
                if client is None or requests >= max_requests:
                    continue
                store.reserve_attempt(100); requests += 1
                try:
                    response = client.request(engine='google_images', q=query, gl='us', hl='en')
                except ProviderError as error:
                    errors.append({'query': query, 'error': str(error)}); continue
                store.archive_response('images', query, response, client.api_key)
                entry = store.responses('images')[-1]; cached[query] = entry
            observed = datetime.fromtimestamp(entry['observed'], timezone.utc).isoformat()
            added.extend(stage_category(store, entry['response'], observed, category, quota))
        # Reuse the first retailer's saved results if the second couldn't fill its share.
        for domain in domains:
            entry = cached.get(f'site:{domain} {TERMS[category]}')
            if entry:
                observed = datetime.fromtimestamp(entry['observed'], timezone.utc).isoformat()
                added.extend(stage_category(store, entry['response'], observed, category, target))
    report = quality_report(store)
    report.update(batchRequests=requests, addedListingIDs=added, errors=errors, categoryTargets=TARGETS)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--db', default=str(Path(__file__).parent / 'local-data/live-imports.sqlite'))
    parser.add_argument('--max-requests', type=int, default=0, help='Default offline; max 20, monthly cap remains 100')
    parser.add_argument('--output', required=True)
    args = parser.parse_args()
    if not 0 <= args.max_requests <= 20:
        parser.error('--max-requests must be 0..20')
    store = ImportStore(args.db, 'live')
    client = SerpApiClient(load_serpapi_key(), max_requests=args.max_requests) if args.max_requests else None
    report = run_batch(store, client, args.max_requests)
    Path(args.output).write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({key: report[key] for key in ('totalListings', 'suggestedCategoryCounts', 'retailers', 'batchRequests', 'providerUsage', 'errors')}, indent=2))


if __name__ == '__main__':
    main()
