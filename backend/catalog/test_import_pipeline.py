import concurrent.futures
import json
from pathlib import Path
import tempfile
import threading
import unittest
from http.server import ThreadingHTTPServer
from urllib.request import Request, urlopen
from urllib.error import HTTPError

from import_pipeline import ImportStore, Conflict, QuotaExceeded, canonical_url
from import_worker import process_links, poll_queries, ReplayClient, fetch_page, public_addresses, AcquisitionError
from import_service import make_handler

ROOT = Path(__file__).parent


class PipelineTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / 'imports.sqlite'
        self.time = 1800000000
        self.store = ImportStore(self.path, clock=lambda: self.time)
        self.html = (ROOT / 'fixtures/product-page.html').read_text()
        self.config = json.loads((ROOT / 'fixtures/import-config.json').read_text())

    def ingest(self, owner='a', request='one', url='https://shop.example/jeans'):
        sub = self.store.submit(owner, request, url, True)
        process_links(self.store, lambda url: (url, self.html))
        return self.store.submission(sub['id'], owner)

    def approve(self, cid):
        return self.store.review(cid, title='Fixture jeans', category='pants', retailer='Fixture store',
                                 image_url='https://images.example/jeans.jpg', source_verified=True, image_use_approved=True)

    def test_both_sources_converge_without_overwriting_reviewed_record(self):
        sub = self.ingest()
        self.assertEqual(self.store.search()['total'], 0)
        record = self.approve(sub['candidate_id'])
        self.assertEqual(self.store.index_jobs()[0]['action'], 'upsert')
        self.assertEqual(self.store.index_jobs()[0]['state'], 'pending')
        report = poll_queries(self.store, self.config, ReplayClient(ROOT / 'fixtures/shopping-replay.json'))
        self.assertEqual(report[0]['candidateIds'], [record['id']])
        self.assertEqual(len(self.store.candidates()), 1)
        self.assertEqual(self.store.search('jeans')['products'][0]['title'], 'Fixture jeans')
        with self.store.db() as db:
            self.assertEqual(db.execute('SELECT count(*) FROM evidence').fetchone()[0], 2)
            self.assertEqual(db.execute('SELECT count(*) FROM provider_responses').fetchone()[0], 3)
        # Search is independent of the raw first-200 Firestore fetch.
        self.assertEqual(self.store.search(category='shoes')['total'], 0)

    def test_private_submission_authorization_and_confirmation(self):
        with self.assertRaises(ValueError):
            self.store.submit('a', 'x', 'https://shop.example/jeans', False)
        sub = self.ingest()
        self.assertIsNone(self.store.submission(sub['id'], 'b'))
        self.assertNotIn('owner', sub)
        self.assertEqual(self.store.submission(sub['id'], 'a')['state'], 'needs_review')

    def test_retailer_query_filters_by_actual_destination_not_label(self):
        class Client:
            def search(self, query):
                return {'shopping_results': [
                    {'product_id': 'ok', 'title': 'Jeans', 'source': 'Wrong display label', 'product_link': 'https://www.pacsun.com/jeans', 'thumbnail': 'https://images.example/jeans.jpg'},
                    {'product_id': 'wrong', 'title': 'Jeans', 'source': 'PacSun', 'product_link': 'https://other.example/jeans'},
                    {'product_id': 'spoof', 'title': 'Jeans', 'source': 'PacSun', 'product_link': 'https://pacsun.com.evil.example/jeans'}]}
        config = dict(self.config, queries=[{'query': 'Pacsun jeans', 'retailerId': 'pacsun'}],
                      retailers={'pacsun': {'name': 'PacSun', 'merchantHosts': ['www.pacsun.com', 'pacsun.com']}})
        report = poll_queries(self.store, config, Client())
        self.assertEqual(report[0]['excludedMerchantOffers'], 2)
        self.assertEqual(len(self.store.candidates()), 1)
        self.assertEqual(self.store.candidates()[0]['url'], 'https://www.pacsun.com/jeans')

    def test_per_tick_budget_includes_details_and_searches(self):
        config = dict(self.config, maxRequestsPerTick=1)
        report = poll_queries(self.store, config, ReplayClient(ROOT / 'fixtures/shopping-replay.json'))
        with self.store.db() as db:
            self.assertEqual(db.execute('SELECT attempts FROM usage').fetchone()[0], 1)
        self.assertEqual(report[0]['error'], 'tick_budget_exhausted')

    def test_idempotency_and_conflicting_retry(self):
        a = self.store.submit('a', 'x', 'https://shop.example/jeans?utm_source=test&variant=blue', True)
        b = self.store.submit('a', 'x', 'https://shop.example/jeans?variant=blue', True)
        self.assertEqual(a['id'], b['id'])
        with self.assertRaises(Conflict):
            self.store.submit('a', 'x', 'https://shop.example/jeans?variant=red', True)
        self.assertNotEqual(canonical_url(a['url']), canonical_url('https://shop.example/jeans?variant=red'))

    def test_shopping_tracking_does_not_split_listing_identity(self):
        first = canonical_url('https://www.pacsun.com/tee.html?glCountry=US&glCurrency=USD&srsltid=tracking-a&variant=blue')
        second = canonical_url('https://www.pacsun.com/tee.html?glCountry=US&glCurrency=USD&srsltid=tracking-b&variant=blue')
        self.assertEqual(first, second)
        self.assertIn('glCurrency=USD', first)
        self.assertIn('variant=blue', first)

    def test_daily_quota_does_not_block_idempotent_retry(self):
        self.store.submit('a', '1', 'https://shop.example/jeans', True, daily_limit=1)
        self.store.submit('a', '1', 'https://shop.example/jeans', True, daily_limit=1)
        with self.assertRaises(QuotaExceeded):
            self.store.submit('a', '2', 'https://shop.example/other', True, daily_limit=1)

    def test_concurrent_requests_create_one_submission(self):
        with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
            ids = list(pool.map(lambda _: self.store.submit('a', 'same', 'https://shop.example/jeans', True)['id'], range(10)))
        self.assertEqual(len(set(ids)), 1)

    def test_reclaimed_job_cannot_be_finished_by_old_worker(self):
        sub = self.store.submit('a', 'x', 'https://shop.example/jeans', True)
        first = self.store.claim()
        self.assertIsNone(self.store.claim())
        self.time += 301
        second = self.store.claim()
        self.store.finish(first, error='old_error')
        self.assertEqual(self.store.submission(sub['id'], 'a')['state'], 'processing')
        self.store.finish(second, error='source_blocked')
        self.assertEqual(self.store.retry(sub['id'], 'a')['state'], 'queued')

    def test_failed_link_retains_status_and_can_retry(self):
        sub = self.store.submit('a', 'x', 'https://shop.example/jeans', True)
        def fail(url):
            raise RuntimeError('secret-token-private-url')
        process_links(self.store, fail)
        status = self.store.submission(sub['id'], 'a')
        self.assertEqual(status['error'], 'RuntimeError')
        self.store.retry(sub['id'], 'a')
        process_links(self.store, lambda url: (url, self.html))
        self.assertEqual(self.store.submission(sub['id'], 'a')['state'], 'needs_review')

    def test_schedule_and_budget_survive_restart(self):
        client = ReplayClient(ROOT / 'fixtures/shopping-replay.json')
        poll_queries(self.store, self.config, client)
        restarted = ImportStore(self.path, clock=lambda: self.time)
        self.assertEqual(poll_queries(restarted, self.config, client), [])
        with restarted.db() as db:
            self.assertEqual(db.execute('SELECT attempts FROM usage').fetchone()[0], 3)
        self.time += 86401
        config = dict(self.config, monthlyRequestLimit=3)
        report = poll_queries(restarted, config, client)
        self.assertTrue(all(r['error'] == 'monthly_budget_exhausted' for r in report))
        self.assertEqual(len(restarted.candidates()), 1)

    def test_budget_reservation_is_atomic(self):
        def reserve(_):
            try:
                self.store.reserve_attempt(2)
                return True
            except QuotaExceeded:
                return False
        with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
            self.assertEqual(sum(pool.map(reserve, range(10))), 2)

    def test_fixture_database_cannot_be_used_live(self):
        with self.assertRaises(ValueError):
            ImportStore(self.path, mode='live')

    def test_review_requires_source_and_image_approval(self):
        sub = self.ingest()
        with self.assertRaises(ValueError):
            self.store.review(sub['candidate_id'], title='Jeans', category='pants', retailer='Shop',
                              image_url='https://images.example/jeans.jpg', source_verified=True, image_use_approved=False)
        self.assertEqual(self.store.search()['total'], 0)
        self.approve(sub['candidate_id'])
        self.store.remove(sub['candidate_id'])
        self.assertEqual(self.store.search()['total'], 0)
        self.assertEqual(self.store.submission(sub['id'], 'a')['state'], 'removed')
        self.assertEqual(self.store.index_jobs()[0]['action'], 'delete')

    def test_search_over_entire_catalog_and_page(self):
        for i in range(205):
            from retail_product import from_metadata
            from link_metadata import extract_metadata
            cid = self.store.stage(from_metadata(extract_metadata(self.html, f'https://shop.example/{i}')), f'https://shop.example/{i}', 'test')
            self.approve(cid)
        self.assertEqual(self.store.search(limit=100)['total'], 205)
        self.assertEqual(len(self.store.search(offset=200)['products']), 5)

    def test_provider_archive_redacts_credentials(self):
        self.store.archive_response('search', 'query', {'api_key': 'secret', 'message': 'secret'}, 'secret')
        with self.store.db() as db:
            self.assertNotIn('secret', db.execute('SELECT response FROM provider_responses').fetchone()[0])

    def test_http_denies_unauthenticated_cross_user_and_admin_writes(self):
        def verify(token):
            if token not in ('a', 'b'):
                raise ValueError()
            return token
        server = ThreadingHTTPServer(('127.0.0.1', 0), make_handler(self.store, verify))
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        base = f'http://127.0.0.1:{server.server_port}'
        def request(path, token=None, payload=None):
            headers = {'Authorization': 'Bearer ' + token} if token else {}
            req = Request(base + path, headers=headers, data=json.dumps(payload).encode() if payload is not None else None)
            try:
                with urlopen(req, timeout=3) as response:
                    return response.status, json.load(response)
            except HTTPError as error:
                with error:
                    return error.code, json.load(error)
        self.assertEqual(request('/v1/products')[0], 401)
        status, sub = request('/v1/product-submissions', 'a', {'url': 'https://shop.example/jeans', 'clientRequestId': 'api', 'confirmSharedCatalog': True})
        self.assertEqual(status, 202)
        path = '/v1/product-submissions/' + sub['id']
        self.assertEqual(request(path, 'b')[0], 404)
        self.assertEqual(request(path, 'a')[0], 200)
        self.assertEqual(request('/v1/products', 'a', {'status': 'active'})[0], 404)
        self.assertEqual(request('/v1/product-submissions', 'a', {'url': 'https://shop.example/jeans', 'clientRequestId': 'api', 'confirmSharedCatalog': True, 'owner': 'b'})[0], 400)
        process_links(self.store, lambda url: (url, self.html))
        self.approve(self.store.submission(sub['id'], 'a')['candidate_id'])
        self.assertEqual(request('/v1/products?q=jeans', 'b')[1]['total'], 1)


class FetchTests(unittest.TestCase):
    def test_html_success_and_size_or_type_failure(self):
        import io
        from types import SimpleNamespace
        class Response:
            status = 200
            content_type = 'text/html; charset=utf-8'
            payload = b'<html>Product</html>'
            def __init__(self):
                self.body = io.BytesIO(self.payload)
                self.fp = SimpleNamespace(raw=SimpleNamespace(_sock=SimpleNamespace(settimeout=lambda _: None)))
            def getheader(self, key, default=None):
                return self.content_type if key == 'Content-Type' else default
            def read1(self, size):
                return self.body.read(size)
        class Connection:
            def __init__(self, *args): pass
            def request(self, *args, **kwargs): pass
            def getresponse(self): return Response()
            def close(self): pass
        resolver = lambda *a, **k: [(2,1,6,'',('8.8.8.8',443))]
        url = 'https://shop.example/product'
        self.assertEqual(fetch_page(url, ['shop.example'], resolver, Connection), (url, '<html>Product</html>'))
        Response.payload = b'x' * 2_000_001
        with self.assertRaisesRegex(AcquisitionError, 'response_too_large'):
            fetch_page(url, ['shop.example'], resolver, Connection)
        Response.content_type = 'application/octet-stream'
        with self.assertRaisesRegex(AcquisitionError, 'unsupported_content_type'):
            fetch_page(url, ['shop.example'], resolver, Connection)

    def test_rejects_private_dns_and_unsupported_hosts_before_connection(self):
        with self.assertRaises(AcquisitionError):
            public_addresses('shop.example', lambda *a, **k: [(2,1,6,'',('127.0.0.1',443))])
        with self.assertRaises(AcquisitionError):
            fetch_page('https://other.example/product', ['shop.example'])

    def test_pins_validated_address_and_rechecks_redirect_host(self):
        calls = []
        class Response:
            status = 302
            def getheader(self, key, default=None):
                return 'https://private.example/item' if key == 'Location' else default
        class Connection:
            def __init__(self, host, address, timeout):
                calls.append((host, address))
            def request(self, *a, **k): pass
            def getresponse(self): return Response()
            def close(self): pass
        resolver = lambda *a, **k: [(2,1,6,'',('8.8.8.8',443))]
        with self.assertRaises(AcquisitionError):
            fetch_page('https://shop.example/product', ['shop.example'], resolver, Connection)
        self.assertEqual(calls, [('shop.example', '8.8.8.8')])


class CredentialTests(unittest.TestCase):
    def test_environment_precedence_and_private_key_file(self):
        from import_cli import load_serpapi_key
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'serpapi.key'
            path.write_text('test-file-key\n')
            path.chmod(0o600)
            self.assertEqual(load_serpapi_key({}, path), 'test-file-key')
            self.assertEqual(load_serpapi_key({'SERPAPI_API_KEY': 'test-env-key'}, path), 'test-env-key')
            path.chmod(0o644)
            with self.assertRaisesRegex(ValueError, '0600'):
                load_serpapi_key({}, path)
            link = Path(directory) / 'link'
            link.symlink_to(path)
            with self.assertRaises(OSError):
                load_serpapi_key({}, link)

    def test_empty_or_missing_key_fails_without_value_disclosure(self):
        from import_cli import load_serpapi_key
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'serpapi.key'
            with self.assertRaisesRegex(ValueError, 'Configure'):
                load_serpapi_key({}, path)
            path.write_text('')
            path.chmod(0o600)
            with self.assertRaisesRegex(ValueError, 'empty or malformed'):
                load_serpapi_key({}, path)


if __name__ == '__main__':
    unittest.main()
