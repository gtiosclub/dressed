"""Compare a hybrid ranking without adding incomparable provider similarity scores.

Each provider file uses evaluate_product_matching.py's query format. Thresholds
are provider-specific and must be calibrated on a separate tuning set. Only
products passing their provider's threshold can enter reciprocal-rank fusion.
"""
import argparse
import json
import math
from pathlib import Path
from evaluate_product_matching import evaluate


def fuse(runs, thresholds, k=60):
    if not runs or len(runs) != len(thresholds) or k <= 0:
        raise ValueError('one calibrated threshold per provider is required')
    by_provider = []
    for run, threshold in zip(runs, thresholds):
        evaluate(run, threshold)  # validates scores, unique IDs and threshold
        by_provider.append({row['id']: row for row in run})
    keys = set(by_provider[0])
    if any(set(run) != keys for run in by_provider):
        raise ValueError('all providers must evaluate exactly the same queries')
    output = []
    for query in sorted(keys):
        relevant = set(by_provider[0][query]['relevantIds'])
        scores = {}
        for provider, threshold in zip(by_provider, thresholds):
            row = provider[query]
            if set(row['relevantIds']) != relevant:
                raise ValueError('providers must use identical ground truth')
            best = {}
            for match in row['matches']:
                if match['score'] >= threshold:
                    best[match['id']] = max(best.get(match['id'], 0), match['score'])
            for rank, pid in enumerate(sorted(best, key=lambda pid: (-best[pid], pid)), 1):
                scores[pid] = scores.get(pid, 0) + 1 / (k + rank)
        output.append({'id': query, 'relevantIds': sorted(relevant),
                       'matches': [{'id': pid, 'score': score / (len(runs) / (k + 1))}
                                   for pid, score in sorted(scores.items(), key=lambda item: (-item[1], item[0]))[:5]]})
    return output

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run', type=Path, action='append', required=True)
    parser.add_argument('--threshold', type=float, action='append', required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    rows = fuse([json.loads(path.read_text()) for path in args.run], args.threshold)
    args.output.write_text(json.dumps(rows, indent=2))
    print(json.dumps(evaluate(rows, 0), indent=2))
