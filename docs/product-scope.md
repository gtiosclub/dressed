# Product scope

## Purpose

Help people capture clothing with less manual work, organize a digital closet, share memorable outfits with peers, find similar pieces, and visualize combinations before wearing them.

Core user questions:

- How can I add clothing from a photo, camera, or another app quickly?
- How can I inspect separate pieces within an outfit?
- How can I save and share an outfit with friends?
- How can I find an exact or visually similar item?
- How can I arrange my clothing on a visual representation of myself?

## Navigation

Use three top-level tabs, in this order. Names below are proposed UI copy.

| Tab | Primary job | Child flows |
| --- | --- | --- |
| My Closet | Browse owned items and saved outfits | Category filters, item detail/edit, create outfit, wishlist, future try-on |
| Discovery | Browse individual clothing ideas and reach OOTD posts | Item search, OOTD feed, comments, likes, clothing breakdown, profiles, future similar items |
| Camera | Capture or import clothing | Camera, photo library, incoming share draft, extraction, review, destination selection |

Discovery uses a Discovery / OOTD switch inside the tab. Discovery shows individual public clothing ideas; OOTD shows user-published outfit posts. Profile and settings are child destinations, not extra tabs. Camera must offer a photo-library fallback if permission is denied or the device lacks a camera. Authentication gates the app shell; signing out clears user-specific state.

Following the user's November 17 UI correction, the current prototype's one top
For You / Friends switch controls a ranked outfit-photo grid and chronological
outfit cards in `InfiniteDiscoveryFeed`. The former inner switch is removed;
paging, refresh, retry and loaded posts are shared across both layouts. The catalog
clothing-ideas view remains in the repository but is no longer this tab's default
destination. This is an observed prototype change; the first-release roadmap below
still requires live publication and service integration.

The November 19 publication implementation adds explicit photo selection and
1–10 closet-item tags (or a saved outfit) to New post. Share copies the photo and
item images to separate published media and stores their names/categories in the
post snapshot. This is implemented client behavior with locally tested rules;
live Storage setup and deployment are still unverified. See the
[publication contract](../backend/schemas/post-publication.md).

The current feed has a persistent-comment client and emulator-tested access rules published to `out-fitted` on November 17, 2026. Real-account save/relaunch and cross-account verification remain pending. See [comment contract](../backend/schemas/comments.md).

The earlier catalog/OOTD prototype opened to a two-column grid of individual catalog ideas with search and suggested styles. OOTD contains the outfit post feed. Post cards do not navigate; garment pins, Find items, comments and likes act on the feed, and Find items opens a sheet of published pieces. The plus button opens a new-post screen; Share inserts a local preview only for Debug demo posts. Likes and comments are local UI state, not backend records. Synthetic items and posts support the Debug UI walkthrough while live catalog sourcing, publication, public media loading, and saved-post access remain lead work. This does not add another top-level tab. See the [implementation plan](discovery-ootd-implementation-plan.md). Note: Saved Posts and the Friends-card save control were removed from the active Discovery UI to match the approved Figma design.

## First release: capture, closet, outfits, OOTD

The first milestone lets a user sign in, select a garment photo from the library, manually enter its name/category, and save one item to My Closet. Camera capture and extraction follow later. They can then compose a saved outfit and publish it to a chronological OOTD feed. Another signed-in user can inspect the outfit's separate pieces and save the post.

Included:

- Existing email/password authentication connected to a session-aware app shell.
- Photo-library selection and manual clothing details for the first milestone.
- Later: garment extraction supplies suggestions to the same details/review flow. It does not block the first milestone.
- Manual editing and save/cancel first; multi-item selection follows extraction later.
- Closet grid, item detail, category filtering and item deletion.
- Categories: Tops, Pants, Skirts, Dresses, Shoes, Outerwear, Accessories, Other. Pants and Skirts stay separate, matching the team's notes.
- Saved outfits using selected closet items and a simple 2D arrangement.
- OOTD publishing from a saved outfit, caption, OOTD feed and clothing breakdown.
- Loading, empty, failed, permission-denied and retry states for each asynchronous flow.
- Ownership rules and failure cleanup for private items/media before backend integration is considered complete.

An OOTD post represents an outfit. A source outfit photo can be scanned into individual garments; publishing the original photo is a separate explicit choice and can follow the composite-only first release.

## Next release: import and discover

- **Share to Dressed:** receive supported images or URLs from the iOS share sheet; queue a draft for the same review flow. It should not silently fill the closet. External apps only participate when they provide a supported share payload.
- Wishlist destination for pieces a user wants rather than owns. Do not label imported products as owned by default.
- Product URL import with editable partial metadata and an unsupported-link fallback. This does not imply access to every social app, private post or retailer catalog.
- Text/category/tag search over an explicitly defined public dataset.
- AI-suggested category/tags that users can correct; preserve user-authored tags.
- Similar-piece recommendations, beginning with a bounded corpus and evaluated retrieval baseline.

“Exact match” is only shown when an identifier or verified product source supports it. Visual resemblance alone is labeled “similar.” A recommendation cannot supply a real purchase link unless its source has one.

## Visualization progression

1. Arrange cut-out garments on a 2D outfit canvas and save their positions.
2. Prototype a 2D avatar/mannequin backdrop with movable garments; describe it as outfit visualization, not fit prediction.
3. Consider personalized avatars, measurements, 3D rotation and realistic try-on only after the prototype demonstrates value and the team has selected assets, rendering technology and a feasible garment representation.

No first-release promise of body scanning, AR, sizing accuracy, physics, photorealistic try-on or generated views of unseen garment surfaces.

## Later ideas

Follows and personalized feed ranking; likes/comments; per-user weighted tags; learned recommendation models; weather-based outfit suggestions; challenges; notifications; streaks; widgets; affiliate links; jewelry/hairstyles. Keep these visible without making them dependencies of the first end-to-end flow.

## Demo exit criteria

For milestone 1, account A selects a photo, enters its name/category, saves it and sees it after relaunch. For the later end-to-end demo, account A saves multiple manually described items, creates an outfit and publishes it. Account B sees that post and its item breakdown, saves it, and sees the saved state after relaunch. Account B cannot read A's private closet or write A's records. A failed import can be retried without duplicate items. Deleting a private original does not break an already published outfit snapshot.

Use development data. A wider public launch additionally needs a defined report/block/moderation process and account/content deletion policy; those decisions are outside the initial classroom demo scope.

## Custom products and profile photos — November 30 direction

Clothing scan/private closet saves and shared catalog contributions remain distinct. My Closet’s + offers private Scan or Upload and a separate Contribute a Product action; Discovery has no submission CTA. Profile points are an informational star/number, with no contribution-history button. Product details may show separately consented, moderated community photos with rounded tiles and self-reported ownership attribution; feed product images remain approved clean cutouts only. Profile editing supports a user-selected circular photo crop, explicit save/removal and member-visible profile images.

See the [user plan](custom-product-upload-user-plan.md) and [cloud implementation/rollout](product-contributions-cloud.md). Cloud-backed code and the admin dashboard are implemented on the contribution branch; production activation and real-account acceptance are still pending.
