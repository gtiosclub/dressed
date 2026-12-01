import tempfile
import unittest
from pathlib import Path
from import_category_batch import normalize_image, stage_category, run_batch
from import_pipeline import ImportStore


class CategoryBatchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.store = ImportStore(Path(self.temp.name) / 'db.sqlite', 'live')
        self.row = {'title': 'Tiered Maxi Skirt | Pacsun',
                    'link': 'https://www.pacsun.com/brand/maxi-skirt-0840604230001.html?utm_source=x',
                    'original': 'https://www.pacsun.com/images/skirt.jpg'}

    def test_rejects_collections_external_hosts_and_missing_image(self):
        for url in ['https://www.pacsun.com/womens/skirts/', 'https://evil.example/brand/skirt-0840604230001.html',
                    'https://www.hollisterco.com/shop/us/womens-skirts', 'https://www.pacsun.com/blog/style.html']:
            self.assertIsNone(normalize_image(dict(self.row, link=url), '2026-11-24T00:00:00Z'))
        self.assertIsNone(normalize_image(dict(self.row, original=None), '2026-11-24T00:00:00Z'))

    def test_search_metadata_never_fabricates_price_brand_or_verified_category(self):
        product = normalize_image(self.row, '2026-11-24T00:00:00Z')
        self.assertTrue(product['requiresReview'])
        self.assertIsNone(product['brand']); self.assertIsNone(product['sourceCategory'])
        self.assertIsNone(product['offers'][0]['amount'])
        self.assertEqual(product['offers'][0]['availability'], 'unknown')
        self.assertEqual(product['photos'][0]['reuseStatus'], 'unreviewed')

    def test_caps_category_and_deduplicates_tracking_and_variant_urls(self):
        duplicate = dict(self.row, link=self.row['link'] + '&color=red')
        different = dict(self.row, link='https://www.pacsun.com/brand/mini-skirt-0840604230002.html')
        response = {'images_results': [self.row, duplicate, different]}
        self.assertEqual(len(stage_category(self.store, response, '2026-11-24T00:00:00Z', 'skirts', 1)), 1)
        self.assertEqual(len(stage_category(self.store, response, '2026-11-24T00:00:00Z', 'skirts', 2)), 1)
        self.assertEqual(stage_category(self.store, response, '2026-11-24T00:00:00Z', 'skirts', 2), [])
        self.assertEqual(len(self.store.candidates()), 2)

    def test_live_batch_reserves_and_respects_attempt_limit(self):
        class Client:
            api_key = 'fixture-secret'
            calls = 0
            def request(self, **params):
                self.calls += 1
                return {'images_results': []}
        client = Client()
        report = run_batch(self.store, client, max_requests=2)
        self.assertEqual(client.calls, 2)
        self.assertEqual(report['batchRequests'], 2)
        self.assertEqual(report['providerUsage'][0]['attempts'], 2)
        self.assertEqual(len(self.store.responses('images')), 2)

    def test_offline_cached_replay_spends_nothing_and_never_publishes(self):
        self.store.archive_response('images', 'site:pacsun.com skirt', {'images_results': [self.row]})
        report = run_batch(self.store)
        self.assertEqual(report['totalListings'], 1)
        self.assertEqual(report['batchRequests'], 0)
        self.assertEqual(report['providerUsage'], [])
        self.assertEqual(report['states'], {'needs_review': 1})
        self.assertEqual(self.store.search()['total'], 0)
        self.assertEqual(run_batch(self.store)['addedListingIDs'], [])


if __name__ == '__main__':
    unittest.main()
