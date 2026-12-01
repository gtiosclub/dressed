# Cutout-only catalog, demo posts and catalog-based import

> December 1 update: the current implementation uses Firestore for catalog membership, with bundled cutouts/vectors as a cache. New accounts start empty. The demo-post seeding and catalog-pruning steps below are historical plans and are superseded: existing demo posts stay unchanged pending actual-author mappings; catalog publishing must not create or delete posts. See [architecture](architecture.md#december-1-catalog-and-account-data-boundaries).

Plan, November 29, 2026. Owner: `lead`.

## Status (November 29, 2026): implemented on branch `feature/cutout-catalog`

| Area | Result |
|---|---|
| Catalog | 214 reviewed studio cutouts: accessories 37, dresses 32, outerwear 35, tops 34, shoes 30, pants 24, skirts 22. Sources: Toteme, Everlane, Aimé Leon Dore, Stüssy, Hill House Home, Mansur Gavriel, Cuyana, gorjana, Kith, Outdoor Voices. Built with [`backend/catalog/cutouts`](../backend/catalog/cutouts/README.md). |
| Firestore | `catalogProducts` replaced with the same 214 records (the 80 old records were deleted; a backup was saved off-repo first). 13 demo posts written under `dressed_demo`. The two broken `@test` posts and their like record were deleted. |
| App | Discovery and search read the bundled pack and show only cutouts, framed like closet tiles. Feed tiles whose photo cannot load are removed instead of showing "Post image unavailable". Photo import saves only catalog cutouts; matching combines the visual feature print with colour. |

**Deviation from the plan: no Firebase Storage.** The `out-fitted` project is on the Spark
plan with billing off and has no Storage bucket, so cutouts (21 MB as WebP) and demo post
photos ship in the app (`dressed/Resources/CatalogPack.bundle`, `DemoPosts.bundle`) instead
of Storage. This is also why every real post's photo was unavailable: its upload had nowhere
to go. **Users cannot publish posts with photos until the project has a Storage bucket**
(Blaze plan); that is a decision for the project owner.

**Verification:** 97 unit tests pass (one test was already skipped). Four XCUITests in
`dressedUITests/CatalogCutoutUITests.swift` pass against the real signed-in test account (no
mock flags): Discovery For You and Friends show no unavailable posts, a product page opens,
and photo import offers and saves catalog cutouts only. SwiftLint is not installed on the
verifying Mac and was not run. Physical-device import (on-device embedding) was not tested.

## Quality bar

**Every garment image in the app is a clean studio cutout, or it doesn't ship.** This covers the catalog, Discovery, search results, import matches and new closet items. The reference is the seeded closet set (`dressed/PreviewContent/Preview*.imageset`): a single product, front-facing, evenly lit, on a fully transparent background, sitting on the grey `DSColor.tile`.

A cutout passes only if **all** of the following hold:

| # | Criterion | How it is checked |
|---|---|---|
| Q1 | The product only: no person, skin, hair, hanger, mannequin, tag card, prop or packaging | Vision face, human and hand detection on the source; skin-tone pixel check on the cutout; human review |
| Q2 | Fully transparent background: no halo, shadow, floor or colour fringe | Alpha must be 0 outside the mask and 1 inside, with only a thin edge band in between; corner and border pixels all alpha 0; no near-background colours along the edge |
| Q3 | Clean edges: smooth, anti-aliased, no jagged steps, bites or stray islands | Count of connected alpha components = 1 (allow small fragments only for jewellery chains and laces); edge-roughness score; human review at 3× zoom |
| Q4 | Complete garment: nothing cropped by the frame | Mask bounding box ≥ 2% from every image edge |
| Q5 | Studio presentation: flat lay or ghost mannequin, front-facing, product centred, not folded into an unreadable shape | Source-photo selection rules (below) plus human review |
| Q6 | Resolution: long side ≥ 1200 px before downscale; exported at 1024 px long side, PNG, padded to a consistent margin | Script check |
| Q7 | Visual consistency across the set: similar scale in the tile, similar lighting, no heavily stylised or off-white product shots | Contact-sheet review, by category |

**Human review is mandatory.** No cutout is uploaded until it has been seen in a contact sheet at the app's real tile size **and** at 3× zoom on both the grey tile and pure black (black exposes white halos). Anything doubtful is rejected, not "fixed later". Fewer, perfect items beat more, decent ones.

## Current state (observed)

- `catalogProducts` in Firestore (project `out-fitted`) holds roughly 80 products from Princess Polly, Lucy & Yak, tentree and Allbirds, built by `backend/catalog/seed_retail_catalog.py`. Their `imageURL` values are retailer photos, often worn by models with a background. `cutoutImageURL` exists in the schema but isn't filled in.
- `CatalogProduct.displayImageURL` (`dressed/Common/Models/CatalogSchema.swift:23`) falls back to the raw `imageURL`, which is how unedited photos reach Discovery.
- `backend/catalog/build_catalog_pack.py` cuts garments out of **photos of people wearing them** with a clothes-parsing model. That approach can't meet the quality bar and is replaced below.
- Import review: `SharedImportReviewView.accept` (`dressed/Camera/Views/SharedImportReviewView.swift:236`) keeps "the person's own crop" as the closet image even when a catalog match is chosen. Unselected suggestions can also be saved from the photo, through "Add Piece Manually" and the outline editor.
- Discovery shows "Post image unavailable" for two real posts by `@test` whose `composite.jpg` can't be loaded. The three demo posts (`authorId == "dressed_demo"`) only render because `FirebasePublishedPostImageLoader` swaps in bundled assets.

## Decisions (agreed with Eric, November 29, 2026)

1. **Image rights:** not a blocker for this prototype. Quality is the deciding factor. Known risk: retailer images aren't licensed for public redistribution, so this must be revisited before any public release.
2. **Test posts:** the two broken `@test` posts may be deleted from Firebase.
3. **Existing closet items** already saved from photos stay as they are. No migration.
4. **Docs:** update as needed. Catalog search replaces drawn outlines as the "manual fallback" the import rules require.

## Workstream 1: clean-cutout catalog

**Target:** 15–30 approved cutouts per category for tops, pants, skirts, dresses, shoes, outerwear and accessories. The hard floor is 10 per category. Matching against 5 options gives poor suggestions, so 5–10 is not enough.

### 1a. Source photos that are already product-only

Cutting garments off a person always leaves cuts like the ones in the current closet. Start instead from the retailer's own product shots.

- Use each product's full Shopify gallery (`/products/<handle>.json`), not just its first image. Most retailers include a flat lay or ghost mannequin shot on a plain background.
- Choose the image per product with these rules, in order:
  1. Reject any image where Vision detects a face, body or hand.
  2. Prefer a near-uniform border: sample a 4% frame; low variance and near white or light grey.
  3. Prefer front-facing images, those with the largest single foreground object, and the highest resolution.
- **Widen the source list.** The current retailers mostly shoot on models. Add stores known for consistent flat lay or ghost mannequin photography, including the brands behind the current closet references: COS, Uniqlo, Everlane, Arket, & Other Stories, Aritzia, Mejuri (jewellery), Nike and New Balance (shoes). Confirm per store that it has a product JSON or structured feed and clean studio shots before adding a connector.
- Products without a qualifying studio image are **dropped**, never "best effort".

### 1b. Background removal

Run several matting engines on each chosen image and keep the best result that passes the automatic checks:

1. Apple Vision `VNGenerateForegroundInstanceMaskRequest`: local and free. Near perfect on plain studio backgrounds.
2. BiRefNet (high-resolution matting, open source, run locally through `rembg` or its reference code). Strongest open-source edge quality on fine detail such as knit fuzz, chains and laces.
3. A paid API (remove.bg or Photoroom) **only** for images where 1 and 2 fail but the source is good. At about 50 images the cost is small; confirm current per-image pricing before the first paid call.

Post-processing, applied consistently:

- Decontaminate edge colours so white-background bleed doesn't leave a light fringe.
- Remove islands smaller than 0.2% of the mask area (jewellery is exempt; review it by eye).
- Trim to the alpha bounding box, then pad onto a square canvas so the product fills about 80% of the long side. This gives uniform scale in the grid.
- Export as 1024 px PNG with sRGB colour and premultiplied-safe alpha.

### 1c. Automatic checks and contact sheet

- Run checks Q1–Q4 and Q6 from the quality bar. Any failure moves the image to a `rejected/` folder with the reason.
- Generate an HTML contact sheet grouped by category. It shows every passing cutout on `DSColor.tile` at real tile size, at 3× zoom, and on black. Each one has approve and reject controls, which write `review.json`.
- **Only approved cutouts continue.** Repeat with new sources until every category meets the target.

### 1d. Publish (writes to `out-fitted`)

- Upload approved PNGs to Firebase Storage at `catalog/cutouts/{productId}.png`. Add a Storage rule that lets signed-in users read; writes come from the admin script only.
- Update `catalogProducts`:
  - Set `cutoutImageURL` (https download URL) on approved products.
  - **Delete products that have no approved cutout.** Use `upload_catalog_seed.py` with a dry run first, then `--apply`.
- Rebuild the matching pack (`index.json`, `vectors.bin`, `cutouts/`) from the **approved cutouts**, so import matches show exactly the same images as Discovery. Replace the person-parsing step in `build_catalog_pack.py` with a step that reads the approved set.

### 1e. App changes

- Make `CatalogProduct.displayImageURL` return only `cutoutImageURL`.
- Discovery retail tiles, search results and product detail **hide** any product without a cutout. They never show `imageURL`, and never show a placeholder in place of a product.
- Show cutouts with `.scaledToFit()` and consistent padding on `DSColor.tile`, matching the closet grid, not `.scaledToFill()` crops.
- Add a short fade-in on load, consistent with the closet grid, so placeholders don't flash.

## Workstream 2: no more "Post image unavailable"

- **Delete the two `@test` posts** (`37a3aa7a-…`, `6fbc428b-…`), including their comments, likes and Storage objects. Approved.
- **Seed 8–12 demo posts** through an admin script, as author `dressed_demo` with a seeded profile:
  - Upload real outfit photos to the canonical path `posts/dressed_demo/{postId}/composite.jpg` so they load exactly like user posts.
  - The photos don't need to be cutouts but must meet a photo quality bar: well lit, in focus, a full outfit visible, at least 1080 px on the short side, and visually consistent with the existing `DemoFront*` and `DemoOutfitPhoto*` images.
  - Each post's item snapshot references approved catalog cutouts, so the post detail breakdown is cutouts too.
- **Remove the bundled-asset swap** in `FirebasePublishedPostImageLoader` once seeded posts load from Storage.
- **Fallback:** if a post's image fails after one retry, **drop that tile from the grid and the Friends rail.** "Post image unavailable" is never shown in the feed. A post the user opens directly can keep a quiet error state.

## Workstream 3: import flow (photo → catalog cutouts)

From the provided mockup (camera → share to Dressed → import).

1. **Capture or share.** Camera or Share to Dressed opens the photo. On-device recognition finds pieces (for example "3 of 3") and highlights each region on the photo.
2. **Per-piece match.** For the selected piece:
   - Show the **top 3 catalog cutouts** as rows: cutout thumbnail, product title, brand.
   - Below them: "None of these? Find it yourself" opens catalog search, which also shows cutouts only.
   - Footer: **Back**, a strip of the cutouts chosen so far, and **Skip** (nothing chosen) or **Next** (once a cutout is chosen).
   - **There is no "use my photo" option.** The photo is only a query; its pixels never enter the closet.
3. **Import summary.**
   - Shows a grid of the chosen cutouts, then a list with per-row "…" actions (change, remove).
   - **Import as Outfit** saves the pieces and an outfit made of them.
   - **Import as Individual Pieces** saves the pieces only.
   - **Find More** adds another piece through catalog search.
4. **Save.**
   - The closet item's image is the **catalog cutout PNG**, copied into local closet storage, with name and category from the product.
   - The review keeps the "Similar to …" source note; the app never claims an exact product match.
   - `ClothingItem` keeps its six milestone fields. No product ID is added.
5. **Remove** "Add Piece Manually", the region editor, the outline drawing tool and the photo-crop save path from import. Catalog search is now the manual fallback.
6. **Matching quality.**
   - Matching uses the cutout pack (Workstream 1d).
   - The simulator needs the Mac bridge (`backend/recognition/local_service.py --apple-vision`). Devices embed on-device.
   - Recognition only has to locate and classify pieces well enough to build a query; it no longer has to produce a presentable cutout.
7. **Existing closet items** stay as they are (Decision 3).

## Docs to update when each workstream lands

- `docs/IOS_DEVELOPMENT.md`: remove the outline and "Add Piece Manually" instructions; describe the catalog-match import and the cutout pack.
- `docs/product-scope.md` and `docs/data-roadmap.md`: import now saves catalog cutouts, not user crops.
- `backend/catalog/README.md`: the new cutout pipeline, quality checks, review contact sheet and publish steps.
- `AGENTS.md`, under implementation boundaries: the manual fallback for failed extraction is catalog search.
- `docs/README.md`: link to this plan.

## Order of work

Each step goes on its own topic branch and PR.

| Step | Work | Touches Firebase? |
|---|---|---|
| 1 | Cutout pipeline, automatic checks and contact sheet; iterate sources until every category meets the target | No, local only |
| 2 | Eric approves the contact sheet | No |
| 3 | Upload cutouts, add the Storage rule, update and prune `catalogProducts`, rebuild the pack | **Yes** |
| 4 | App: cutout-only Discovery and search | No |
| 5 | Delete `@test` posts, seed demo posts, add the feed fallback, remove the asset swap | **Yes** |
| 6 | Import flow redesign (Workstream 3) | No |
| 7 | Docs updates | No |

## Verification

- **Automatic:** pipeline unit tests (selection rules, alpha checks, padding); the existing `backend/catalog` tests; app unit tests for cutout-only filtering and the save path that uses the catalog image.
- **Visual:** simulator screenshots, through real test-account sign-in without mock flags, of:
  - Discovery For You and Friends
  - Discovery search
  - Closet after an import
  - The full import flow from both Camera and Share to Dressed
- **Done when:** a full scroll of Discovery and every catalog search category shows **zero** raw photos, backgrounds or placeholders, and an import from a real outfit photo produces only catalog cutouts in the closet. Report anything not checked.
