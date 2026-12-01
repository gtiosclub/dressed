"""Append reviewed cutouts to an existing catalog pack without rebuilding the rest.

    python append.py WORK_DIR IDS.json PACK_DIR --vision-tool PATH

IDS.json is the list of product ids approved in contact-sheet review. Only those are packed (with
pack.py's rules) and added to PACK_DIR; products already there are left byte-for-byte unchanged.
"""
from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('work', type=Path)
    parser.add_argument('ids', type=Path)
    parser.add_argument('pack', type=Path)
    parser.add_argument('--vision-tool', type=Path, required=True)
    args = parser.parse_args()

    index = json.loads((args.pack / 'index.json').read_text())
    existing = {p['id'] for p in index['products']}
    wanted = set(json.loads(args.ids.read_text())) - existing
    records = {r['id']: r for r in json.loads((args.work / 'candidates.json').read_text())
               if r.get('id') in wanted}
    if missing := wanted - records.keys():
        raise SystemExit(f'not in candidates.json: {sorted(missing)}')

    with tempfile.TemporaryDirectory() as temp:
        subset, out = Path(temp) / 'work', Path(temp) / 'out' / 'pack'
        subset.mkdir()
        (subset / 'cutouts').symlink_to((args.work / 'cutouts').resolve())
        (subset / 'candidates.json').write_text(json.dumps(list(records.values())))
        subprocess.run([sys.executable, str(Path(__file__).with_name('pack.py')), str(subset), str(out),
                        '--vision-tool', str(args.vision_tool)], check=True)
        added = json.loads((out / 'index.json').read_text())
        # pack.py silently skips records that failed QC; an approved id must never go missing.
        if len(added['products']) != len(wanted):
            skipped = wanted - {p['id'] for p in added['products']}
            raise SystemExit(f'rejected by QC or curation: {sorted(skipped)}')
        if (added['model'], added['dimension']) != (index['model'], index['dimension']):
            raise SystemExit('embedding model differs from the existing pack')
        for product in added['products']:
            name = f"{product['id']}.webp"
            shutil.copyfile(out / 'cutouts' / name, args.pack / 'cutouts' / name)
        with (args.pack / 'vectors.bin').open('ab') as vectors:
            vectors.write((out / 'vectors.bin').read_bytes())
        index['products'] += added['products']
        index['colors'] += added['colors']
        (args.pack / 'index.json').write_text(json.dumps(index, ensure_ascii=False, separators=(',', ':')))
    print(f"added {len(wanted)}, total {len(index['products'])}")


if __name__ == '__main__':
    main()
