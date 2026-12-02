"""Build a fashion embedding index from the reviewed, versioned cutout export."""
import argparse
import json
from datetime import datetime, timezone
from pathlib import Path
import numpy as np
from PIL import Image
from encoder import MODEL, REVISION, embed, load_encoder

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--export', type=Path, required=True)
    parser.add_argument('--catalog', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    manifest = json.loads((args.export / 'manifest.json').read_text())
    catalog = {p['id']:p for p in json.loads(args.catalog.read_text()) if p['status']=='active'}
    entries = [row for row in manifest['mapping'] if row['id'] in catalog]
    model, transform = load_encoder()
    vectors = []
    for start in range(0, len(entries), 8):
        batch = entries[start:start+8]
        images = [Image.open(args.export / 'images' / (row['imageId']+'.jpg')).convert('RGB') for row in batch]
        vectors.extend(embed(model, transform, images))
        print(f'Indexed {min(start+8,len(entries))}/{len(entries)}', flush=True)
    args.output.mkdir(parents=True, exist_ok=True)
    np.save(args.output / 'vectors.npy', np.stack(vectors), allow_pickle=False)
    metadata = {'model': MODEL, 'revision': REVISION, 'indexTime': datetime.now(timezone.utc).isoformat(),
                'products': [{'id':row['id'], 'category':catalog[row['id']]['category'], 'sourceSHA256':row['sourceSHA256']} for row in entries]}
    (args.output / 'index.json').write_text(json.dumps(metadata, indent=2))
    # Self-query is a plumbing check only, never a worn-photo quality benchmark.
    matrix = np.stack(vectors)
    nearest = np.argmax(matrix @ matrix.T, axis=1)
    print(json.dumps({'products':len(entries),'dimension':int(matrix.shape[1]),'selfQueryTop1':float(np.mean(nearest==np.arange(len(entries))))}), flush=True)
