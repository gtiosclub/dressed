import io
import json
from pathlib import Path
import tempfile
import unittest
from admin_auth import password_record
from admin_api import AdminApp
from import_pipeline import ImportStore


class AccountTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.store = ImportStore(Path(self.temp.name) / 'test.sqlite')
        self.app = AdminApp(self.store, {}, {'admin@example.com': password_record('fixture-password')}, 'https://admin.example.com')

    def call(self, path, body=None, cookie='', csrf='', origin='https://admin.example.com'):
        raw = json.dumps(body).encode() if body is not None else b''
        env = {'PATH_INFO': path, 'REQUEST_METHOD': 'POST' if body is not None else 'GET',
               'HTTP_ORIGIN': origin, 'HTTP_COOKIE': cookie, 'HTTP_X_CSRF_TOKEN': csrf,
               'REMOTE_ADDR': '127.0.0.1', 'CONTENT_TYPE': 'application/json', 'CONTENT_LENGTH': str(len(raw)),
               'wsgi.input': io.BytesIO(raw)}
        result = {}
        def start(status, headers):
            result.update(status=int(status.split()[0]), headers=dict(headers))
        result['body'] = json.loads(b''.join(self.app(env, start)))
        return result

    def login(self):
        return self.call('/admin/auth/login', {'email': 'ADMIN@example.com', 'password': 'fixture-password'})

    def test_session_csrf_logout_and_separation_from_app_accounts(self):
        self.assertEqual(self.call('/admin/api/overview')['status'], 401)
        login = self.login()
        self.assertEqual(login['status'], 200)
        cookie = login['headers']['Set-Cookie']
        self.assertIn('HttpOnly', cookie)
        self.assertIn('Secure', cookie)
        self.assertIn('SameSite=Strict', cookie)
        csrf = login['body']['csrf']
        self.assertEqual(self.call('/admin/api/overview', cookie=cookie)['status'], 200)
        self.assertEqual(self.call('/admin/api/submissions', {}, cookie=cookie)['status'], 403)
        self.assertEqual(self.call('/admin/auth/logout', {}, cookie=cookie, csrf=csrf, origin='https://evil.example')['status'], 403)
        self.assertEqual(self.call('/admin/auth/logout', {}, cookie=cookie, csrf=csrf)['status'], 200)
        self.assertEqual(self.call('/admin/api/overview', cookie=cookie)['status'], 401)
        self.assertEqual(self.call('/admin/auth/login', {'email': 'app-user@example.com', 'password': 'fixture-password'})['status'], 401)

    def test_wrong_password_and_rate_limit(self):
        for _ in range(8):
            self.assertEqual(self.call('/admin/auth/login', {'email': 'admin@example.com', 'password': 'incorrect'})['status'], 401)
        self.assertEqual(self.login()['status'], 429)

    def test_expired_and_revoked_account_sessions_are_rejected(self):
        login = self.login()
        cookie = login['headers']['Set-Cookie']
        with self.store.db() as db:
            db.execute('UPDATE admin_sessions SET expires=0')
        self.assertEqual(self.call('/admin/api/overview', cookie=cookie)['status'], 401)
        cookie = self.login()['headers']['Set-Cookie']
        self.app.accounts.accounts.clear()
        self.assertEqual(self.call('/admin/api/overview', cookie=cookie)['status'], 401)
