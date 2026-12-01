"""Reprocess archived shopping responses, optionally buying bounded missing details.

Searches are never repeated. Merchant pages are never fetched. Offline is default.
"""
from datetime import datetime, timezone
from urllib.parse import urlsplit

from import_pipeline import QuotaExceeded
from retail_product import from_candidate
from shopping_experiment import normalize_search, ProviderError


def iso(timestamp):
    return datetime.fromtimestamp(timestamp, timezone.utc).isoformat()


def replay_imports(store, config, client=None, max_new_details=0, details_per_query=4):
    if type(max_new_details) is not int or not 0 <= max_new_details <= min(100, config.get('maxRequestsPerTick', 100)):
        raise ValueError('detail limit must fit maxRequestsPerTick')
    if type(details_per_query) is not int or not 1 <= details_per_query <= 10:
        raise ValueError('details_per_query must be 1–10')
    if max_new_details and (client is None or store.mode != 'live'):
        raise ValueError('paid detail acquisition requires live store and client')
    searches = {row['input']: row for row in store.responses('search')}
    details = {row['input']: row for row in store.responses('details')}
    summary = {'searchRequests': 0, 'detailRequests': 0, 'cachedDetails': 0, 'runs': []}
    retailers = config.get('retailers', {})
    all_ids = set()
    for spec in config['queries']:
        spec = {'query': spec} if isinstance(spec, str) else spec
        query = spec['query'].strip()
        retailer_id = spec.get('retailerId')
        retailer = retailers.get(retailer_id, {})
        hosts = retailer.get('merchantHosts')
        if retailer_id and not hosts:
            raise ValueError('unknown retailer or missing merchant hosts')
        saved = searches.get(query)
        if not saved:
            summary['runs'].append({'query': query, 'error': 'search_not_archived'})
            continue
        per_query = 0
        errors = []
        raw_rows = saved['response'].get('shopping_results', [])
        preferred = {name.casefold() for name in retailer.get('searchSourceNames', [])}
        eligible_tokens = {row.get('immersive_product_page_token') for row in raw_rows
                           if isinstance(row, dict) and (not preferred or str(row.get('source', '')).casefold() in preferred)}

        def resolve(token):
            nonlocal per_query
            cached = details.get(token)
            if cached is None:
                if token not in eligible_tokens or client is None or summary['detailRequests'] >= max_new_details or per_query >= details_per_query:
                    raise ProviderError('detail_deferred')
                try:
                    store.reserve_attempt(config['monthlyRequestLimit'])
                except QuotaExceeded:
                    raise ProviderError('monthly_budget_exhausted') from None
                per_query += 1
                summary['detailRequests'] += 1
                try:
                    response = client.details(token)
                except ProviderError as error:
                    errors.append(str(error))
                    raise
                observed = store.clock()
                store.archive_response('details', token, response, getattr(client, 'api_key', None))
                cached = {'response': response, 'observed': observed}
                details[token] = cached
            else:
                summary['cachedDetails'] += 1
            return {**cached['response'], '_dressedObservedAt': iso(cached['observed'])}

        # Cached off-label results are free to inspect and may contain a target merchant offer.
        # Only uncached target-labeled results may consume the acquisition budget.
        ordered = sorted(raw_rows, key=lambda row: not (isinstance(row, dict) and
                         row.get('immersive_product_page_token') in eligible_tokens))
        candidates = normalize_search({**saved['response'], 'shopping_results': ordered}, resolve,
                                      max_details=100, limit=100)
        ids = set()
        excluded = unresolved = pending_redirects = 0
        missing = {'description': 0, 'images': 0, 'currency': 0, 'category': 0}
        for candidate in candidates:
            product = from_candidate(candidate, candidate.get('observedAt') or iso(saved['observed']))
            offers = [offer for offer in product['offers'] if offer.get('productURL')]
            pending_redirects += len(candidate.get('pendingOffers', []))
            if not offers:
                unresolved += 1
            for offer in offers:
                if hosts and urlsplit(offer['productURL']).hostname not in hosts:
                    excluded += 1
                    continue
                listing = dict(product, offers=[offer])
                cid = store.stage(listing, offer['productURL'], 'serpapi')
                if cid not in ids:
                    missing['description'] += not bool(listing['description'])
                    missing['images'] += not bool(listing['photos'])
                    missing['currency'] += not bool(offer['currency'])
                    missing['category'] += not bool(listing['sourceCategory'])
                ids.add(cid)
        all_ids.update(ids)
        summary['runs'].append({'query': query, 'retailerId': retailer_id, 'searchCandidates': len(candidates),
                                'candidateIds': sorted(ids), 'unresolved': unresolved,
                                'pendingRedirectOffers': pending_redirects, 'excludedMerchantOffers': excluded,
                                'newDetailRequests': per_query, 'missingFields': missing, 'errors': errors})
    summary['uniqueListingsStaged'] = len(all_ids)
    return summary
