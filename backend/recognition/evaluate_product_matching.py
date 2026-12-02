"""Score saved real-image retrieval runs; no network calls and no invented ground truth.

Input: [{"id":"photo-piece", "relevantIds":["catalog-id"],
         "matches":[{"id":"catalog-id","score":0.8}]}]
An empty relevantIds explicitly labels a no-good-catalog-match query.
Use separate tuning and held-out sets; scores are not accuracy probabilities.
"""
import argparse
import json
import math
from pathlib import Path


def evaluate(samples, threshold):
    if not samples or not math.isfinite(threshold) or not 0 <= threshold <= 1:
        raise ValueError('provide labeled queries and a threshold between 0 and 1')
    seen, positive, hits1, hits5, negative, false_accept = set(), 0, 0, 0, 0, 0
    for sample in samples:
        sid = sample['id']
        if sid in seen or not sid:
            raise ValueError('query IDs must be unique')
        seen.add(sid)
        relevant = set(sample['relevantIds'])
        scores = {}
        for match in sample['matches']:
            value = match['score']
            if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or not 0 <= value <= 1:
                raise ValueError('scores must be finite ranking signals between 0 and 1')
            if value >= threshold:
                scores[match['id']] = max(value, scores.get(match['id'], 0))
        ranked = sorted(scores, key=lambda key: (-scores[key], key))[:5]
        if relevant:
            positive += 1
            hits1 += bool(ranked and ranked[0] in relevant)
            hits5 += bool(relevant.intersection(ranked))
        else:
            negative += 1
            false_accept += bool(ranked)
    return {'queries': len(samples), 'threshold': threshold, 'matchableQueries': positive,
            'top1HitRate': hits1 / positive if positive else None,
            'top5HitRate': hits5 / positive if positive else None,
            'noMatchQueries': negative, 'falseAcceptRate': false_accept / negative if negative else None}

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('results', type=Path)
    parser.add_argument('--threshold', required=True, type=float)
    args = parser.parse_args()
    print(json.dumps(evaluate(json.loads(args.results.read_text()), args.threshold), indent=2))
