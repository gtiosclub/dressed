"""Bounded acquisition adapters and restart-safe scheduled discovery."""
import http.client
import ipaddress
import json
import socket
import ssl
import time
from urllib.parse import urljoin, urlsplit

from import_pipeline import canonical_url, identity, now_iso, QuotaExceeded
from link_metadata import extract_metadata
from retail_product import from_metadata, from_candidate
from shopping_experiment import normalize_search, ProviderError


class AcquisitionError(ValueError):
    pass


def public_addresses(host, resolver=socket.getaddrinfo):
    addresses = list(dict.fromkeys(info[4][0] for info in resolver(host, 443, type=socket.SOCK_STREAM)))
    if not addresses or any(not ipaddress.ip_address(address).is_global for address in addresses):
        raise AcquisitionError('non_public_destination')
    return addresses


class PinnedHTTPS(http.client.HTTPSConnection):
    """Connect to the validated address; TLS still validates the original hostname."""
    def __init__(self, host, address, timeout):
        super().__init__(host, timeout=timeout, context=ssl.create_default_context())
        self.address = address

    def connect(self):
        raw = socket.create_connection((self.address, 443), self.timeout)
        try:
            self.sock = self._context.wrap_socket(raw, server_hostname=self.host)
        except BaseException:
            raw.close()
            raise


def fetch_page(url, allowed_hosts, resolver=socket.getaddrinfo, connection= PinnedHTTPS):
    deadline = time.monotonic() + 30
    for _ in range(5):
        url = canonical_url(url)
        parts = urlsplit(url)
        if parts.hostname not in allowed_hosts:
            raise AcquisitionError('unsupported_host')
        addresses = public_addresses(parts.hostname, resolver)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise AcquisitionError('fetch_timeout')
        conn = connection(parts.hostname, addresses[0], min(10, remaining))
        try:
            conn.request('GET', parts.path + ('?' + parts.query if parts.query else ''), headers={
                'User-Agent': 'DressedCatalogImport/1.0', 'Accept': 'text/html,application/xhtml+xml',
                'Accept-Encoding': 'identity'})
            response = conn.getresponse()
            if response.status in (301, 302, 303, 307, 308):
                location = response.getheader('Location')
                if not location:
                    raise AcquisitionError('redirect_without_location')
                url = urljoin(url, location)
                continue
            if response.status != 200:
                raise AcquisitionError('source_http_' + str(response.status))
            if response.getheader('Content-Type', '').split(';')[0].strip().lower() not in ('text/html', 'application/xhtml+xml'):
                raise AcquisitionError('unsupported_content_type')
            if response.getheader('Content-Encoding', 'identity').lower() != 'identity':
                raise AcquisitionError('unsupported_content_encoding')
            chunks, size = [], 0
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise AcquisitionError('fetch_timeout')
                # Set each read deadline on the live response socket, including connection-close responses.
                response.fp.raw._sock.settimeout(min(10, remaining))
                chunk = response.read1(min(65536, 2_000_001-size))
                if not chunk:
                    break
                size += len(chunk)
                if size > 2_000_000:
                    raise AcquisitionError('response_too_large')
                chunks.append(chunk)
            html = b''.join(chunks).decode('utf-8', errors='replace')
            if any(marker in html.lower() for marker in ('verify you are human', 'access denied', 'are you a robot')):
                raise AcquisitionError('source_blocked')
            return url, html
        finally:
            conn.close()
    raise AcquisitionError('too_many_redirects')


def process_links(store, fetch, max_jobs=10):
    if not 1 <= max_jobs <= 100:
        raise ValueError('max_jobs must be 1–100')
    completed = []
    for _ in range(max_jobs):
        job = store.claim()
        if not job:
            break
        try:
            existing = store.candidate_for_url(job['url'])
            if existing:
                store.finish(job, existing)
                completed.append({'id': job['id'], 'candidateId': existing, 'state': 'processed', 'reused': True})
                continue
            final_url, html = fetch(job['url'])
            product = from_metadata(extract_metadata(html, final_url))
            cid = store.stage(product, final_url, 'user-link')
            store.finish(job, cid)
            completed.append({'id': job['id'], 'candidateId': cid, 'state': 'processed'})
        except Exception as error:
            # Never store exception text, URLs or credentials from a third-party transport.
            code = str(error) if isinstance(error, AcquisitionError) else type(error).__name__
            store.finish(job, error=code)
            completed.append({'id': job['id'], 'state': 'failed', 'error': code})
    return completed


def poll_queries(store, config, client):
    """One bounded scheduler tick. Run again safely; SQLite owns due times and budget."""
    queries = config['queries']
    if not isinstance(queries, list) or not 1 <= len(queries) <= 20:
        raise ValueError('configure 1–20 queries')
    interval = config.get('intervalSeconds', 86400)
    max_details = config.get('detailsPerQuery', 2)
    if type(interval) is not int or interval < 300 or type(max_details) is not int or not 0 <= max_details <= 5:
        raise ValueError('invalid interval or detail limit')
    specs = []
    retailers = config.get('retailers', {})
    for value in queries:
        spec = {'query': value} if isinstance(value, str) else value
        if not isinstance(spec, dict) or not isinstance(spec.get('query'), str) or not 1 <= len(spec['query'].strip()) <= 300:
            raise ValueError('queries must contain 1–300 characters')
        retailer_id = spec.get('retailerId')
        hosts = None
        if retailer_id is not None:
            retailer = retailers.get(retailer_id)
            hosts = retailer.get('merchantHosts') if isinstance(retailer, dict) else None
            if not isinstance(hosts, list) or not hosts or any(
                not isinstance(h, str) or not h or canonical_url('https://' + h + '/') != 'https://' + h + '/'
                for h in hosts
            ):
                raise ValueError('retailer query requires explicit valid merchantHosts')
        specs.append((spec['query'].strip(), retailer_id, tuple(hosts) if hosts else None))
    cap = config['monthlyRequestLimit']
    if type(cap) is not int or cap < 1:
        raise ValueError('monthlyRequestLimit must be positive')
    report = []
    tick_limit = config.get('maxRequestsPerTick', 100)
    if type(tick_limit) is not int or not 1 <= tick_limit <= 100:
        raise ValueError('maxRequestsPerTick must be 1–100')
    attempts = 0

    def call(method, value):
        nonlocal attempts
        if attempts >= tick_limit:
            raise ProviderError('tick_budget_exhausted')
        try:
            store.reserve_attempt(cap)
        except QuotaExceeded:
            raise ProviderError('monthly_budget_exhausted') from None
        attempts += 1
        response = method(value)
        store.archive_response(method.__name__, value, response, getattr(client, 'api_key', None))
        return response

    for query, retailer_id, hosts in dict.fromkeys(specs):
        if attempts >= tick_limit:
            break  # Leave unattempted queries due for the next bounded tick.
        key = identity('serpapi:us:en:' + query + (':' + retailer_id if retailer_id else ''))
        token = store.schedule_claim(key, interval)
        if token is None:
            continue
        ids, unresolved, excluded, error = [], 0, 0, None
        try:
            raw = call(client.search, query)
            source_names = retailers.get(retailer_id, {}).get('searchSourceNames') if retailer_id else None
            candidates = normalize_search(raw, lambda value: call(client.details, value), max_details, 10,
                                          preferred_sources=source_names)
            for candidate in candidates:
                # One canonical listing per merchant URL. Retain only that merchant's offer.
                product = from_candidate(candidate, now_iso())
                direct = [o for o in product['offers'] if o.get('productURL')]
                if not direct:
                    unresolved += 1
                for offer in direct:
                    if hosts is not None and urlsplit(offer['productURL']).hostname not in hosts:
                        excluded += 1
                        continue
                    listing = dict(product, offers=[offer])
                    ids.append(store.stage(listing, offer['productURL'], 'serpapi'))
                if candidate.get('resolution') not in ('merchant_url_found', 'unresolved', 'merchant_redirect_pending'):
                    error = candidate['resolution']
        except Exception as exc:
            error = str(exc) if isinstance(exc, ProviderError) else type(exc).__name__
        store.schedule_finish(key, token, error)
        report.append({'query': query, 'retailerId': retailer_id, 'candidateIds': sorted(set(ids)),
                       'unresolved': unresolved, 'excludedMerchantOffers': excluded, 'error': error})
    return report


class ReplayClient:
    def __init__(self, path):
        with open(path) as file:
            self.data = json.load(file)

    def search(self, query):
        if query not in self.data.get('searches', {}):
            raise ProviderError('missing_fixture_query')
        return self.data['searches'][query]

    def details(self, token):
        if token not in self.data.get('details', {}):
            raise ProviderError('missing_fixture_detail')
        return self.data['details'][token]
