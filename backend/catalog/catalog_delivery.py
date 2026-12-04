"""Durable cutout preparation and explicit, idempotent Firestore publication."""
from dataclasses import asdict
import hashlib
import io
import os
import json
from pathlib import Path
import shutil
import time
from urllib.parse import urljoin, urlsplit, urlunsplit, parse_qsl, urlencode

from import_pipeline import Conflict, canonical_url, identity
from import_worker import AcquisitionError, PinnedHTTPS, public_addresses
from cutouts.publish_firestore import encode
from gemini_review import ReviewError


def studio_image_url(url):
    """Request the same evidenced retailer asset at review resolution, not a new image."""
    parts = urlsplit(url)
    query = dict(parse_qsl(parts.query, keep_blank_values=True))
    if parts.hostname == 'img.hollisterco.com' and parts.path.startswith('/is/image/anf/'):
        query.pop('policy', None)
        query.update(wid='1400', qlt='90')
    elif parts.hostname in ('www.pacsun.com', 'images.pacsun.com') and parts.path.startswith('/dw/image/'):
        query['sw'] = '1400'
    else:
        return url
    return urlunsplit(parts._replace(query=urlencode(query)))


def fetch_image(url, allowed_hosts, resolver=None, connection=PinnedHTTPS):
    deadline = time.monotonic() + 30
    for _ in range(5):
        url = canonical_url(url)
        parsed = urlsplit(url)
        if parsed.hostname not in allowed_hosts:
            raise AcquisitionError('image_host_not_approved')
        addresses = public_addresses(parsed.hostname, resolver) if resolver else public_addresses(parsed.hostname)
        conn = connection(parsed.hostname, addresses[0], 10)
        try:
            conn.request('GET', parsed.path + ('?' + parsed.query if parsed.query else ''),
                         headers={'User-Agent': 'DressedCatalogImport/1.0', 'Accept': 'image/*', 'Accept-Encoding': 'identity'})
            response = conn.getresponse()
            if response.status in (301, 302, 303, 307, 308):
                url = urljoin(url, response.getheader('Location', ''))
                continue
            if response.status != 200 or response.getheader('Content-Type', '').split(';')[0] not in ('image/jpeg', 'image/png', 'image/webp'):
                raise AcquisitionError('image_unavailable')
            chunks, size = [], 0
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise AcquisitionError('image_timeout')
                if response.fp is None:  # HTTPResponse closes after the final Content-Length bytes.
                    break
                response.fp.raw._sock.settimeout(min(10, remaining))
                chunk = response.read1(min(65536, 12_000_001 - size))
                if not chunk:
                    break
                size += len(chunk)
                if size > 12_000_000:
                    raise AcquisitionError('image_too_large')
                chunks.append(chunk)
            return b''.join(chunks)
        finally:
            conn.close()
    raise AcquisitionError('image_redirect_limit')


def prepare_cutout(data, directory):
    """CPU-only open-source mask plus the existing Dressed edge finishing pipeline."""
    from PIL import Image, ImageOps
    from rembg import new_session, remove
    from cutouts.finish import finish
    Image.MAX_IMAGE_PIXELS = 20_000_000
    image = ImageOps.exif_transpose(Image.open(io.BytesIO(data))).convert('RGB')
    if min(image.size) < 400:
        raise AcquisitionError('image_resolution_too_low')
    original_size = image.size
    image.thumbnail((1400, 1400))
    directory.mkdir(parents=True, exist_ok=True)
    original, mask_path, output = directory / 'source.png', directory / 'mask.png', directory / 'cutout.png'
    image.save(original)
    mask = remove(image, session=new_session('u2netp', providers=['CPUExecutionProvider']), only_mask=True)
    mask.convert('L').save(mask_path)
    metrics = asdict(finish(original, mask_path, output))
    flags = []
    for flag, bad in [('low resolution', max(original_size) < 1200), ('product touches frame', metrics['edge_margin'] < .01),
                      ('uneven background', metrics['background_spread'] > 6), ('multiple regions', metrics['components'] > 2),
                      ('detached region removed', metrics['dropped_fraction'] > .04),
                      ('background on edges', metrics['residual_background'] > .25), ('tiny product', metrics['coverage'] < .02),
                      ('possible skin or tan fabric', metrics['skin_fraction'] > .2)]:
        if bad:
            flags.append(flag)
    return output, {'metrics': metrics, 'flags': flags, 'method': 'u2netp+dressed-finish-v1'}


class FirestoreCatalog:
    def __init__(self, project, credentials_file=None):
        import requests
        self.http = requests.Session()
        self.credentials = json.loads(Path(credentials_file or os.environ['DRESSED_PUBLISHER_ACCOUNT_FILE']).read_text())
        self.expires = 0
        self.root = f'projects/{project}/databases/(default)/documents'
        self.base = 'https://firestore.googleapis.com/v1/' + self.root

    def authenticate(self):
        if self.expires > time.time():
            return
        result = self.http.post('https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword',
            params={'key': self.credentials['apiKey']}, json={'email': self.credentials['email'],
            'password': self.credentials['password'], 'returnSecureToken': True}, timeout=20)
        result.raise_for_status()
        body = result.json()
        if body['localId'] != self.credentials['uid']:
            raise ValueError('unexpected publisher identity')
        self.http.headers['Authorization'] = 'Bearer ' + body['idToken']
        self.expires = time.time() + min(int(body['expiresIn']), 3600) - 120

    def put(self, record):
        self.authenticate()
        # Restrict this adapter to public catalog records; never posts or user data.
        if not record['id'] or '/' in record['id']:
            raise ValueError('invalid catalog id')
        name = self.root + '/catalogProducts/' + record['id']
        document = {'name': name, 'fields': {k: encode(v) for k, v in record.items()}}
        response = self.http.post(self.base + ':commit', json={'writes': [{'update': document}]}, timeout=30)
        response.raise_for_status()
        actual = self.http.get('https://firestore.googleapis.com/v1/' + name, timeout=30)
        actual.raise_for_status()
        if actual.json().get('fields') != document['fields']:
            raise ValueError('publication_readback_mismatch')

    def urls(self):
        self.authenticate()
        page = None
        while True:
            response = self.http.get(self.base + '/catalogProducts', params={'pageSize': 200, **({'pageToken': page} if page else {})}, timeout=30)
            response.raise_for_status()
            body = response.json()
            for document in body.get('documents', []):
                value = document.get('fields', {}).get('productURL', {}).get('stringValue')
                if value:
                    yield canonical_url(value), document['name'].rsplit('/', 1)[-1]
            page = body.get('nextPageToken')
            if not page:
                break


class CatalogDelivery:
    def __init__(self, store, directory, public_origin, publisher=None, reviewer=None):
        self.reviewer = reviewer
        self.store, self.directory, self.public_origin, self.publisher = store, Path(directory), public_origin.rstrip('/'), publisher
        self.directory.mkdir(parents=True, exist_ok=True)
        with store.db() as db:
            db.executescript('''
              CREATE TABLE IF NOT EXISTS cutout_jobs (
                product_id TEXT PRIMARY KEY, version TEXT NOT NULL, state TEXT NOT NULL,
                path TEXT, quality TEXT, error TEXT, updated REAL NOT NULL);
              CREATE TABLE IF NOT EXISTS cloud_catalog_urls (url TEXT PRIMARY KEY, product_id TEXT NOT NULL);
              CREATE TABLE IF NOT EXISTS publications (
                product_id TEXT PRIMARY KEY, version TEXT NOT NULL, cloud_id TEXT NOT NULL, url TEXT NOT NULL, published REAL NOT NULL);
            ''')

    def sync_cloud_urls(self):
        urls = list(self.publisher.urls())
        with self.store.db() as db:
            db.executemany('INSERT INTO cloud_catalog_urls VALUES (?,?) ON CONFLICT(url) DO UPDATE SET product_id=excluded.product_id', urls)
        return len(urls)

    def detail(self, cid):
        with self.store.db() as db:
            row = db.execute('SELECT * FROM cutout_jobs WHERE product_id=?', (cid,)).fetchone()
            catalog = db.execute("SELECT record FROM catalog WHERE id=? AND state='active'", (cid,)).fetchone()
            if not row or not catalog or row['version'] != identity(catalog['record']):
                return {'state': 'awaiting_review'}
            value = {k: row[k] for k in ('version', 'state', 'error')}
            value['quality'] = json.loads(row['quality']) if row['quality'] else None
            if row['state'] in ('ready', 'published'):
                value['previewURL'] = f'/admin/api/cutouts/{cid}/{row["version"]}'
            return value

    def preview(self, cid, version):
        with self.store.db() as db:
            row = db.execute("SELECT path FROM cutout_jobs WHERE product_id=? AND version=? AND state IN ('ready','published')", (cid, version)).fetchone()
        return Path(row['path']).read_bytes() if row else None

    def work(self, allowed_hosts, fetcher=fetch_image, processor=prepare_cutout, limit=1):
        with self.store.db() as db:
            records = db.execute("SELECT id,record FROM catalog WHERE state='active' ORDER BY id").fetchall()
        processed = 0
        for row in records:
            if processed >= limit:
                break
            cid, version = row['id'], identity(row['record'])
            with self.store.db() as db:
                db.execute('BEGIN IMMEDIATE')
                existing = db.execute('SELECT * FROM cutout_jobs WHERE product_id=?', (cid,)).fetchone()
                if existing and existing['version'] == version and not (self.reviewer and existing['state'] == 'ready' and not json.loads(existing['quality'] or '{}').get('agentReview')) and (existing['state'] != 'processing' or existing['updated'] > self.store.clock() - 1800):
                    continue
                db.execute("INSERT INTO cutout_jobs VALUES (?,?,'processing',NULL,NULL,NULL,?) ON CONFLICT(product_id) DO UPDATE SET version=excluded.version,state='processing',path=NULL,quality=NULL,error=NULL,updated=excluded.updated", (cid, version, self.store.clock()))
            processed += 1
            try:
                record = json.loads(row['record'])
                source_url = studio_image_url(record['imageURL'])
                data = fetcher(source_url, allowed_hosts)
                path, quality = processor(data, self.directory / 'private' / cid / version)
                quality['sourceImageURL'] = source_url
                if self.reviewer:
                    quality['agentReview'] = self.reviewer.review(record, data, path)
                    if quality['agentReview']['verdict'] != 'pass':
                        quality.setdefault('flags', []).append('Gemini requests a closer look')
                with self.store.db() as db:
                    db.execute("UPDATE cutout_jobs SET state='ready',path=?,quality=?,updated=? WHERE product_id=? AND version=?",
                               (str(path), json.dumps(quality), self.store.clock(), cid, version))
            except Exception as error:
                code = str(error) if isinstance(error, (AcquisitionError, ReviewError)) else type(error).__name__
                with self.store.db() as db:
                    db.execute("UPDATE cutout_jobs SET state='failed',error=?,updated=? WHERE product_id=? AND version=?", (code, self.store.clock(), cid, version))
        return processed

    def publish(self, cid, revision, cutout_approved, actor):
        if cutout_approved is not True or self.publisher is None or not self.public_origin.startswith('https://'):
            raise ValueError('reviewed cutout and configured publisher required')
        with self.store.db() as db:
            db.execute('BEGIN IMMEDIATE')
            candidate = db.execute('SELECT * FROM candidates WHERE id=?', (cid,)).fetchone()
            if not candidate or candidate['state'] != 'approved':
                raise ValueError('approve product details first')
            self.store.check_revision(candidate, revision)
            catalog = db.execute("SELECT record FROM catalog WHERE id=? AND state='active'", (cid,)).fetchone()
            job = db.execute("SELECT * FROM cutout_jobs WHERE product_id=? AND state IN ('ready','published')", (cid,)).fetchone()
            if not catalog or not job or job['version'] != identity(catalog['record']):
                raise Conflict('prepare a cutout for the current review')
            if self.reviewer and not json.loads(job['quality'] or '{}').get('agentReview'):
                raise Conflict('Gemini review is required; retry cutout preparation')
            record = json.loads(catalog['record'])
            cloud = db.execute('SELECT product_id FROM cloud_catalog_urls WHERE url=?', (canonical_url(record['productURL']),)).fetchone()
            cloud_id = cloud[0] if cloud else cid
            filename = cid + '-' + job['version'] + '.png'
            public = self.directory / 'public'
            public.mkdir(exist_ok=True)
            shutil.copyfile(job['path'], public / filename)
            record.update(id=cloud_id, cutoutImageURL=self.public_origin + '/catalog-media/' + filename)
            self.publisher.put(record)
            db.execute("UPDATE cutout_jobs SET state='published',error=NULL WHERE product_id=?", (cid,))
            db.execute('INSERT INTO publications VALUES (?,?,?,?,?) ON CONFLICT(product_id) DO UPDATE SET version=excluded.version,cloud_id=excluded.cloud_id,url=excluded.url,published=excluded.published',
                       (cid, job['version'], cloud_id, record['cutoutImageURL'], self.store.clock()))
            db.execute('INSERT OR REPLACE INTO cloud_catalog_urls VALUES (?,?)', (canonical_url(record['productURL']), cloud_id))
            self.store.audit(db, actor, 'publish', cid, {'cloudId': cloud_id, 'cutoutVersion': job['version']})
        return {'published': cloud_id, 'cutoutImageURL': record['cutoutImageURL']}
