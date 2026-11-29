"""Enrich existing review candidates from archived, identity-matched search evidence.

Offline by default. No retailer crawling, new candidates, approval or cloud writes.
"""
import argparse
from copy import deepcopy
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
import json
from pathlib import Path
import re
from urllib.parse import urlsplit, parse_qsl

from import_cli import load_serpapi_key
from import_pipeline import ImportStore, canonical_url, QuotaExceeded
from import_quality import quality_report
from shopping_experiment import SerpApiClient, ProviderError

# Navigation context is not a variant. All other parameters remain significant.
NAVIGATION = {'categoryId', 'faceout', 'gridProductPosition', 'pagefm', 'prodvm'}


def identity_parts(url):
    try:
        p = urlsplit(canonical_url(url))
    except (ValueError, TypeError):
        return None
    host = p.hostname.removeprefix('www.')
    if host not in ('pacsun.com', 'hollisterco.com'):
        return None
    if host == 'hollisterco.com' and not p.path.startswith('/shop/us/p/'):
        return None
    return host, p.path, tuple((k, v) for k, v in parse_qsl(p.query) if k not in NAVIGATION)


def match_result(target_url, row):
    """Exact locale/variant identity, or an explicit PacSun SKU alias with matching slug."""
    target, source = identity_parts(target_url), identity_parts(row.get('link'))
    if not target or not source or target[0] != source[0]:
        return False
    if target == source:
        return True
    if target[0] != 'pacsun.com' or target[2] != source[2]:
        return False
    match = re.fullmatch(r'(.+)-(\d{10,})\.html', target[1])
    other = re.fullmatch(r'(.+)-(\d+)\.html', source[1])
    return bool(match and other and match[1] == other[1] and
                re.search(r'\bSKU\s*:\s*' + re.escape(match[2]) + r'\b', str(row.get('snippet') or ''), re.I))


def number(value):
    if isinstance(value, bool) or not isinstance(value, (str, int, float)):
        return None
    try:
        value = Decimal(str(value).replace(',', ''))
        return str(value) if value.is_finite() and value >= 0 else None
    except InvalidOperation:
        return None


MONEY = r'(?P<symbol>USD\s*|US\$\s*|\$\s*)(?P<amount>\d[\d,]*(?:\.\d{1,2})?)'


def quote(row):
    """Parse only product price extensions, never shipping, old price, or installments."""
    result = {}
    rich = row.get('rich_snippet', {})
    if not isinstance(rich, dict):
        return result
    for location in ('top', 'bottom'):
        block = rich.get(location, {})
        if not isinstance(block, dict):
            continue
        extensions = block.get('extensions', [])
        if not isinstance(extensions, list):
            continue
        stock = {value.casefold() for value in extensions if isinstance(value, str)}
        if stock & {'out of stock', 'sold out'}:
            result['availability'] = 'outOfStock'
        elif 'in stock' in stock:
            result['availability'] = 'inStock'
        for value in extensions:
            if not isinstance(value, str):
                continue
            if value.casefold() == 'in stock':
                result['availability'] = 'inStock'
            elif value.casefold() in ('out of stock', 'sold out'):
                result['availability'] = 'outOfStock'
            if re.search(r'delivery|shipping|/mo|per month|installment|interest|payments|from\s', value, re.I):
                continue
            match = re.match('^' + MONEY, value)
            if not match:
                continue
            suffix = value[match.end():].strip()
            # Ranges remain ranges, not a falsely exact purchasable quote.
            ranged = re.fullmatch(r'(?:to|–|-)\s*(?:USD\s*|US\$\s*|\$\s*)?(\d[\d,]*(?:\.\d{1,2})?)', suffix)
            if ranged:
                low, high = number(match['amount']), number(ranged[1])
                if low is None or high is None or Decimal(low) > Decimal(high):
                    continue
                result.update(lowPrice=low, highPrice=high, priceText=value)
            elif not suffix or suffix.startswith('Old price '):
                result.update(amount=number(match['amount']), priceText=value)
            else:
                continue
            if match['symbol'].strip() in ('USD', 'US$'):
                result['currency'] = 'USD'
            else:
                detected = block.get('detected_extensions', {})
                currency = detected.get('currency') if isinstance(detected, dict) else None
                if isinstance(currency, str) and re.fullmatch('[A-Z]{3}', currency):
                    result['currency'] = currency
            return result
    return result


def patch_product(product, target_url, row, observed):
    if not match_result(target_url, row):
        return None
    result = deepcopy(product)
    source = canonical_url(row['link'])
    evidence = {'method': 'serpapi.google.organic', 'sourceURL': source}
    snippet = row.get('snippet') if isinstance(row.get('snippet'), str) else ''
    title = row.get('title') if isinstance(row.get('title'), str) else ''
    changed = False

    def fill(field, value, method=None):
        nonlocal changed
        if value and not result.get(field):
            result[field] = value
            result['evidence'][field] = dict(evidence, method=method or evidence['method'])
            changed = True

    # Brand requires both the retailer path and an explicit matching title prefix.
    if urlsplit(source).hostname.removeprefix('www.') == 'pacsun.com':
        slug = urlsplit(source).path.split('/')[1]
        words = slug.split('-')
        prefix = ' '.join(title.split()[:len(words)])
        if prefix.casefold().replace(' ', '-') == slug.casefold():
            fill('brand', prefix, 'serpapi.google.title_and_brand_path')
    if (re.match(r'^(A |An |This |These |Our |Made |Designed |Featuring )', snippet)
            and not re.search(r'SKU:|shipping|promotions|prices|sold out|no longer available', snippet, re.I)):
        fill('description', snippet, 'serpapi.google.snippet_excerpt')
    breadcrumb = row.get('displayed_link', '')
    if isinstance(breadcrumb, str) and '›' in breadcrumb:
        leaf = breadcrumb.split('›')[-1].strip()
        if re.search(r'\b(shirts?|tees|tops|jeans|pants|skirts?|dresses|jackets?|coats?|shoes|sneakers|hats?|bags?|accessories)\b', leaf, re.I):
            fill('sourceCategory', leaf, 'serpapi.google.breadcrumb')
    sku = re.search(r'\bSKU\s*:\s*(\d+)\b', snippet, re.I)
    if sku and not result['identifiers'].get('retailerSKU'):
        result['identifiers']['retailerSKU'] = sku[1]
        result['evidence']['identifiers.retailerSKU'] = evidence
        changed = True
    values = quote(row)
    snippet_unavailable = bool(re.search(r'\b(Sold Out!|This item is no longer available\.)', snippet, re.I))
    if snippet_unavailable:
        values['availability'] = 'outOfStock'
    # Fill missing quotes only; this command does not refresh/replace an existing price.
    if values:
        for index, offer in enumerate(result['offers']):
            if not offer.get('productURL') or identity_parts(offer['productURL']) != identity_parts(target_url):
                continue
            has_quote = any(offer.get(k) is not None for k in ('amount', 'lowPrice', 'highPrice'))
            for field, value in values.items():
                if field in ('amount', 'lowPrice', 'highPrice', 'priceText', 'currency') and has_quote:
                    continue
                if offer.get(field) in (None, '', 'unknown'):
                    offer[field] = value
                    result['evidence'][f'offers.{index}.{field}'] = dict(evidence, method=(
                        'serpapi.google.snippet_excerpt' if field == 'availability' and snippet_unavailable
                        else 'serpapi.google.rich_snippet'))
                    changed = True
            # An enrichment timestamp belongs to an enriched quote, not all prior offers.
            if not has_quote and any(k in values for k in ('amount', 'lowPrice', 'highPrice')):
                offer['observedAt'] = observed
    if not changed:
        return None
    result['observedAt'] = max(product['observedAt'], observed)
    result['warnings'] = list(dict.fromkeys(result['warnings'] + ['search_metadata_requires_review']))
    return result


def apply_url_currency(store):
    changed = set()
    for candidate in store.candidates():
        if candidate['state'] != 'needs_review':
            continue
        product = deepcopy(candidate['product'])
        updated = False
        for index, offer in enumerate(product['offers']):
            url = offer.get('productURL')
            parts = identity_parts(url)
            if not parts or parts[0] != 'pacsun.com' or offer.get('currency'):
                continue
            params = dict(parse_qsl(urlsplit(url).query))
            # Explicit retailer currency selection, never an inference from the dollar symbol.
            if params.get('glCurrency') == 'USD' and params.get('glCountry') == 'US':
                offer['currency'] = 'USD'
                product['evidence'][f'offers.{index}.currency'] = {
                    'method': 'retailer_url.explicit_currency_parameter', 'sourceURL': url}
                updated = True
        if updated:
            store.stage(product, candidate['url'], 'retailer_url.currency')
            changed.add(candidate['id'])
    return changed


def apply_cached(store):
    changed = apply_url_currency(store)
    for entry in store.responses('enrichment-organic'):
        observed = datetime.fromtimestamp(entry['observed'], timezone.utc).isoformat()
        for raw in entry['response'].get('organic_results', []):
            if not isinstance(raw, dict):
                continue
            for candidate in store.candidates():
                if candidate['state'] != 'needs_review':
                    continue
                patch = patch_product(candidate['product'], candidate['url'], raw, observed)
                if patch:
                    store.stage(patch, candidate['url'], 'serpapi.google.enrichment')
                    changed.add(candidate['id'])
    return sorted(changed)


def queries_for(rows, covered_ids=None):
    queries = []
    covered_ids = covered_ids or set()
    for host, scope in [('pacsun.com', 'pacsun.com'), ('hollisterco.com', 'hollisterco.com/shop/us/p/')]:
        ids = []
        for row in sorted(rows, key=lambda item: item['url']):
            parts = identity_parts(row['url'])
            if not parts or parts[0] != host or row['state'] != 'needs_review':
                continue
            match = re.search(r'-(\d+)(?:\.html)?$', parts[1])
            if match and match[1] not in ids and (host, match[1]) not in covered_ids:
                ids.append(match[1])
        for offset in range(0, len(ids), 3):
            queries.append('site:' + scope + ' (' + ' OR '.join('"' + x + '"' for x in ids[offset:offset+3]) + ')')
    return queries


def run(store, client=None, max_requests=0):
    if type(max_requests) is not int or not 0 <= max_requests <= 50:
        raise ValueError('max_requests must be 0..50')
    if max_requests and (store.mode != 'live' or client is None):
        raise ValueError('live store and client required')
    before = quality_report(store)
    updated = set(apply_cached(store))
    cached = {row['input'] for row in store.responses('enrichment-organic')}
    covered = set()
    for query in cached:
        for host in ('pacsun.com', 'hollisterco.com'):
            if query.startswith('site:' + host):
                covered.update((host, identifier) for identifier in re.findall(r'"(\d+)"', query))
    requests, errors = 0, []
    for query in queries_for(store.candidates(), covered):
        if query in cached or client is None or requests >= max_requests:
            continue
        try:
            store.reserve_attempt(100)
        except QuotaExceeded:
            errors.append({'error': 'monthly_budget_exhausted'}); break
        requests += 1
        try:
            response = client.request(engine='google', q=query, gl='us', hl='en')
        except ProviderError as error:
            errors.append({'query': query, 'error': str(error)}); continue
        store.archive_response('enrichment-organic', query, response, getattr(client, 'api_key', None))
        updated.update(apply_cached(store))
        print(json.dumps({'requests': requests, 'updatedListings': len(updated)}), flush=True)
    after = quality_report(store)
    after.update(enrichmentRequests=requests, updatedListingIDs=sorted(updated), errors=errors,
                 beforeMissingFields=before['missingFields'])
    return after


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--db', default=str(Path(__file__).parent / 'local-data/live-imports.sqlite'))
    parser.add_argument('--max-requests', type=int, default=0)
    parser.add_argument('--output', required=True)
    args = parser.parse_args()
    if not 0 <= args.max_requests <= 50:
        parser.error('--max-requests must be 0..50')
    client = SerpApiClient(load_serpapi_key(), max_requests=args.max_requests) if args.max_requests else None
    report = run(ImportStore(args.db, 'live'), client, args.max_requests)
    Path(args.output).write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({key: report[key] for key in ('totalListings', 'missingFields', 'providerUsage', 'enrichmentRequests', 'errors')}, indent=2))


if __name__ == '__main__':
    main()
