"""Shared product import operations. Defaults to isolated fixture mode; cloud writes absent."""
import argparse
import json
import os
import stat
from pathlib import Path
import time
import threading
from http.server import ThreadingHTTPServer

from import_pipeline import ImportStore
from import_worker import process_links, poll_queries, fetch_page, ReplayClient
from shopping_experiment import SerpApiClient

ROOT = Path(__file__).resolve().parent


def load_serpapi_key(environ=None, key_file=None):
    """Never log secret values. Prefer process environment over an owner-only local file."""
    environ = os.environ if environ is None else environ
    key = environ.get('SERPAPI_API_KEY', '').strip()
    if key:
        return key
    path = Path(key_file) if key_file is not None else ROOT / 'local-data' / 'serpapi.key'
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except FileNotFoundError:
        raise ValueError('Configure SERPAPI_API_KEY or backend/catalog/local-data/serpapi.key') from None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError('SerpApi key file must be owner-owned and mode 0600')
        key = os.read(fd, 8193).decode('utf-8').strip()
        if not key or len(key) > 8192 or any(c.isspace() for c in key):
            raise ValueError('SerpApi key file is empty or malformed')
        return key
    finally:
        os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--mode', choices=('fixture', 'live'), default='fixture')
    parser.add_argument('--db', type=Path)
    sub = parser.add_subparsers(dest='command', required=True)
    submit = sub.add_parser('submit', help='operator/local intake; HTTP derives owner from verified token')
    submit.add_argument('--owner', required=True)
    submit.add_argument('--request-id', required=True)
    submit.add_argument('--url', required=True)
    submit.add_argument('--confirm-shared-catalog', action='store_true')
    worker = sub.add_parser('work', help='process a bounded batch of submitted links')
    worker.add_argument('--config', type=Path, required=True)
    worker.add_argument('--max-jobs', type=int, default=10)
    worker.add_argument('--html-fixture', type=Path)
    poll = sub.add_parser('poll', help='run one scheduler tick or keep checking due queries')
    poll.add_argument('--config', type=Path, required=True)
    poll.add_argument('--replay', type=Path)
    poll.add_argument('--watch', action='store_true')
    replay = sub.add_parser('reprocess', help='reprocess archived searches; offline unless a detail budget is explicit')
    replay.add_argument('--config', type=Path, required=True)
    replay.add_argument('--max-new-details', type=int, default=0)
    replay.add_argument('--details-per-query', type=int, default=4)
    replay.add_argument('--output', type=Path)
    sub.add_parser('candidates')
    sub.add_parser('contributions')
    sub.add_parser('cleanup-photos')
    contribution = sub.add_parser('review-contribution')
    contribution.add_argument('id')
    contribution.add_argument('--accept', action='store_true')
    contribution.add_argument('--target-id', default='')
    contribution.add_argument('--verified-candidate', default='')
    contribution.add_argument('--reason', default='')
    contribution.add_argument('--reviewer', required=True)
    contribution.add_argument('--photos-approved', action='store_true')
    quality = sub.add_parser('quality', help='read-only coverage, metadata completeness, and category suggestions')
    quality.add_argument('--output', type=Path)
    sub.add_parser('index-jobs', help='inspect pending image-index handoff; no embedding worker is configured')
    approve = sub.add_parser('approve', help='operator review, not user-controlled promotion')
    approve.add_argument('id')
    approve.add_argument('--title', required=True)
    approve.add_argument('--retailer', required=True)
    approve.add_argument('--category', required=True)
    approve.add_argument('--image-url', required=True)
    approve.add_argument('--source-verified', action='store_true')
    approve.add_argument('--image-use-approved', action='store_true')
    remove = sub.add_parser('remove')
    remove.add_argument('id')
    search = sub.add_parser('search')
    search.add_argument('--query', default='')
    search.add_argument('--category')
    search.add_argument('--offset', type=int, default=0)
    search.add_argument('--limit', type=int, default=20)
    export = sub.add_parser('export', help='export active reviewed records matching RetailCatalogRecord; no upload')
    export.add_argument('output', type=Path)
    serve = sub.add_parser('serve')
    serve.add_argument('--port', type=int, default=8768)
    serve.add_argument('--firebase-project')
    serve.add_argument('--config', type=Path, help='also run link worker and scheduled discovery')
    serve.add_argument('--html-fixture', type=Path)
    serve.add_argument('--replay', type=Path)
    args = parser.parse_args()
    store = ImportStore(args.db or ROOT / 'local-data' / (args.mode + '-imports.sqlite'), args.mode)
    result = None
    if args.command in ('contributions', 'review-contribution', 'cleanup-photos'):
        from contributions import Contributions
        service = Contributions(store)
        if args.command == 'contributions':
            result = service.pending()
        elif args.command == 'cleanup-photos':
            service.cleanup()
            result = {'cleaned': True}
        else:
            result = service.review(args.id, accept=args.accept, target_id=args.target_id,
                                    verified_candidate=args.verified_candidate, reason=args.reason,
                                    reviewer=args.reviewer, photos_approved=args.photos_approved)
    elif args.command == 'submit':
        result = store.submit(args.owner, args.request_id, args.url, args.confirm_shared_catalog)
    elif args.command in ('work', 'poll'):
        config = json.loads(args.config.read_text())
        if args.command == 'work':
            if args.mode == 'fixture':
                if not args.html_fixture:
                    parser.error('fixture work requires --html-fixture; no network fallback')
                html = args.html_fixture.read_text()
                fetch = lambda url: (url, html)
            else:
                if args.html_fixture:
                    parser.error('live mode refuses fixture HTML')
                hosts = config.get('allowedHosts', [])
                if not hosts:
                    parser.error('configure approved allowedHosts for live page fetching')
                fetch = lambda url: fetch_page(url, hosts)
            result = process_links(store, fetch, args.max_jobs)
        else:
            if args.mode == 'fixture':
                if not args.replay:
                    parser.error('fixture polling requires --replay; no network fallback')
                client = ReplayClient(args.replay)
            else:
                if args.replay:
                    parser.error('live mode refuses replay fixtures')
                client = SerpApiClient(load_serpapi_key(), max_requests=100)
            while True:
                if args.mode == 'live':
                    client.requests = 0  # Per-tick cap; SQLite additionally enforces monthly aggregate attempts.
                result = poll_queries(store, config, client)
                if not args.watch:
                    break
                print(json.dumps(result), flush=True)
                time.sleep(60)
    elif args.command == 'reprocess':
        from import_replay import replay_imports
        config = json.loads(args.config.read_text())
        if args.max_new_details and args.mode != 'live':
            parser.error('new provider requests require live mode')
        client = SerpApiClient(load_serpapi_key(), max_requests=100) if args.max_new_details else None
        result = replay_imports(store, config, client, args.max_new_details, args.details_per_query)
        if args.output:
            args.output.write_text(json.dumps(result, indent=2) + '\n')
    elif args.command == 'quality':
        from import_quality import quality_report
        result = quality_report(store)
        if args.output:
            args.output.write_text(json.dumps(result, indent=2) + '\n')
    elif args.command == 'candidates':
        result = store.candidates()
    elif args.command == 'index-jobs':
        result = store.index_jobs()
    elif args.command == 'approve':
        result = store.review(args.id, title=args.title, category=args.category, retailer=args.retailer,
                              image_url=args.image_url, source_verified=args.source_verified,
                              image_use_approved=args.image_use_approved)
    elif args.command == 'remove':
        store.remove(args.id)
        result = {'removed': args.id}
    elif args.command == 'search':
        result = store.search(args.query, args.category, args.offset, args.limit)
    elif args.command == 'export':
        records, offset = [], 0
        while True:
            page = store.search(offset=offset, limit=100)
            records.extend(page['products'])
            if page['nextOffset'] is None:
                break
            offset = page['nextOffset']
        args.output.write_text(json.dumps(records, indent=2) + '\n')
        result = {'exported': len(records), 'path': str(args.output), 'mode': args.mode}
    elif args.command == 'serve':
        from import_service import make_handler, firebase_verifier, development_verifier
        if args.mode == 'live':
            if not args.firebase_project:
                parser.error('live API requires --firebase-project and Firebase Admin credentials')
            verify = firebase_verifier(args.firebase_project)
        else:
            if args.firebase_project:
                parser.error('fixture API uses only the explicit development token')
            verify = development_verifier(os.environ.get('DRESSED_IMPORT_DEV_TOKEN'))
        server = ThreadingHTTPServer(('127.0.0.1', args.port), make_handler(store, verify))
        stop = threading.Event()
        background = None
        if args.config:
            config = json.loads(args.config.read_text())
            if args.mode == 'fixture':
                if not args.html_fixture or not args.replay:
                    parser.error('fixture workers require --html-fixture and --replay')
                html = args.html_fixture.read_text()
                fetch = lambda url: (url, html)
                client = ReplayClient(args.replay)
            else:
                if args.html_fixture or args.replay:
                    parser.error('live workers refuse fixtures')
                if not config.get('allowedHosts'):
                    parser.error('live workers require approved allowedHosts')
                fetch = lambda url: fetch_page(url, config['allowedHosts'])
                client = SerpApiClient(load_serpapi_key(), max_requests=100)
            def run_workers():
                while not stop.is_set():
                    try:
                        if args.mode == 'live':
                            client.requests = 0
                        links = process_links(store, fetch)
                        polls = poll_queries(store, config, client)
                        if links or polls:
                            print(json.dumps({'processedLinks': len(links), 'discoveryQueries': len(polls),
                                              'failedLinks': sum(x['state'] == 'failed' for x in links),
                                              'failedQueries': sum(x['error'] is not None for x in polls)}), flush=True)
                    except Exception as error:
                        print(json.dumps({'workerError': type(error).__name__}), flush=True)
                    stop.wait(5)
            background = threading.Thread(target=run_workers, daemon=True)
            background.start()
        print(f'Import API listening on 127.0.0.1:{args.port} ({args.mode})', flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            stop.set()
            if background:
                background.join(timeout=35)
            server.server_close()
    if result is not None:
        print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
