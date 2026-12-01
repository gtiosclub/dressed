"""Read-only import coverage report. Suggestions are not verified source attributes."""
from collections import Counter
from urllib.parse import urlsplit

from seed_retail_catalog import category_for


def quality_report(store):
    rows = store.candidates()
    retailers, states, suggestions = Counter(), Counter(), Counter()
    missing = Counter({field: 0 for field in ('title', 'brand', 'description', 'images', 'sourceCategory', 'amount', 'currency')})
    listings = []
    for row in rows:
        product = row['product']
        host = urlsplit(row['url']).hostname
        retailers[host] += 1
        states[row['state']] += 1
        suggestion = category_for({'title': product.get('title') or '', 'product_type': 'mens'})
        if suggestion:
            suggestions[suggestion] += 1
        for field in ('title', 'brand', 'description', 'sourceCategory'):
            missing[field] += not bool(product.get(field))
        missing['images'] += not bool(product.get('photos'))
        offers = product.get('offers', [])
        for field in ('amount', 'currency'):
            missing[field] += not any(offer.get(field) is not None for offer in offers)
        listings.append({'id': row['id'], 'url': row['url'], 'title': product.get('title'),
                         'state': row['state'], 'observedAt': product.get('observedAt'),
                         'imageReferences': len(product.get('photos', [])),
                         'suggestedCategory': suggestion, 'categorySuggestionMethod': 'title_keywords' if suggestion else None})
    with store.db() as db:
        usage = [dict(row) for row in db.execute('SELECT bucket,attempts FROM usage ORDER BY bucket')]
        submissions = {row[0]: row[1] for row in db.execute('SELECT state,count(*) FROM submissions GROUP BY state')}
    return {'mode': store.mode, 'totalListings': len(rows), 'retailers': dict(retailers), 'states': dict(states),
            'missingFields': dict(missing), 'suggestedCategoryCounts': dict(suggestions),
            'providerUsage': usage, 'submissionStates': submissions, 'listings': listings,
            'limitations': ['Category suggestions require review; they are not source-backed categories.',
                            'Listing count includes variants; it is not a unique garment count.',
                            'Image references are not downloaded, approved for reuse, or indexed.']}
