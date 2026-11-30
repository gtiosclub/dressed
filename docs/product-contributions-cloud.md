# Reviewed uploads: cloud rollout and verification

The contribution branch implements Firebase-backed product submissions, profile-photo upload, a private reviewer dashboard and an opt-in product-detail community gallery. These are reviewable code changes; production resources, reviewer claims and the phone's API endpoint have not been changed by this implementation. The existing local Python service remains a development/reference implementation.

## Boundaries

- Native profile photos: PhotosPicker → circular crop → sanitized 512px JPEG → owner-scoped Storage version → transactional `users/{uid}.avatarPath`. Identity edits preserve the latest photo pointer. Other members can read only the active photo; retired files cannot be read after pointer removal. Failed profile writes retain uploads for safe retry.
- Native product submission: authenticated HTTPS API → Firestore submission + private Storage evidence → reviewer decision. Retries have stable request IDs; revisions have fresh request IDs and optimistic revision checks.
- Public products: an accepted record plus a human-approved transparent cover. No raw evidence-photo fallback. Revocation suppresses the record even if an older version exists in the bundled catalog.
- Community gallery: independent contributor consent and reviewer approval; self-reported “Owned by” or “Shared by,” never a verified purchase claim. Signed-in readers can view approved gallery images, owners can remove theirs, and members can report images for reviewer action.
- Verification: manual source review with source URL, title and variant notes; a pasted URL alone earns no badge. Evidence expires after 30 days. Automatic retailer extraction and semantic visual embeddings are not required for this slice; users have manual details and reviewers can supply an already-made cutout.
- Points: backend transaction, at most one useful reward per person/product. Neither the profile nor client requests can modify the total. Profile displays a noninteractive star and the returned number, or a dash when unavailable.

The native app talks to the new HTTPS API only when `CONTRIBUTION_API_BASE_URL` is configured. Until then it preserves local drafts honestly. The curated catalog is overlaid with the hosted catalog rather than replaced; remote revocations take precedence.

## Operator setup before production rollout

Use the existing `out-fitted` project, not a new project. Confirm the live budget and current spend in Billing before rollout. The last inspected configuration was a $20/month alerts-only budget, with $10/$18/$20 alerts; it is not a hard cap. No unattended spend-monitoring task or automatic billing shutdown has been installed.

1. Provision Cloud Storage in the Firebase console if absent. The current client configuration names `out-fitted.firebasestorage.app`. Choose its location deliberately; deploy the reviewed Storage/Firestore rules before testing uploads with real accounts. Do not open blanket public writes or switch rules to test mode.
2. Install the checked-in dependencies with `npm ci` at the repository root and `npm ci --prefix backend/functions`. Use a supported Node version from the functions package.
3. Create a dedicated Hosting site for the review dashboard, keeping the existing app site untouched. The checked-in Hosting target `catalog-review` maps to `out-fitted-review`; verify that site name is available and belongs to this project before creating it. If it is unavailable, pick a new site and update the target mapping.
4. Deploy only the contribution functions, their indexes/rules and the dedicated dashboard target. Do not deploy the unrelated outfit-prefetch function: it can invoke paid image generation and is outside this feature.
5. Import the reviewed bundled catalog with the script below before switching the iOS catalog to the API. This keeps existing product IDs matchable and copies approved cutouts into hosted media. The script does not crawl retailers, invent verification or overwrite existing community edits/revocations.
6. Grant a designated reviewer's existing Firebase Auth UID the `catalogReviewer` custom claim. The dashboard uses normal Firebase email/password sign-in and server enforcement. A reviewer cannot approve their own submission; use separate submitter/reviewer development accounts for acceptance tests.
7. Set `CONTRIBUTION_API_BASE_URL` to `https://out-fitted-review.web.app/api` in the intended iOS build configuration (adjust if a different site was chosen), then build/install the app. The Hosting `/api` prefix is intentional.

Commands below are rollout instructions, not actions already performed:

```sh
# Inspect first; create only the new review site after confirming its name/target.
npx firebase hosting:sites:list --project out-fitted
npx firebase hosting:sites:create out-fitted-review --project out-fitted

npx firebase deploy --project out-fitted \
  --only functions:contributionApi,functions:cleanupAbandonedContributionUploads,firestore:rules,firestore:indexes,storage,hosting:catalog-review

# Uses Application Default Credentials kept outside the repository.
# Dry run first; --apply performs writes. Existing product IDs are skipped.
node backend/functions/seed-reviewed-catalog.mjs \
  --project out-fitted --bucket out-fitted.firebasestorage.app \
  --pack dressed/Resources/CatalogPack.bundle
# Repeat with --apply after reviewing the dry-run output.

node backend/functions/manage-reviewer.mjs --project out-fitted --uid REVIEWER_UID --grant
# Repeat with --apply after verifying the UID. Use --revoke to remove the claim.
```

Sign in again after changing custom claims. The admin web config contains only the existing public Firebase client API key, not a private server credential. Check its API/application restrictions allow the intended web Auth flow. Tokens stay in memory, not URLs or browser local storage. The production Hosting config excludes the fixture server.

## Data and review workflow

Canonical records live in `contributionProducts`; owner submission histories in `contributionSubmissions`; upload metadata in `contributionUploads`; identity locks and rewards/totals in dedicated server-only collections. Approved community photos and reports have separate records. Direct mobile SDK reads/writes to these collections are denied; authenticated server endpoints enforce ownership and reviewer claims.

Use the dashboard queue to compare evidence and proposed matches. Accepting a new product creates an awaiting-cover record. Upload a transparent PNG, inspect it, and explicitly approve the clean cover before publication. Changes Requested returns the submission to the owner for a new revision. Reject records a reason. Product evidence verification, gallery approval and cutout approval are separate actions. A stale revision fails and asks the reviewer to refresh.

The backend bounds uploads, per-user daily intake, query sizes and function instances. A scheduled job removes abandoned unreferenced evidence after seven days. Pending/accepted evidence is retained. Profile uploads left by interrupted/ambiguous saves require a separate retention policy before broad public launch; never blindly delete a potentially committed image.

## Verification and rollout checks

- Local emulator tests cover unauthenticated/unauthorized access, immutable profile files, current profile pointer, image size/type, raw evidence privacy, duplicate/retry behavior, revision conflicts, points, image publication gates and community-photo moderation.
- Native unit tests cover crop output, profile-save recovery, profile metadata preservation, revision IDs/consent, safe API media origins and gallery races/errors. These do not prove physical-device upload behavior.
- Admin Playwright walkthroughs use an explicit loopback fixture server at widths 375, 768 and 1440. Fixture sign-in and publication are not Firebase acceptance evidence.
- Before public intake, test real sign-in with two designated development users: upload, relaunch, reviewer decision, requested change, clean cover, profile replacement/removal, gallery removal/report and cross-owner denial. Use synthetic images, not real-user data.
- Record current dollar spend and usage before/after cloud rollout and at meaningful development milestones; stop and investigate unexpected changes. Instance/upload limits reduce exposure but do not make the $20 alert a guaranteed cap.

The Cloud Storage bucket, dedicated Hosting site, reviewer UID and real-account acceptance results must be confirmed during rollout. No private credentials belong in client code or this document.

## Recorded local verification — November 30

- Native focused tests: 29 passed across profile crop/save, profile metadata, contribution payload/revision and community-gallery models. This is simulator-hosted unit testing, not native UI or real-account upload acceptance.
- Cloud API: 17 integration tests passed against local Firestore/Storage emulators. Full security rules: 25 passed. Two stale baseline assertions were aligned with existing owner-deletion rules; no post/comment deletion policy was changed.
- Admin Playwright fixture walkthrough: 375×812, 768×1024 and 1440×1000, no horizontal overflow. Covered accept/cover publication, requested changes, rejection, consent restrictions, self-review, evidence verification, unpublish, photo reporting/revocation, 403/409/empty states and sign-out. Final normal console had no errors or warnings.
- Reviewed catalog seed dry run: 214 valid records/cutouts; no cloud writes.
- SwiftLint is unavailable. No live Firebase authentication, cloud upload or production publication is claimed by these local checks.
