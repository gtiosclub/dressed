# Dressed product review

A static reviewer workspace for the contribution API. Queue, match comparison, review decisions, cutout approval, retailer evidence, audit history, unpublishing and community-photo reports are separate actions. The backend—not this page—must enforce reviewer claims, owner isolation, revision checks, consent and no self-review.

## Run a local fixture walkthrough

```sh
python3 admin/dev-server.py --fixtures --port 8789
```

Open `http://127.0.0.1:8789`, then choose **Open fixture workspace**. This explicit loopback-only server supplies synthetic records, generated garment images and in-memory decisions. It never calls Firebase or publishes anything. Restart it to reset records. Fixture code is excluded from Hosting deployment. Without `--fixtures`, the script serves static files but does not proxy a live API.

## Production setup (not deployed)

`config.json` contains the existing public Firebase project/API key configuration, not a secret. The current API key must allow Firebase Auth requests from the Hosting website; if it is restricted to the iOS application, configure the project's web client/API key before use. Do not loosen restrictions on an unrelated key. No service-account credentials belong in this directory.

The app signs in through Firebase Auth's password REST endpoint and keeps ID/refresh tokens only in memory. Reloading or signing out ends the browser session. The first admin queue request checks actual reviewer access; a client-side role flag never grants it. Existing users need a backend-issued `catalogReviewer` or `admin` claim. Passwords are cleared after sign-in attempts. No credentials or tokens are placed in URLs.

Merge `firebase-hosting.example.json` into the root `firebase.json` after reviewing the Hosting target. It serves `admin/` and forwards `/api/**` to `contributionApi` in `us-central1`. The function receives the original `/api/v1/...` path and must strip the `/api` prefix. Review the target/region before deployment. The example includes CSP, no-referrer and no-sniff headers, and excludes the fixture server and documentation.

Authenticated images are fetched as bytes with the Firebase bearer token and displayed through revocable blob URLs. Tokens are never sent to retailer image hosts. The UI only permits PNG cover files with transparency, at least 512 pixels per side, at most 20 megapixels and at most 4 MiB. These client checks supplement backend validation; they do not prove a mask is visually clean. A reviewer must explicitly approve the image quality.

## API contract

All routes below are relative to `/api`:

- `GET /v1/admin/contributions?state=&cursor=` → `{submissions, nextCursor}`.
- `GET /v1/admin/contributions/:id` → `{submission, matches, history, productHistory?, product?}`. Unix-second timestamps; submission/product both carry `revision`. New accepted products use `awaiting_cover` until cover approval; review decisions apply only to `pending_review` records.
- `POST /v1/admin/contributions/:id/review` → `{action, reason, targetId?, expectedRevision, approveGallery}`. Actions: `accept`, `request_changes`, `reject`. Gallery approval is disabled without contributor `shareGallery` consent. `ownershipConfirmed` is an ownership claim, not a verified purchase.
- `GET /v1/contribution-photos/:id` → authenticated image bytes.
- `POST /v1/admin/products/:id/cover` → `{image: base64PNG, approved: true, expectedRevision}`.
- `POST /v1/admin/products/:id/verification` → `{url, checked: true, evidenceTitle, variantNotes, expectedRevision}`.
- `POST /v1/admin/products/:id/unpublish` → `{reason, expectedRevision}`.
- `GET /v1/admin/community-reports` → `{reports}`.
- `GET /v1/community-photos/:id/image` → authenticated image bytes.
- `DELETE /v1/community-photos/:id` → revoke the selected photo.

Product responses include `coverURL` when an approved cover exists. Error responses use `{error:{code,message}}`, including 403 for permissions and 409 for stale revisions. The UI preserves decision notes when a mutation fails and asks for refresh after a conflict. There is no automatic retry of review mutations.

## Design and verification

See [DESIGN.md](DESIGN.md). Main breakpoints are 375px, 768px and 1440px. Keyboard focus and status/error announcements are present. No live-authentication or production-publication claim follows from fixture tests.

Sources: [Firebase Auth REST API](https://firebase.google.com/docs/reference/rest/auth), [Firebase Hosting rewrites](https://firebase.google.com/docs/hosting/full-config). Checked November 30, 2026.

### Observed fixture verification — November 30, 2026

- Playwright MCP exercised the rendered workspace at explicit 1440 × 1000, 768 × 1024 and 375 × 812 viewports. No horizontal page overflow; desktop, tablet and mobile screenshots inspected.
- Accepted a pending submission; confirmed it moved to Awaiting cover; uploaded the synthetic transparent 512px PNG; explicitly checked image approval and published the fixture cover.
- Requested changes with a reason, rejected a pending record with confirmation, verified disabled self-review controls and disabled gallery approval without contributor consent.
- Recorded scoped retailer evidence, unpublished with a reason and confirmation, and removed a reported community photo. These were fixture actions, not real retailer verification or live publication.
- Checked empty queue, signed-out screen, a simulated non-reviewer 403, and a simulated revision conflict with preserved notes. Confirmed final normal walkthrough produced no console errors/warnings. Expected HTTP errors occurred only during deliberate denied/conflict checks.
- `node --check admin/app.js`, Python fixture-server syntax and `git diff --check` passed. Backend authentication/ownership tests are separate from this fixture walkthrough.
