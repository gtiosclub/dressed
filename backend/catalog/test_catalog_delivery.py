import json
from pathlib import Path
import tempfile
import unittest
from catalog_delivery import CatalogDelivery, studio_image_url, fetch_image
from import_pipeline import ImportStore, Conflict
from import_worker import process_links

ROOT = Path(__file__).parent

class Publisher:
    def __init__(self): self.records = {}
    def put(self, record): self.records[record['id']] = record
    def urls(self): return [('https://shop.example/jeans', 'existing-cloud-id')]

class DeliveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(); self.addCleanup(self.temp.cleanup)
        self.store = ImportStore(Path(self.temp.name) / 'db.sqlite')
        self.store.submit('test', 'test', 'https://shop.example/jeans', True)
        process_links(self.store, lambda u: (u, (ROOT / 'fixtures/product-page.html').read_text()))
        self.cid = self.store.candidates()[0]['id']
        self.publisher = Publisher()
        self.delivery = CatalogDelivery(self.store, Path(self.temp.name) / 'media', 'https://admin.example.com', self.publisher)

    def approve(self, title='Reviewed jeans'):
        self.store.review(self.cid, title=title, retailer='Fixture', category='pants', image_url='https://images.example/jeans.jpg', source_verified=True, image_use_approved=True)

    def revision(self):
        with self.store.db() as db:
            return self.store.revision(db.execute('SELECT * FROM candidates WHERE id=?',(self.cid,)).fetchone())

    def prepare(self):
        def process(data, directory):
            directory.mkdir(parents=True, exist_ok=True)
            path = directory / 'cutout.png'; path.write_bytes(b'fixture-png')
            return path, {'flags': []}
        return self.delivery.work([], fetcher=lambda *_: b'fixture', processor=process)

    def test_explicit_review_idempotent_publish_and_existing_cloud_identity(self):
        self.approve(); self.delivery.sync_cloud_urls()
        with self.assertRaises(Conflict): self.delivery.publish(self.cid, self.revision(), True, 'operator')
        self.assertEqual(self.prepare(), 1)
        self.assertEqual(self.prepare(), 0)
        with self.assertRaises(ValueError): self.delivery.publish(self.cid, self.revision(), False, 'operator')
        self.delivery.publish(self.cid, self.revision(), True, 'operator')
        self.delivery.publish(self.cid, self.revision(), True, 'operator')
        self.assertEqual(list(self.publisher.records), ['existing-cloud-id'])
        self.assertTrue(self.publisher.records['existing-cloud-id']['cutoutImageURL'].startswith('https://admin.example.com/catalog-media/'))
        self.assertEqual(self.delivery.detail(self.cid)['state'], 'published')

    def test_changed_details_invalidate_previous_cutout(self):
        self.approve(); self.prepare(); old_revision = self.revision()
        self.approve('Changed name')
        with self.assertRaises(Conflict): self.delivery.publish(self.cid, old_revision, True, 'operator')
        with self.assertRaises(Conflict): self.delivery.publish(self.cid, self.revision(), True, 'operator')
        self.assertEqual(self.delivery.detail(self.cid)['state'], 'awaiting_review')
        self.assertEqual(self.prepare(), 1)

    def test_failed_preparation_requires_retry_and_never_publishes(self):
        self.approve()
        def fail(*_): raise ValueError('untrusted third-party error')
        self.delivery.work([], fetcher=fail)
        self.assertEqual(self.delivery.detail(self.cid)['state'], 'failed')
        self.assertEqual(self.delivery.detail(self.cid)['error'], 'ValueError')
        self.assertEqual(self.prepare(), 0)
        with self.assertRaises(Conflict): self.delivery.publish(self.cid, self.revision(), True, 'operator')
        self.assertFalse(self.publisher.records)

    def test_only_supported_retailer_assets_receive_resolution_parameters(self):
        url = 'https://img.hollisterco.com/is/image/anf/fixture_prod1?policy=product-medium'
        self.assertEqual(studio_image_url(url), 'https://img.hollisterco.com/is/image/anf/fixture_prod1?wid=1400&qlt=90')
        other = 'https://other.example/image?sw=300&variant=red'
        self.assertEqual(studio_image_url(other), other)

    def test_image_download_handles_response_closing_after_final_chunk(self):
        from types import SimpleNamespace
        class Response:
            status = 200
            fp = SimpleNamespace(raw=SimpleNamespace(_sock=SimpleNamespace(settimeout=lambda _: None)))
            def getheader(self, key, default=''): return 'image/jpeg' if key == 'Content-Type' else default
            def read1(self, size): self.fp = None; return b'jpeg-fixture'
        class Connection:
            def __init__(self, *_): pass
            def request(self, *_args, **_kwargs): pass
            def getresponse(self): return Response()
            def close(self): pass
        result = fetch_image('https://images.example/item.jpg', ['images.example'],
                             resolver=lambda *_args, **_kwargs: [(2, 1, 6, '', ('8.8.8.8', 443))], connection=Connection)
        self.assertEqual(result, b'jpeg-fixture')

    def test_gemini_failure_blocks_publication_and_success_is_saved_once(self):
        class Reviewer:
            calls = 0
            def review(self, *_):
                self.calls += 1
                if self.calls == 1: raise ValueError('provider failed')
                return {'verdict': 'needs_review', 'notes': 'Inspect edge.'}
        reviewer = Reviewer(); self.delivery.reviewer = reviewer
        self.approve(); self.prepare()
        self.assertEqual(self.delivery.detail(self.cid)['state'], 'failed')
        with self.assertRaises(Conflict): self.delivery.publish(self.cid, self.revision(), True, 'operator')
        with self.store.db() as db: db.execute('DELETE FROM cutout_jobs')
        self.prepare(); self.prepare()
        self.assertEqual(reviewer.calls, 2)
        self.assertEqual(self.delivery.detail(self.cid)['quality']['agentReview']['verdict'], 'needs_review')
        with self.assertRaises(ValueError): self.delivery.publish(self.cid, self.revision(), False, 'operator')
        self.delivery.publish(self.cid, self.revision(), True, 'operator')

    def test_enabling_gemini_requires_review_of_existing_ready_cutout(self):
        self.approve(); self.prepare()
        class Reviewer:
            def review(self, *_): return {'verdict': 'pass', 'notes': 'Intact.'}
        self.delivery.reviewer = Reviewer()
        with self.assertRaises(Conflict): self.delivery.publish(self.cid, self.revision(), True, 'operator')
        self.assertEqual(self.prepare(), 1)
        self.delivery.publish(self.cid, self.revision(), True, 'operator')
