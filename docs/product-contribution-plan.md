# Product contributions: photos, credit and verification

Status: user-approved direction; initial implementation on `codex/product-contributions`. See [implementation and verification](product-contributions-implementation.md) for what is built and what remains deferred. Prepared November 29, 2026. “User-submitted project” is interpreted as a product.

## Key architecture points

- One shared product can have many contributors, photos, variants and retailer offers. Keep the private six-field ClothingItem unchanged.
- Existing RetailProduct supports photos, variants, offers and evidence. The uncommitted local import pipeline supports authenticated URL submissions, exact-URL deduplication and operator review; native integration, multi-photo community submissions and visual matching remain proposed.
- Keep three independent dimensions: publication state, evidence/verification state and search-index readiness. A successful upload is not publication or verification.
- Canonical catalog writes and verification belong to the backend. Users submit changes; they cannot overwrite another contributor’s work or grant themselves badges.

## Recommendation

Extend the existing import pipeline with a contribution record and multi-photo review. Ship exact identity checks first, then add visual similarity as a suggestion system; never automatically merge products based only on appearance or matching descriptions.

## Decision context

The desired experience is “add this product once, let the community improve it, and retain accurate credit.” A submission can begin with a link or photos. Allowing photo-only submissions is a proposed expansion of the current link-required roadmap. Launch scale, moderation owner and budget remain TBD. Marketplace selling, garment authenticity certification and private closet publication are outside this scope.

## Options and total cost

Planning assumptions: 1,000 submissions/month, three retained photos each, 10,000 initial products; USD over 12 months. Person-days mean eight hours. Estimates are not measured delivery commitments. Let B be monthly shared API/database/media/moderation cash, E embedding compute, P PostgreSQL hosting, and Q a sized managed-search quote; these are unknown until storage, traffic and retention are measured. Launch cash is the first month; labor remains separate.

| Approach | First useful slice | Launch cash; monthly cash | 12-month cash; maintenance | Decisive tradeoff |
| --- | --- | --- | --- | --- |
| Extend current pipeline: URL/identifier matching and reviewer suggestions | 12–20 days including native review, uploads, attribution and backend integration | B; B | 12B; 4–8 hours/month | Lowest migration; weak recall for photo-only duplicates |
| Same flow plus self-hosted PostgreSQL/pgvector | 18–30 days total | B+E+P; same monthly | 12(B+E+P); 8–16 hours/month | Portable vectors and relational joins; team owns hosting/backups and model evaluation |
| Same flow plus managed Qdrant | 16–26 days total | B+E+Q; same monthly | 12(B+E+Q); 4–10 hours/month | Less index operations; extra service and export/rebuild dependency |

[pgvector](https://github.com/pgvector/pgvector) supports exact/approximate nearest-neighbor search under a [permissive license](https://github.com/pgvector/pgvector/blob/master/LICENSE), with no software license fee. [Qdrant Cloud](https://qdrant.tech/pricing/) has resource-based paid pricing; its free prototype tier has 1 GB RAM/4 GB disk and [inactivity suspension/deletion](https://qdrant.tech/documentation/cloud/create-cluster/), so it is not the production cost assumption. Checked on the preparation date. Neither option supplies product identity decisions or trustworthy verification automatically.

## Technical implementation

### User flow

1. **Add product:** paste/share a retailer link or select photos.
2. **Photos:** propose 1–8 selected images per submission, including imported retailer images. Choose cover, reorder, remove and optionally label front/back/detail/tag/on-body. Keep alternate colors attached to their variant. Multiple garments require separate submissions.
3. **Details:** review name/category and optional brand, color, style code and link. Show which values came from the retailer versus the user; unknown price stays unknown.
4. **Possible existing product:** compare candidates with explanations: “Same retailer product ID,” “Same brand/style code,” or “Looks similar.” Choose “This is the same product—add my photos/details,” “Different variant,” or “None of these.” User selection is a review request, not authority to merge.
5. **Public preview:** show exactly which photos, fields and contributor credit will be visible. Wishlist and closet saves are separate, opt-in actions.
6. **Submit:** preserve the draft and display upload progress, retry per failed photo, and durable processing/review status. Confirm publication separately from submission acceptance.

### Attribution

Use “Added by [handle]” for the first accepted community contribution, “Imported by [handle]” for a user-triggered link import, and “Catalog import” for scheduled imports. “Created by” should be reserved for an actual designer/maker claim, not whoever entered the record.

Show later credits as “Photos by…” and “Details contributed by…”. Store immutable contributor user IDs and contribution IDs; resolve current handles for display. Proposed credit choice: public handle or “Community contributor,” disclosed before submission. Merging retains all accepted contributions and original timestamps; rejected/no-op duplicate submissions do not displace the original credit.

### Identity and similarity

Check normalized URL plus variant parameters, retailer-scoped product IDs, and reliable brand/style identifiers first. Exact byte hashes detect repeated uploads; perceptual hashes and image embeddings suggest similar photos/products. Matching names or descriptions alone never establish identity. Search across approved photos, then aggregate by product so many photos cannot flood the candidate list.

Same product/variant: attach a reviewed contribution. Same style/different color: related variant. Same product/different seller: separate offer. Merely similar: separate products. Contradictory identifiers trigger review. Store evidence and reversible merge aliases; preserve saves and attribution when redirecting old IDs.

### Verification

Use scoped labels:
- **Community submitted:** approved for publication, identity not retailer-confirmed.
- **Retailer link checked:** backend fetched a supported retailer page and matched product identity/variant; show source and checked-at date.
- **Needs recheck:** evidence changed, expired or became inaccessible.

A pasted link alone earns no badge. Price/availability have separate observation times. User-added photos remain community photos even on a link-checked product. This badge does not certify authenticity, purchase, ownership or endorsement. Report incorrect identity/link and retain the evidence history.

### Records, recovery and rollout

Extend RetailProduct rather than fork it. Add proposed ProductSubmission, ProductContribution and ProductVerification records; each photo carries contributor, source, variant, order, review state and media ID. Keep durable upload IDs, server-derived ownership, atomic finalization and cleanup of abandoned files. Strip location metadata from public derivatives; preview public copies rather than expose private closet originals. Keep field-level revisions and source conflicts for reviewers.

Start with backend submission/media/credit contracts, then the native link/photo review flow and exact duplicate handling, then link evidence and reviewer tools, then measured visual retrieval. Approval writes an indexing outbox event; failed indexing retries without republishing. Removing a photo also invalidates its search vector. Live deployment is a separate step.

## Decision gates

- **Product:** Neal to confirm photo-only submissions, the proposed eight-photo limit and optional public credit; photo-only products would be eligible after review with Community submitted status.
- **Quality:** before visual matching release, evaluate at least 200 labeled same/different/variant pairs; proposed target is at least 90% top-five recall on held-out same-product cases. Never auto-merge visual-only matches. Test concurrent exact duplicates, wrong variants and reversible merges.
- **Operations:** designate a reviewer and budget before public intake. Require cross-owner denial, interrupted-upload recovery, no duplicate publication on retries, retained credits after merges, and badge revocation/recheck tests.

Decision requested: agree on this user flow and the three product defaults before implementation.

## Repository evidence

Observed sources: main’s ProductLinkReviewView and ProductLinkStore; shared RetailProduct model; local backend/catalog/retail_product.py and IMPORTS.md; docs/final-stretch-roadmap.md. The local import files and roadmap contain unfinished work and are not proof of deployed behavior. This proposal changes no code, backend configuration or existing contract.


## Contribution rewards

User-approved direction: show “Is your item already here?” before submission. Proposed rewards are 10 for a new useful product, 5 for a useful confirmed match, 3 for useful photos/details, and 5 for newly checked retailer evidence. The initial implementation awards at most once per person/product, after operator acceptance; retries, repeated information and rejection award nothing. No cash redemption or leaderboard.
