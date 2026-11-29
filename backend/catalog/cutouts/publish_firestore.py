"""Publish the reviewed cutout catalog and demo posts to Firestore, and remove named test posts.

    python publish_firestore.py --project out-fitted --manifest catalog-manifest.json \
        --demo demo_posts.json [--delete-post ID ...] [--apply]

Uses the operator's gcloud login (Firestore REST). Without --apply it only prints the plan.
- catalogProducts becomes exactly the manifest: manifest records are written (overwriting), every
  other catalog record is deleted, so no product without a studio cutout remains.
- Demo posts are written under the demo author; their pieces reference catalog products.
- Each --delete-post removes that post, its comments, and any users/*/postLikes record for it.
Writes a receipt next to the manifest.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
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


def demo_documents(demo: dict, catalog: list[dict]) -> list[dict]:
    now = datetime.now(timezone.utc).replace(microsecond=0)
    docs = []
    for post in demo['posts']:
        items = []
        for wanted in post['items']:
            matches = [p for p in catalog if p['title'].startswith(wanted)]
            if not matches:
                raise SystemExit(f"demo post {post['id']}: no catalog product titled {wanted!r}")
            product = matches[0]
            items.append({'sourceItemId': product['id'], 'name': product['title'][:80], 'category': product['category'],
                          'mediaPath': f"posts/{demo['author']}/{post['id']}/items/{product['id']}.jpg",
                          'productURL': product['productURL']})
        created = now - timedelta(days=post['daysAgo'], hours=post['daysAgo'] * 3 % 11)
        docs.append({'id': post['id'], 'schemaVersion': 1, 'authorId': demo['author'], 'caption': post['caption'],
                     'outfitSnapshot': {'name': post['outfit'], 'items': items},
                     'mediaPath': f"posts/{demo['author']}/{post['id']}/composite.jpg",
                     'createdAt': Timestamp(created.isoformat().replace('+00:00', 'Z')), 'likeCount': 0})
    return docs


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--project', required=True)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--demo', type=Path, required=True)
    parser.add_argument('--delete-post', action='append', default=[])
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    catalog = json.loads(args.manifest.read_text())
    demo = json.loads(args.demo.read_text())
    if len({p['id'] for p in catalog}) != len(catalog) or any('cutoutImageURL' not in p for p in catalog):
        raise SystemExit('manifest must have unique ids and a cutout for every product')
    db = Firestore(args.project)
    existing = set(db.ids('catalogProducts'))
    keep = {p['id'] for p in catalog}
    obsolete = sorted(existing - keep)
    posts = demo_documents(demo, catalog)

    writes = [{'update': {'name': f"{db.root}/catalogProducts/{p['id']}",
                          'fields': {k: encode(v) for k, v in p.items()}}} for p in catalog]
    writes += [{'delete': f'{db.root}/catalogProducts/{i}'} for i in obsolete]
    writes += [{'update': {'name': f"{db.root}/posts/{p['id']}", 'fields': {k: encode(v) for k, v in p.items()}}}
               for p in posts]
    removed_posts = []
    for post_id in args.delete_post:
        names = [f'{db.root}/posts/{post_id}'] + db.subdocuments(f'posts/{post_id}', 'comments') \
            + db.group_names('postLikes', post_id)
        removed_posts.append({'post': post_id, 'documents': names})
        writes += [{'delete': n} for n in names]

    plan = {'project': args.project, 'catalogWritten': len(catalog), 'catalogDeleted': len(obsolete),
            'demoPosts': [p['id'] for p in posts], 'deletedPosts': removed_posts}
    print(json.dumps(plan, indent=1))
    if not args.apply:
        print('dry run; pass --apply to write')
        return
    receipts = db.commit(writes)
    # Read back what was written.
    after = set(db.ids('catalogProducts'))
    if after != keep:
        raise SystemExit(f'catalog readback mismatch: {len(after)} records, expected {len(keep)}')
    for post in posts:
        db.request(f"{db.base}/posts/{post['id']}")
    for removed in removed_posts:
        try:
            db.request(f"{db.base}/posts/{removed['post']}")
            raise SystemExit(f"post {removed['post']} still exists")
        except urllib.error.HTTPError as error:
            if error.code != 404: raise
    plan['commitTimes'] = [r.get('commitTime') for r in receipts]
    (args.manifest.parent / 'firestore-publish-receipt.json').write_text(json.dumps(plan, indent=1))
    print('applied and verified')


if __name__ == '__main__':
    main()
