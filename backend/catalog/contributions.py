"""Community contributions; private uploads, reviewer-only publication and points.

Uses ImportStore's catalog and transaction boundary. No public approval API.
"""
import base64
import hashlib
from io import BytesIO
import json
import re
import uuid
from difflib import SequenceMatcher
from PIL import Image, ImageOps
from import_pipeline import CATEGORIES, Conflict, QuotaExceeded, canonical_url, identity, now_iso
from retail_product import empty_product

MAX_PHOTOS = 8
Image.MAX_IMAGE_PIXELS = 20_000_000
ROLES = ('front', 'back', 'detail', 'tag', 'on-body', 'other')
CHOICES = ('same', 'variant', 'new', 'unsure')


def clean_text(value, limit=120, required=False):
    if not isinstance(value, str) or len(value) > limit or (required and not value.strip()):
        raise ValueError('invalid text')
    return value.strip()


def normalized_photo(encoded):
    try:
        raw = base64.b64decode(encoded, validate=True)
        if not 0 < len(raw) <= 2_000_000:
            raise ValueError('image too large')
        with Image.open(BytesIO(raw)) as source:
            if source.width * source.height > 20_000_000:
                raise ValueError('image too large')
            source.load()
            image = ImageOps.exif_transpose(source).convert('RGB')
        image.thumbnail((1600, 1600))
        # Construct a new image: no EXIF, GPS, comments or source metadata survives.
        clean = Image.new('RGB', image.size)
        clean.paste(image)
        pixels = list(clean.resize((9, 8)).convert('L').getdata())
        bits = sum((pixels[y * 9 + x] > pixels[y * 9 + x + 1]) << (y * 8 + x)
                   for y in range(8) for x in range(8))
        out = BytesIO()
        clean.save(out, format='JPEG', quality=85)
        data = out.getvalue()
        return data, hashlib.sha256(data).hexdigest(), f'{bits:016x}'
    except Exception as error:
        raise ValueError('invalid image') from error


class Contributions:
    def __init__(self, store):
        self.store = store
        with store.db() as db:
            db.executescript('''
                CREATE TABLE IF NOT EXISTS contribution_photos (
                    id TEXT PRIMARY KEY, owner TEXT NOT NULL, request_id TEXT NOT NULL,
                    bytes BLOB NOT NULL, hash TEXT NOT NULL, visual_hash TEXT NOT NULL, created REAL NOT NULL,
                    UNIQUE(owner,request_id));
                CREATE TABLE IF NOT EXISTS contributions (
                    id TEXT PRIMARY KEY, owner TEXT NOT NULL, request_id TEXT NOT NULL,
                    payload TEXT NOT NULL, state TEXT NOT NULL, product_id TEXT, points INTEGER NOT NULL DEFAULT 0,
                    created REAL NOT NULL, reviewed REAL, reason TEXT, UNIQUE(owner,request_id));
                CREATE TABLE IF NOT EXISTS contribution_rewards (
                    owner TEXT NOT NULL, product_id TEXT NOT NULL, kind TEXT NOT NULL,
                    contribution_id TEXT NOT NULL, points INTEGER NOT NULL,
                    PRIMARY KEY(owner,product_id,kind));
                CREATE TABLE IF NOT EXISTS product_verifications (
                    product_id TEXT PRIMARY KEY, url TEXT NOT NULL, checked REAL NOT NULL,
                    expires REAL NOT NULL, evidence_id TEXT NOT NULL);
            ''')

    def upload(self, owner, request_id, encoded):
        clean_text(request_id, 100, True)
        data, digest, visual = normalized_photo(encoded)
        with self.store.db() as db:
            db.execute('BEGIN IMMEDIATE')
            old = db.execute('SELECT * FROM contribution_photos WHERE owner=? AND request_id=?', (owner, request_id)).fetchone()
            if old:
                if old['hash'] != digest:
                    raise Conflict('upload ID reused')
                return {'id': old['id']}
            if db.execute('SELECT count(*) FROM contribution_photos WHERE owner=? AND created>?',
                          (owner, self.store.clock() - 86400)).fetchone()[0] >= 80:
                raise QuotaExceeded('daily photo limit')
            pid = uuid.uuid4().hex
            db.execute('INSERT INTO contribution_photos VALUES(?,?,?,?,?,?,?)',
                       (pid, owner, request_id, data, digest, visual, self.store.clock()))
            return {'id': pid}

    def photo(self, owner, pid):
        with self.store.db() as db:
            row = db.execute('SELECT * FROM contribution_photos WHERE id=?', (pid,)).fetchone()
            if not row:
                return None
            if row['owner'] == owner:
                return bytes(row['bytes'])
            # Public derivatives only after approval, and only while their product is active.
            records = db.execute("SELECT record FROM catalog WHERE state='active'")
            if any(any(p.get('mediaId') == pid for p in json.loads(r[0])['retailProduct']['photos']) for r in records):
                return bytes(row['bytes'])
            return None

    def validate(self, owner, payload, submitting=False):
        allowed = {'clientRequestId', 'title', 'category', 'brand', 'styleCode', 'color', 'url',
                   'photos', 'choice', 'targetId', 'publicCredit', 'confirmSharedCatalog'}
        if not isinstance(payload, dict) or set(payload) - allowed:
            raise ValueError('unexpected fields')
        data = {k: clean_text(payload.get(k, ''), 300 if k == 'title' else 120,
                              submitting and k == 'title') for k in ('title', 'brand', 'styleCode', 'color')}
        data['url'] = canonical_url(payload['url']) if payload.get('url') else ''
        if payload.get('category') not in CATEGORIES:
            raise ValueError('category required')
        data['category'] = payload['category']
        photos = payload.get('photos', [])
        if not isinstance(photos, list) or not 0 <= len(photos) <= MAX_PHOTOS:
            raise ValueError('maximum eight photos')
        seen = set()
        with self.store.db() as db:
            for p in photos:
                if not isinstance(p, dict) or set(p) != {'id', 'role'} or p['role'] not in ROLES:
                    raise ValueError('invalid photo')
                if p['id'] in seen or not db.execute('SELECT 1 FROM contribution_photos WHERE id=? AND owner=?', (p['id'], owner)).fetchone():
                    raise ValueError('unavailable photo')
                seen.add(p['id'])
        data['photos'] = photos
        if submitting:
            if not photos and not data['url']:
                raise ValueError('photo or link required')
            data['clientRequestId'] = clean_text(payload.get('clientRequestId'), 100, True)
            if payload.get('confirmSharedCatalog') is not True or type(payload.get('publicCredit')) is not bool:
                raise ValueError('explicit publication and credit choices required')
            data['publicCredit'] = payload['publicCredit']
            if payload.get('choice') not in CHOICES:
                raise ValueError('matching decision required')
            data['choice'] = payload['choice']
            data['targetId'] = clean_text(payload.get('targetId', ''), 100)
            if data['choice'] in ('same', 'variant'):
                with self.store.db() as db:
                    if not db.execute("SELECT 1 FROM catalog WHERE id=? AND state='active'", (data['targetId'],)).fetchone():
                        raise ValueError('target unavailable')
        return data

    def matches(self, owner, payload):
        data = self.validate(owner, payload)
        with self.store.db() as db:
            records = [json.loads(r[0]) for r in db.execute("SELECT record FROM catalog WHERE state='active'")]
            photo_hashes = [db.execute('SELECT hash,visual_hash FROM contribution_photos WHERE id=? AND owner=?',
                                      (p['id'], owner)).fetchone() for p in data['photos']]
            results = []
            for record in records:
                product = record['retailProduct']
                reason, score = '', 0.0
                if data['url'] and record.get('productURL') and canonical_url(record['productURL']) == data['url']:
                    reason, score = 'Same retailer link; check the variant', 1.0
                elif (data['brand'] and data['styleCode'] and
                      (product.get('brand') or '').casefold() == data['brand'].casefold() and
                      product.get('identifiers', {}).get('styleCode', '').casefold() == data['styleCode'].casefold()):
                    reason, score = 'Same brand and style code; check the color', .98
                else:
                    for p in product['photos']:
                        if any(h['hash'] == p.get('contentHash') for h in photo_hashes):
                            reason, score = 'Same photo; confirm product identity', .95
                            break
                        if p.get('visualHash') and any((int(h['visual_hash'], 16) ^ int(p['visualHash'], 16)).bit_count() <= 6 for h in photo_hashes):
                            reason, score = 'Similar photo pattern; may be a different product', max(score, .7)
                    similarity = SequenceMatcher(None, data['title'].casefold(), record['title'].casefold()).ratio()
                    if data['title'] and record['category'] == data['category'] and similarity >= .35 and similarity * .65 > score:
                        reason, score = 'Similar name and category; not an exact match', similarity * .65
                if score:
                    results.append({'id': record['id'], 'title': record['title'], 'brand': product.get('brand') or '',
                                    'color': product.get('attributes', {}).get('color', ''), 'imageURL': record.get('imageURL'),
                                    'reason': reason, '_score': score})
            results.sort(key=lambda x: (-x['_score'], x['id']))
            return {'matches': [{k: v for k, v in r.items() if k != '_score'} for r in results[:5]]}

    def submit(self, owner, payload):
        data = self.validate(owner, payload, True)
        raw = json.dumps(data, sort_keys=True)
        with self.store.db() as db:
            db.execute('BEGIN IMMEDIATE')
            old = db.execute('SELECT * FROM contributions WHERE owner=? AND request_id=?', (owner, data['clientRequestId'])).fetchone()
            if old:
                if old['payload'] != raw:
                    raise Conflict('request ID reused')
                return self._status(old)
            if db.execute('SELECT count(*) FROM contributions WHERE owner=? AND created>?', (owner, self.store.clock() - 86400)).fetchone()[0] >= 20:
                raise QuotaExceeded('daily contribution limit')
            sid = uuid.uuid4().hex
            db.execute('INSERT INTO contributions(id,owner,request_id,payload,state,created) VALUES(?,?,?,?,?,?)',
                       (sid, owner, data['clientRequestId'], raw, 'pending_review', self.store.clock()))
            return self._status(db.execute('SELECT * FROM contributions WHERE id=?', (sid,)).fetchone())

    @staticmethod
    def _status(row):
        return {'id': row['id'], 'state': row['state'], 'productId': row['product_id'],
                'points': row['points'], 'reason': row['reason']}

    def history(self, owner):
        with self.store.db() as db:
            rows = db.execute('SELECT * FROM contributions WHERE owner=? ORDER BY created DESC', (owner,)).fetchall()
            total = db.execute('SELECT coalesce(sum(points),0) FROM contribution_rewards WHERE owner=?', (owner,)).fetchone()[0]
            return {'contributions': [dict(self._status(r), title=json.loads(r['payload'])['title']) for r in rows], 'points': total}

    def pending(self):
        with self.store.db() as db:
            return [dict(r, payload=json.loads(r['payload'])) for r in db.execute("SELECT * FROM contributions WHERE state='pending_review'")]

    def review(self, sid, *, accept, target_id='', verified_candidate='', reason='', reviewer='', photos_approved=False):
        """Local operator only. Identity and image-use review precede this operation."""
        clean_text(reviewer, 128, True)
        with self.store.db() as db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT * FROM contributions WHERE id=?', (sid,)).fetchone()
            if not row:
                raise ValueError('unknown contribution')
            if row['state'] != 'pending_review':
                return self._status(row)
            data = json.loads(row['payload'])
            if not accept:
                db.execute("UPDATE contributions SET state='rejected',reason=?,reviewed=? WHERE id=?", (clean_text(reason, 300, True), self.store.clock(), sid))
            else:
                if data['photos'] and not photos_approved:
                    raise ValueError('review image use before publication')
                # Resolve exact URL at approval time under a write lock, including concurrent submissions.
                records = [json.loads(r[0]) for r in db.execute("SELECT record FROM catalog WHERE state='active'")]
                exact = next((r for r in records if data['url'] and r.get('productURL') and canonical_url(r['productURL']) == data['url']), None)
                strong = next((r for r in records if data['brand'] and data['styleCode'] and
                               (r['retailProduct'].get('brand') or '').casefold() == data['brand'].casefold() and
                               r['retailProduct'].get('identifiers', {}).get('styleCode', '').casefold() == data['styleCode'].casefold() and
                               r['retailProduct'].get('attributes', {}).get('color', '').casefold() == data['color'].casefold()), None)
                target = next((r for r in records if r['id'] == target_id), None) if target_id else (exact or strong)
                if target:
                    existing = target['retailProduct']
                    for value, old in ((data['brand'], existing.get('brand')),
                                       (data['styleCode'], existing.get('identifiers', {}).get('styleCode')),
                                       (data['color'], existing.get('attributes', {}).get('color'))):
                        if value and old and value.casefold() != old.casefold():
                            raise ValueError('conflicting product identity; review as a separate variant')
                if target_id and not target:
                    raise ValueError('review target unavailable')
                if data['choice'] == 'same' and not target:
                    raise ValueError('reviewer must confirm a target for a same-product claim')
                if data['choice'] == 'variant' and (not data['targetId'] or not any(r['id'] == data['targetId'] for r in records)):
                    raise ValueError('variant parent unavailable')
                evidence = None
                if verified_candidate:
                    evidence = db.execute("SELECT * FROM candidates WHERE id=? AND state='approved'", (verified_candidate,)).fetchone()
                    if (not evidence or not data['url'] or canonical_url(evidence['url']) != data['url']
                            or evidence['updated'] < self.store.clock() - 30 * 86400):
                        raise ValueError('reviewed retailer evidence must match submitted URL')
                new = target is None
                pid = target['id'] if target else uuid.uuid4().hex
                product = target['retailProduct'] if target else empty_product('community', pid, data['url'] or None, now_iso())
                if new:
                    product.update(title=data['title'], brand=data['brand'] or None, requiresReview=False,
                                   productURL=data['url'] or None, sourceCategory=data['category'],
                                   identifiers={'styleCode': data['styleCode']} if data['styleCode'] else {},
                                   attributes={'color': data['color']} if data['color'] else {})
                changes = 0
                for entry in data['photos']:
                    photo = db.execute('SELECT * FROM contribution_photos WHERE id=? AND owner=?', (entry['id'], row['owner'])).fetchone()
                    if not photo:
                        raise ValueError('photo expired; request resubmission')
                    if not any(p.get('contentHash') == photo['hash'] for p in product['photos']):
                        product['photos'].append({'url': f'/v1/contribution-photos/{photo["id"]}', 'sourceURL': None,
                            'role': 'primary' if not product['photos'] else entry['role'], 'reuseStatus': 'approved',
                            'mediaId': photo['id'], 'contentHash': photo['hash'], 'visualHash': photo['visual_hash'],
                            'contributionId': sid, 'creditUserId': row['owner'] if data['publicCredit'] else None})
                        changes += 1
                if not product['photos'] and evidence:
                    ep = json.loads(evidence['product'])
                    product['photos'] = [p for p in ep['photos'] if p.get('reuseStatus') == 'approved']
                if not product['photos']:
                    raise ValueError('approved product needs at least one usable photo')
                if not new:
                    for key in ('brand',):
                        if data[key] and not product.get(key):
                            product[key] = data[key]; changes += 1
                    for key, bucket in (('color', 'attributes'), ('styleCode', 'identifiers')):
                        if data[key] and not product[bucket].get(key):
                            product[bucket][key] = data[key]; changes += 1
                record = target or {'id': pid, 'category': data['category'], 'retailer': data['brand'] or 'Community',
                    'productURL': data['url'] or None, 'title': data['title'], 'source': 'community', 'status': 'active'}
                record['retailProduct'] = product
                record['imageURL'] = product['photos'][0]['url']
                if data['choice'] == 'variant' and new:
                    record['variantOf'] = data['targetId']
                verified_new = evidence is not None and not db.execute('SELECT 1 FROM product_verifications WHERE product_id=?', (pid,)).fetchone()
                if evidence:
                    if not record.get('productURL'):
                        record['productURL'] = data['url']
                        product['productURL'] = data['url']
                    db.execute('INSERT OR REPLACE INTO product_verifications VALUES(?,?,?,?,?)',
                               (pid, data['url'], self.store.clock(), self.store.clock()+30*86400, verified_candidate))
                    record['verification'] = {'state': 'retailer_link_checked', 'url': data['url'],
                                              'checkedAt': self.store.clock(), 'expiresAt': self.store.clock()+30*86400}
                else:
                    record.setdefault('verification', {'state': 'community_submitted'})
                kind, amount = ('new_product', 10) if new else ('match', 5) if data['choice'] == 'same' and changes else ('link', 5) if verified_new else ('details', 3) if changes else ('none', 0)
                # Never reward re-importing a product already credited to this owner.
                prior = db.execute('SELECT 1 FROM contribution_rewards WHERE owner=? AND product_id=?', (row['owner'], pid)).fetchone()
                points = amount if not prior else 0
                if points:
                    db.execute('INSERT INTO contribution_rewards VALUES(?,?,?,?,?)', (row['owner'], pid, kind, sid, points))
                if new or changes or verified_new or points:
                    record.setdefault('contributions', []).append({'id': sid, 'kind': ('imported' if data['url'] else 'added') if new else ('link_checked' if verified_new and not changes else 'photos_details'),
                        'userId': row['owner'] if data['publicCredit'] else None, 'createdAt': row['created']})
                raw = json.dumps(record, allow_nan=False)
                db.execute("INSERT INTO catalog VALUES(?,?,'active') ON CONFLICT(id) DO UPDATE SET record=excluded.record", (pid, raw))
                db.execute("INSERT INTO index_jobs VALUES(?,?,'upsert','pending') ON CONFLICT(product_id) DO UPDATE SET version=excluded.version,action='upsert',state='pending'", (pid, identity(raw)))
                db.execute("UPDATE contributions SET state='accepted',product_id=?,points=?,reviewed=?,reason=? WHERE id=?", (pid, points, self.store.clock(), 'Reviewed by '+reviewer, sid))
            return self._status(db.execute('SELECT * FROM contributions WHERE id=?', (sid,)).fetchone())

    def cleanup(self):
        """Expire unused uploads after seven days; never remove pending or published media."""
        with self.store.db() as db:
            protected = {p['id'] for r in db.execute("SELECT payload FROM contributions WHERE state IN ('pending_review','accepted')") for p in json.loads(r[0])['photos']}
            rows = db.execute('SELECT id FROM contribution_photos WHERE created<?', (self.store.clock()-7*86400,)).fetchall()
            for row in rows:
                if row['id'] not in protected:
                    db.execute('DELETE FROM contribution_photos WHERE id=?', (row['id'],))
