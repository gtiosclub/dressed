## Catalog matching integration (December 1, 2026)

`RemoteCatalogMatcher` sends reviewed on-device garment crops through authenticated Firebase callables to a private Marqo FashionSigLIP worker. The worker searches a versioned 287-product index; the backend and client recheck active Firestore catalog membership. Server-controlled rollout requires no teammate keys or client environment flags. Google Product Search onboarding was attempted but the API rejected new projects, so it is not the runtime provider. No new Core ML segmentation weights are bundled. A 21-photo catalog-source diagnostic favors fashion embeddings over Apple feature prints, but held-out outfit accuracy and no-match calibration remain unverified. [Catalog matching setup, evidence and limits](../backend/recognition/PRODUCT_MATCHING.md).

## Avatar onboarding (November 28, 2026, branch `viz-avatar-onboarding`)

After sign-in, each account sees `AvatarOnboardingView` once on each device (`dressed/Onboarding`):
welcome, full-body photo guide (camera via `CameraCaptureView` or the photo library), review,
generation, then a pixel-mosaic reveal adapted from Eric's `eric-avatar-exp` branch. Generation
reuses `TryOnPipeline.prepareAvatar`, which saves the stylized avatar as the owner's current
try-on avatar, so the Avatar tab dresses that avatar instead of `TryOnBitmap.neutralFigure()`.
The photo stays in memory and is not saved or uploaded to Firebase. It is sent to OpenAI, and
the guide screen says so. Skipping or finishing marks onboarding done (`UserDefaults`, per
owner). The Avatar tab adds a change-photo button and a "No avatar yet" empty state that open
the same flow. Debug flags: `-showAvatarOnboarding`, `-skipAvatarOnboarding` and
`-mockAvatarCreator` (returns the neutral figure, with no API call). `-mockSignedIn` skips it.
The app no longer generates an avatar from the neutral figure on its own (`ProfileView`,
`GarmentBodyPartCoordinator` and `syncWornItems` wait for the owner's avatar), so a background
job cannot overwrite the photo avatar and no credits are spent before the photo. The avatar
prompt now asks the model to keep the person recognizable. Paid image requests are capped per
launch (`TryOnRequestBudget`), and try-on job errors appear in a dismissible banner. No Figma
frame exists. The production key path (server-side proxy) and a "remove avatar" action are TBD.
Not yet built or run on a simulator.

## Try-on outfit composites (November 28, 2026)

**Recommended path (implemented on client):** lazy **aligned outfit** rendering — one
OpenAI images call per worn combination when the user wears pieces or opens Full Screen Try
On (`TryOnVersions.alignedOutfitProcessing`, `refreshAlignedOutfitComposite`). Inputs are
the canonical avatar plus up to three worn-source references (originals, body-part cache, or
fitted assets). Output is saved on the draft as `compositeImagePath`; cache invalidation is
sorted visible worn garment IDs plus avatar version. Body-part PNGs remain optional **input
references** only; `TryOnVersions.bodyPartTileCompositingEnabled` is **false**, so slot
stacking and skin-slot baking are not the primary display path.

**Later (template, not deployed):** a Firebase Callable or Storage trigger
`onClosetItemWritten` may queue regeneration for that item against the current closet,
capped (e.g. 20 outfits), storing metadata under
`users/{uid}/outfitComposites/{hash}`. See [backend/functions/README.md](../backend/functions/README.md)
and [garment-body-part.md](../backend/schemas/garment-body-part.md). Full combinatorial
generation on every upload is explicitly **not** done on the client.

**L1/L2 sync (December 1, 2026):** each sign-in lists every `outfitComposites` record in
one query, downloads the ready renders for the current avatar that L1 lacks (four at a time),
then uploads any L1 render Firebase does not hold (`AlignedOutfitCloudCache.backupL1ToL2`).
Uploads write the Storage PNG before the Firestore record, so a ready record always has an
image; the `outfitCacheIndex` key list is best effort. Renders drawn on other avatars are
backed up but not downloaded. Not yet verified on a simulator or device.

**Worn outfit sync (December 1, 2026):** the avatar's current outfit (`StudioWornRecord`:
closet item id per category plus `updatedAt`) is written to `users/{uid}/tryOn/worn`
about two seconds after each of the owner's own picks (`StudioWornCloudSync`). At sign-in
the app reads it, waits for the closet restore and L1 hydrate, then applies it when it is
newer than this device's pick (last write wins on device clocks), so the cached render
shows without a new OpenAI call. Starter outfits are never pushed and wait for that read.
Items missing from the closet are dropped. The owner-only rule is deployed and passes
emulator tests. Not yet verified on a simulator or device.

Per-item **body-region** layers still cache locally/Firestore for reuse as references.
See [garment-body-part.md](../backend/schemas/garment-body-part.md). Firestore/Storage
rule changes are in-repo and not deployed unless published separately.

## Post photo and outfit publication (November 19, 2026)

The current New post composer now requires an explicitly selected Photos image and
1–10 tagged pieces from the signed-in owner's local closet, or a saved outfit.
Choosing an outfit copies its name and item selection; missing pieces block that
selection rather than silently producing a partial outfit. The ten-item publishing
limit keeps every snapshot item within Firestore's rule-evaluation budget; private
outfits retain their existing limit. Audio selection was a placeholder and is no
longer shown. The caption limit is 500 characters.

`PostComposerModel` coordinates selection and loading through `PostCompositionSource`.
On Share it freezes a `PostPublicationDraft`, including an ID, caption, photo and
item metadata/bytes. `FirebasePostPublisher` uses injected media/document stores,
checks the Firebase identity, and uploads separate JPEG copies before creating
`posts/{id}` in an idempotent transaction. See [publication contract](../backend/schemas/post-publication.md).
The main image is at `posts/{uid}/{id}/composite.jpg`; individual copies are at
`posts/{uid}/{id}/items/{sourceItemId}.jpg`. Images are rendered afresh to strip
source metadata, bound dimensions and flatten item transparency onto white. No
private image paths are written to the public snapshot. The existing `Post`,
`PublishedOutfitSnapshot`, and six-field `ClothingItem` contracts are reused.

Only a successful commit inserts the live post into Friends. Refresh merges avoid
showing the same post twice. Both feed layouts load published main images, and
Friends cards and For You previews offer Outfit details with the saved names,
categories and separately published item images. Debug demo publication is local
and uses an in-memory image cache, not Firebase.

The same frozen draft is retried after failure, with editing disabled to avoid
changing an ambiguous request. Failed uploads or rejected commits trigger cleanup;
a lost commit acknowledgement is resolved with a server read. If the result is
still unknown, media is retained and Retry Share checks the same ID before writing.
Pending uploads are owner-only; published copies become immutable and readable to
signed-in users. Removing a private original does not remove a published copy.
Post deletion remains unavailable. Abandoned uploads after process termination
need owner/administrator maintenance; there is no deployed scheduled cleanup job.

The updated Firestore and Storage rules are local changes, tested against synthetic
users in the emulators. They have **not been deployed by this change**. Live Storage
availability and billing must be confirmed before deployment; prior setup notes
recorded Storage as unavailable. No billing, bucket, cloud service, or existing user
data was changed. Native simulator and test results are recorded with this change;
they do not establish successful publication to the live project.

## Persistent comments implementation (November 17, 2026)

The current feed now opens `PostCommentsSheet` from Friends cards and For You
previews. `CommentsViewModel` coordinates loading, empty, submitting, retry,
refresh, cancellation and removed-post states through an injected `CommentService`.
`FirebaseCommentService` reads/writes `posts/{postId}/comments/{commentId}` using
the app's configured Firebase project. Normal Debug and Release launches use live
posts; `-demoPosts` and fixture-backed mock-session tests use isolated demo data
(unless `-livePosts` is supplied). Demo comments are labeled and never written to
Firestore. The older `OOTDFeedView` still contains its historical local prototype.

While the comment sheet is open, `CommentsViewModel` consumes a Firestore snapshot
stream for the latest 50 comments. Remote creates and deletes therefore update all
open viewers without requiring a local submission or manual refresh. The listener
ignores cache-only snapshots, preserves the explicit server refresh path, and is
removed when SwiftUI cancels the sheet task.

The user's request authorizes this implementation, superseding the proposal-only
scope of #215 for this work. Assumptions for this bounded implementation: signed-in
community reads; authenticated author creation; plain text of 1–1,000 characters;
newest-first latest 50 with document ID tie-breaking; pull-to-refresh. Display is
“You” or “Member” until a trusted public profile contract exists; no email or
client-supplied display identity is published. Editing, deletion, reporting and
moderation remain TBD before public launch. No aggregate comment count is claimed.

Comment IDs are retained across a failed submission. A transaction checks the
parent post and existing comment before creating a document with a server timestamp.
A repeated request with the same author/text is a no-op. The UI clears the draft
only after write acknowledgement; failure retains it and prevents editing until
retry or dismissal. A subsequent refresh failure does not resubmit the saved text.
Server reads avoid presenting a cached write as verified database persistence.
Rules deny impersonation, extra fields, whitespace-only/oversized text, changes,
deletes, unbounded queries and access after the parent post is removed. Parent
post creation remains closed. Orphan cleanup remains part of the publication/
deletion contract; hiding orphan comments does not delete them.

Verification: all 13 Firebase emulator cases passed, including synthetic
cross-user comment persistence and denial checks. The standalone view-model checks
passed, and the five new Swift files pass focused SwiftLint. Full-repository lint
still reports pre-existing violations. A signed iPhone 17 Pro iOS 26.0 build passed.
The first focused UI run passed feed switching but found inherited accessibility
identifiers on the new button; the card now explicitly contains its child elements.
After the interrupted run, both focused fixture-backed UI checks passed, including
comment submission and reopening from both feed layouts. No hot reload is claimed for this structural change.

Before pushing to main, PR #257 arrived with newer saved-post integration and
profile work. Those commits are preserved, including the bookmark row below the
Discovery header and both post-fetch contracts. The four affected UI cases passed
across the latest merged-tree run and a focused retry rerun: comment submit/reopen,
feed switching, saved-post relaunch/unsave, and failed-save retry. The retry test now
waits for enabled state and scrolls its footer fully into view before tapping. The
earlier merged-tree checks also covered removed saved posts, pieces, read failures
and failed refresh. All 11 saved-post state scenarios passed. Screenshots of the
comment sheet and feed were inspected; these UI checks use synthetic demo data.

The emulator-tested rules were published to `out-fitted` with user approval on
November 17, 2026. The console showed the new active version (8:00 PM), no
unpublished changes, and content matching the tested file. A real-account
save/relaunch/cross-account check is **not yet performed**. Existing legacy
uppercase collections are untouched. See `backend/schemas/comments.md` for mapping
and test commands. The new sheet reuses design-system tokens and buttons; no live
Figma design-context tool was available for an independent frame comparison.

# Architecture and shared contracts

## Data branch retirement integration (November 17, 2026)

All seven remaining Data PRs are included in the integration: #142, #157, #158,
#159, #160, #228 and #229. The clothing update follows `users/{ownerId}/items`;
outfit deletion remains scoped to `users/{ownerId}/outfits`. Existing shared test
targets are retained alongside the standalone recognition lab.

Recognition uses the on-device pipeline by default and preserves interrupted
manual drafts. The P18 loopback clue demonstration requires the explicit Debug
argument `-recognitionGapFixture`; it does not replace the normal recognizer.
The multi-photo Vision safeguard against degenerate simulator CPU outputs remains
in place. The recognition prototype's device performance and accuracy gates are
still open; merging it does not establish those results.

## Subteam integration (November 10, 2026)

The data, viz, and social integration histories are combined in this revision.
The signed-in shell keeps My Closet, Discovery, and Camera
as its three top-level tabs. Profile opens as a child sheet from My Closet or
Discovery; Try On opens its Avatar Studio destination. The social team's
`DiscoverySectionSwitch` now selects the current Discovery ideas and OOTD
sections. Both the data team's multi-photo import and the viz team's outfit
studio are present in the combined app.
The studio model uses `ObservableObject` with a nonisolated type declaration:
on the iOS 18.6 and 26.2 simulators, actor-isolated deallocation crashed all
model tests, while the nonisolated declaration passed the 20-test viz suite.

`PublishedPostImageView` and the social post-detail screen remain separate components.
The saved-post controls and grid are connected to OOTD as described below; live post
media remains unavailable. The current Firestore
rules still deny saved-post writes, and the feed has no public media loader.
Their presence in the project does not establish a production publication or
bookmark flow. The local changes on `feat/camera-capture-screen` are separate
from this committed branch integration.

## Persistent OOTD likes (November 17, 2026)

The working tree now models one like at `users/{uid}/postLikes/{postId}` and exposes only
`posts/{postId}.likeCount` to other signed-in viewers. `FirebasePostLikeFunctions` uses one
Firestore transaction to create/delete the private relationship and increment/decrement the public
count. The rules require both changes in the same atomic request, prevent direct count edits, and
allow only the owner to read a relationship. Repeated desired states are no-ops. `Post.likeCount`
is optional so existing posts decode as zero until their first like.

`PostLikesViewModel` disables repeat taps while a write is pending, keeps the last confirmed state
on failure, and reloads the signed-in user's relationship after relaunch. Debug fixtures persist in
UserDefaults and do not contact Firebase. The Firestore emulator suite passes like, unlike, retry,
privacy, and direct-write rejection checks. The rules are not deployed to `out-fitted`, so this is
not yet a live production feature.

## Social branch promotion (November 17, 2026)

The integration preserves main’s per-user saved-post state and adds its existing Save controls and Saved Posts destination to the infinite Discovery feed. The Friends cards and outfit-preview sheet share the same saved state. Demo saved-post lookups also resolve the paged fixtures after relaunch. Both bulk saved-post lookup and single-post detail lookup remain in `PostFunctions`. The public profile component from #256 is included without introducing a live profile route or backend service.

Validation: the signed Debug simulator build and 10 focused fixture-backed XCUITests passed on iPhone 17 Pro / iOS 26.2, covering saved-post persistence, unavailable posts, read/write failures, pieces, navigation, composition, layout switching, and pagination retry. Discovery and Saved Posts screenshots were inspected. Ranking, pagination, and all 11 saved-state command-line scenarios passed. SwiftLint was unavailable; fresh authentication, live backend access, and the full UI suite were not reverified.

## Eric design system integration (November 17, 2026)

`social_main` incorporates Eric's shared tokens, presentational components, Tabler
assets, preview gallery, custom four-tab bar, and Discovery header/search styling.
The existing `InfiniteDiscoveryFeed`, chronological paging/retry model, ranking,
and post-detail services remain in place. After the user's navigation correction,
one top `DiscoveryHeader` switch controls that persistent feed: **For You** shows
the ranked outfit grid and **Friends** shows chronological outfit cards. The inner
picker was removed; switching layouts keeps the same loaded pages and retry state.
The separate catalog clothing-ideas screen is no longer the For You destination;
its view remains in the project.
The system tab bar is also hidden on Discovery's navigation content so its
invisible hit area cannot intercept the feed's Retry button. The correction passed
a signed simulator build and four focused fixture-backed UI tests: one-header
layout switching, tab/profile navigation, local post preview, and paging/retry to
the final page. Both layout screenshots were inspected. SwiftLint still reports
inherited errors; fresh authentication and live Figma comparison were not repeated.
 The header's create button
opens the existing local preview composer, with preview sharing enabled only for
the demo source; it does not publish to Firebase. Social-only screens use the shared
Tabler icon API as well. No service contracts or backend rules changed.

Validation on iPhone 17 Pro / iOS 26.0: signed Debug build passed; five
fixture-backed XCUITests passed across closet/tab/profile navigation, Discovery
style search and search access, local post composition, and paging/retry/end of
feed. Search, composer, feed, and tab screenshots were inspected. A launch
without mock flags restored the existing Firebase session; fresh credential
submission was not tested because the guide does not contain test credentials.
Both Swift command-line checks (ranking and pagination) passed. SwiftLint reported
241 findings, including 75 errors; all errors also occur on either pre-merge
`social_main` or `eric`. This was not a full UI-suite or live Figma verification.
`NavigationUITests.swift` was added to the explicit Xcode test source list so its
navigation coverage actually executes.

## OOTD recommendation ranking baseline (November 16, 2026)

`dressed/Discovery/ViewModels/FeedRanker.swift` now contains a deterministic,
dependency-injected ranking baseline for public OOTD `Post` snapshots. It can
combine normalized recency, category and author affinity, saved-outfit category
similarity, follows, smoothed saves, trend, novelty, exploration, session intent,
public snapshot completeness, dismissals, and repeat exposure. A greedy rerank
penalizes repeated authors, saturated categories, and category-set similarity.

`InfiniteDiscoveryFeed` applies that projection only to **For You**. The
underlying `ChronologicalFeedModel` and **Friends** presentation retain service
order, so an empty ranking context is an explicit chronological fallback. The
current live call supplies that empty context because durable impressions,
dismissals, follows, saves, and preference aggregation are not implemented.
The ranker does not read private closet records and is not a deployed backend
recommendation service. Moving scoring behind an authorized, versioned service
remains lead work before real personalization.

## Discovery header and search (November 7, 2026)

The Discovery tab follows the "for u" Figma frame. `DiscoveryHeader` replaces the
segmented picker with a profile button, a **For You / Friends** switch and a create-post
button. The November 17 correction makes For You the ranked outfit grid and Friends the
chronological outfit cards within `InfiniteDiscoveryFeed`.
The profile button moved from a floating button into the header, and OOTD's create button
moved from the feed into the header. Search is a floating "Search Styles & People" button
above the tab bar on both sections; tapping it opens the style search and suggestions, plus
People results matched by username prefix (`UserProfileFunctions.search(usernamePrefix:limit:)`,
a single-field Firestore range query on `users.username` that the existing signed-in list
rule already allows). Tapping the selected For You segment opens an All / Posts / Products
filter for the grid; the segment nudges once per launch to hint at it. Debug builds fill an
empty Friends rail with ten local sample posts (`FriendsSampleFixtures`) that never reach
the backend. Behavior, data sources
and accessibility identifiers are unchanged apart from the labels and the new
`discovery.searchButton`.

## Navigation bar and icons (November 7, 2026)

The signed-in shell now hides the system tab bar and shows the design system's
`DSTabBar` below the `TabView`, matching the dressed-design Figma bar: Closet,
Discovery, Avatar, Camera, with the purple active tab. Tab tags and launch flags are
unchanged. The bar hides while the keyboard is visible. UI tests locate tabs by
`tab.closet`, `tab.discovery`, `tab.avatar` and `tab.camera`. All app icons are now
Tabler icons from `Assets.xcassets`; SF Symbols are no longer used. The product scope's
three-tab description predates the Avatar tab and is unchanged. See
[the design system README](../dressed/Common/DesignSystem/README.md).

## Saved posts on OOTD (November 2026)

Each published OOTD card has a Save control, and the bookmark button in the feed
header opens a Saved Posts screen inside the Discovery tab. `SavedPostsState` builds
the grid from the saved IDs: one entry per ID, sorted by post ID, so the toggle and
the grid can't disagree and a refresh doesn't reorder them. A saved ID with no post
gets a "No longer available" entry that can still be unsaved, never a post card. A
save or unsave changes the state only after the write succeeds. `AppTabs` creates
one `SavedPostsViewModel` per signed-in user, so signing out discards it. It reads
and writes through the injected `SavedPostFunctions` and `PostFunctions.fetchPosts(ids:)`.
Tapping a saved post opens its published pieces, because posts have no separate page.

Debug builds use `DemoSavedPostFunctions`, which keeps synthetic IDs in UserDefaults.
`-livePosts` and Release builds use Firestore. Live saving can't work until
[#94](https://github.com/gtiosclub/dressed/issues/94): `firestore.rules` still denies
`users/{uid}/savedPosts`, so reads show an error with Retry and writes show "Couldn't
save". Debug launch arguments for checking these states: `-resetSavedPosts`,
`-seedSavedPosts` (two posts and one removed post), `-failSavedPostReads 1,2` and
`-failNextSavedPostWrite`.

Still undecided: newest-first order needs `createdAt`, which `fetchSavedPostIds`
doesn't return, and Firestore finishes a write only once the server confirms it, so
offline the toggle keeps its spinner until the connection returns. If the first load
fails, feed cards show Save even for a post that's already saved; saving it again is
harmless.

To check the state logic without a simulator, from the repository root:

```sh
xcrun swiftc dressed/Common/Models/*.swift dressed/Discovery/ViewModels/SavedPostsState.swift \
  dressedStateChecks/*.swift -o /private/tmp/saved-posts-state-check
/private/tmp/saved-posts-state-check
```

`SavedPostsUITests` in `dressedUITests/NavigationUITests.swift` covers the fixture-backed
screens with the mock session. Neither check covers real sign-in or the Firestore rules.

Checked on November 2, 2026, on an iPhone 17 Pro simulator with iOS 27.0:

- The state check passed all 11 scenarios.
- `SavedPostsUITests` passed 6 of 6, and each screen was checked in its screenshots.
- The whole `dressedUITests` target passed 11 of 15. The four failures are
  `testThreeTabsClosetSectionsAndAvatarEntry`, `testManualPieceWhenNoSuggestions`,
  `testSelectTop` and `testReviewSelectTwoSkipOneSaveOutfitAndReopen`. They fail at the
  same lines on `main` without this work.
- A scratch app ran the real Firebase functions and `SavedPostsViewModel` against the
  Firestore emulator. Lookups across two batches, a missing post, a malformed post,
  invalid IDs, repeated saves and unsaves, an unavailable entry and an offline lookup
  behaved as described above. Writes passed a stand-in rule requiring the document shape
  in #94; that rule doesn't check ownership.
- With `firestore.rules` on the emulator, a signed-in test token can't read or write
  its own `savedPosts` and can look up posts by ID. A signed-out client can do neither.

Not checked: real sign-in and sign-out in the running app, the live Firebase project,
the owner-only rule itself, a physical device, dark mode and a Release build.

## Discovery and OOTD navigation update (October 18, 2026)

Historical prototype behavior; the November 17 integration above supersedes its shell and feed routing.

The signed-in Discovery tab now uses a Discovery / OOTD switch based on the
supplied prototype. Discovery renders individual `CatalogProduct` ideas in a
two-column grid with search and a detail page. Debug builds show synthetic
catalog ideas by default; `-showCatalog` or `-liveCatalog` selects the HTTP
catalog client. Release builds use that client and need a configured catalog
service; the existing local fixture API is not a live retailer source. Style
suggestions are backed only by Debug fixture associations until a public style
contract exists. An idea never becomes a private closet item on tap.

OOTD renders the existing `Post` outfit snapshots as vertical cards with
in-feed pin, Find items, comment and like controls. Find items shows published
pieces in a category-filtered sheet. Debug UI tests use synthetic posts with
`-mockSignedIn` (or the explicit `-demoPosts` flag); normal authenticated Debug
and Release sessions use Firestore. Share now copies a selected photo and tagged
items into the published snapshot described above. Persistent comments and public
media loading are connected in the current `InfiniteDiscoveryFeed`. Saved posts are described above. The earlier midsemester
Discovery post prototype below records previous behavior, not the current
navigation.

The OOTD plus button pushes the New post composition screen within the Discovery
tab. The photo picker replaces the former fixed outfit placeholder; Outfit details
opens real closet/saved-outfit selection. The older `OOTDFeedView` below remains a
historical preview and is not the app's current feed.
The Find items sheet uses the prototype's product-row layout, sort and category
chips, and a local bookmark toggle. Only the first Debug demo post has fixture
brands, prices, ratings, and alternatives; other posts display their published
piece names/categories without invented product metadata. Bookmarks in this
sheet are UI state, not persisted saved items.

The new fixture-backed `testDiscoveryIdeasAndOOTDPostsAreSeparate` UI test passed
on the iPhone 17 Pro iOS 26.0 simulator on October 18. It showed individual ideas,
switched to OOTD, exercised the in-feed controls, and
displayed both published pieces. This is separate from real-account authentication testing;
the test uses the existing isolated mock session.

## Recognition experiment

`backend/recognition/product_search.py` now parses a synthetic Google Product
Search response into separate, unselected garment candidates with normalized
boxes. It resolves similar product IDs only against active records in the local
catalog and leaves an empty/manual result when no regions are found. A developer
can run it against a saved response. `object_localization.py` separately parses
generic Google Vision garment boxes. The legacy `local_service.py` serves fixtures
only and makes no cloud request; current Camera and shared-image recognition do
not call it. There is no
hosted/authenticated endpoint, indexed product set, live catalog match, or
measured recognition quality on user photos. A local evaluation harness compares
saved responses with annotated garment boxes; its bundled example is synthetic
and demonstrates scoring only. See
[`backend/recognition/README.md`](../backend/recognition/README.md).

## Local catalog prototype

The local product-link flow accepts pasted HTTPS links in Camera and URL shares in
the Share Extension. Both reach review, where the user enters a name and
category and explicitly confirms Wishlist. The separate owner-scoped
`SavedProductLink` record persists on-device without a photo; it does not alter
the six-field `ClothingItem`. Dressed does not infer exact identity from a photo.
Shared link drafts expire after 24 hours; Wishlist storage is not backend-enforced
or synced across devices.

P19 prototype (not deployed): in Debug, link review asks the loopback-only
`backend/links/local_service.py` (port 8767) to read the page and return a draft.
Each field carries its source. Name and category prefill only when the page states
them; price, availability and image appear as optional details the person can turn
off; variant stays open unless the link names one. A blocked, failed or missing
service leaves the manual form with the link filled in. The app never fetches store
pages and holds no keys. A hosted, authenticated endpoint and the Dressed category
list are TBD. Real-store accuracy has not been measured; see `backend/links/README.md`.

`backend/catalog/catalog.py` ingests a synthetic fixture feed into local
SQLite and serves a read-only API on loopback. It records stable product IDs,
changed fields, full versus partial runs, and stale/unavailable status. Discovery
Search now requests that API through an injected client service and shows loading,
empty, error, and retry states. Debug builds accept `-catalogAPIURL` for simulator
checks; release builds use the `CATALOG_API_BASE_URL` build setting. The demo
source uses `.example` URLs and does not fetch retailer pages or offer working
purchase links. Catalog products are separate from private `ClothingItem`
records. On October 12, 2026, the four catalog behavior tests and iOS Simulator
build passed; Discovery Search displayed all three fixture products on iOS
26.2, with category filtering and a no-match search state observed. On October 12,
the network client displayed three products from the loopback API, a server search
returned one sneaker, and stopping the server displayed the retry state. This
is still synthetic local data, not a hosted retailer integration. See
[`backend/catalog/README.md`](../backend/catalog/README.md) for commands.

## Midsemester Discovery post prototype

The Discovery Feed section now displays a two-column grid of outfit-post
previews. The separate Search section still opens the catalog prototype.
Both sections keep an inline search field below the Feed/Search switch, so
switching sections does not move the search entry. The signed-in tab shell
shows a profile icon in each tab's navigation bar; its account sheet contains
Sign Out. A public profile editor is not connected.
A tap opens a post with its author, caption,
and outfit artwork. A small button on the image opens the published pieces in a
draggable sheet. The sheet sorts by original post order, piece name, or category;
price and popularity sorting need data the published snapshot does not contain.
Those rows share the catalog row layout without turning snapshots into catalog
products. Product links appear only when a snapshot has a usable HTTPS URL.
Focusing search replaces the post grid with suggested styles and the native
keyboard. Selected styles appear as removable chips immediately below the
search bar and wrap into new rows when needed. Tapping a suggested style adds
its chip below the bar. Pressing the keyboard's Search key shows post results
filtered by author, caption, outfit name, or published piece name. The clear
button removes search text and all selected style chips. Tapping empty space
outside the search field and suggested styles returns to the prior feed state
and discards edits from the current search session. Selected styles filter
locally against the demo style associations or visible post text.
Style associations for synthetic posts live only in the demo view. A public
style-tag contract is still TBD. `-mockSignedIn` and `-demoPosts` select
synthetic snapshots; normal authenticated builds use `FirebasePostFunctions`.
Public media loading, author profiles, and saved-post state are not connected. Live posts
therefore show an explicit image fallback;
the demo artwork does not resolve private clothing paths. `-showCatalog` still
opens the Search section for existing Debug tests. Saved-post reads and writes
remain closed by Firestore rules until owner-only rules are reviewed and tested.

## Local import prototype in progress

The current `main` working tree contains a local-only import prototype under
`dressed/Camera/ViewModels/PrototypeImportStore.swift`,
`dressed/Camera/Views/PrototypeImportView.swift`, and
`DressedShareExtension/ShareViewController.swift`. A share extension accepts one
supported image from file, data, or UIImage share representations, converts it
to a bounded JPEG, writes a user-bound draft into `group.gtiosclub.dressed`, and tells the
user to open Dressed. Camera and photo-library images enter the same review
screen. Apple's on-device Vision classifier may suggest a category for one
garment in the whole image; no-match and failure states allow manual details.
The user edits the name/category before confirming. Camera review additionally
tries a Debug-only Google Vision service through loopback automatically: each detected crop starts
unselected, can be corrected, and only selected pieces save. A missed piece can
be added manually. This Debug path has no credentials in the app. Cancelling review keeps a
shared draft queued, with a Camera action to reopen it. Confirmed pieces are
stored as private on-device JPEG or PNG images and JSON files for the signed-in user. My
Closet supports local search, category filtering, item details, edits, and deletion.

This is a prototype path, not the proposed S1 release flow. The local Google
test suggests boxes, not masks or product identities. It does not upload to Firebase Storage, sync
between devices, or enforce cloud ownership. Device signing requires the App
Group capability on both targets. On October 11, 2026, an iPhone 16 Pro iOS
18.6 simulator build passed; a synthetic image shared from Photos appeared in
the extension and then in Dressed's review. A reviewed piece was saved locally
and remained visible after relaunch. The synthetic drawing produced the manual
`other` fallback, so recognition quality on real garment photos is unverified.
On October 12, the integrated app and extension built for iOS Simulator and
the Camera screen opened on an iOS 26.2 iPhone 17 Pro simulator. The revised
closet detail, name edit, and category empty-result interaction were exercised
on an iOS 18.6 iPhone 16 Pro simulator with a synthetic saved shirt. The revised
photo review, share cancellation, and closet deletion interactions have not yet
been verified on a device or in a complete native UI walkthrough.
The six-field `ClothingItem` contract is unchanged; the local image path is a
prototype storage reference.

On October 16, 2026, the loopback fixture returned two unselected suggestions
in the iOS 18.6 simulator. One selected crop saved as a local closet record;
the other was not saved. Separately, a live call through the same local service
returned three Dress boxes for Google's public sample image. This does not
verify live Google recognition from inside the app or accuracy on personal photos.

The shared-image review now keeps an owner-bound, 24-hour review draft in the App
Group. Recognition starts when a new review opens. Both Debug and Release use
on-device body landmarks and whole-image classification. The #208 pipeline
offers an opt-in native-resolution crop/context-reuse/scanline-mask trial and removes a
duplicate Camera classifier task. Imports default to original processing until
physical-phone speed and quality checks pass. Simulator builds explicitly select a supported
CPU for image classification; device builds keep automatic compute selection. Current iOS
27 simulator body-pose and foreground-mask inference still fail, as recorded in the
[environment investigation](verification/recognition-208/vision-environment.md). The diagnostic compares the
original processing path against the new path without writing closet records.
Interrupted processing drafts restart on return, including drafts with manual
pieces; this is restart, not guaranteed execution while the app is suspended.
The standalone `DressedSpeedLab` target references the same source files and runs without
Firebase, authentication or an App Group entitlement. It supplies independent diagnostics,
not a closet-save flow. See [recognition performance guide](recognition-speed-demo.md) for measured results,
cancellation behavior and physical-device verification limits.
Each suggestion starts unselected. The user can adjust a rectangular region
or trace a polygon around a garment. Each suggested region attempts a
transparent cutout with Apple's foreground-instance mask (historical; since November 29, 2026 the saved closet image is the matched catalog cutout, see docs/cutout-catalog-plan.md), then a local edge
flood fill for plain product-photo backgrounds; a hand-drawn outline
overrides that attempt. Both cutouts save as PNG when selected and confirmed.
They can edit names and categories, add a missed piece manually, and save
selected pieces together with a local outfit. Stable IDs allow a retry to reuse
the same records. The foreground mask can include skin or miss fabric, and the
on-device heuristic does not reliably detect every piece or establish product identity; flat lays and overlapping items
may need a manually drawn outline. The Google adapter merges two nearby,
similarly sized shoe detections into one unselected pair candidate and suppresses
highly overlapping same-category boxes. These rules do not guarantee every
pair or duplicate is handled correctly. The Share Extension itself still only
queues the image: Apple's [extension URL-opening API](https://developer.apple.com/documentation/foundation/nsextensioncontext/open%28_%3Acompletionhandler%3A%29) supports Today and iMessage extensions on iOS, not Share extensions, so this extension cannot directly launch the containing app. This path has
no Firebase Storage or Firestore sync and no backend ownership enforcement.
On October 16, signed iOS 18.6 simulator UI tests passed for a seeded shared
image: two of three candidates were selected, edited, saved as one outfit, and
found again after relaunch. A separate seeded image with no suggestions passed
the manual-piece and save flow. These tests do not measure recognition quality
on real photos or verify cloud access rules.

On October 16, the iOS 27 simulator loaded a queued public shoe photo under
the real test account without starting recognition. A manually traced shoe
outline appeared in review, then saved as one local PNG with a 1638×787
image size and an alpha channel. The local recognition adapter's 21 tests passed,
including nearby and distant shoe cases. Those checks predate the automatic
foreground mask; its accuracy and direct share-extension foregrounding still
need broader image testing. A later iOS 27 simulator check selected a public
shoe from Photos and automatically produced one unselected generic candidate
with a 1620×785 transparent PNG. The classifier failed to create an Espresso
context on that simulator, so category recognition was not verified.

## Local saved-outfit prototype

My Closet now has Pieces and Outfits sections. A signed-in user can select local
closet pieces, name an outfit, arrange their photos on a 2D canvas, and save it
to owner-scoped on-device JSON. Saved outfits reopen with their piece list and
show a warning if a referenced piece was deleted. This uses the shared `Outfit`
record and normalized placement coordinates. It does not sync through Firebase,
provide outfit editing, or publish a post. On October 16, 2026, the iOS 18.6
Simulator build passed. With two synthetic closet pieces, an outfit was saved,
opened, and remained available after an app relaunch. The position controls and
missing-piece state have not yet been exercised in a full native UI walkthrough.

## Observed baseline

Issue #50 adds a session-aware shell: the root waits for Firebase Auth's initial
state, shows the existing sign-in screen when signed out, and shows My Closet,
Discovery, and Camera tabs when signed in. Discovery has Feed and Search
sections. These tabs contain honest empty/coming-soon states; closet, feed,
search, and import behavior still belong to their own tickets. Signing out
returns to authentication and discards the tab view's user-specific state.
The session service is injected, with local preview sessions for both states.
Debug builds can launch with `-mockSession` for a synthetic sign-in and
sign-out walkthrough without contacting Auth.

The original baseline below describes the project before #50:

As of commit `5c10212`:

- `dressed.xcodeproj` is at the repository root. Swift and assets live in `dressed/`.
- `dressed/DressedApp.swift` calls `FirebaseBootstrap.configureIfNeeded()` once at launch (App Check providers only when enabled; see `docs/IOS_DEVELOPMENT.md`).
- `dressed/ContentView.swift` displays `Authentication` from `dressed/firebase/AuthPage.swift`.
- Email/password sign-in and account creation exist; success prints to the console. There is no authenticated tab shell yet.
- Firebase packages include Core, Auth, Storage, Firestore, Database, AI and AILogic. Linking a package does not mean its service is provisioned or used.
- The client Firebase plist is present and matches `gtiosclub.dressed`. Xcode 26.6 and an iOS 26.5 simulator built the project during setup.
- Closet models, persistence services, extraction, share extension, feed, search, avatars and recommendation logic are not implemented in this baseline.
- Firestore/Storage rules, indexes and a backend smoke flow have not been verified.

The current planning branch adds schema-only Codable types in `dressed/Common/Models` and JSON examples under `backend/schemas`; these do not implement persistence or features. The model definitions are the canonical field source, including the six required fields on ClothingItem.

The access-rules work added Firestore and Storage rules with emulator tests for synthetic users. Firestore rules were published to `out-fitted` on September 28, 2026; live Rules Playground simulations confirmed owner and non-owner read decisions. Storage rules remain local because live Storage is unavailable. See [Firebase testing](officers/firebase-testing.md) before assigning live database work.

The visualization prototype lives in `Closet/Views` and opens from the Profile sheet, preserving the three top-level tabs and the Closet's Pieces, Outfits, and Wishlist sections. `AvatarStudioView` offers customization, try-on, full-body viewing, and a picture flow. `AvatarView` renders a faceless procedural mannequin (`Mannequin`, `MannequinGeometry`) with RealityKit's non-AR camera. Users drag it to turn it on a turntable (`AvatarOrbit`), and clothes are still flat 2D images that narrow and fade as it turns. Body, face, hair and bangs are presets, and skin is a light tint on porcelain. This is outfit visualization, not fit prediction. The chosen look is saved on the device for each account (`AvatarLookStore`, `PrototypeCloset/<ownerId>/avatar.json`), like prototype closet pieces and outfits, so it survives sign-out; syncing it to the backend Avatar record below is TBD. Studio saved fits are temporary in-memory state and do not replace the persisted Outfit flow. The 3D model source, 3D garment representation and take-pic capture of the 3D view are TBD. A replacement model must keep the procedural figure's framing: 1 unit tall, feet at y = 0, facing +z.

Everything below is a proposed contract. Confirm details in the lead planning tickets before implementation. Firestore plus Storage is the proposed primary persistence stack; do not build a parallel Realtime Database model merely because that dependency is linked.

## Source organization

Inspired by the shared-code and feature-based MVVM layout inspected in SideQuest. `Common/Models` holds the shared records. The first Camera and Closet view files and the clothing/outfit Firebase files were created for linked student tickets. `ImportCandidateRow` renders a candidate review row; `ClothingFunctions` and `OutfitFunctions` now include default owner-scoped Firestore save and fetch operations. These components do not constitute a complete import or closet flow. Create other feature folders when their tickets are implemented.

```text
dressed/
  DressedApp.swift
  ContentView.swift
  Common/
    Models/              shared Codable schema templates (present)
    Firebase/            clothing/outfit Firestore save/fetch (present); future session service
    Views/               future reusable cards and state views
  Closet/
    Views/               starter ClothingItemCard and CategorySelector (present)
    ViewModels/
  Camera/
    Views/               ChoosePhotoButton and ImportCandidateRow (present)
    ViewModels/
  Outfits/
    Views/
    ViewModels/
  Discovery/
    Views/
    ViewModels/
  Profile/
    Views/
    ViewModels/
  firebase/AuthPage.swift existing authentication, retained for now
backend/schemas/          JSON examples, contract map, validation harness
```

Use descriptive `View` and `ViewModel` suffixes consistently in new code. Existing filenames remain authoritative until explicitly moved. Views render state and emit actions; view models coordinate state; injected service adapters perform I/O. Previews use fixtures and do not access production Firebase. Team names are ownership labels, not duplicate model hierarchies. SideQuest's branch policy is not adopted by reference.

## Proposed data model

For the first closet milestone, `ClothingItem` has six fields and no schema version. Other proposed records currently have `schemaVersion: 1`; leads must decide their migration policy before those records are stored. Owned records have `ownerId` (posts use `authorId`). Write timestamps with server timestamps, decoding them to dates in domain models. Use Storage object paths as canonical media references instead of assuming a permanent download URL. Keep UI selection, loading, drag gestures and temporary errors out of persisted entities.

| Entity | Minimum fields beyond ID/version | Visibility |
| --- | --- | --- |
| UserProfile | username, displayName, avatarPath?, createdAt | Signed-in community profile; no email or measurements |
| ClothingItem | ownerId, name, category, imagePath, createdAt | Owner only |
| Outfit | ownerId, name?, placements, createdAt, updatedAt | Owner only |
| Post | authorId, caption, outfitSnapshot, mediaPath, createdAt | Signed-in community |
| SavedPost | ownerId, postId, createdAt | Owner only |
| ImportDraft | ownerId, payload kind, temporary media, candidates, status, importId | Local/private draft, not a published post |
| Avatar, later | ownerId, appearance parameters, optional measurements with units | Owner only |
| PreferenceEvent, later | ownerId, event type, target type/ID, occurredAt | Owner only |

`category`: `tops`, `pants`, `skirts`, `dresses`, `shoes`, `outerwear`, `accessories`, `other`.

Wishlist destinations and import-source metadata belong to later import work in `ImportSchema.swift`. They are not required to save a manual closet item.

`placements`: array of item ID, normalized center x/y, normalized width, rotation in degrees, and layer order. Store a placement schema version with the outfit. Render using aspect ratio; avoid saving device-specific point coordinates.

### Reference and deletion policy

Private outfits reference owned clothing IDs. If a clothing item is deleted, the editor shows a missing-item state and asks the user to remove or replace it before publishing. A published post contains a snapshot of the garment display metadata and separate publishable media. Saving a post creates a relationship, not a copy into the user's closet. If the author deletes a post, it disappears from saved-post results with a removed-content state.

Do not make private closet objects public to support feed images. Generate separate post media only with the user's publish action. Define media deletion and orphan cleanup before enabling post deletion. A public snapshot must not contain the original full-resolution capture, body measurements, email or other private metadata.

### Example serialized item

Illustrative JSON representation; production Firestore timestamps use its timestamp type.

```json
{
  "id": "item_001",
  "ownerId": "user_a",
  "name": "Blue shirt",
  "category": "tops",
  "imagePath": "users/user_a/items/item_001/original.jpg",
  "createdAt": "2026-09-28T19:00:00Z"
}
```

### Example published snapshot

```json
{
  "id": "post_001",
  "schemaVersion": 1,
  "authorId": "user_a",
  "caption": "Today's outfit",
  "mediaPath": "posts/user_a/post_001/composite.jpg",
  "outfitSnapshot": {
    "name": "Monday",
    "items": [{"sourceItemId": "item_001", "name": "Blue shirt", "category": "tops", "mediaPath": "posts/user_a/post_001/item_001.png"}]
  },
  "createdAt": "2026-09-28T19:10:00Z"
}
```

## Proposed backend paths

- `users/{uid}`: community-safe profile fields only.
- `users/{uid}/items/{itemId}` and `users/{uid}/outfits/{outfitId}`: private ownership-scoped records.
- `users/{uid}/savedPosts/{postId}`: deterministic IDs for idempotent save/unsave.
- `posts/{postId}`: publishable snapshots readable by signed-in users, author-writable.
- Storage `users/{uid}/items/{itemId}/...`: private item media.
- Storage `posts/{uid}/{postId}/...`: separately published media under author ownership.

Rules must check auth, ownership, immutable owner IDs, allowed fields and media ownership. Client filtering is not authorization. Cross-user read/write tests, reference validation, storage MIME/size limits and cleanup behavior are foundation deliverables, not assumptions. Storage and Firestore writes are not one atomic operation; retry with stable import/item IDs and compensate for failed metadata writes.

Feed query: order by createdAt descending with document ID as a tie breaker, limit 20, cursor pagination. Declare and version any indexes the chosen queries require. Search starts with a documented constrained query contract; arbitrary substring/full-text search is not assumed to be provided by the database.

## Proposed service boundaries

Every I/O operation is `async throws`. Authentication comes from the session; a caller-supplied owner ID never grants authorization. Return typed domain errors such as unauthenticated, forbidden, invalidInput, unsupportedSource, noDetection, offline and unavailable. Cancellation must stop UI work and avoid publishing partial results.

| Service | Operations and outputs | Contract |
| --- | --- | --- |
| SessionStore | observe user, sign in/out | Clear cached private data when user changes |
| ClosetRepository | list(category?, cursor) -> page; save(draft, importId) -> item; delete(id) | Owner scope; stable IDs make retries safe |
| ExtractionService | extract(image) -> candidates | Candidate IDs, crop/mask, suggested category/tags; empty result recoverable |
| StorageService | upload(image, ownedPath) -> media reference; delete(reference) | Typed media validation and cleanup |
| OutfitRepository | save(placements, name?) -> outfit; list(cursor) -> page | Validate item ownership and missing references |
| PostRepository | publish(outfitId, caption) -> post; feed(cursor) -> page; delete(id) | Create authorized snapshot; no private media references |
| SavedPostRepository | setSaved(postId, Bool); list(cursor) -> page | Idempotent relation; handle deleted post |
| UserRepository | getProfile(id); updateOwnProfile(draft) | Separate profile from auth credentials |
| ImportCoordinator, next | accept(payload) -> draft; confirm(selectedDrafts) -> items | Share, camera and library reuse confirmation/persistence |
| SearchService, next | search(query, filters, cursor) -> result page | Explicit dataset and supported matching semantics |
| RecommendationService, later | similar(item/image, limit) -> scored candidates | Corpus IDs, score, provenance, and optional verified product URL |

Provide mock success, empty, delayed, no-detection and failed responses before connecting views to Firebase. Review the provided Swift schema templates, optional fields and date handling in lead issue #49. The clothing and outfit function protocols include default Firestore save/fetch implementations. Dependency-injected mocks and the broader import and closet flows remain to be implemented.

## Ingestion state machine

`source selection -> draft received -> processing -> review -> saving -> saved`

Processing can transition to retry or manual crop. Review allows item-level select/deselect and metadata correction. Cancel discards temporary assets. Saving failures retain the draft and selected IDs. Only confirmed items are persisted. The share extension queues an authenticated-user-bound payload in an App Group; it must not assume arbitrary control over the containing app's launch behavior. Expiration, sign-out/user changes and duplicate deliveries must be handled before release.

## Assigning this work

This document explains the broader system, not the expected size of a student task. Leads own unresolved choices and multi-step integrations. Students use the [small-ticket backlog](backlog.md). Follow [officer guidance](officers/README.md) before turning any proposed service into an assignment.

## Approved first implementation path

Photo-library selection and manual name/category entry come first. Views display supplied values and report interactions; view models hold screen state and call functions; Firebase functions perform individual reads/writes; Common/Models defines records. Leads connect these into the first closet flow. Later extraction can supply suggestions to that same form. See [the roadmap](delivery-plan.md).

## Live retailer catalog

`FirebaseCatalogService` reads at most 200 `catalogProducts` documents for authenticated Discovery browsing. `RetailCatalogRecord` maps the catalog envelope into `CatalogProduct` while preserving nested `RetailProduct` photos, descriptions, options and offers. The For You feed adds a retailer shelf and a searchable full catalog without changing outfit/Friends routing. Catalog records remain separate from owned clothing and wishlist confirmation. Client catalog writes are denied. See [retailer implementation](retailer-import-implementation.md).

## December 1: catalog and account-data boundaries

Firestore `catalogProducts` is the normal app catalog source. The client reads
all pages (200 records per request, ordered by document ID), filters active records
and resolves cutout references against the local asset cache or an HTTPS URL. The
287-product bundled pack is an image/vector cache, not an account seed or an
authoritative membership list. Photo matching consults Firestore membership before
returning locally indexed suggestions; manual product search uses cloud metadata.
A cloud error is surfaced rather than silently falling back to fixture products.

New accounts start with empty closets, outfits and follow lists. Debug builds do
not seed data automatically. `-seedDemoCloset`, `-seedClosetFixture` and
`-seedFriendsFixture` require an explicitly mocked session; normal Firebase
authentication never activates them. Existing user data is not deleted.

New posts use the authenticated Firebase UID through `FirebasePostPublisher`;
Firestore rules reject author impersonation and allow only the author to delete
a post. Catalog publishing no longer manufactures posts or prunes unrelated
products. By Neal's explicit instruction, existing demo posts remain untouched
until real-author mappings are supplied. The shared public feed may therefore
still contain those historical demo posts; they are not newly seeded account data.

## Custom profile photos (December 1, 2026)

The profile editor selects an image through PhotosPicker and previews it before
Save. `ProfilePhotoModel` re-encodes it as an orientation-corrected, metadata-free
JPEG with an 800 px maximum dimension. `UserProfileStore` uploads through the
injected `ProfilePhotoFunctions` service, then persists the returned Storage path
in the existing `users/{uid}.avatarPath` field. No Auth photoURL or external image
hosting is used. Own and author profile headers load that path with the authenticated
Firebase Storage SDK and fall back to initials when unavailable.

Profile media lives at `profilePhotos/{uid}/{UUID}.jpg`, separate from private
closet images and try-on avatars. Storage rules allow only the owner to upload or
delete, allow signed-in members to read, and limit uploads to nonempty JPEGs of at
most 2 MiB. Each replacement gets a new path; a failed Firestore save triggers
best-effort cleanup of the new image, and a successful save triggers best-effort
cleanup of the previous image. Failed cleanup can leave an orphan object; there is
no server cleanup job yet. Photo selection and dismissing without Save never upload.

The Storage rule was deployed to `out-fitted` on December 1, 2026 after confirming
it was the only difference from the live Storage rules. Emulator checks reproduce
the old permission denial and pass with the new rule. Live testing also exposed
Firestore's immutable `createdAt` check rejecting a timestamp re-encoded through
Swift `Date` because its nanoseconds changed. Profile upserts now use a transaction
that preserves the exact existing Firestore timestamp, without relaxing the rules.

A normally signed iOS 27 simulator run with the existing real test-account session
selected a sample landscape photo, saved it successfully, displayed it on the profile,
and loaded the same photo after terminating and relaunching the app. A server read
confirmed the new `avatarPath` and unchanged original `createdAt`. All 12 profile/social
regression tests pass, including timestamp precision, replacement and failed-save
cleanup; the 23 emulator rules tests passed before deployment. Cross-account UI
rendering and physical-device upload remain untested. SwiftLint is not installed on
the verification machine.
