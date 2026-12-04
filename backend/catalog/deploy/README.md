# Hosted import admin

The server extends the existing SQLite pipeline on one persistent Google Compute
Engine VM. The VM has a dedicated identity with only `aiplatform.endpoints.predict`
and an OAuth scope tested against Compute metadata credentials. A separate
Firebase machine identity publishes only `catalogProducts` under tested Firestore
rules. The operator login is independent of Firebase app accounts.

## Deployment shape

- Project: `dressed-511821`; instance: `dressed-import-admin`, `us-east1-b`.
- E2 small, 20 GB standard persistent disk; isolated `dressed-admin` network.
- Public HTTPS: `https://dressed-admin.35-231-117-159.sslip.io`.
- Caddy terminates TLS; Gunicorn listens only on `127.0.0.1:8769`.
- SSH accepts Google's IAP range only; no project-wide Firestore IAM grant.
- Code: `/opt/dressed/catalog`; state/media: `/var/lib/dressed`; configuration:
  `/etc/dressed`. Credentials are never part of the source archive.
- `dressed-worker.timer` runs a bounded tick hourly. SQLite retains due dates,
  leases, query history, review history and monthly attempt counts across restarts.

The IP-derived domain avoids buying a domain. Its DNS depends on sslip.io. The
external IP is reserved as `dressed-admin-ip`, so restarting the VM retains the
URL. Keep the reservation attached; unused reserved addresses also incur charges.
A user-owned domain would remove the dependency on sslip.io.

## Private configuration

The server's account file contains salted scrypt password hashes, not cleartext
operator passwords. Sessions last eight hours, are revocable, and use HttpOnly,
Secure, SameSite=Strict cookies. Authenticated writes require a CSRF token and
matching Origin. Sign-in attempts have persistent rate limits. There is no public
signup or password reset flow in this first operator-only version.

Configure these in a root-owned `/etc/dressed/admin.env` (readable by the dressed
service group), without committing values:

```
DRESSED_IMPORT_MODE=live
DRESSED_IMPORT_DB=/var/lib/dressed/imports.sqlite
DRESSED_ADMIN_ACCOUNTS_FILE=/etc/dressed/admin-accounts.json
DRESSED_ADMIN_ORIGIN=https://dressed-admin.35-231-117-159.sslip.io
DRESSED_CATALOG_PROJECT=out-fitted
DRESSED_PUBLISHER_ACCOUNT_FILE=/etc/dressed/catalog-publisher.json
DRESSED_MEDIA_DIR=/var/lib/dressed/media
DRESSED_IMPORT_CONFIG=/opt/dressed/catalog/config/hosted-discovery.json
DRESSED_SERPAPI_KEY_FILE=/etc/dressed/serpapi.key
DRESSED_VERTEX_PROJECT=dressed-511821
```

Do not set `DRESSED_ADMIN_OPERATORS` on the hosted service. The old bearer-token
mode remains solely for local previews/backward-compatible tooling. The publisher
credential is a machine identity, not Neal's app account or administrator account;
its UID is restricted in `firestore.rules`. Never grant it `roles/datastore.user`.

## Search and publication behavior

Never-run queries precede previously run queries. Each tick attempts at most one
query and three provider calls, with a durable 100-attempt monthly ceiling. A
query returning no new URLs doubles its interval on successive empty runs, capped
at four weeks. Detail responses are reused for seven days. Cloud catalog URLs are
synced daily, so existing app products are counted as known rather than requeued.
No search engine can guarantee new results; the Activity view reports measured
new/known counts rather than promising novelty.

Product approval queues CPU-only `u2netp` cutout preparation with the existing
Dressed edge-finishing code. Quality metrics and flags are shown alongside a
light/dark preview. A separate explicit cutout confirmation publishes an immutable
hosted PNG and upserts the catalog record. Publication checks the current record
revision and cutout version and reads the Firestore record back. Repeating a
publication reuses the same product ID. No posts are written or reassigned.

The CPU mask is not Apple's on-device Vision embedding model. Newly hosted
products appear in catalog browsing/text search, but are not automatically added
to the app's bundled visual-matching vectors. Gemini 2.5 Flash-Lite compares the
source with the cutout rendered on light and dark backgrounds. It checks visible
product preservation, category compatibility, remaining background and people;
it cannot verify exact SKU, authenticity, licensing or availability from pixels.
Responses must satisfy the local schema; incomplete/malformed responses fail the
job. Failed jobs require an operator retry, and the same completed version is
not reviewed again. Human cutout review remains mandatory.

Vertex is enabled in `dressed-511821`. The custom `dressedGeminiReviewer` IAM role
contains only `aiplatform.endpoints.predict`. The attached service account has no
Firestore or Storage IAM permissions and no exported private key. REST calls use
the metadata server's short-lived token. Google documents the narrower first-party
prediction scope in its [API reference](https://cloud.google.com/vertex-ai/docs/reference/rpc/google.cloud.aiplatform.v1).
Only product metadata and bounded retailer/cutout images are sent, not account
credentials, closet photos or posts. Model instructions treat image/metadata text
as untrusted. Model findings never execute tools or modify catalog metadata.

## Budget and pause behavior

User authorization: **at most $25/month for this workflow**. The base estimate is
about $17/month before low-volume traffic: E2 small at $0.016752855/hour (~$12.23
at 730 h), IPv4 at $0.005/hour (~$3.65), and 20 GB standard disk (~$0.80).
Prices checked December 1 against [Google Compute pricing](https://cloud.google.com/products/compute/pricing/general-purpose)
and [network pricing](https://cloud.google.com/vpc/network-pricing). These are
estimates, not a billing guarantee or an estimate of unrelated project services.
SerpApi was verified on its existing free 250-search plan; no upgrade is performed.

The root-owned `dressed-budget.timer` samples outbound bytes every minute. It
reserves $19 ($18 infrastructure plus $1 Gemini allowance) plus a conservative $0.25/GiB, and at $23 estimated writes
a pause marker, stops services, and shuts down the VM to leave headroom. The disk
still accrues storage charges while stopped. Provider calls are independently
capped in SQLite. Gemini reserves each attempt before the network call, including
failed/uncertain calls, up to 100 per UTC month. Each call contains three images
no larger than 1024 pixels, bounded metadata and 512 output tokens. A conservative
$0.01/request allocation reserves $1; actual token usage is normally lower. No
automatic retry or higher-priced model fallback is enabled. Cloud billing is delayed and this meter cannot guarantee a
perfect hard cap. Inspect actual billing before restarting a paused instance.

## Verification and activation

132 catalog tests pass. Earlier verification passed 23 existing Firebase access
checks and ten publisher checks covering valid writes and denied ordinary-user
writes, invalid media, deletions, author impersonation and private closet access.
The approved credential/database transfer is complete. HTTPS login, secure
sessions, unauthorized access rejection and Firestore catalog reads were checked.
The hourly worker and minute-level budget guard are enabled. The first scheduled
search found two new products with three provider calls.

Playwright checked the actual HTTPS login/icon and responsive widths 375/768/1440.
Authenticated UI publication checks use a disposable synthetic publisher. These
checks do not claim a production catalog publication or native-app verification.

### Activation checkpoint

A real retailer photo produced a transparent cutout on the VM. Gemini activation
is currently blocked before inference: the metadata token endpoint returned 403
with the narrow `cloud-vertex-ai.firstparty.predict` scope. The account is enabled,
is in this project, and its sole verified IAM grant is prediction access. Changing
to Compute's documented `cloud-platform` token scope remains pending explicit
operator approval after automatic approval review rejected the change. No broader
scope was applied. Review failures block publication; no production product was
published by this smoke test.
