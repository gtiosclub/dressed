> **Current scope — November 30:** retain custom product upload, profile-photo upload, the redesigned profile and Settings. Navigation, tab order/bar/container, Camera UI, Avatar gestures and Discovery feed UI are restored to `main`; Profile opens from Discovery. Earlier navigation experiments remain only in the preserved `codex/product-contributions` history. The narrower implementation is on `codex/profile-contributions-original-ui`.

# Product contributions branch

This branch now includes a native reviewed contribution flow, a Firebase Firestore/Storage API, profile-photo upload and a reviewer web dashboard. Cloud deployment has not been performed. The local Python implementation remains a reference/test backend. See [cloud rollout and verification](product-contributions-cloud.md) for the current architecture and operational prerequisites. Learned visual embeddings and automatic image generation are not implemented.

## User flow

My Closet → + → Contribute a Product starts a resumable, owner-scoped draft. The + opens “Missing something? Add your own clothes.” with a primary Scan or Upload action for the private closet and a separate catalog contribution action. Product Link → Contribute This Product reuses the same flow. Choose up to eight photos, a cover and ordering, label views, and review title/category with optional brand, style code, color and link. Photos upload privately when checking matches; a public preview requires explicit permission before submission. Original image metadata is removed from public derivatives.

“Is your item already here?” shows up to five candidates with reasons. A comparison offers Same Product or Different Color or Version. None Match and Not Sure are separate choices. These are reviewer suggestions, never client authorization to merge. Existing products, credit and fields are preserved; conflicting identity cannot be approved into the same product.

My Contributions shows durable submission state and awarded points. Pending contributions have zero awarded points. The backend awards one reward per person/product: new product 10, a useful confirmed match 5, useful photos/details 3, or newly checked retailer evidence 5. These awards do not stack. Repeated information, rejected submissions and retries earn nothing. No leaderboard or cash redemption exists.

Public credit is optional. Records retain immutable contributor IDs; the app resolves current profile usernames. A profile that cannot be resolved displays Community contributor. First contributions say Added by or Imported by; later contributions say Photos/details by. Private closet records and Wishlist persistence are unchanged.

## Run locally

Use a Python virtual environment and install `backend/catalog/requirements-imports.txt`. The import CLI defaults to isolated fixture mode. See `backend/catalog/IMPORTS.md` for fixture token and Firebase authentication setup.

```sh
python backend/catalog/import_cli.py serve --firebase-project YOUR_DEVELOPMENT_PROJECT
```

For real Firebase users, select `--mode live` before `serve` and use Application Default Credentials outside the repository. The loopback development-token mode is for backend tests and is not a native sign-in bypass.

The native app uses the `CONTRIBUTION_API_BASE_URL` Xcode build setting (HTTPS). Debug accepts `CONTRIBUTION_API_URL` in the launch environment, including simulator loopback at `http://127.0.0.1:8768`. No endpoint is enabled by default: the UI saves drafts and clearly reports that the service is unavailable. Phone access requires an authorized HTTPS deployment; 127.0.0.1 on a phone is not this Mac.

When configured, catalog search reads the contribution service’s reviewed catalog; it replaces, rather than silently combines with, the Firestore seed source. Populate that same local catalog via the existing import pipeline. The service is a local prototype with SQLite media blobs, not a production storage deployment. Host/process quotas, monitoring, backups and object-storage migration remain production setup work. Firebase Blaze is needed if Firebase Cloud Storage is chosen for live photo storage; the branch does not enable it.

## API and review

All routes require a verified Firebase bearer token (fixture token only in fixture mode). Owner comes from the token. No public review/points/verification mutation endpoint exists.

| Route | Purpose |
| --- | --- |
| POST /v1/contribution-photos | One base64 image with clientRequestId, maximum 2 MB decoded; returns media ID |
| GET /v1/contribution-photos/{id} | Owner-only before acceptance; authenticated catalog readers after publication |
| POST /v1/contribution-matches | Validated draft fields and owned media IDs; returns candidate reasons |
| POST /v1/contributions | Explicit publication/credit choices, matching decision and stable request ID |
| GET /v1/contributions | Own submission history and total awarded points |
| GET /v1/products | Reviewed searchable catalog, same endpoint as the imported catalog |

Limits: eight images per submission, 80 uploaded images and 20 submissions per owner per rolling day. Upload retry IDs cannot change bytes. Submission retry IDs cannot change payload. Client locks the submitted draft before sending; lost responses can safely retry the identical request.

```sh
python backend/catalog/import_cli.py contributions
python backend/catalog/import_cli.py review-contribution SUBMISSION_ID \
  --accept --reviewer REVIEWER_ID --photos-approved
# For an existing product, explicitly confirm the target after comparing evidence:
python backend/catalog/import_cli.py review-contribution SUBMISSION_ID \
  --accept --target-id PRODUCT_ID --reviewer REVIEWER_ID --photos-approved
# Reject with a reason:
python backend/catalog/import_cli.py review-contribution SUBMISSION_ID \
  --reviewer REVIEWER_ID --reason 'Wrong product or photos'
python backend/catalog/import_cli.py cleanup-photos
```

Approval requires actual image-use review. Canonical catalog publication, index outbox writes and points are one transaction. Exact normalized URLs and brand/style/color identity are rechecked inside the transaction to handle simultaneous submissions. Photos are deduplicated using normalized content hashes. Unused uploads expire after seven days when cleanup runs; pending/accepted media is retained.

A link alone never grants verification. Fetch/stage it with the existing configured supported-host worker, review the extracted candidate with the existing `approve` command, then pass `--verified-candidate CANDIDATE_ID` when approving the contribution. This also requires the operator to confirm it is the same product/variant. The backend requires approved evidence matching the submitted URL. Badge reads “Retailer link checked,” with date and source; it expires to Needs recheck after 30 days. It is not authenticity verification, price freshness, or verification of community photos.

## Matching limits

Implemented: normalized URL, brand/style code, normalized repeated-photo hashes, coarse perceptual photo hashes and name/category similarity. Results are deduplicated by product. No similarity percentage or exact-match claim is shown for appearance. Perceptual hashes help repeated/cropped-looking imagery but are not semantic clothing embeddings, and have not been validated against the planned 200-pair dataset. Reviewed merge aliases, automatic cross-retailer identity resolution, a visual embedding index and ongoing evidence rechecks remain later work. Operator review is required; no automated identity decision relies solely on visual similarity.

Photo-only products have no fabricated retailer URL. The catalog contract now permits an absent productURL; detail screens omit shopping actions when it is absent. Existing link-bearing records remain compatible.

## Verification

Run `python -m unittest discover -s backend/catalog -p 'test_*.py'`. Contribution tests cover authentication, cross-owner media access, publication consent, duplicate/conflicting retries, points, attribution, variants, invalid evidence and rejection. XCUITest class ProductContributionUITests uses explicit fixtures to exercise comparison, consent, pending points and retry UI; these are separate from real-authentication acceptance checks. A live production endpoint and real phone upload checks remain undeployed/untested until that environment is configured.

### Local verification record — November 29, 2026

- Signed simulator build passed on iPhone 17 Pro / iOS 27.
- Full catalog/backend suite: 118 tests passed, including 15 contribution/access/verification tests.
- ProductContributionTests: 3 Swift tests passed.
- ProductContributionUITests: all 5 cases passed across final runs. An initial retry test dismissed the sheet by overscrolling; it was corrected to scroll only until the saved field is visible, and the rerun passed.
- Inspected exported screenshots of side-by-side product comparison and the submitted/pending-points receipt.
- UI tests use synthetic photos and fixture service responses. Backend HTTP tests independently exercise authentication and submissions; no live Firebase contribution deployment or real-account phone upload is claimed.
- SwiftLint is not installed. Existing compiler warnings remain; no warning-free claim.

### Main synchronization

Merged main’s reviewed cutout catalog update (`ab9c7a6`). Discovery retains cutout-only product imagery and its cache; raw contribution photos remain available in submission review and matching, not the Discovery product gallery. Attribution, scoped verification and optional retailer URLs are retained. A reviewed photo-only contribution still needs an approved cutout before it can supply a Discovery tile; the contribution pipeline does not generate studio cutouts automatically.

### Contribution navigation

The latest direction removes Add product from Discovery and its empty search results. My Closet’s pieces/categories use the shared DSFloatingActionButton beside Search Your Closet; Outfits retains its existing New Outfit action. The + opens a short, scrollable medium/large sheet: “Missing something? Add your own clothes.” Scan or Upload is the primary private-closet action, while Contribute a Product is a separate secondary action with explicit public-review copy. The My Closet location is the working assumption pending any user correction. Product detail Suggest an edit remains contextual; link review retains its explicit handoff.

The profile has no contribution-history button or contribution sheet. A noninteractive Tabler star and points total sit beside the identity information, with a stacked fallback for constrained space. Points come from the authenticated service; unavailable totals show a dash rather than a false zero. Pull to refresh also reloads points. Submission history remains within the contribution flow itself.

The dashboard and separate cover-approval workflow are now implemented in `admin/` and `backend/functions/contributions.js`; production rollout remains pending. Native interaction checks remain deferred to the user’s manual testing preference. See the cloud rollout document for current verification evidence.

### Firebase billing and the local draft

The current phone build has no contribution API endpoint. Local drafts preserve unfinished input; they are not cloud submissions. The prototype currently persists contributions and media in SQLite, so enabling billing does not automatically publish or migrate that backend.

For the existing `out-fitted` Firebase project, the user can open the Firebase console, choose Upgrade → Blaze, and link a Cloud Billing account. Set a budget alert while upgrading; an alerts-only budget does not stop spending. Blaze is pay-as-you-go and is required for Cloud Storage for Firebase. Sources checked November 29, 2026: [Firebase plans](https://firebase.google.com/docs/projects/billing/firebase-pricing-plans), [Storage billing requirements](https://firebase.google.com/docs/storage/faqs-storage-changes-announced-sept-2024), [budget alerts](https://firebase.google.com/docs/projects/billing/budget-alerts).

Remaining engineering work: durable cloud persistence/media, authenticated hosted submission endpoints, reviewer permissions and publication/image gates, then the app’s HTTPS endpoint configuration. No billing, cloud deployment, or data migration was performed in this navigation pass.

## November 30 implementation expansion

- Profile editor supports photo-library selection, circular drag/pinch crop, explicit save/removal, sanitized 512px JPEG, transactional photo pointer updates and authenticated active-photo reads. Name edits preserve the latest photo pointer across devices.
- Firebase contribution API stores durable submissions, uploaded media, reviewer revisions, identity locks, points and product publication state. Client writes to canonical records and totals are denied.
- Admin dashboard has review queues, comparison, accept/request-changes/reject actions, separate approved cover upload, manual source-evidence verification, community-photo reports and revocation.
- Product details display opt-in reviewed community photos with rounded tiles and self-reported Owned by / Shared by credit. These photos never become Discovery covers automatically.
- Native submission history can reopen requested-change revisions with fresh retry IDs and retained uploaded media.
- Deployment config, Firestore indexes, explicit reviewer-role CLI and reviewed catalog seed importer are included. The importer validates all 214 current bundled cutouts in dry-run mode. No production data was seeded.

Earlier local verification records below/above refer to their dated implementation, not live cloud acceptance. Production bucket/site/reviewer setup and real-account phone upload checks remain rollout work.
