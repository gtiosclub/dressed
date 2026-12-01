import json
from pathlib import Path
import tempfile
import unittest

from import_pipeline import ImportStore
from import_replay import replay_imports
from import_worker import process_links
from retail_product import from_metadata
from link_metadata import extract_metadata

ROOT = Path(__file__).parent


class ReplayTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.store = ImportStore(Path(self.temp.name) / 'live.sqlite', 'live', clock=lambda: 1800000000)
        self.fixture = json.loads((ROOT / 'fixtures/shopping-replay.json').read_text())
        self.config = {'queries': ['fixture baggy jeans'], 'monthlyRequestLimit': 2, 'maxRequestsPerTick': 2}
        self.store.archive_response('search', 'fixture baggy jeans', self.fixture['searches']['fixture baggy jeans'])

    def test_offline_replay_is_repeatable_preserves_time_and_does_not_spend(self):
        self.store.archive_response('details', 'fixture-jeans-token', self.fixture['details']['fixture-jeans-token'])
        first = replay_imports(self.store, self.config)
        product = self.store.candidates()[0]['product']
        with self.store.db() as db:
            count = db.execute('SELECT count(*) FROM evidence').fetchone()[0]
        second = replay_imports(self.store, self.config)
        self.assertEqual(first['uniqueListingsStaged'], 1)
        self.assertEqual(second['detailRequests'], 0)
        self.assertEqual(second['searchRequests'], 0)
        self.assertEqual(product['observedAt'], self.store.candidates()[0]['product']['observedAt'])
        with self.store.db() as db:
            self.assertEqual(db.execute('SELECT count(*) FROM evidence').fetchone()[0], count)
            self.assertEqual(db.execute('SELECT count(*) FROM usage').fetchone()[0], 0)

    def test_missing_details_are_deferred_offline_then_fetched_once(self):
        offline = replay_imports(self.store, self.config)
        self.assertEqual(offline['uniqueListingsStaged'], 0)
        fixture = self.fixture
        class Client:
            calls = 0
            def details(self, token):
                self.calls += 1
                return fixture['details'][token]
        client = Client()
        report = replay_imports(self.store, self.config, client, 1)
        self.assertEqual(report['uniqueListingsStaged'], 1)
        self.assertEqual(client.calls, 1)
        replay_imports(self.store, self.config, client, 1)
        self.assertEqual(client.calls, 1)

    def test_existing_link_reuses_candidate_without_fetching(self):
        self.store.archive_response('details', 'fixture-jeans-token', self.fixture['details']['fixture-jeans-token'])
        replay_imports(self.store, self.config)
        submission = self.store.submit('test-user', 'retry-one', 'https://shop.example/jeans?utm_source=test', True)
        def should_not_fetch(url):
            raise AssertionError('duplicate link should not be fetched')
        result = process_links(self.store, should_not_fetch)
        self.assertTrue(result[0]['reused'])
        self.assertEqual(self.store.submission(submission['id'], 'test-user')['state'], 'needs_review')
        self.assertEqual(len(self.store.candidates()), 1)

    def test_partial_or_older_data_cannot_erase_richer_newer_metadata(self):
        url = 'https://shop.example/jeans'
        html = '<script type="application/ld+json">{"@type":"Product","name":"New title","description":"Cotton denim","image":"https://img.example/front.jpg"}</script>'
        rich = from_metadata(extract_metadata(html, url))
        rich['observedAt'] = '2026-11-24T00:00:00+00:00'
        self.store.stage(rich, url, 'user-link')
        poor = dict(rich, description=None, title='Old title', photos=[], observedAt='2026-11-20T00:00:00Z')
        self.store.stage(poor, url, 'serpapi')
        result = self.store.candidates()[0]['product']
        self.assertEqual(result['title'], 'New title')
        self.assertEqual(result['description'], 'Cotton denim')
        self.assertTrue(result['photos'])

    def test_replay_fills_offer_metadata_without_overwriting_newer_quote(self):
        from retail_product import empty_product, empty_offer
        url = 'https://shop.example/jeans'
        old = empty_product('test', 'one', url, '2026-11-24T01:00:01Z')
        old['offers'] = [dict(empty_offer(old['observedAt']), productURL=url, priceText='$52.00')]
        self.store.stage(old, url, 'serpapi')
        replayed = dict(old, observedAt='2026-11-24T01:00:00Z', offers=[dict(old['offers'][0], amount='52.0')])
        self.store.stage(replayed, url, 'serpapi')
        self.assertEqual(self.store.candidates()[0]['product']['offers'][0]['amount'], '52.0')
        changed = dict(replayed, offers=[dict(replayed['offers'][0], priceText='$10.00', amount='10.0')])
        self.store.stage(changed, url, 'serpapi')
        self.assertEqual(self.store.candidates()[0]['product']['offers'][0]['amount'], '52.0')

    def test_category_report_suggests_without_mutating_source_data(self):
        from import_quality import quality_report
        self.store.archive_response('details', 'fixture-jeans-token', self.fixture['details']['fixture-jeans-token'])
        replay_imports(self.store, self.config)
        report = quality_report(self.store)
        self.assertEqual(report['suggestedCategoryCounts'], {'pants': 1})
        self.assertEqual(report['missingFields']['sourceCategory'], 1)
        self.assertIsNone(self.store.candidates()[0]['product']['sourceCategory'])

    def test_cached_off_label_detail_can_supply_target_merchant_without_spending(self):
        config = dict(self.config, retailers={'target': {'merchantHosts': ['shop.example'], 'searchSourceNames': ['Target store']}},
                      queries=[{'query': 'fixture baggy jeans', 'retailerId': 'target'}])
        self.store.archive_response('details', 'fixture-jeans-token', self.fixture['details']['fixture-jeans-token'])
        report = replay_imports(self.store, config)
        self.assertEqual(report['detailRequests'], 0)
        self.assertEqual(report['uniqueListingsStaged'], 1)


if __name__ == '__main__':
    unittest.main()
