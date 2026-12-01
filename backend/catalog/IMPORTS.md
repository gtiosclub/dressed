# Shared product import system

User-confirmed links and scheduled SerpApi discoveries now enter one durable SQLite pipeline. It runs locally, exposes authenticated submission/status/search endpoints, and preserves review before catalog publication. It does not write to live Firestore, change the app's Wishlist, or claim image matching is implemented.

## What is implemented

- Owner-scoped submissions with explicit shared-catalog confirmation, stable request IDs, daily intake limits, and conflict detection.
- Persistent processing leases, failed status, owner-authorized retries, and restart recovery.
- Exact normalized-URL deduplication across intake sources. Known tracking parameters are removed; variant parameters remain. Cross-retailer identity merging is not attempted.
- Source evidence and sanitized provider response archives in the database, including unresolved shopping results.
- Supported-host page fetching with public DNS checks, a pinned connection address, original-host TLS verification, redirect revalidation, response limits, and deadlines. No browser automation, proxy rotation, or blocked-source bypass.
- SerpApi scheduling with persisted due times, pre-request monthly attempt reservation shared by workers, and bounded detail/result counts. Failures consume our attempt budget conservatively.
- Operator review requiring category, retailer, title, verified destination, and approved selected image. A user cannot promote through the HTTP API. Newly observed evidence does not overwrite an approved record.
- Search across all approved local catalog records, category filtering and bounded offset pages. This is a small-catalog scan, not a scalable search index or a snapshot-stable cursor.
- Atomic pending upsert/delete handoff records for a future image index. These remain `pending`; there is no embedding consumer or match-ready claim.
- Isolated fixture/live databases. Switching mode against an existing database is rejected.

## Start the complete offline system

From the repository root, supply a local development token through your environment. It must be at least 32 characters. Never commit it. Fixture mode has one synthetic authenticated owner; it is not real Firebase sign-in.

```sh
export DRESSED_IMPORT_DEV_TOKEN="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
python3 backend/catalog/import_cli.py serve \
  --config backend/catalog/fixtures/import-config.json \
  --html-fixture backend/catalog/fixtures/product-page.html \
  --replay backend/catalog/fixtures/shopping-replay.json
```

The server binds only `127.0.0.1:8768`. Its worker checks every five seconds, processes up to ten queued links per pass, and executes only due discovery queries. The fixture schedule runs daily; restarting does not force another run. All fixture URLs/images are synthetic and unusable as real retail destinations.

Submit a confirmed link:

```sh
curl --fail-with-body http://127.0.0.1:8768/v1/product-submissions \
  -H "Authorization: Bearer $DRESSED_IMPORT_DEV_TOKEN" \
  -H 'Content-Type: application/json' \
  --data '{"url":"https://shop.example/jeans","clientRequestId":"local-demo-1","confirmSharedCatalog":true}'
```

Use the returned `id` with `GET /v1/product-submissions/{id}` and the same Authorization header. The response moves from `queued` through `processing` to `needs_review`, or `failed`. This endpoint does not accept a caller-provided owner. Reusing a request ID for another URL returns 409. `POST /v1/product-submissions/{id}/retry` with `{}` retries a failed owned submission. Cross-account reads/retries return 404, and unauthenticated requests return 401.

Review from the operator CLI:

```sh
python3 backend/catalog/import_cli.py candidates
python3 backend/catalog/import_cli.py approve <candidate-id> \
  --title 'Fixture jeans' --retailer 'Fixture store' --category pants \
  --image-url https://images.example/jeans.jpg \
  --source-verified --image-use-approved
python3 backend/catalog/import_cli.py search --query jeans
python3 backend/catalog/import_cli.py index-jobs
```

The approval flags are operator attestations, not automated verification. In fixture mode they describe synthetic test evidence only. Never approve real source/image use without actually checking it. Only the selected approved image is projected into the catalog. Approval does not validate the truth of every extracted offer; unknown or ambiguous prices/variants retain their source state.

The authenticated search route is `GET /v1/products?q=jeans&category=pants&offset=0&limit=20`. It returns catalog envelopes with nested `RetailProduct` data, `total`, and `nextOffset`. There is intentionally no public promotion endpoint. `remove <candidate-id>` hides a listing and queues an index deletion. `export /private/tmp/reviewed-catalog.json` exports active envelopes for review, without uploading them. The earlier fixed-80-record seed uploader is not this pipeline's publisher.

## Separate worker commands

### Reprocess and enrich saved searches

Replay existing responses without new network requests:

```sh
python3 backend/catalog/import_cli.py --mode live reprocess \
  --config backend/catalog/config/pacsun-hollister.json \
  --output backend/catalog/local-data/replay-report.json
python3 backend/catalog/import_cli.py --mode live quality \
  --output backend/catalog/local-data/quality-report.json
```

`--mode live` selects the real-data database; reprocessing remains offline unless
`--max-new-details` is explicitly positive. For a bounded enrichment run, append
`--max-new-details 12 --details-per-query 4`. It reuses all cached detail responses,
never repeats search calls, and buys missing details only for configured target
source labels. Final merchant-host checks still decide which offers enter staging.
The per-query limit counts new calls, not cache hits. All new attempts reserve
the existing monthly budget before contacting SerpApi. Failed requests consume
the conservative attempt budget; successful responses are cached for later replay.

`searchSourceNames` in the retailer preset prioritizes detail spending. A search
label is not proof of retailer identity. Offline replay also inspects already
cached off-label details because they may contain a valid target-retailer offer.
The preset now avoids spending on unrelated first results just because they
ranked highly for a query containing a retailer name.

The quality report counts missing fields and retailer coverage. Title-based
category suggestions are labeled `title_keywords` and do not mutate the source
category. Descriptions under `about_the_product.description` and explicit numeric
offer amounts are retained. Currency stays unknown unless explicitly provided;
an installment quote does not become the full item price. Replaying preserves
observation times, does not duplicate identical evidence, and does not overwrite
newer quotes or reviewed listings with older responses. Missing metadata can be
filled from compatible evidence without discarding richer fields.

User links whose normalized URL is already staged reuse that candidate without
another page fetch. This preserves the submission's separate owner/status record
and shared-catalog confirmation. New unsupported URLs still need a supported
acquisition source or manual review; the existing private Wishlist is unaffected.

These are useful for an external process supervisor or one-shot diagnostics:

```sh
python3 backend/catalog/import_cli.py work \
  --config backend/catalog/fixtures/import-config.json \
  --html-fixture backend/catalog/fixtures/product-page.html
python3 backend/catalog/import_cli.py poll \
  --config backend/catalog/fixtures/import-config.json \
  --replay backend/catalog/fixtures/shopping-replay.json
```

`poll --watch` checks every 60 seconds. Due times and request usage live in SQLite, not process memory. A run reserves its next interval before calling the provider; interruption may delay that query until the next interval but will not immediately repeat paid requests. Requests that cannot fit the budget record a failure. Failed queries are not retried in a tight loop. The monthly counter uses UTC calendar months; it is an application cap, not SerpApi's subscription renewal calendar.

## Configure live acquisition

1. Copy `import-config.example.json` into ignored `backend/catalog/local-data/` and choose real queries, an explicit small monthly request cap, and reviewed source hosts. The example uses a conservative 100 attempts/month, not the roadmap's unapproved 2,400-call example.
2. Put `SERPAPI_API_KEY` in the process environment, or save it to ignored `backend/catalog/local-data/serpapi.key` with owner-only permissions (`0600`). The environment takes precedence. The loader refuses symlinks, other-owner files, empty/malformed files, and group/world-readable files. The key is never stored in the checked-in config or returned to clients.
3. Add exact supported retailer/redirect hosts to `allowedHosts` after source review. An empty list fails closed for live link processing. Image fetching is not implemented; images are retained as references.
4. Run a single bounded discovery tick first:

```sh
python3 backend/catalog/import_cli.py --mode live poll \
  --config backend/catalog/local-data/import-config.json
```

5. Inspect candidates, response evidence, unresolved results, and source correctness before approving any listing. Missing merchant destinations are archived but not promoted. No automatic Google redirect resolution is added in this pipeline; unresolved offers require follow-up review/acquisition.
6. For Firebase-authenticated HTTP intake, create a backend environment and install `requirements-imports.txt`. Configure Application Default Credentials outside the repo and provide the intended Firebase project explicitly. The server uses Admin SDK ID-token verification with revocation checking and derives the owner from `uid`; it never trusts a body field.

```sh
python3 -m venv backend/catalog/local-data/venv
backend/catalog/local-data/venv/bin/pip install -r backend/catalog/requirements-imports.txt
backend/catalog/local-data/venv/bin/python backend/catalog/import_cli.py --mode live serve \
  --firebase-project <development-project-id> \
  --config backend/catalog/local-data/import-config.json
```

The combined live service requires both Firebase configuration and a SerpApi key. To operate only one adapter, use separate `work` / `poll` commands and start `serve` without `--config`. The authentication integration follows [Firebase's server-side ID-token verification guidance](https://firebase.google.com/docs/auth/admin/verify-id-tokens). Real credentials and revocation checks have not been exercised by fixture tests.

## Storage and operational limits

### PacSun and Hollister discovery preset

`config/pacsun-hollister.json` configures six US/English shopping queries covering
PacSun jeans/graphic tees/hoodies and Hollister jeans/cardigans/jackets. Each tick
allows at most 18 provider attempts, including details; the durable shared monthly
limit is 100. Each query is due weekly, and one-shot `poll` exits after its bounded
tick. `--watch` must be running for future due queries to execute.

```sh
python3 backend/catalog/import_cli.py --mode live poll \
  --config backend/catalog/config/pacsun-hollister.json
```

Retailer-specific query objects contain `query` and `retailerId`; the configuration
maps each retailer to exact `merchantHosts`. Staging checks the actual offer URL
host, not the merchant display label. Off-target offers are counted in
`excludedMerchantOffers` and retained only in raw response evidence. Unknown
merchant redirects remain unresolved. Existing string queries remain supported
for broad discovery. The preset's `allowedHosts` stays empty: retailer discovery
via SerpApi does not enable direct page fetching or authorize image indexing.

PacSun/Hollister are the user-selected first sources. Nike and Urban Outfitters
are next feed-access candidates, with no accounts/applications or feeds activated.
See [retailer research](../../reports/Dressed%20retailer%20and%20brand%20priorities.md).

Default data is ignored under `backend/catalog/local-data/{fixture,live}-imports.sqlite`. It includes submitted URLs, private owner IDs, source evidence, review states, responses, schedules, and usage. Restrict host filesystem access and define backup/retention before deployment. Keep API and workers on the same durable volume; separate database copies do not share quotas or scheduling state. Resetting the database resets its cap.

The built-in HTTP server is loopback development infrastructure. Public hosting requires TLS, a production HTTP server/proxy, authenticated deployment identity, request/concurrency limits, monitored durable storage, and a measured retention policy. This change does not provision hosting or modify cloud access rules. No existing private wishlist entries are imported automatically.

Outstanding integration: native contribution confirmation/status UI; live Firebase token verification; hosted deployment; publication into the app's existing Firestore catalog; approved retailer acquisition checks; image-index consumer; freshness refresh jobs; query-driven external expansion; production cursor/search scaling. Current iOS catalog browsing remains on its existing service. These are explicit remaining milestones, not implied completed behavior.

## Verification

```sh
python3 -m unittest discover -s backend/catalog -p 'test_*.py'
python3 -m unittest discover -s backend/links -p 'test_*.py'
```

The catalog suite includes synthetic cross-source convergence, owner isolation, explicit confirmation, idempotency conflicts, concurrent duplicate intake, restart-safe schedules/quotas, failed acquisition/retry, stale-worker leases, source/image approval, full-catalog pagination, credential redaction, blocked DNS/redirects, and actual loopback HTTP authorization. Fixture checks do not establish real retailer extraction quality, production hosting, or image matching accuracy.

### November 24 verification record

- 66 catalog tests and 18 existing link-reader tests passed locally. Existing older SQLite/HTTP tests emit resource-cleanup warnings on Python 3.14; the suites pass. CI was configured but has not run remotely.
- The combined fixture service ran on port 8768. Scheduled discovery and an authenticated HTTP contribution converged on one synthetic listing; operator approval made it searchable through the authenticated HTTP endpoint.
- The exported listing decoded through the actual Swift `RetailCatalogRecord` and round-tripped through `CatalogProduct`, preserving reviewed image metadata.
- An image-index upsert remains pending. No image index consumer or visual matching was exercised.
- Firebase Admin 7.8.0 was installed in the ignored local virtual environment. Real Firebase token verification and live SerpApi calls remain untested; no SerpApi key was configured in the execution environment.
- No native UI, production Firestore catalog, cloud rules, or deployment changed.

### PacSun/Hollister live trial, later November 24

After the user configured the local key, the six-query preset completed one live
tick: **18 provider attempts, 18 archived responses, six staged listing URLs**
(two PacSun, four Hollister). No query errors were reported. All six remain
`needs_review`; zero were approved, published to Firestore, or image-indexed.
Two Hollister jacket URLs refer to different `seq` selections of the same product
page, so six listings is not a claim of six distinct garment designs.

The run inspected ten search candidates per query and allowed at most two detail
lookups per query. It reported 48 unresolved search candidates and excluded 19
off-target merchant offers. These are different units, not additional unique
products. Saved responses retain the evidence for later resolution without
repeating the completed search calls. Merchant hostname checks do not verify
current stock, region, variant identity, or image reuse rights.

The real responses exposed `srsltid` tracking in PacSun links. A failing regression
test reproduced identity splitting; normalization now removes that field while
retaining locale/currency/variant parameters, and the regression passes. The two
new affected staging records were re-keyed with a local database backup; original
provider responses and evidence were retained. A summary is stored in ignored
`local-data/pacsun-hollister-trial-summary.json`.

The live command was one-shot and has exited. No unattended live polling process
was installed. Future runs respect persisted weekly due times and the remaining
monthly cap. Nike and Urban Outfitters remain research/feed-access candidates.

### Import reliability pass, November 24

The subsequent enrichment used **zero new shopping searches and 12 new detail
attempts**, adding 11 listing URLs for **17 total**: six PacSun and 11 Hollister.
One detail attempt returned a provider error; completed results were retained.
The local monthly attempt ledger is now 30/100. Listing counts include variants.

All 17 have titles, image references, and extracted numeric offer amounts. Sixteen
have a brand and 12 have descriptions. All 17 still lack an explicit currency and
source category. The review report suggests six tops, five pants, and six
outerwear items from title keywords; those suggestions are not approved fields.
No source page was crawled and no listing was published or image-indexed.

A real PacSun URL was submitted under a synthetic validation owner and reused its
staged record without a retailer request. This verifies the backend intake path for
an already known real URL, not native UI integration, real Firebase identity, or
extraction of a new arbitrary retailer page. A second offline replay retained 17
listings with zero requests. Raw responses and reports remain in ignored local-data.

Final checks: 81 catalog tests and 18 existing link-reader tests passed. All 17
staged products decoded and round-tripped through the actual Swift `RetailProduct`
model, retaining `requiresReview` and unverified variants. No native UI changed.

### First 100 category batch, November 24

The local live staging database now holds **100 review candidates**: 62 PacSun and
38 Hollister. Suggested coverage is 20 tops, 20 pants, 15 outerwear, 15 dresses,
10 skirts, 10 shoes, and 10 accessories. There are 96 distinct retailer page
paths: four extra URL variants came from the earlier shopping import. The new
batch skips already-seen page paths, including alternate query-string variants.
These figures are listings, not 100 verified distinct garment designs.

`import_category_batch.py` adds a bounded Google Images discovery adapter into
the existing `ImportStore.stage` pipeline. It accepts only known PacSun product
paths ending in numeric IDs and Hollister US `/shop/us/p/` product paths. A title,
original image reference, matching title-category suggestion, and direct retailer
product URL are required. Collection pages and other hosts are rejected. It uses
[SerpApi's documented image result fields](https://serpapi.com/images-results),
archives raw responses for replay, and never crawls retailer pages. This is
search-derived metadata, not a verified retailer feed.

All 100 have titles, direct product links, and image references. **83 lack a
numeric price**, 84 lack brand metadata, 88 lack descriptions, and all 100 lack
explicit currency and source-verified categories. Unknown fields stay unknown;
category suggestions do not become source facts. Image references have not been
downloaded, approved for reuse, or indexed for matching. All 100 remain
`needs_review`; the approved catalog and index queue are empty. Nothing was
published to Firebase or added to a user's closet.

The monthly local attempt ledger is **46/100**, including earlier imports and
failed attempts. The batch used 14 searches after a successful one-call image
probe; an earlier organic probe consumed an attempt without an archived response.
Completed image searches are reused on reruns. There is no new unattended poller.

```sh
# Offline by default; replay saved evidence without using the key or spending requests.
python3 backend/catalog/import_category_batch.py \
  --output backend/catalog/local-data/category-batch-100-replay.json

# Explicit bounded live acquisition, only while category targets have gaps.
python3 backend/catalog/import_category_batch.py --max-requests 14 \
  --output backend/catalog/local-data/category-batch-100.json
```

The live option permits at most 20 requests per invocation and retains the shared
100-attempt monthly cap. Targets and discovery terms are explicit in the module.
A rerun after reaching all targets added zero records and made zero requests.
Five focused tests cover collection/host rejection, missing images, unknown
metadata, category caps, variant deduplication, offline replay, nonpublication,
and request accounting. The full catalog suite passed before the final extra
budget test (85 tests); that additional test and all four prior adapter tests
passed together. All 18 link-reader tests also passed with local socket access.

Editable review checklist: ignored `local-data/first-100-listings.md`.
Machine-readable quality report: `local-data/category-batch-100-replay.json`.
Full review-contract export: `local-data/first-100-products.json`.
These artifacts and the SQLite database remain local and are excluded from Git.

### Price and metadata enrichment

`import_enrichment.py` enriches **existing review candidates only**. It never
adds listings, approves records, publishes, or queues image indexing. It replays
archived organic search evidence before acquiring bounded groups of product-ID
searches. Run offline by default:

```sh
python3 backend/catalog/import_enrichment.py \
  --output backend/catalog/local-data/enrichment-replay.json

# Explicit live budget; all acquisition paths share the 100/month attempt ledger.
python3 backend/catalog/import_enrichment.py --max-requests 10 \
  --output backend/catalog/local-data/enrichment-report.json
```

The adapter checks the retailer host, product path, locale and selected variant.
Hollister navigation parameters can differ, but `seq` must match. A PacSun alias
requires the same brand/product slug and an explicit matching SKU in the source
snippet. Similar titles alone cannot establish identity. Non-US Hollister prices
are rejected for US listings. Matching never rewrites the existing listing URL.

Price extraction uses product-price rich-snippet extensions, rejecting shipping,
installments and ambiguous prose. The leading current price in an explicit
current/old-price extension is retained. A range remains `lowPrice`/`highPrice`,
not an exact `amount`. A dollar symbol alone does not establish USD. Currency
requires an explicit code or an existing PacSun offer URL explicitly selecting
`glCountry=US&glCurrency=USD`. Search-result stock status remains reviewable,
not a fresh checkout guarantee. Existing numeric quotes are not refreshed or
replaced by this fill-missing-fields command.

Brand extraction requires agreement between a PacSun brand-path segment and an
explicit source-title prefix. Descriptions are conservative source snippet
excerpts, marked as such in field evidence. Search breadcrumbs can supply a
source category, and explicit SKU text can supply a retailer identifier.
Each populated field records its source URL and extraction method. Unknowns,
variant verification, image-use review and `requiresReview` are preserved.

#### Enrichment run outcome, November 24

The bounded pass changed **69 of the same 100 candidate IDs**. Coverage changed:

| Field present | Before | After |
| --- | ---: | ---: |
| Exact numeric price | 17 | 54 |
| Brand | 16 | 62 |
| Description | 12 | 32 |
| Source breadcrumb category | 0 | 60 |
| Explicit currency | 0 | 6 |
| Title / image reference | 100 | 100 |

One further listing has a price range; 45 have neither an exact amount nor a
range. Ninety-four still lack an explicit currency code. These are search-derived
quotes and excerpts, not verified current checkout data. The catalog is **not
ready for publication** merely because these fields were populated.

The shared local monthly ledger reached **100/100 attempts** (54 additional
attempts in this pass, including probes, timeouts and failed searches). No cap was
raised. Six grouped lookups initially failed; the four network failures were
retried once. A final 11-query title-search pass had limited yield. Successfully
queried product IDs are excluded from future regrouping, so updates to staging
order cannot cause duplicate paid discovery. Remaining fields require additional
source evidence, such as an approved retailer feed or verified manual input;
more search requests would not guarantee complete coverage.

The database backup is `local-data/before-enrichment.sqlite`. Final quality and
before/after counts are in `local-data/enrichment-final.json`, the editable
per-listing checklist is `local-data/enrichment-review.md`, and the new full
export is `local-data/enriched-100-products.json`. The original first-100 review
checklist and export were retained. All artifacts are ignored local files.

Verification: 96 catalog tests passed, including ten enrichment tests. A final
offline replay changed zero records and made zero requests. All 100 IDs were
retained in `needs_review`, and the approved catalog and index queue stayed empty.
No Firebase publication, retailer crawling, image download, or native UI change
occurred. Existing Python test helpers emitted non-failing resource warnings.
