#!/usr/bin/env python3
"""Loopback-only static preview. --fixtures serves synthetic API data, never Firebase."""
import argparse
import base64
import copy
import json
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import struct
import time
from urllib.parse import urlparse, parse_qs
import zlib

ROOT = Path(__file__).resolve().parent

def png(cutout=True):
    width = height = 512
    rows = []
    for y in range(height):
        row = bytearray([0])
        for x in range(width):
            shirt = (145 < x < 365 and 130 < y < 440) or (80 < x < 430 and 130 < y < 240)
            neck = (223 < x < 287 and 130 < y < 180)
            if shirt and not neck:
                color = (100, 130, 150, 255) if x < 254 else (91, 119, 140, 255)
            else:
                color = (238, 233, 227, 0 if cutout else 255)
            row.extend(color)
        rows.append(bytes(row))
    def chunk(kind, content):
        return struct.pack('>I', len(content)) + kind + content + struct.pack('>I', zlib.crc32(kind + content) & 0xffffffff)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(b''.join(rows))) + chunk(b'IEND', b'')

COVER = png()
SOURCE = png(False)
BASE = {'ownerId': 'fixture-contributor', 'category': 'tops', 'brand': 'Sample Works', 'styleCode': 'SW-204', 'color': 'Washed blue', 'url': 'https://example.com/products/studio-shirt', 'photos': [{'id': 'front', 'role': 'front'}, {'id': 'back', 'role': 'detail'}], 'choice': 'new', 'targetId': '', 'publicCredit': True, 'shareGallery': True, 'ownershipConfirmed': True, 'revision': 1, 'createdAt': 1796011200, 'updatedAt': 1796011200, 'points': 0}
INITIAL = [dict(BASE, id='fixture-shirt', title='Washed cotton studio shirt', state='pending_review'), dict(BASE, id='fixture-coat', title='Double-faced wool coat', category='outerwear', color='Charcoal', shareGallery=False, state='pending_review'), dict(BASE, id='fixture-accepted', title='A clean place in the catalog', state='awaiting_cover', productId='fixture-product', points=10), dict(BASE, id='fixture-self', title='Your own submission', ownerId='reviewer-fixture', state='pending_review')]
RECORDS = {item['id']: item for item in copy.deepcopy(INITIAL)}
PRODUCTS = {'fixture-product': {'id': 'fixture-product', 'title': 'A clean place in the catalog', 'revision': 1, 'state': 'awaiting_cover', 'coverRevision': 0, 'verification': {'state': 'community_submitted'}}}
HISTORY = {}
REPORTS = [{'id': 'report-one', 'photoId': 'community-one', 'reporterId': 'member-one', 'reason': 'This photo appears to show a different shirt.', 'createdAt': 1796011300, 'state': 'open'}]

class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ROOT), **kwargs)

    def send_json(self, data, status=200):
        raw = json.dumps(data).encode()
        self.send_response(status); self.send_header('Content-Type', 'application/json'); self.send_header('Cache-Control', 'no-store'); self.send_header('Content-Length', str(len(raw))); self.end_headers(); self.wfile.write(raw)

    def authorized(self):
        if self.headers.get('Authorization') == 'Bearer fixture-reviewer': return True
        self.send_json({'error': {'code': 'permission-denied', 'message': 'Catalog reviewer access required.'}}, 403)
        return False

    def api_path(self):
        return urlparse(self.path).path.removeprefix('/api')

    def do_GET(self):
        path = urlparse(self.path).path
        if path == '/config.json' and args.fixtures:
            self.send_json({'projectId': 'local-fixtures', 'apiKey': 'fixture-no-cloud-key', 'apiBase': '/api', 'fixture': True}); return
        if path == '/fixtures/cover.png' and args.fixtures:
            self.send_response(200); self.send_header('Content-Type', 'image/png'); self.send_header('Content-Length', str(len(COVER))); self.end_headers(); self.wfile.write(COVER); return
        if not path.startswith('/api/'):
            return super().do_GET()
        if not args.fixtures:
            self.send_json({'error': {'message': 'No local API is configured. Use Firebase Hosting emulators or --fixtures.'}}, 503); return
        if not self.authorized(): return
        route = self.api_path()
        if route == '/v1/admin/contributions':
            desired = parse_qs(urlparse(self.path).query).get('state', [''])[0]
            records = [item for item in RECORDS.values() if not desired or item['state'] == desired]
            self.send_json({'submissions': records, 'nextCursor': None}); return
        if route.startswith('/v1/admin/contributions/'):
            item = RECORDS.get(route.split('/')[-1])
            if not item: self.send_json({'error': {'message': 'Submission not found.'}}, 404); return
            self.send_json({'submission': item, 'matches': [{'id': 'fixture-product', 'title': 'Washed cotton studio shirt', 'brand': 'Sample Works', 'color': 'Washed blue', 'imageURL': '/v1/products/fixture-product/cover', 'reason': 'Same brand and style code. Compare the color and garment details.'}], 'history': HISTORY.get(item['id'], []), 'product': PRODUCTS.get(item.get('productId'))}); return
        if route == '/v1/admin/community-reports': self.send_json({'reports': REPORTS}); return
        if route.startswith('/v1/contribution-photos/') or route.endswith('/image') or route.endswith('/cover'):
            data = COVER if route.endswith('/cover') else SOURCE
            self.send_response(200); self.send_header('Content-Type', 'image/png'); self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data); return
        self.send_json({'error': {'message': 'Not found.'}}, 404)

    def do_POST(self):
        if not args.fixtures: self.send_json({'error': {'message': 'No local API is configured.'}}, 503); return
        if not self.authorized(): return
        length = int(self.headers.get('Content-Length', 0))
        if length > 6 * 1024 * 1024: self.send_json({'error': {'message': 'Request too large.'}}, 413); return
        body = json.loads(self.rfile.read(length) or b'{}'); route = self.api_path(); parts = route.split('/')
        if route.startswith('/v1/admin/contributions/') and route.endswith('/review'):
            item = RECORDS.get(parts[-2])
            if not item: self.send_json({'error': {'message': 'Missing submission.'}}, 404); return
            if item['ownerId'] == 'reviewer-fixture': self.send_json({'error': {'message': 'Cannot review your own submission.'}}, 403); return
            if item['revision'] != body.get('expectedRevision'): self.send_json({'error': {'message': 'Revision conflict.'}}, 409); return
            if item['state'] != 'pending_review': self.send_json({'error': {'code': 'revision_conflict', 'message': 'Refresh this record.'}}, 409); return
            action = body['action']; item['state'] = {'accept': 'awaiting_cover', 'request_changes': 'changes_requested', 'reject': 'rejected'}[action]; item['revision'] += 1; item['reason'] = body['reason']
            if action == 'accept':
                item['productId'] = body.get('targetId') or 'product-' + item['id']; item['points'] = 5 if body.get('targetId') else 10
                PRODUCTS.setdefault(item['productId'], {'id': item['productId'], 'title': item['title'], 'revision': 1, 'state': 'awaiting_cover', 'coverRevision': 0})
            HISTORY.setdefault(item['id'], []).append({'action': action, 'actorId': 'reviewer-fixture', 'reason': body['reason'], 'createdAt': time.time(), 'revision': item['revision']})
            self.send_json(item); return
        if route.startswith('/v1/admin/products/'):
            product = PRODUCTS.get(parts[-2]); action = parts[-1]
            if not product: self.send_json({'error': {'message': 'Product not found.'}}, 404); return
            if product['revision'] != body.get('expectedRevision'): self.send_json({'error': {'message': 'Revision conflict.'}}, 409); return
            if action == 'cover':
                if not body.get('approved') or not base64.b64decode(body.get('image', '')).startswith(b'\x89PNG'):
                    self.send_json({'error': {'message': 'Approve a valid PNG.'}}, 400); return
                product['state'] = 'published'; product['coverRevision'] += 1; product['coverURL'] = f"/v1/products/{product['id']}/cover"
                for item in RECORDS.values():
                    if item.get('productId') == product['id'] and item['state'] == 'awaiting_cover': item['state'] = 'accepted'
            elif action == 'verification': product['verification'] = {'state': 'retailer_link_checked', 'url': body['url'], 'checkedAt': time.time()}
            elif action == 'unpublish': product['state'] = 'unpublished'; product.pop('coverURL', None)
            else: self.send_json({'error': {'message': 'Not found.'}}, 404); return
            product['revision'] += 1; self.send_json({'product': product}); return
        self.send_json({'error': {'message': 'Not found.'}}, 404)

    def do_DELETE(self):
        if not args.fixtures: self.send_json({'error': {'message': 'No local API is configured.'}}, 503); return
        if not self.authorized(): return
        photo = self.api_path().split('/')[-1]
        for report in REPORTS:
            if report['photoId'] == photo: report['state'] = 'resolved'
        self.send_json({'removed': True})

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--fixtures', action='store_true')
parser.add_argument('--port', type=int, default=8789)
args = parser.parse_args()
print(f"Dressed admin preview: http://127.0.0.1:{args.port}; fixtures={args.fixtures}", flush=True)
ThreadingHTTPServer(('127.0.0.1', args.port), Handler).serve_forever()
