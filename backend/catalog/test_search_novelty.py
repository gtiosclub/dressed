import json
from pathlib import Path
import tempfile
import unittest
from import_pipeline import ImportStore
from import_worker import poll_queries, ReplayClient

ROOT = Path(__file__).parent

class SearchNoveltyTests(unittest.TestCase):
    def test_known_results_back_off_and_cached_details_do_not_spend_again(self):
        with tempfile.TemporaryDirectory() as temp:
            clock = [1000000]
            store = ImportStore(Path(temp) / 'test.sqlite', clock=lambda: clock[0])
            config = dict(json.loads((ROOT / 'fixtures/import-config.json').read_text()),
                          queries=['fixture baggy jeans'], intervalSeconds=3600, monthlyRequestLimit=100)
            client = ReplayClient(ROOT / 'fixtures/shopping-replay.json')
            first = poll_queries(store, config, client)[0]
            self.assertEqual((first['newCount'], first['knownCount'], first['attempts']), (1, 0, 2))
            self.assertEqual(poll_queries(store, config, client), [])
            clock[0] += 3601
            repeat = poll_queries(store, config, client)[0]
            self.assertEqual((repeat['newCount'], repeat['knownCount'], repeat['attempts']), (0, 1, 1))
            with store.db() as db:
                self.assertEqual(db.execute('SELECT due FROM schedules').fetchone()[0], clock[0] + 7200)
            self.assertEqual(len(store.candidates()), 1)
            clock[0] += 3601
            self.assertEqual(poll_queries(store, config, client), [])

    def test_one_query_per_tick_rotates_unattempted_queries_first(self):
        with tempfile.TemporaryDirectory() as temp:
            store = ImportStore(Path(temp) / 'test.sqlite')
            config = dict(json.loads((ROOT / 'fixtures/import-config.json').read_text()), maxQueriesPerTick=1)
            client = ReplayClient(ROOT / 'fixtures/shopping-replay.json')
            self.assertEqual(poll_queries(store, config, client)[0]['query'], 'fixture baggy jeans')
            self.assertEqual(poll_queries(store, config, client)[0]['query'], 'fixture empty search')
            self.assertEqual(poll_queries(store, config, client), [])
