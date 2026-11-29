import base64
from io import BytesIO
import json
from pathlib import Path
import tempfile
import unittest
from PIL import Image
from contributions import Contributions, normalized_photo
from import_pipeline import ImportStore, Conflict


def image(color='blue'):
    out = BytesIO(); Image.new('RGB', (40, 60), color).save(out, 'JPEG')
    return base64.b64encode(out.getvalue()).decode()


class ContributionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = ImportStore(Path(self.temp.name) / 'catalog.sqlite')
        self.api = Contributions(self.store)
        self.photo = self.api.upload('alice', 'photo-1', image())['id']
        self.payload = dict(clientRequestId='request-1', title='Blue denim jacket', category='outerwear',
                            brand='Example', styleCode='J123', color='Blue', url='',
                            photos=[{'id': self.photo, 'role': 'front'}], choice='new', targetId='',
                            publicCredit=True, confirmSharedCatalog=True)

    def tearDown(self): self.temp.cleanup()

    def accept(self, payload=None, owner='alice', **kwargs):
        submission = self.api.submit(owner, payload or self.payload)
        return self.api.review(submission['id'], accept=True, reviewer='test-reviewer', photos_approved=True, **kwargs)

    def test_private_upload_and_owner_scoped_history(self):
        self.assertIsNone(self.api.photo('bob', self.photo))
        self.assertIsNotNone(self.api.photo('alice', self.photo))
        self.api.submit('alice', self.payload)
        self.assertEqual(self.api.history('bob')['contributions'], [])
        with self.assertRaises(ValueError): self.api.submit('bob', self.payload)

    def test_pending_no_points_then_atomic_idempotent_award(self):
        pending = self.api.submit('alice', self.payload)
        self.assertEqual(pending['points'], 0)
        self.assertEqual(pending['state'], 'pending_review')
        self.assertEqual(self.api.submit('alice', self.payload)['id'], pending['id'])
        first = self.accept()
        self.assertEqual(first['points'], 10)
        self.assertEqual(self.accept(), first)
        self.assertEqual(self.api.history('alice')['points'], 10)
        self.assertIsNotNone(self.api.photo('bob', self.photo))
        record = self.store.search()['products'][0]
        self.assertEqual(record['contributions'][0]['userId'], 'alice')
        self.assertEqual(record['verification']['state'], 'community_submitted')

    def test_conflicting_retry_and_untrusted_fields_rejected(self):
        self.api.submit('alice', self.payload)
        with self.assertRaises(Conflict): self.api.submit('alice', dict(self.payload, title='Changed'))
        for field in ('points', 'owner', 'verified', 'state'):
            with self.assertRaises(ValueError): self.api.submit('alice', dict(self.payload, **{field: 100}))

    def test_repeated_upload_is_idempotent_but_changed_bytes_conflict(self):
        self.assertEqual(self.api.upload('alice', 'photo-1', image())['id'], self.photo)
        with self.assertRaises(Conflict): self.api.upload('alice', 'photo-1', image('red'))

    def test_same_item_adds_photos_retains_credit_no_repeated_points(self):
        product = self.accept()['productId']
        bob_photo = self.api.upload('bob', 'photo-2', image('red'))['id']
        payload = dict(self.payload, clientRequestId='bob-1', choice='same', targetId=product,
                       photos=[{'id': bob_photo, 'role': 'back'}], publicCredit=False)
        result = self.accept(payload, 'bob', target_id=product)
        self.assertEqual(result['points'], 5)
        self.assertEqual(len(self.store.search()['products']), 1)
        record = self.store.search()['products'][0]
        self.assertEqual(len(record['retailProduct']['photos']), 2)
        self.assertEqual(record['contributions'][0]['userId'], 'alice')
        self.assertIsNone(record['contributions'][1]['userId'])
        repeat = self.accept(dict(payload, clientRequestId='bob-2'), 'bob', target_id=product)
        self.assertEqual(repeat['points'], 0)

    def test_duplicate_information_does_not_earn_points(self):
        pid = self.accept()['productId']
        photo = self.api.upload('bob', 'copy', image())['id']
        result = self.accept(dict(self.payload, photos=[{'id': photo, 'role': 'front'}], choice='same', targetId=pid), 'bob', target_id=pid)
        self.assertEqual(result['points'], 0)

    def test_similar_items_are_suggestions_not_merges(self):
        pid = self.accept()['productId']
        results = self.api.matches('alice', self.payload)['matches']
        self.assertEqual(results[0]['id'], pid)
        self.assertIn('style code', results[0]['reason'])
        new = self.accept(dict(self.payload, clientRequestId='request-2', color='Red', choice='variant', targetId=pid))
        self.assertNotEqual(new['productId'], pid)
        variant = next(r for r in self.store.search()['products'] if r['id'] == new['productId'])
        self.assertEqual(variant['variantOf'], pid)

    def test_link_alone_never_verifies_and_exact_url_deduplicates(self):
        payload = dict(self.payload, url='https://shop.example/jacket?utm_source=app')
        first = self.accept(payload)
        second = self.accept(dict(payload, clientRequestId='request-2', url='https://shop.example/jacket'))
        self.assertEqual(first['productId'], second['productId'])
        self.assertEqual(second['points'], 0)
        self.assertEqual(self.store.search()['products'][0]['verification']['state'], 'community_submitted')

    def test_badge_requires_reviewed_evidence(self):
        sid = self.api.submit('alice', dict(self.payload, url='https://shop.example/jacket'))['id']
        with self.assertRaises(ValueError):
            self.api.review(sid, accept=True, reviewer='operator', photos_approved=True, verified_candidate='invented')

    def test_rejection_does_not_publish_or_award(self):
        sid = self.api.submit('alice', self.payload)['id']
        self.api.review(sid, accept=False, reviewer='operator', reason='Wrong product')
        self.assertEqual(self.store.search()['total'], 0)
        self.assertEqual(self.api.history('alice')['points'], 0)

    def test_limits_confirmation_and_invalid_images(self):
        with self.assertRaises(ValueError): self.api.upload('alice', 'bad', 'not image')
        with self.assertRaises(ValueError): self.api.submit('alice', dict(self.payload, confirmSharedCatalog=False))
        with self.assertRaises(ValueError): self.api.submit('alice', dict(self.payload, photos=self.payload['photos'] * 9))
        with self.assertRaises(ValueError): self.api.submit('alice', dict(self.payload, photos=[], url=''))
        clean, _, _ = normalized_photo(image())
        self.assertFalse(Image.open(BytesIO(clean)).getexif())

    def test_publication_requires_photo_review(self):
        sid = self.api.submit('alice', self.payload)['id']
        with self.assertRaises(ValueError): self.api.review(sid, accept=True, reviewer='operator')
        self.assertEqual(self.api.history('alice')['points'], 0)

if __name__ == '__main__': unittest.main()

class ContributionHTTPTests(unittest.TestCase):
    def test_authentication_owner_isolation_and_no_public_approval(self):
        import threading
        from http.server import ThreadingHTTPServer
        from urllib.request import Request, urlopen
        from urllib.error import HTTPError
        from import_service import make_handler
        with tempfile.TemporaryDirectory() as directory:
            store = ImportStore(Path(directory) / 'test.sqlite')
            def verify(token):
                if token not in ('alice', 'bob'): raise ValueError('invalid')
                return token
            server = ThreadingHTTPServer(('127.0.0.1', 0), make_handler(store, verify))
            thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
            def call(path, body=None, token='alice'):
                headers = {'Content-Type': 'application/json'}
                if token: headers['Authorization'] = 'Bearer '+token
                req = Request(f'http://127.0.0.1:{server.server_port}'+path,
                              data=json.dumps(body).encode() if body is not None else None, headers=headers)
                try:
                    with urlopen(req) as response: return response.status, response.read()
                except HTTPError as error: return error.code, error.read()
            try:
                self.assertEqual(call('/v1/contributions', token='')[0], 401)
                self.assertEqual(call('/v1/contributions', token='forged')[0], 401)
                status, raw = call('/v1/contribution-photos', {'clientRequestId': 'photo', 'image': image()})
                self.assertEqual(status, 201); pid = json.loads(raw)['id']
                self.assertEqual(call('/v1/contribution-photos/'+pid, token='bob')[0], 404)
                self.assertEqual(call('/v1/contribution-photos/'+pid)[0], 200)
                self.assertEqual(call('/v1/contributions/approve', {})[0], 404)
                payload = dict(clientRequestId='submission', title='Test shirt', category='tops', photos=[{'id': pid, 'role': 'front'}],
                               choice='new', targetId='', publicCredit=False, confirmSharedCatalog=True)
                self.assertEqual(call('/v1/contribution-matches', payload)[0], 200)
                status, result = call('/v1/contributions', payload)
                self.assertEqual(status, 202)
                self.assertEqual(json.loads(result)['points'], 0)
                self.assertEqual(json.loads(call('/v1/contributions', token='bob')[1])['contributions'], [])
                self.assertEqual(call('/v1/contributions', {'owner': 'bob', 'points': 100})[0], 400)
                self.assertEqual(call('/v1/contribution-photos', {'clientRequestId': 'bad', 'image': 'garbage'})[0], 400)
            finally:
                server.shutdown(); server.server_close(); thread.join()

class VerificationTests(unittest.TestCase):
    setUp = ContributionTests.setUp
    tearDown = ContributionTests.tearDown
    accept = ContributionTests.accept
    def test_checked_link_requires_fresh_approved_evidence_and_expires(self):
        from retail_product import empty_product
        url = 'https://shop.example/jacket'
        product = empty_product('test', 'jacket', url, '2026-11-29T00:00:00Z')
        product['title'] = 'Blue denim jacket'
        product['photos'] = [{'url': 'https://shop.example/image.jpg', 'role': 'primary', 'sourceURL': url, 'reuseStatus': 'unreviewed'}]
        cid = self.store.stage(product, url, 'test')
        # stage returns an ID; approval supplies reviewed retailer/image evidence.
        if isinstance(cid, dict): cid = cid['id']
        self.store.review(cid, title='Blue denim jacket', category='outerwear', retailer='Example',
                          image_url='https://shop.example/image.jpg', source_verified=True, image_use_approved=True)
        submission = self.api.submit('alice', dict(self.payload, url=url))
        result = self.api.review(submission['id'], accept=True, reviewer='operator', photos_approved=True,
                                 verified_candidate=cid)
        record = next(r for r in self.store.search()['products'] if r['id'] == result['productId'])
        self.assertEqual(record['verification']['state'], 'retailer_link_checked')
        now = self.store.clock()
        self.store.clock = lambda: now + 31 * 86400
        record = next(r for r in self.store.search()['products'] if r['id'] == result['productId'])
        self.assertEqual(record['verification']['state'], 'needs_recheck')

    def test_conflicting_identity_cannot_merge_or_award(self):
        pid = self.accept()['productId']
        submission = self.api.submit('alice', dict(self.payload, clientRequestId='wrong', color='Red', choice='same', targetId=pid))
        with self.assertRaises(ValueError):
            self.api.review(submission['id'], accept=True, reviewer='operator', photos_approved=True, target_id=pid)
        self.assertEqual(self.api.history('alice')['points'], 10)
