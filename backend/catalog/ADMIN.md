# Import studio

The repository-owned web admin reviews the durable SQLite import queue. It is a
separate server process from acquisition and the native app. It does **not** read
or write Firestore, generate cutouts, or call OpenAI. Approval creates an active
**local** catalog record and the existing pending index handoff; it does not mean
that an image is cut out, indexed, published, or available in the iOS app.

## Start locally

From the repository root, generate a private operator token mapping in your shell:

```sh
export DRESSED_ADMIN_OPERATORS="$(python3 -c 'import json,secrets; print(json.dumps({secrets.token_urlsafe(36):"neal"}))')"
export DRESSED_IMPORT_MODE=fixture
export DRESSED_IMPORT_DB=/private/tmp/dressed-admin-fixture.sqlite
python3 backend/catalog/admin_api.py
```

Open http://127.0.0.1:8769. Enter the token (the mapping's key) to unlock the page.
Retrieve it privately from your shell; do not commit it or share screenshots of it.
The UI keeps it in memory only, never localStorage or a URL. Reloading or locking
clears it. Use a unique token/name per operator; rotate credentials by replacing
the mapping and restarting the server. Public submission tokens and normal
Firebase user tokens do not confer admin access. An empty/short mapping fails
startup. This is operator bearer authentication, not Firebase sign-in or SSO.

Populate the same fixture database using the existing import CLI:

```sh
python3 backend/catalog/import_cli.py --db /private/tmp/dressed-admin-fixture.sqlite \
  poll --config backend/catalog/fixtures/import-config.json \
  --replay backend/catalog/fixtures/shopping-replay.json
```

For existing real evidence, set mode to `live` and the database path to the live
imports database. **Back it up first**, or use SQLite's backup API to make a review
copy. The mode is checked against the database and cannot be switched in place.
Opening the admin never starts acquisition or spends provider credits.

## Review flow

- Search titles/retailer URLs, filter status, and page through 24 candidates.
- Open the source, select an image to inspect, edit title/retailer, and choose a
  category. Both source verification and image-use approval are required.
- Approve locally or remove from the local catalog. Both actions atomically record
  the operator identity and details. A revision mismatch returns 409; refresh and
  review again. Review events are retained in `admin_events`.
- Submit a new link with explicit shared-queue confirmation. Intake retains the
  existing per-owner request IDs, quotas, and URL normalization.
- Inspect the latest 100 submissions and retry a failed job. Retry preserves its
  original owner and is operator-audited. It queues work; it does not execute it.
- Cutouts, AI review and Firestore publication are explicitly unavailable in this
  first slice. Never approve a source merely because its metadata is complete.

## Single-host deployment

The included WSGI app runs with Gunicorn in a non-root container. From the repo:

```sh
# Set DRESSED_ADMIN_OPERATORS securely in the deployment environment first.
docker compose -f backend/catalog/compose.admin.yml up --build -d
```

The service binds the host's loopback address only. Place it behind a TLS reverse
proxy or a private-network tunnel, add proxy rate/concurrency limits, and restrict
access to operators. Do not publish port 8769 directly to the internet. `/healthz`
is a data-free liveness endpoint; API endpoints require a bearer credential.
No CORS or cookie authentication is enabled. Assets expose only the application
shell. Responses disable caching and framing; client-rendered evidence uses text
nodes rather than HTML.

The named volume retains SQLite across restarts. Keep one host and one shared
volume for the admin and acquisition workers; independent database copies cannot
coordinate leases or quotas. Back up with SQLite's backup API and test restore.
Only the admin is started by this Compose file. Configure and run acquisition
separately using [IMPORTS.md](IMPORTS.md); use a process supervisor for the existing
worker/scheduler. Live acquisition requires reviewed hosts and its own provider
key. No cloud credentials or local data are copied into the container image.
The cutout pipeline currently requires a **Mac worker**, not this Linux container.
No hosting account, domain, TLS proxy or unattended paid worker is provisioned here.

## Firestore and cutout integration boundary

Current main has a separate [studio cutout pipeline](cutouts/README.md) and
`cutouts/publish_firestore.py`. That script now upserts catalog records only and leaves all posts untouched;
it is intentionally **not** invoked by this admin. Normal app catalog reads use
Firestore; this admin still reviews the separate import staging queue.
A follow-up should add versioned original/mask/cutout assets, quality results,
bounded OpenAI review jobs, and a separately authorized publication operation with
a dry-run diff and receipt. Keep catalog approval, cutout readiness and cloud
publication as independent states. Reuse the existing cutout quality checks; do
not interpret a local metadata approval as a studio-cutout quality verdict.

## Verification

```sh
python3 -m unittest discover -s backend/catalog -p 'test_*.py'
python3 -m unittest discover -s backend/links -p 'test_*.py'
node --check backend/catalog/admin/admin.js
```

Admin tests cover denial of ordinary/absent credentials, required attestations,
image selection validation, revision conflicts, audit records, owner-preserving
retries, pagination, and unsafe request shapes. Browser QA must use a disposable
copy or synthetic records, never approve real image rights as a test.

### Implementation verification, November 30, 2026

- 113 catalog tests and 18 link-reader tests passed. Older helpers emit non-failing
  Python resource warnings.
- Isolated Playwright MCP exercised token login, candidate search, image selection,
  synthetic approval/audit history, removal, failed-submission retry and link intake.
  Checks at 375, 768 and 1440 px reported no horizontal overflow.
- A product-switch race was reproduced: old controls remained usable during the
  detail fetch. The form now clears immediately and the approval flow was rerun.
- Retailer image loading was observed; unavailable/slow images get a bounded loading
  state and fallback. Synthetic image-host failures are expected during fixture QA.
- Gunicorn returned 200 for health/authenticated overview and 401 for missing auth.
  Compose configuration validates. Docker image execution was not tested because
  the Docker daemon is unavailable. No hosted deployment or cloud write was made.
- All browser mutations used a disposable database copy and synthetic test records;
  the original 100 review candidates were not approved or removed.

## Minimal admin interface (December 1)

The web interface follows the native app's white background, neutral image tiles,
rounded search and segmented controls, and `#9D83EB` / `#A98BFF` accents. Small
accent text uses a darker purple for legibility. Review is the default view;
provider usage and scheduler details live in Activity. Evidence and review
history are collapsed until requested. At widths up to 700 px, opening a product
switches to a focused detail view with a Back to products control.

### Why scheduled searches do not immediately repeat

- `poll_queries` hashes the exact query, US/English context and optional retailer
  ID into a persistent schedule key. Duplicate specs within a tick run once.
- SQLite atomically reserves the next due time **before** the provider call.
  Polling or restarting before that time does not call the provider again. The
  PacSun/Hollister preset uses a weekly interval; the synthetic fixture is daily.
- Products converge on a normalized merchant URL. Tracking parameters are removed,
  variant parameters are preserved, and repeat discoveries reuse the existing
  candidate. Approved or removed candidates are not silently reset by discovery.
- Each search/detail attempt reserves the shared monthly budget first. Per-tick
  and detail limits also bound spending. All workers must share the same database.

The hosted worker prioritizes never-run queries, then the oldest due query. It
records new/known counts per run, caches detail responses for seven days, and
backs off empty searches up to four weeks. A daily Firestore URL sync avoids
requeuing known catalog items. Novelty is measured, not guaranteed.

### Verification

Playwright MCP exercised synthetic login, product selection, image preview,
approval/history, status filters, pagination, empty search, submission retry,
link intake, Activity, mobile return navigation and locking. All three views
were checked at 375, 768 and 1440 px without horizontal overflow. Product images
were fulfilled from a bundled test asset; an unavailable source image was also
observed. The 115 catalog tests pass, including scheduler restart/budget and
operator authorization tests; JavaScript syntax checks pass. The test server
used a disposable fixture database and the existing non-secret unit-test token.
No live provider calls, review decisions or Firestore writes were made.


## Hosted Google review (December 1 update)

The live admin is https://dressed-admin.35-231-117-159.sslip.io. The current hosted
implementation supersedes the earlier local-only verification notes above.
See [deployment setup and limits](deploy/README.md) for the account, worker,
publisher, Gemini authentication, and budget configuration.

The interface uses the actual app icon and web mappings of native design tokens.
Approved pieces show cutout review first; source photos and editable details are
collapsed. Gemini compares the original with the cutout on white and dark
backgrounds. Its structured findings are advisory and never change metadata or
publish automatically. Errors and incomplete responses fail closed. Explicit
operator approval remains mandatory. No OpenAI key or SDK is used.

132 catalog tests pass, including durable Gemini attempt limits, malformed
responses, conflicting visual flags, review caching and publication gates.
Playwright exercised synthetic account login, cutout review, explicit publication,
expanded details, all tabs and logout at 375/768/1440. The live HTTPS login and
app icon were checked at those widths; unauthenticated overview returns 401.
Authenticated browser mutations used synthetic fixtures, not production records.

Live Gemini activation is pending the OAuth-scope approval recorded in the deploy
runbook. The real CPU cutout test passed; a real model review has not yet passed.
