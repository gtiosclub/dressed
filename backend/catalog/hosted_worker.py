"""One bounded timer tick: sync known URLs, rotate discovery, prepare one approved cutout."""
import fcntl
import json
import os
from pathlib import Path
import time
from urllib.parse import urlsplit
from link_metadata import extract_metadata
from retail_product import from_metadata

from admin_api import create_app
from import_cli import load_serpapi_key
from import_worker import fetch_page, process_links, poll_queries
from shopping_experiment import SerpApiClient


def main():
    with open('/var/lib/dressed/worker.lock', 'w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        if Path('/var/lib/dressed/paused').exists():
            print('Worker paused by budget/operator control.', flush=True)
            return
        app = create_app()
        config = json.loads(Path(os.environ['DRESSED_IMPORT_CONFIG']).read_text())
        with app.store.db() as db:
            previous = db.execute("SELECT value FROM settings WHERE key='catalog_synced_at'").fetchone()
        if not previous or float(previous[0]) < time.time() - 86400:
            count = app.delivery.sync_cloud_urls()
            with app.store.db() as db:
                db.execute("INSERT OR REPLACE INTO settings VALUES ('catalog_synced_at',?)", (str(time.time()),))
            print(json.dumps({'knownCatalogProducts': count}), flush=True)
        if config.get('scheduledSearchesEnabled', False):
            key = load_serpapi_key(key_file=os.environ['DRESSED_SERPAPI_KEY_FILE'])
            client = SerpApiClient(key, max_requests=config['maxRequestsPerTick'])
            print(json.dumps({'searches': poll_queries(app.store, config, client)}), flush=True)
        # Search thumbnails are not enough for clean cutouts. Acquire retailer gallery
        # evidence once per day at most, respecting the same host/DNS/block checks.
        with app.store.db() as db:
            db.execute('CREATE TABLE IF NOT EXISTS enrichment_attempts (candidate_id TEXT PRIMARY KEY, attempted REAL NOT NULL, error TEXT)')
            candidates = db.execute("SELECT id,url,product FROM candidates WHERE state='needs_review' ORDER BY updated DESC").fetchall()
        enriched = 0
        for candidate in candidates:
            if enriched >= 2:
                break
            product = json.loads(candidate['product'])
            if any(urlsplit(photo['url']).hostname in config.get('imageHosts', []) for photo in product.get('photos', [])):
                continue
            with app.store.db() as db:
                attempted = db.execute('SELECT attempted FROM enrichment_attempts WHERE candidate_id=?', (candidate['id'],)).fetchone()
                if attempted and attempted[0] > time.time() - 86400:
                    continue
                db.execute('INSERT OR REPLACE INTO enrichment_attempts VALUES (?,?,NULL)', (candidate['id'], time.time()))
            enriched += 1
            try:
                url, html = fetch_page(candidate['url'], config.get('allowedHosts', []))
                app.store.stage(from_metadata(extract_metadata(html, url)), candidate['url'], 'retailer-gallery')
            except Exception as error:
                with app.store.db() as db:
                    db.execute('UPDATE enrichment_attempts SET error=? WHERE candidate_id=?', (type(error).__name__, candidate['id']))
        if config.get('allowedHosts'):
            print(json.dumps({'links': process_links(app.store, lambda url: fetch_page(url, config['allowedHosts']), max_jobs=2)}), flush=True)
        print(json.dumps({'cutoutsProcessed': app.delivery.work(config.get('imageHosts', []), limit=1)}), flush=True)


if __name__ == '__main__':
    main()
