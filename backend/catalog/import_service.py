"""Authenticated loopback API for shared product submissions and reviewed catalog search.

Use a TLS reverse proxy and a production server before hosting publicly. No admin
review/promotion route is exposed. Firebase tokens are verified server-side.
"""
import json
import secrets
from http.server import BaseHTTPRequestHandler
from urllib.parse import parse_qs, urlsplit

from import_pipeline import Conflict, QuotaExceeded


def firebase_verifier(project_id):
    import firebase_admin
    from firebase_admin import auth
    app = firebase_admin.initialize_app(options={'projectId': project_id}, name='catalog-imports')

    def verify(token):
        claims = auth.verify_id_token(token, app=app, check_revoked=True)
        return claims['uid']
    return verify


def development_verifier(token):
    if not token or len(token) < 32:
        raise ValueError('set DRESSED_IMPORT_DEV_TOKEN to at least 32 characters')

    def verify(value):
        if not secrets.compare_digest(value, token):
            raise ValueError('invalid token')
        return 'local-development-user'
    return verify


def make_handler(store, verify):
    from contributions import Contributions
    contributions = Contributions(store)
    class Handler(BaseHTTPRequestHandler):
        def setup(self):
            super().setup()
            self.connection.settimeout(15)

        def send(self, status, value):
            body = json.dumps(value, allow_nan=False).encode()
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(body)

        def owner(self):
            header = self.headers.get('Authorization', '')
            if not header.startswith('Bearer ') or len(header) > 8192:
                raise PermissionError()
            try:
                uid = verify(header[7:])
                if not isinstance(uid, str) or not uid or len(uid) > 128:
                    raise ValueError()
                return uid
            except Exception:
                raise PermissionError() from None

        def handle_request(self, post=False):
            try:
                owner = self.owner()
                parts = urlsplit(self.path)
                if post:
                    if self.headers.get('Transfer-Encoding'):
                        raise ValueError('chunked bodies unsupported')
                    size = int(self.headers.get('Content-Length', '0'))
                    limit = 2_800_000 if parts.path == '/v1/contribution-photos' else 16384
                    if not 0 < size <= limit:
                        raise ValueError('body must be 1 byte to 8 KB')
                    data = json.loads(self.rfile.read(size))
                    if not isinstance(data, dict):
                        raise ValueError('JSON object required')
                    if parts.path == '/v1/contribution-photos':
                        if set(data) != {'clientRequestId', 'image'}:
                            raise ValueError('invalid upload')
                        return self.send(201, contributions.upload(owner, data['clientRequestId'], data['image']))
                    if parts.path == '/v1/contribution-matches':
                        return self.send(200, contributions.matches(owner, data))
                    if parts.path == '/v1/contributions':
                        return self.send(202, contributions.submit(owner, data))
                    if parts.path == '/v1/product-submissions':
                        if set(data) != {'url', 'clientRequestId', 'confirmSharedCatalog'}:
                            raise ValueError('expected url, clientRequestId, confirmSharedCatalog')
                        result = store.submit(owner, data['clientRequestId'], data['url'], data['confirmSharedCatalog'])
                        return self.send(202, result)
                    if parts.path.startswith('/v1/product-submissions/') and parts.path.endswith('/retry'):
                        sid = parts.path.split('/')[-2]
                        if not store.submission(sid, owner):
                            return self.send(404, {'error': 'not_found'})
                        return self.send(202, store.retry(sid, owner))
                elif parts.path == '/v1/contributions':
                    return self.send(200, contributions.history(owner))
                elif parts.path.startswith('/v1/contribution-photos/'):
                    image = contributions.photo(owner, parts.path.rsplit('/', 1)[-1])
                    if image is None:
                        return self.send(404, {'error': 'not_found'})
                    self.send_response(200)
                    self.send_header('Content-Type', 'image/jpeg')
                    self.send_header('Content-Length', str(len(image)))
                    self.send_header('Cache-Control', 'private, no-store')
                    self.end_headers()
                    self.wfile.write(image)
                    return
                elif parts.path == '/v1/products':
                    query = parse_qs(parts.query)
                    result = store.search(query.get('q', [''])[0], query.get('category', [None])[0],
                                          int(query.get('offset', ['0'])[0]), int(query.get('limit', ['20'])[0]))
                    return self.send(200, result)
                elif parts.path.startswith('/v1/product-submissions/'):
                    result = store.submission(parts.path.rsplit('/', 1)[-1], owner)
                    if result:
                        return self.send(200, result)
                return self.send(404, {'error': 'not_found'})
            except PermissionError:
                return self.send(401, {'error': 'authentication_required'})
            except QuotaExceeded:
                return self.send(429, {'error': 'submission_limit_reached'})
            except Conflict:
                return self.send(409, {'error': 'request_conflict'})
            except (ValueError, TypeError, UnicodeError):
                return self.send(400, {'error': 'invalid_request'})
            except Exception:
                return self.send(503, {'error': 'temporarily_unavailable'})

        def do_POST(self):
            self.handle_request(post=True)

        def do_GET(self):
            self.handle_request()

        def log_message(self, *args):
            pass  # Never log bearer tokens, submitted URLs or account IDs.

    return Handler
