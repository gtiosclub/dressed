"""Operator-only WSGI console. No public hosting, paid work, or cloud publication by default."""
import argparse
from datetime import datetime, timezone
from http import HTTPStatus
import json
import os
from pathlib import Path
import secrets
from urllib.parse import parse_qs
from wsgiref.simple_server import make_server, WSGIRequestHandler

from import_pipeline import ImportStore, Conflict, QuotaExceeded, CATEGORIES

ROOT = Path(__file__).resolve().parent


class AdminApp:
    def __init__(self, store, operators):
        # Each credential identifies one operator. Ordinary submission/Firebase tokens grant no access.
        if not operators or any(not isinstance(k, str) or not 32 <= len(k) <= 4096 or
                                not k.isascii() or not isinstance(v, str) or not 1 <= len(v) <= 128
                                for k, v in operators.items()):
            raise ValueError('configure unique operator tokens (32+ ASCII characters) and names')
        self.store, self.operators = store, operators

    def __call__(self, env, start_response):
        headers = [('Cache-Control', 'no-store'), ('X-Content-Type-Options', 'nosniff'),
                   ('Referrer-Policy', 'no-referrer'), ('X-Frame-Options', 'DENY'),
                   ('Content-Security-Policy', "default-src 'none'; script-src 'self'; style-src 'self'; "
                    "img-src 'self' https:; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'")]
        def respond(code, value, kind='application/json'):
            body = json.dumps(value, allow_nan=False).encode() if kind == 'application/json' else value
            start_response(f'{code} {HTTPStatus(code).phrase}', headers +
                           [('Content-Type', kind), ('Content-Length', str(len(body)))])
            return [body]
        path, method = env.get('PATH_INFO', '/'), env['REQUEST_METHOD']
        assets = {'/favicon.svg': ('favicon.svg', 'image/svg+xml'), '/': ('index.html', 'text/html; charset=utf-8'),
                  '/admin.js': ('admin.js', 'text/javascript; charset=utf-8'),
                  '/admin.css': ('admin.css', 'text/css; charset=utf-8')}
        if method == 'GET' and path in assets:
            name, kind = assets[path]
            return respond(200, (ROOT / 'admin' / name).read_bytes(), kind)
        if method == 'GET' and path == '/healthz':
            return respond(200, {'status': 'ok'})
        header = env.get('HTTP_AUTHORIZATION', '')
        supplied = header[7:] if header.startswith('Bearer ') else ''
        actor = None
        if supplied.isascii() and len(supplied) <= 4096:
            for token, name in self.operators.items():
                if secrets.compare_digest(supplied, token):
                    actor = name
        if not actor:
            return respond(401, {'error': 'Operator sign-in required.'})
        try:
            if method == 'GET':
                result = self.read(path, parse_qs(env.get('QUERY_STRING', '')), actor)
            elif method == 'POST':
                if env.get('CONTENT_TYPE', '').split(';')[0] != 'application/json' or env.get('HTTP_TRANSFER_ENCODING'):
                    raise ValueError('Send a JSON object.')
                size = int(env.get('CONTENT_LENGTH', '0'))
                if not 0 < size <= 16384:
                    raise ValueError('Request must be between 1 byte and 16 KB.')
                data = json.loads(env['wsgi.input'].read(size))
                if not isinstance(data, dict):
                    raise ValueError('Send a JSON object.')
                result = self.write(path, data, actor)
            else:
                return respond(405, {'error': 'Method not allowed.'})
            return respond(200, result) if result is not None else respond(404, {'error': 'Not found.'})
        except Conflict:
            return respond(409, {'error': 'This record changed. Refresh and review it again.'})
        except QuotaExceeded:
            return respond(429, {'error': 'Daily intake limit reached.'})
        except (ValueError, TypeError, KeyError, UnicodeError):
            return respond(400, {'error': 'Invalid request. Check the fields and required confirmations.'})
        except Exception:
            return respond(503, {'error': 'Service unavailable. Retry shortly.'})

    def read(self, path, query, actor):
        with self.store.db() as db:
            if path == '/admin/api/overview':
                bucket = datetime.fromtimestamp(self.store.clock(), timezone.utc).strftime('%Y-%m')
                return {'operator': actor, 'mode': self.store.mode, 'categories': CATEGORIES,
                        'states': dict(db.execute('SELECT state,count(*) FROM candidates GROUP BY state')),
                        'usage': [dict(r) for r in db.execute('SELECT * FROM usage ORDER BY bucket DESC')],
                        'currentMonth': bucket,
                        'schedules': [dict(r) for r in db.execute('SELECT id,due,last_error FROM schedules ORDER BY due')],
                        'capabilities': {'cutouts': False, 'agentReview': False, 'firebasePublication': False}}
            if path == '/admin/api/candidates':
                state = query.get('state', ['needs_review'])[0]
                term = query.get('q', [''])[0].strip().lower()
                offset = int(query.get('offset', ['0'])[0])
                if state not in ('all', 'needs_review', 'approved', 'removed') or len(term) > 300 or not 0 <= offset <= 100000:
                    raise ValueError()
                where = "(?='all' OR state=?) AND instr(lower(json_extract(product,'$.title') || ' ' || url),?)>0"
                args = (state, state, term)
                total = db.execute('SELECT count(*) FROM candidates WHERE ' + where, args).fetchone()[0]
                rows = db.execute('SELECT * FROM candidates WHERE ' + where + ' ORDER BY updated DESC,id LIMIT 24 OFFSET ?', (*args, offset))
                items = []
                for row in rows:
                    product = json.loads(row['product'])
                    items.append({'id': row['id'], 'title': product.get('title') or 'Untitled product',
                                  'url': row['url'], 'state': row['state']})
                return {'items': items, 'total': total, 'nextOffset': offset + 24 if offset + 24 < total else None}
            prefix = '/admin/api/candidates/'
            if path.startswith(prefix):
                cid = path[len(prefix):]
                row = db.execute('SELECT * FROM candidates WHERE id=?', (cid,)).fetchone()
                if row:
                    return {**dict(row), 'product': json.loads(row['product']), 'revision': self.store.revision(row),
                            'events': [dict(r, detail=json.loads(r['detail'])) for r in db.execute(
                                'SELECT * FROM admin_events WHERE target=? ORDER BY id DESC LIMIT 30', (cid,))]}
            if path == '/admin/api/submissions':
                return {'items': [dict(r) for r in db.execute(
                    'SELECT id,url,state,created,error,candidate_id FROM submissions ORDER BY created DESC LIMIT 100')]}
        return None

    def write(self, path, data, actor):
        parts = path.split('/')
        if len(parts) == 6 and parts[1:4] == ['admin', 'api', 'candidates']:
            cid, action = parts[4:]
            revision = data.get('revision')
            if not isinstance(revision, str) or len(revision) != 32:
                raise ValueError('review revision required')
            if action == 'approve':
                if set(data) != {'revision', 'title', 'category', 'retailer', 'imageURL', 'sourceVerified', 'imageUseApproved'}:
                    raise ValueError()
                return self.store.review(cid, title=data['title'], category=data['category'], retailer=data['retailer'],
                                         image_url=data['imageURL'], source_verified=data['sourceVerified'],
                                         image_use_approved=data['imageUseApproved'], actor=actor, expected_revision=revision)
            if action == 'remove' and set(data) == {'revision'}:
                self.store.remove(cid, actor=actor, expected_revision=revision)
                return {'removed': cid}
        if path == '/admin/api/submissions':
            if set(data) != {'url', 'clientRequestId', 'confirmSharedCatalog'}:
                raise ValueError()
            # Operator identity is assigned by the server; the caller cannot choose another owner.
            return self.store.submit(actor, data['clientRequestId'], data['url'], data['confirmSharedCatalog'])
        if len(parts) == 6 and parts[1:4] == ['admin', 'api', 'submissions'] and parts[5] == 'retry' and not data:
            sid = parts[4]
            with self.store.db() as db:
                db.execute('BEGIN IMMEDIATE')
                row = db.execute('SELECT state FROM submissions WHERE id=?', (sid,)).fetchone()
                if not row:
                    return None
                if row['state'] != 'failed':
                    raise Conflict()
                db.execute("UPDATE submissions SET state='queued',error=NULL,lease_until=NULL,lease_token=NULL WHERE id=?", (sid,))
                self.store.audit(db, actor, 'retry', sid, {})
            return {'id': sid, 'state': 'queued'}
        return None


def create_app():
    operators = json.loads(os.environ.get('DRESSED_ADMIN_OPERATORS', '{}'))
    mode = os.environ.get('DRESSED_IMPORT_MODE', 'fixture')
    path = os.environ.get('DRESSED_IMPORT_DB', str(ROOT / 'local-data' / f'{mode}-imports.sqlite'))
    # Validate credentials before opening/creating storage.
    app = AdminApp(None, operators)
    app.store = ImportStore(path, mode)
    return app


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Local admin preview. Use Gunicorn behind TLS on a server.')
    parser.add_argument('--port', type=int, default=8769)
    args = parser.parse_args()
    class QuietHandler(WSGIRequestHandler):
        def log_message(self, *args):
            pass
    with make_server('127.0.0.1', args.port, create_app(), handler_class=QuietHandler) as server:
        print(f'Import admin: http://127.0.0.1:{args.port}', flush=True)
        server.serve_forever()
