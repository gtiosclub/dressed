# Catalog matching

Dressed uses its existing Apple Vision / optional Core ML garment-crop pipeline, then a private Marqo FashionSigLIP worker to retrieve similar products from the active catalog. Firebase Auth protects the public callable; Cloud Run IAM protects model inference. Teammates need no API keys or local environment flags.

## Why this implementation

Google Vision Product Search was tested against `dressed-511821` on December 1, 2026. Its import operation rejected all 287 references with: “Product Search doesn't onboard new projects.” The error directs users to Vision Warehouse. No Google Product Search index was created and that provider is not enabled.

[Search for commerce's documented search API](https://docs.cloud.google.com/retail/docs/reference/rest/v2/projects.locations.catalogs.servingConfigs/search) takes a text query, while its [Similar Items model](https://docs.cloud.google.com/retail/docs/models#similar-items) uses a known context product. Neither establishes an uploaded-photo replacement for this flow. Vision Warehouse supports image search, but adds a managed corpus/index deployment. With 287 products, a fashion encoder and exact vector comparison are sufficient; a vector database is unnecessary at this size.

The selected [Marqo FashionSigLIP](https://huggingface.co/Marqo/marqo-fashionSigLIP) weights are Apache-2.0 and pinned to `c56244cc94f92419e8369fa71efdaf403b124ce8`. Only safetensors weights are loaded. No remote model Python code is executed. Model attribution and license ship in the container. This uses the open-source weights, not Marqo's paid API.

## Observed quality and limits

A diagnostic compared the same 21 original retailer photos (three per category) against all 287 catalog products, with known categories supplied:

| Retrieval model | Correct first result | Correct in first five |
| --- | ---: | ---: |
| Apple feature-print similarity | 13/21 | 17/21 |
| FashionSigLIP | 20/21 | 20/21 |

This compares embedding retrieval, not the old matcher's additional color boost. These are catalog-source images, not an independent held-out set of user outfits. The reference self-query check is 287/287; that is a plumbing check, not recognition accuracy. [Recorded comparison](../../docs/verification/catalog-matching/source-photo-comparison.json).

The initial server threshold is **0.6**, below every known-product score in this small diagnostic. It is provisional, not a calibrated probability or a validated no-match boundary. A consented held-out dataset including no-good-match photos remains necessary. Inferred category errors, partial crops, occlusion and layered garments remain limitations. No new Core ML segmentation weights are bundled; the prior experimental parser is still evaluation-only.

## Request flow

1. The phone obtains a garment crop through the existing review draft accessor, preferring an available garment mask or user outline. `RemoteCatalogMatcher` creates a proportional 1024px white-square JPEG and strips original metadata.
2. `ConfiguredProductMatcher` reads the authenticated `catalogMatchingConfiguration` callable, caching the server rollout decision for 60 seconds per account. Disabled or unreachable configuration retains the existing local matcher. No client environment setting is required.
3. `matchCatalogProducts` validates Firebase Auth, size and category, reserves a shared request allowance, then obtains a Google ID token for the private worker. It sends only the crop inline; no crop bytes are persisted or logged by application code.
4. The pinned encoder generates a 768-dimensional normalized query vector. The worker compares against the entire versioned index, applies category filtering and returns ranked IDs/scores.
5. The callable rechecks current Firestore catalog membership and cutout availability, removes duplicate/weak hits, and returns up to five suggestions. The phone rechecks membership and drops in-flight results after an account switch. An enabled matcher returning no results or an error does not manufacture local matches. “Find it yourself” remains available.

The client caches rankings for five minutes per account/crop/category, while rechecking active catalog records on every display. Results remain suggestions and require explicit review before saving. Source photo pixels are not saved as catalog items.

## Deployment and controls

- Firebase project: `out-fitted`.
- Callables: `catalogMatchingConfiguration`, `matchCatalogProducts` in `us-central1`.
- Private worker: `dressed-fashion-matcher` in `us-central1`, with 2 CPU, 4 GiB, one maximum instance, one concurrent request and one warm instance for the demo. Only the existing Firebase runtime identity is granted invocation access.
- Server parameters in `backend/functions/.env.out-fitted`: `CATALOG_MATCHING_URL`, `CATALOG_MATCHING_MIN_SCORE`, `CATALOG_MATCHING_ENABLED`, `CATALOG_MATCHING_USER_DAILY_LIMIT`, `CATALOG_MATCHING_GLOBAL_DAILY_LIMIT`. These are non-secret deployment settings; teammates do not configure them locally.
- At the user’s explicit request for the demo, both daily limits are `0` (disabled), and the app-level burst restriction is disabled. Authenticated searches still update server-only usage counters. Nonzero daily settings can restore caps; Cloud Run remains bounded to one instance and one concurrent inference request. The old 20/account/day limit caused HTTP 429 responses after a few multi-garment uploads.
- Disable `CATALOG_MATCHING_ENABLED` and redeploy the two callables to roll back to local matching. Keep the previous worker revision for rollback. No change to private closet data or catalog records is required.

The HTTP startup probe waits for `/health` after model loading; it does not mark the worker ready merely because Gunicorn opened its port. `backend/matching/configure_service.sh` reproduces the deployed settings. A minimum of one warm instance prevents ordinary idle scale-to-zero cold starts; restarts can still occur. Gunicorn uses `--timeout 0` so CPU throttling does not trigger its worker watchdog; Cloud Run’s request deadline remains enforced. This follows [Google’s Python guidance](https://docs.cloud.google.com/run/docs/tips/python).

Hosting incurs Cloud Run compute, warm-instance, build and artifact-storage costs. There is no Marqo API bill or per-query model license fee. No monthly cost is claimed without measuring traffic and cold starts.

## Refreshing catalog coverage

The worker currently ships a **287-product snapshot**. Firestore removals take effect immediately at response filtering, but additions and changed reference images require an index rebuild/redeployment. Automatic incremental indexing is not implemented. The model, revision and catalog vectors must change together.

1. Read the current active Firestore catalog into a JSON snapshot.
2. Use `export_product_search.py` to prepare proportional white-background references from explicitly reviewed local cutouts. Despite its historical name, its JPEG export is also the fashion-index input. Remote-only cutouts are reported as skipped and require reviewed local staging.
3. From `backend/matching`, run `build_index.py` against that export and authoritative snapshot. It records source hashes and the model revision in `index/index.json`; `index/vectors.npy` holds vectors. Never let bundled metadata alone decide active catalog membership.
4. Run local worker tests and the retrieval comparison, build the Docker image, and deploy a new private worker revision. The full Dockerfile downloads pinned model weights during build and runs offline during inference.

```sh
python backend/recognition/export_product_search.py \
  --catalog /path/to/current-catalog.json --pack dressed/Resources/CatalogPack.bundle \
  --output /path/to/new-export --bucket dressed-511821-product-search --product-set catalog-version
# From backend/matching, using the documented model dependencies:
python build_index.py --export /path/to/new-export --catalog /path/to/current-catalog.json --output index
MATCHING_TEST_EXPORT=/path/to/new-export python -m unittest test_server -v
```

The private `dressed-511821-product-search` bucket contains the initial reviewed reference export from the rejected Google import. It contains public catalog references only; it is not a private user-photo store and is not required for runtime fashion inference.

## Validation and future improvement

`evaluate_product_matching.py` scores saved results using top-one/top-five hit rate and false accepts on labeled no-match queries. `fuse_product_matches.py` tests reciprocal-rank fusion without mixing incompatible raw provider scores. Hybrid retrieval remains an offline experiment; no second provider is called at runtime.

Prioritize a held-out set of at least 100 consented garment queries, separating exact-product relevance from acceptable similar-item relevance. Include layers, cropped bodies, lighting changes, incorrect category hints and no-match cases. Tune thresholds on a separate split. Suggested review targets, not achieved results: ≥90% top-five hit rate on matchable queries and ≤5% false accepts on no-match queries. Measure latency on a physical phone. Additional approved views per product and better garment masks should be evaluated next.
