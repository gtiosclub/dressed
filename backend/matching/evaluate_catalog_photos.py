"""Compare fashion and Apple embeddings on labeled catalog-source photos.

This is a small diagnostic, not held-out outfit accuracy. Query manifest includes
id, image, category, relevantIds; images stay outside the repository.
"""
import argparse
import json
import subprocess
from pathlib import Path
import numpy as np
from PIL import Image
from encoder import load_encoder, embed, prepare

if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--queries',type=Path,required=True)
    parser.add_argument('--apple-helper',type=Path,required=True)
    parser.add_argument('--apple-pack',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    queries=json.loads(args.queries.read_text())
    apple=json.loads((args.apple_pack/'index.json').read_text())
    av=np.fromfile(args.apple_pack/'vectors.bin',dtype=np.float32).reshape(len(apple['products']),-1)
    fashion=json.loads(Path('index/index.json').read_text());fv=np.load('index/vectors.npy',allow_pickle=False)
    model,transform=load_encoder(); results={'apple':[],'fashion':[]}
    for query in queries:
        with Image.open(query['image']) as original:image=prepare(original)
        fashion_vector=embed(model,transform,[image])[0]
        apple_reply=json.loads(subprocess.check_output([str(args.apple_helper),query['image']],timeout=30))
        apple_vector=np.asarray(apple_reply['vector'],dtype=np.float32)
        for name,index,vectors,vector in [('apple',apple,av,apple_vector),('fashion',fashion,fv,fashion_vector)]:
            scores=vectors@vector
            order=[int(i) for i in np.argsort(-scores,kind='stable') if index['products'][int(i)]['category']==query['category']]
            results[name].append({'id':query['id'],'relevantIds':query['relevantIds'],
                'matches':[{'id':index['products'][i]['id'],'score':float(np.clip(scores[i],0,1))} for i in order[:50]]})
        print('Compared',query['id'],flush=True)
    args.output.mkdir(parents=True,exist_ok=True)
    summary={}
    for name,rows in results.items():
        (args.output/(name+'.json')).write_text(json.dumps(rows,indent=2))
        summary[name]={'queries':len(rows),'top1':sum(bool(row['matches']) and row['matches'][0]['id'] in row['relevantIds'] for row in rows),
                       'top5':sum(any(m['id'] in row['relevantIds'] for m in row['matches'][:5]) for row in rows)}
    (args.output/'summary.json').write_text(json.dumps(summary,indent=2))
    print(json.dumps(summary),flush=True)
