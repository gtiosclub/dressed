"""Upsert reviewed catalog records to Firestore without modifying posts or other products.

    python publish_firestore.py --project out-fitted --manifest catalog-manifest.json [--apply]

Uses the operator's gcloud login. Dry-run by default. Existing posts are left
untouched until their real authors are explicitly mapped in a separate migration.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


class Timestamp(str):
    pass


def encode(value):
    if value is None: return {'nullValue': None}
    if isinstance(value, bool): return {'booleanValue': value}
    if isinstance(value, int): return {'integerValue': str(value)}
    if isinstance(value, float): return {'doubleValue': value}
    if isinstance(value, Timestamp): return {'timestampValue': str(value)}
    if isinstance(value, str): return {'stringValue': value}
    if isinstance(value, list): return {'arrayValue': {'values': [encode(v) for v in value]}}
    if isinstance(value, dict): return {'mapValue': {'fields': {k: encode(v) for k, v in value.items()}}}
    raise ValueError(f'unsupported value {value!r}')


class Firestore:
    def __init__(self, project: str):
        self.token = subprocess.check_output(['gcloud', 'auth', 'print-access-token'], text=True).strip()
        self.root = f'projects/{project}/databases/(default)/documents'
        self.base = f'https://firestore.googleapis.com/v1/{self.root}'

    def request(self, url, body=None, method=None):
        req = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(), method=method,
                                     headers={'Authorization': 'Bearer ' + self.token, 'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=60) as response:
            return json.load(response)

    def ids(self, collection: str) -> list[str]:
        names, token = [], None
        while True:
            url = f'{self.base}/{collection}?pageSize=300&mask.fieldPaths=__name__'
            if token: url += '&pageToken=' + urllib.parse.quote(token)
            page = self.request(url)
            names += [d['name'] for d in page.get('documents', [])]
            token = page.get('nextPageToken')
            if not token: return [n.rsplit('/', 1)[1] for n in names]

    def subdocuments(self, parent: str, collection: str) -> list[str]:
        try:
            page = self.request(f'{self.base}/{parent}/{collection}?pageSize=300&mask.fieldPaths=__name__')
        except urllib.error.HTTPError as error:
            if error.code == 404: return []
            raise
        return [d['name'] for d in page.get('documents', [])]

    def group_names(self, collection_id: str, doc_id: str) -> list[str]:
        query = {'structuredQuery': {'from': [{'collectionId': collection_id, 'allDescendants': True}],
                                     'select': {'fields': [{'fieldPath': '__name__'}]}}}
        rows = self.request(f'{self.base}:runQuery', query)
        return [r['document']['name'] for r in rows if 'document' in r and r['document']['name'].endswith('/' + doc_id)]

    def commit(self, writes: list[dict]) -> list[dict]:
        receipts = []
        for start in range(0, len(writes), 400):
            receipts.append(self.request(f'{self.base}:commit', {'writes': writes[start:start + 400]}))
        return receipts


def catalog_writes(root: str, catalog: list[dict]) -> list[dict]:
    """Catalog-only writes; no implicit pruning and no demo-author side effects."""
    if not catalog or len({p['id'] for p in catalog}) != len(catalog):
        raise ValueError('manifest must contain unique catalog products')
    for product in catalog:
        pid = product['id']
        if not isinstance(pid, str) or not pid or '/' in pid or pid in ('.', '..'):
            raise ValueError('invalid catalog id')
        if not isinstance(product.get('cutoutImageURL'), str) or not product['cutoutImageURL']:
            raise ValueError('each catalog product needs a cutout reference')
    return [{'update': {'name': f"{root}/catalogProducts/{p['id']}",
                        'fields': {k: encode(v) for k, v in p.items()}}} for p in catalog]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--project', required=True)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    catalog = json.loads(args.manifest.read_text())
    # Validate before accessing credentials or the network.
    root = f'projects/{args.project}/databases/(default)/documents'
    writes = catalog_writes(root, catalog)
    plan = {'project': args.project, 'catalogWritten': len(catalog), 'catalogDeleted': 0, 'postsChanged': 0}
    print(json.dumps(plan, indent=1))
    if not args.apply:
        print('dry run; pass --apply to write')
        return
    db = Firestore(args.project)
    receipts = db.commit(writes)
    for write in writes:
        actual = db.request(f"{db.base}/{write['update']['name'].split('/documents/', 1)[1]}")
        if actual.get('fields') != write['update']['fields']:
            raise SystemExit('catalog readback mismatch')
    plan['commitTimes'] = [r.get('commitTime') for r in receipts]
    (args.manifest.parent / 'firestore-publish-receipt.json').write_text(json.dumps(plan, indent=1))
    print('applied and verified; posts untouched')


if __name__ == '__main__':
    main()
