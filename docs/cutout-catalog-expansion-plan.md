# Cutout catalog expansion plan

Plan, November 30, 2026. Owner: `lead`. Builds on [cutout-catalog-plan.md](cutout-catalog-plan.md),
which sets the quality bar (Q1–Q7). Nothing here changes that bar.

## Result (November 30, 2026)

71 reviewed cutouts appended to the bundled pack (214 → 285): outerwear +12, pants +16,
shoes +15, skirts +15, tops +13. Firestore was not changed. Folded shirts and trousers from
Taylor Stitch were rejected. Piece C was identified from a search listing as a men's dark blue
checked relaxed-fit cotton shirt.

Follow-up the same day (285 → 287): the owner supplied reference photos for `hm-1341392001`
(Relaxed-Fit Cotton Shirt, H&M) and `nike-416355-102` (Air Monarch IV, Nike). At the owner's
request `3sixteen-9789144334577` (the dark rinse closest to the owner's test photo) is relabelled
"Japanese Selvedge Jeans" by Croosh; its image is still the 3sixteen packshot. All three have source `manual-reference`.

Look-alike product ids:

| Piece | Ids |
|---|---|
| A, Air Monarch IV | `shoe-palace-8822994862286`, `notre-15527846379631`, `shoe-palace-8836709023950`, `shoe-palace-8826501529806`, `a-ma-maniere-10411532091573` |
| B, selvedge jeans | `left-field-10229894971462`, `left-field-10261352775750`, `left-field-10360592924742`, `left-field-7129729564742`, `3sixteen-9789144334577` |
| C, checked shirt | `corridor-15312496820587`, `3sixteen-9682866798833`, `everlane-7994253705302`, `everlane-7994253541462`, `aime-leon-dore-7651493576801` |

The A picks are white or silver retro runners in side profile, mostly with navy accents; no
Monarch-style leather trainer with a qualifying packshot was found.

The sections below are the plan as written before the pass.

## Starting point (observed)

`dressed/Resources/CatalogPack.bundle/index.json` holds **214** cutouts, not ~150:

| Category | Count |
|---|---|
| accessories | 37 |
| outerwear | 35 |
| tops | 34 |
| dresses | 32 |
| shoes | 30 |
| pants | 24 |
| skirts | 22 |

The bundle is about 21 MB as WebP, so roughly 100 KB per item.

## Goal

1. Add **5 look-alike cutouts for each of 3 reference pieces** (15 total). These are similar
   products, not the reference products' own images. The app shows them as "Similar to …"
   and never as an exact match.
2. Grow the whole catalog with the same pipeline, weighted toward the thinnest categories.

The look must match the current closet grid: one product, front-facing, evenly lit,
transparent background, centred at 84% of a 1024 px canvas on `DSColor.tile`.

## The three reference pieces

| # | Reference | What to look for in look-alikes |
|---|---|---|
| A | Nike Air Monarch IV, style 416355-102 (White / Midnight Navy / Metallic Silver) | Chunky "dad" trainer, white leather upper with navy overlays, thick white cupsole. Side profile shot of a single shoe or a pair, matching the sneaker tile already in the closet. |
| B | Croosh Market "Japanese Selvedge Jeans" | Raw or rinse indigo selvedge denim, straight or slightly tapered leg, mid/high rise. Flat lay, front view, with the full leg in frame. *The product page returned HTTP 429 during planning, so the exact wash and fit still need a check by eye.* |
| C | H&M 1341392001 | **TBD.** H&M returned HTTP 403 during planning. Eric to confirm what the item is (garment type, colour, fit) before sourcing. |

### Where to source them

The pipeline (`backend/catalog/cutouts/build.py`) reads public Shopify feeds
(`/products.json`). Each candidate store must be checked for a working feed **and** plain
studio packshots before it goes into `STORES`. Candidates, all unverified:

- **A, trainers:** Kith and Aimé Leon Dore (already in `STORES`; both carry New Balance and
  similar retro trainers, often shot on plain backgrounds). Add `shoes` to Kith's allowed
  categories. If neither yields 5, look for another Shopify sneaker shop with plain white
  side-profile packshots.
- **B, selvedge denim:** small denim brands that shoot flat lays on white, for example
  3sixteen, Naked & Famous, Rogue Territory. Also re-check Stüssy and Aimé Leon Dore jeans.
- **C:** pick stores after the item is identified. COS / Arket / Uniqlo are not Shopify, so
  they need a separate connector, which is out of scope for a 30-minute pass.

Products without a qualifying studio image are dropped. For each piece, pick **5** from the
passing cutouts that are closest in colour and silhouette, so the import matcher has
near-neighbours for it.

## How many to add in about 30 minutes

**Recommendation: add 60–80 cutouts, for roughly 275–295 total.** That covers the 15
look-alikes plus about 50–65 more, aimed at pants and skirts.

Why that number:

- Automatic steps (feed download, cutout, pack) take minutes. The limiting step is the
  **mandatory review by eye** on grey and on black.
- On the last run, only a fraction of candidates passed the automatic checks. Assume about
  a third pass, so 60–80 approved needs about 200–250 candidates from 3–5 new or widened
  stores.
- Reviewing 100–150 passing tiles across contact sheets is about 10–15 minutes if
  done carefully. Faster than that and halos and crops get through.
- Bundle size grows by about 6–8 MB, which is acceptable.

Suggested mix of the 60–80:

| Category | Add | Reason |
|---|---|---|
| shoes | 5 (piece A) + 5 | dad trainers are a gap |
| pants | 5 (piece B) + 10–15 | thinnest after skirts; jeans are under-represented |
| C's category | 5 (piece C) | TBD |
| skirts | 10–15 | thinnest category |
| tops, outerwear | 5–10 each | everyday staples |
| dresses, accessories | 0–5 | already healthy |

Going well beyond ~300 in one pass isn't worth it: review quality drops, and Q7 (consistent
look across the set) gets harder with every new store.

## Steps (30-minute pass)

Follow [`backend/catalog/cutouts/README.md`](../backend/catalog/cutouts/README.md).
Keep feeds and images outside the repository.

| Time | Step |
|---|---|
| 0–5 min | Confirm piece C with Eric. Check 3–5 candidate stores for a working `products.json` and clean packshots. Add the passing stores to `STORES` with only the categories they shoot well. |
| 5–12 min | Save feeds, then run `build.py` on the new feeds only. Automatic rejects go to `rejected/` with a reason. |
| 12–25 min | `sheet.py --include-flagged`. Review every tile on grey and on black. Record rejects and category fixes in `curation.json`. Tag the 5 picks per reference piece. |
| 25–30 min | `pack.py` over old plus new approved cutouts, copy the bundle into `dressed/Resources/`, and do a quick simulator check of the closet grid, Discovery and search. |

**Out of the 30 minutes and needing separate approval:** `publish_firestore.py --apply`,
which replaces `catalogProducts` in `out-fitted`. Run the dry run first.

## Quality guardrails for new stores

- One product per image. No model, hanger, mannequin stand, box or tag card (Q1).
- Shoes: same angle as the existing shoe tiles (side profile, toe to the right where
  possible). Reject top-down and sole shots.
- Jeans: full-length front flat lay. Reject folded, cuffed-only or back views.
- Reject off-white or tinted backdrops that leave a fringe, even if they pass the automatic
  check.
- If a new store's tiles look different from the rest on the contact sheet (lighting,
  scale, saturation), drop the store rather than fix individual images (Q7).

## Verification

- `backend/catalog` tests pass after any change to `build.py`.
- `index.json` count and per-category counts match the approved list.
- Simulator, signed in with the test account (no mock flags): closet grid, Discovery and
  catalog search show only clean cutouts, and an import of a photo containing each reference
  piece suggests at least one of its 5 look-alikes in the top 3.
- Report anything not checked, including physical-device import.

## Open questions

- What is H&M 1341392001? (blocks piece C)
- Exact wash and fit of the Croosh jeans (page was rate-limited).
- Should the 15 look-alikes also be used in a demo post in `demo_posts.json`?
