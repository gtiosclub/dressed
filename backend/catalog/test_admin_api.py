import io
import json
from pathlib import Path
import tempfile
import unittest

from admin_api import AdminApp
from import_pipeline import ImportStore
from import_worker import process_links

ROOT = Path(__file__).parent
TOKEN = 'fixture-admin-token-not-a-real-secret-12345'


class AdminTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.store = ImportStore(Path(self.temp.name) / 'test.sqlite')
        self.app = AdminApp(self.store, {TOKEN: 'test-operator'})
        self.sub = self.store.submit('private-owner', 'fixture', 'https://shop.example/jeans', True)
        process_links(self.store, lambda u: (u, (ROOT / 'fixtures/product-page.html').read_text()))
        self.cid = self.store.candidates()[0]['id']

    def request(self, path, data=None, token=TOKEN, method=None, content_type='application/json'):
        path, _, query = path.partition('?')
        body = json.dumps(data).encode() if data is not None else b''
        env = {'PATH_INFO': path, 'QUERY_STRING': query, 'REQUEST_METHOD': method or ('GET' if data is None else 'POST'),
               'HTTP_AUTHORIZATION': 'Bearer ' + token, 'CONTENT_TYPE': content_type,
               'CONTENT_LENGTH': str(len(body)), 'wsgi.input': io.BytesIO(body)}
        result = {}
        def start(status, headers):
            result.update(status=int(status.split()[0]), headers=dict(headers))
        raw = b''.join(self.app(env, start))
        result['body'] = json.loads(raw) if result['headers']['Content-Type'] == 'application/json' else raw.decode()
        return result

    def detail(self):
        return self.request('/admin/api/candidates/' + self.cid)['body']

    def approval(self, **changes):
        return dict(revision=self.detail()['revision'], title='Reviewed jeans', category='pants', retailer='Fixture shop',
                    imageURL='https://images.example/jeans.jpg', sourceVerified=True, imageUseApproved=True, **changes)

    def test_all_admin_data_and_writes_require_operator(self):
        for path, data in [('/admin/api/overview', None), ('/admin/api/candidates', None),
                           ('/admin/api/submissions', None), ('/admin/api/candidates/' + self.cid, None),
                           ('/admin/api/candidates/' + self.cid + '/approve', self.approval()),
                           ('/admin/api/submissions/' + self.sub['id'] + '/retry', {})]:
            for token in ('', 'ordinary-user-token', '\u2603'):
                self.assertEqual(self.request(path, data, token)['status'], 401)
        self.assertEqual(self.store.search()['total'], 0)

    def test_approval_is_local_and_audited_and_rejects_stale_edit(self):
        payload = self.approval()
        path = '/admin/api/candidates/' + self.cid + '/approve'
        self.assertEqual(self.request(path, payload)['status'], 200)
        self.assertEqual(self.store.search()['total'], 1)
        detail = self.detail()
        self.assertEqual(detail['events'][0]['actor'], 'test-operator')
        self.assertEqual(detail['events'][0]['action'], 'approve')
        self.assertEqual(self.request(path, payload)['status'], 409)
        self.assertEqual(len(self.detail()['events']), 1)
        self.assertEqual(self.request('/admin/api/overview')['body']['capabilities']['firebasePublication'], False)

    def test_approved_metadata_only_change_invalidates_other_review(self):
        path = '/admin/api/candidates/' + self.cid + '/approve'
        self.assertEqual(self.request(path, self.approval())['status'], 200)
        payload = self.approval()
        payload['retailer'] = 'Corrected retailer'
        self.assertEqual(self.request(path, payload)['status'], 200)
        payload['retailer'] = 'Stale retailer'
        self.assertEqual(self.request(path, payload)['status'], 409)
        self.assertEqual(self.store.search()['products'][0]['retailer'], 'Corrected retailer')

    def test_audit_failure_rolls_back_approval(self):
        with self.store.db() as db:
            db.execute("CREATE TRIGGER fail_audit BEFORE INSERT ON admin_events BEGIN SELECT RAISE(ABORT, 'test'); END")
        result = self.request('/admin/api/candidates/' + self.cid + '/approve', self.approval())
        self.assertEqual(result['status'], 503)
        self.assertEqual(self.store.search()['total'], 0)
        self.assertEqual(self.detail()['state'], 'needs_review')
        self.assertEqual(self.store.index_jobs(), [])

    def test_failed_attestations_and_unknown_images_do_not_mutate(self):
        for field, value in [('sourceVerified', False), ('imageUseApproved', False), ('imageURL', 'https://other.example/fake.jpg'), ('category', 'invalid')]:
            payload = self.approval(); payload[field] = value
            self.assertEqual(self.request('/admin/api/candidates/' + self.cid + '/approve', payload)['status'], 400)
        self.assertEqual(self.store.search()['total'], 0)
        self.assertEqual(self.detail()['events'], [])

    def test_remove_revision_and_audit(self):
        stale = self.detail()['revision']
        self.request('/admin/api/candidates/' + self.cid + '/approve', self.approval())
        path = '/admin/api/candidates/' + self.cid + '/remove'
        self.assertEqual(self.request(path, {'revision': stale})['status'], 409)
        self.assertEqual(self.request(path, {'revision': self.detail()['revision']})['status'], 200)
        self.assertEqual(self.store.search()['total'], 0)
        self.assertEqual(self.detail()['events'][0]['action'], 'remove')

    def test_intake_confirmation_and_server_identity(self):
        data = {'url': 'https://shop.example/second', 'clientRequestId': 'admin-new', 'confirmSharedCatalog': False}
        self.assertEqual(self.request('/admin/api/submissions', data)['status'], 400)
        data['confirmSharedCatalog'] = True
        result = self.request('/admin/api/submissions', data)
        self.assertEqual(result['status'], 200)
        self.assertIsNotNone(self.store.submission(result['body']['id'], 'test-operator'))
        data['owner'] = 'someone-else'
        self.assertEqual(self.request('/admin/api/submissions', data)['status'], 400)

    def test_retry_only_failed_submissions_keeps_owner(self):
        path = '/admin/api/submissions/' + self.sub['id'] + '/retry'
        self.assertEqual(self.request(path, {})['status'], 409)
        with self.store.db() as db:
            db.execute("UPDATE submissions SET state='failed',error='failure' WHERE id=?", (self.sub['id'],))
        self.assertEqual(self.request(path, {})['status'], 200)
        self.assertEqual(self.store.submission(self.sub['id'], 'private-owner')['state'], 'queued')
        self.assertEqual(self.request(path, {})['status'], 409)
        self.assertNotIn('owner', self.request('/admin/api/submissions')['body']['items'][0])

    def test_filter_pagination_and_validation(self):
        for i in range(30):
            p = self.store.candidates()[0]['product']
            self.store.stage(p, f'https://shop.example/item-{i}', 'test')
        page = self.request('/admin/api/candidates?q=fixture&state=all')['body']
        self.assertEqual(page['total'], 31)
        self.assertEqual(len(page['items']), 24)
        self.assertEqual(page['nextOffset'], 24)
        second = self.request('/admin/api/candidates?offset=24')['body']
        self.assertEqual(len(second['items']), 7)
        self.assertEqual(self.request('/admin/api/candidates?offset=-1')['status'], 400)
        self.assertEqual(self.request('/admin/api/candidates?state=unknown')['status'], 400)

    def test_shell_and_security_headers(self):
        result = self.request('/', token='')
        self.assertEqual(result['status'], 200)
        self.assertNotIn(TOKEN, result['body'])
        self.assertNotIn('Fixture jeans', result['body'])
        self.assertIn("frame-ancestors 'none'", result['headers']['Content-Security-Policy'])
        self.assertEqual(self.request('/../../local-data/live-imports.sqlite')['status'], 404)
        self.assertEqual(self.request('/admin/api/submissions', {}, content_type='text/plain')['status'], 400)
        with self.assertRaises(ValueError):
            AdminApp(self.store, {'short': 'operator'})


if __name__ == '__main__':
    unittest.main()
