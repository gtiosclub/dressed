"""Durable shared intake, review, and searchable catalog. No network or cloud writes."""
from contextlib import contextmanager
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sqlite3
import time
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit
import uuid

from shopping_experiment import public_url

CATEGORIES = ('tops', 'pants', 'skirts', 'dresses', 'shoes', 'outerwear', 'accessories', 'other')


def canonical_url(value):
    url = public_url(value)
    if not url:
        raise ValueError('public HTTPS product URL required')
    parts = urlsplit(url)
    # Preserve unknown and variant parameters. Only known tracking fields are removed.
    query = [(k, v) for k, v in parse_qsl(parts.query, keep_blank_values=True)
             if not k.lower().startswith('utm_') and k.lower() not in ('gclid', 'fbclid', 'igshid', 'srsltid')]
    return urlunsplit((parts.scheme, parts.netloc, parts.path or '/', urlencode(sorted(query)), ''))


def identity(value):
    return hashlib.sha256(value.encode()).hexdigest()[:32]


def now_iso():
    return datetime.now(timezone.utc).isoformat()


class Conflict(ValueError):
    pass


class QuotaExceeded(ValueError):
    pass


class ImportStore:
    def __init__(self, path, mode='fixture', clock=time.time):
        if mode not in ('fixture', 'live'):
            raise ValueError('invalid mode')
        self.path, self.mode, self.clock = str(path), mode, clock
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        with self.db() as db:
            db.executescript('''
                CREATE TABLE IF NOT EXISTS admin_events (
                    id INTEGER PRIMARY KEY, actor TEXT NOT NULL, action TEXT NOT NULL,
                    target TEXT NOT NULL, detail TEXT NOT NULL, created REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS submissions (
                    id TEXT PRIMARY KEY, owner TEXT NOT NULL, request_id TEXT NOT NULL,
                    url TEXT NOT NULL, state TEXT NOT NULL, created REAL NOT NULL,
                    candidate_id TEXT, error TEXT, lease_until REAL, lease_token TEXT,
                    UNIQUE(owner, request_id));
                CREATE TABLE IF NOT EXISTS candidates (
                    id TEXT PRIMARY KEY, url TEXT NOT NULL UNIQUE, product TEXT NOT NULL,
                    state TEXT NOT NULL, updated REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS evidence (
                    id INTEGER PRIMARY KEY, candidate_id TEXT NOT NULL, source TEXT NOT NULL,
                    product TEXT NOT NULL, observed REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS catalog (
                    id TEXT PRIMARY KEY, record TEXT NOT NULL, state TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS usage (
                    bucket TEXT PRIMARY KEY, attempts INTEGER NOT NULL);
                CREATE TABLE IF NOT EXISTS schedules (
                    id TEXT PRIMARY KEY, due REAL NOT NULL, lease_token TEXT, last_error TEXT);
                CREATE TABLE IF NOT EXISTS cloud_catalog_urls (url TEXT PRIMARY KEY, product_id TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS search_runs (
                    id INTEGER PRIMARY KEY, schedule_id TEXT NOT NULL, query TEXT NOT NULL,
                    retailer_id TEXT, started REAL NOT NULL, new_count INTEGER NOT NULL,
                    known_count INTEGER NOT NULL, attempts INTEGER NOT NULL, error TEXT);
                CREATE TABLE IF NOT EXISTS provider_responses (
                    id INTEGER PRIMARY KEY, kind TEXT NOT NULL, input TEXT NOT NULL,
                    response TEXT NOT NULL, observed REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS index_jobs (
                    product_id TEXT PRIMARY KEY, version TEXT NOT NULL,
                    action TEXT NOT NULL, state TEXT NOT NULL);
            ''')
            existing = db.execute("SELECT value FROM settings WHERE key='mode'").fetchone()
            if existing and existing[0] != mode:
                raise ValueError('fixture and live data must use separate databases')
            db.execute("INSERT OR IGNORE INTO settings VALUES ('mode', ?)", (mode,))

    @contextmanager
    def db(self):
        connection = sqlite3.connect(self.path, timeout=10)
        connection.row_factory = sqlite3.Row
        try:
            with connection:
                yield connection
        finally:
            connection.close()

    def submit(self, owner, request_id, url, confirmed, daily_limit=20):
        if not isinstance(owner, str) or not owner or len(owner) > 128:
            raise ValueError('authenticated owner required')
        if not isinstance(request_id, str) or not 1 <= len(request_id) <= 100:
            raise ValueError('clientRequestId required')
        if confirmed is not True:
            raise ValueError('confirmSharedCatalog must be true')
        url = canonical_url(url)
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT * FROM submissions WHERE owner=? AND request_id=?', (owner, request_id)).fetchone()
            if row:
                if row['url'] != url:
                    raise Conflict('request ID already used for another URL')
                return self._public_submission(row)
            count = db.execute('SELECT count(*) FROM submissions WHERE owner=? AND created>?',
                               (owner, self.clock() - 86400)).fetchone()[0]
            if count >= daily_limit:
                raise QuotaExceeded('daily submission limit reached')
            sid = uuid.uuid4().hex
            db.execute('INSERT INTO submissions(id,owner,request_id,url,state,created) VALUES(?,?,?,?,?,?)',
                       (sid, owner, request_id, url, 'queued', self.clock()))
            return self._public_submission(db.execute('SELECT * FROM submissions WHERE id=?', (sid,)).fetchone())

    @staticmethod
    def _public_submission(row):
        return {k: row[k] for k in ('id', 'url', 'state', 'candidate_id', 'error')}

    def submission(self, sid, owner):
        with self.db() as db:
            row = db.execute('SELECT * FROM submissions WHERE id=? AND owner=?', (sid, owner)).fetchone()
            return self._public_submission(row) if row else None

    def claim(self):
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute("SELECT * FROM submissions WHERE state='queued' OR (state='processing' AND lease_until<?) ORDER BY created,id LIMIT 1", (self.clock(),)).fetchone()
            if not row:
                return None
            token = uuid.uuid4().hex
            db.execute("UPDATE submissions SET state='processing',lease_until=?,lease_token=? WHERE id=?",
                       (self.clock() + 300, token, row['id']))
            return {**dict(row), 'lease_token': token}

    def finish(self, job, candidate_id=None, error=None):
        with self.db() as db:
            state = 'needs_review' if candidate_id else 'failed'
            candidate = db.execute('SELECT state FROM candidates WHERE id=?', (candidate_id,)).fetchone()
            if candidate and candidate[0] in ('approved', 'removed'):
                state = candidate[0]
            db.execute('UPDATE submissions SET state=?,candidate_id=?,error=?,lease_until=NULL,lease_token=NULL WHERE id=? AND lease_token=?',
                       (state, candidate_id, error, job['id'], job['lease_token']))

    def retry(self, sid, owner):
        with self.db() as db:
            changed = db.execute("UPDATE submissions SET state='queued',error=NULL WHERE id=? AND owner=? AND state='failed'", (sid, owner)).rowcount
            if not changed:
                raise Conflict('only failed owned submissions can be retried')
        return self.submission(sid, owner)

    def stage(self, product, url, source):
        url = canonical_url(url)
        cid = identity(url)
        product = json.loads(json.dumps(product, allow_nan=False))
        product.update(id=cid, productURL=url)
        raw = json.dumps(product, allow_nan=False, sort_keys=True)
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            db.execute('INSERT INTO evidence(candidate_id,source,product,observed) SELECT ?,?,?,? WHERE NOT EXISTS(SELECT 1 FROM evidence WHERE candidate_id=? AND source=? AND product=?)',
                       (cid, source, raw, self.clock(), cid, source, raw))
            existing = db.execute('SELECT product FROM candidates WHERE id=?', (cid,)).fetchone()
            if existing:
                previous = json.loads(existing[0])
                def timestamp(value):
                    try:
                        return datetime.fromisoformat(value.replace('Z', '+00:00')).timestamp()
                    except (ValueError, TypeError, AttributeError):
                        return 0
                if timestamp(previous.get('observedAt')) > timestamp(product.get('observedAt')):
                    previous, product = product, previous
                # Preserve useful fields when another acquisition path supplies only partial metadata.
                for field, value in previous.items():
                    if product.get(field) in (None, '', [], {}) and value not in (None, '', [], {}):
                        product[field] = value
                for field in ('evidence', 'identifiers', 'attributes', 'variantOptions'):
                    product[field] = {**previous.get(field, {}), **product.get(field, {})}
                for offer in product.get('offers', []):
                    for other in previous.get('offers', []):
                        if (offer.get('productURL') and offer.get('productURL') == other.get('productURL')
                                and offer.get('priceText') and offer.get('priceText') == other.get('priceText')):
                            for field in ('amount', 'currency', 'condition'):
                                if offer.get(field) is None and other.get(field) is not None:
                                    offer[field] = other[field]
                raw = json.dumps(product, allow_nan=False, sort_keys=True)
            # New discoveries cannot overwrite a reviewed product. Preserve evidence for later review.
            db.execute("INSERT INTO candidates VALUES(?,?,?,'needs_review',?) ON CONFLICT(id) DO UPDATE SET product=CASE WHEN candidates.state='needs_review' THEN excluded.product ELSE candidates.product END,updated=excluded.updated",
                       (cid, url, raw, self.clock()))
        return cid

    def candidate_for_url(self, url):
        with self.db() as db:
            row = db.execute('SELECT id FROM candidates WHERE url=?', (canonical_url(url),)).fetchone()
            return row[0] if row else None

    def responses(self, kind):
        with self.db() as db:
            return [dict(row, response=json.loads(row['response'])) for row in
                    db.execute('SELECT * FROM provider_responses WHERE kind=? ORDER BY id', (kind,))]

    def review(self, cid, *, title, category, retailer, image_url, source_verified, image_use_approved, actor=None, expected_revision=None):
        if category not in CATEGORIES or not all(isinstance(v, str) and 0 < len(v.strip()) <= 300 for v in (title, retailer)):
            raise ValueError('reviewed title, retailer and category required')
        if source_verified is not True or image_use_approved is not True or not public_url(image_url):
            raise ValueError('verified destination and approved image use required')
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT * FROM candidates WHERE id=?', (cid,)).fetchone()
            if not row:
                raise ValueError('candidate not found')
            self.check_revision(row, expected_revision)
            product = json.loads(row['product'])
            if image_url not in [p['url'] for p in product['photos']]:
                raise ValueError('choose an image from the candidate evidence')
            product.update(title=title.strip(), requiresReview=False)
            # Only the selected image has been approved. Do not publish unreviewed gallery images.
            product['photos'] = [dict(p, reuseStatus='approved') for p in product['photos'] if p['url'] == image_url]
            product['evidence']['title'] = {'method': 'operator.review', 'sourceURL': row['url']}
            record = {'id': cid, 'category': category, 'retailer': retailer.strip(), 'productURL': row['url'],
                      'title': title.strip(), 'imageURL': image_url, 'source': urlsplit(row['url']).hostname,
                      'status': 'active', 'retailProduct': product}
            raw = json.dumps(record, allow_nan=False)
            db.execute("INSERT INTO catalog VALUES(?,?,'active') ON CONFLICT(id) DO UPDATE SET record=excluded.record,state='active'", (cid, raw))
            db.execute("UPDATE candidates SET state='approved',product=?,updated=? WHERE id=?",
                       (json.dumps(product), max(self.clock(), row['updated'] + 0.000001), cid))
            db.execute("UPDATE submissions SET state='approved',error=NULL WHERE candidate_id=?", (cid,))
            db.execute("INSERT INTO index_jobs VALUES(?,?,'upsert','pending') ON CONFLICT(product_id) DO UPDATE SET version=excluded.version,action='upsert',state='pending'",
                       (cid, identity(raw)))
            if actor:
                self.audit(db, actor, 'approve', cid, {'title': title.strip(), 'category': category,
                           'retailer': retailer.strip(), 'imageURL': image_url})
        return record

    def candidates(self):
        with self.db() as db:
            return [dict(row, product=json.loads(row['product'])) for row in db.execute('SELECT * FROM candidates ORDER BY updated,id')]

    @staticmethod
    def revision(row):
        return identity(row['state'] + row['product'] + str(row['updated']))

    def check_revision(self, row, expected):
        if expected is not None and expected != self.revision(row):
            raise Conflict('candidate changed; reload before reviewing')

    def audit(self, db, actor, action, target, detail):
        db.execute('INSERT INTO admin_events(actor,action,target,detail,created) VALUES(?,?,?,?,?)',
                   (actor, action, target, json.dumps(detail, allow_nan=False), self.clock()))

    def remove(self, cid, *, actor=None, expected_revision=None):
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT * FROM candidates WHERE id=?', (cid,)).fetchone()
            if not row:
                raise ValueError('candidate not found')
            self.check_revision(row, expected_revision)
            db.execute("UPDATE catalog SET state='removed' WHERE id=?", (cid,))
            db.execute("UPDATE candidates SET state='removed',updated=? WHERE id=?",
                       (max(self.clock(), row['updated'] + 0.000001), cid))
            db.execute("UPDATE submissions SET state='removed' WHERE candidate_id=?", (cid,))
            db.execute("INSERT INTO index_jobs VALUES(?,?,'delete','pending') ON CONFLICT(product_id) DO UPDATE SET version=excluded.version,action='delete',state='pending'",
                       (cid, uuid.uuid4().hex))
            if actor:
                self.audit(db, actor, 'remove', cid, {})

    def index_jobs(self):
        with self.db() as db:
            return [dict(row) for row in db.execute('SELECT * FROM index_jobs ORDER BY product_id')]

    def search(self, query='', category=None, offset=0, limit=20):
        if category is not None and category not in CATEGORIES:
            raise ValueError('invalid category')
        if not isinstance(query, str) or len(query) > 300 or not 0 <= offset <= 100000 or not 1 <= limit <= 100:
            raise ValueError('invalid search or page')
        terms = query.casefold().split()
        with self.db() as db:
            records = [json.loads(row[0]) for row in db.execute("SELECT record FROM catalog WHERE state='active' ORDER BY id")]
        records = [p for p in records if (category is None or p['category'] == category) and
                   all(t in ' '.join([p['title'], p['retailer'], p['retailProduct'].get('brand') or '', p['category']]).casefold() for t in terms)]
        return {'products': records[offset:offset+limit], 'total': len(records),
                'nextOffset': offset + limit if offset + limit < len(records) else None}

    def reserve_attempt(self, monthly_limit):
        if type(monthly_limit) is not int or monthly_limit < 1:
            raise ValueError('positive monthly request limit required')
        bucket = datetime.fromtimestamp(self.clock(), timezone.utc).strftime('%Y-%m')
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            db.execute('INSERT OR IGNORE INTO usage VALUES (?,0)', (bucket,))
            used = db.execute('SELECT attempts FROM usage WHERE bucket=?', (bucket,)).fetchone()[0]
            if used >= monthly_limit:
                raise QuotaExceeded('monthly provider attempt budget exhausted')
            db.execute('UPDATE usage SET attempts=attempts+1 WHERE bucket=?', (bucket,))

    def archive_response(self, kind, value, response, secret=None):
        from discovery_store import sanitize
        with self.db() as db:
            db.execute('INSERT INTO provider_responses(kind,input,response,observed) VALUES(?,?,?,?)',
                       (kind, sanitize(value, secret), json.dumps(sanitize(response, secret), allow_nan=False), self.clock()))

    def schedule_claim(self, key, interval):
        if interval < 300:
            raise ValueError('schedule interval must be at least 300 seconds')
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            db.execute('INSERT OR IGNORE INTO schedules(id,due) VALUES (?,0)', (key,))
            due = db.execute('SELECT due FROM schedules WHERE id=?', (key,)).fetchone()[0]
            if due > self.clock():
                return None
            token = uuid.uuid4().hex
            # Reserve the entire interval before external calls. Crashes cannot cause an immediate paid rerun.
            db.execute('UPDATE schedules SET due=?,lease_token=?,last_error=NULL WHERE id=?', (self.clock()+interval, token, key))
            return token

    def schedule_finish(self, key, token, error):
        with self.db() as db:
            db.execute('UPDATE schedules SET last_error=? WHERE id=? AND lease_token=?', (error, key, token))

    def cached_response(self, kind, value, max_age=604800):
        with self.db() as db:
            row = db.execute('SELECT response FROM provider_responses WHERE kind=? AND input=? AND observed>? ORDER BY observed DESC LIMIT 1',
                             (kind, value, self.clock() - max_age)).fetchone()
            return json.loads(row[0]) if row else None

    def record_search_run(self, key, token, query, retailer_id, new_count, known_count, attempts, error, interval):
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            current = db.execute('SELECT lease_token FROM schedules WHERE id=?', (key,)).fetchone()
            if not current or current[0] != token:
                return
            previous = db.execute('SELECT new_count,error FROM search_runs WHERE schedule_id=? ORDER BY id DESC LIMIT 3', (key,)).fetchall()
            dry_runs = 1
            for row in previous:
                if row['new_count'] or row['error']:
                    break
                dry_runs += 1
            delay = min(interval * (2 ** dry_runs), max(interval, 28 * 86400)) if not new_count and not error else interval
            db.execute('UPDATE schedules SET due=?,last_error=? WHERE id=?', (self.clock() + delay, error, key))
            db.execute('INSERT INTO search_runs(schedule_id,query,retailer_id,started,new_count,known_count,attempts,error) VALUES (?,?,?,?,?,?,?,?)',
                       (key, query, retailer_id, self.clock(), new_count, known_count, attempts, error))

    def cloud_product_for_url(self, url):
        with self.db() as db:
            row = db.execute('SELECT product_id FROM cloud_catalog_urls WHERE url=?', (canonical_url(url),)).fetchone()
            return row[0] if row else None
