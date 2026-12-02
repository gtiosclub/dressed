# Firebase Functions — parallel outfit composite prefetch (requires Blaze)

Requires **Node.js 22** in `package.json` `engines` (Firebase no longer deploys Node 20).

Set secret **`OPENAI_API_KEY`** before deploy (CLI is interactive, or pipe your key):

```sh
cd backend/functions && npm install
firebase functions:secrets:set OPENAI_API_KEY --project out-fitted
# or: printf '%s' "$OPENAI_API_KEY" | firebase functions:secrets:set OPENAI_API_KEY --project out-fitted --data-file -
firebase deploy --only functions:prefetchDefaultOutfits,functions:prefetchOutfitsOnClosetItemCreated --project out-fitted
```

Also deploy **Firestore** and **Storage** rules from the repo root.

## `prefetchDefaultOutfits` (callable, Firebase Auth)

iOS calls this after avatar + closet seed when the Run scheme sets **`FIREBASE_BLAZE_PREFETCH=1`**.

- Body: `{ "combos": [["garmentId", "…"], …] }` — unique sorted ids per row, min 2 garments.
- Server parallel OpenAI (default **4**, env `OUTFIT_DEFAULT_PARALLEL`).
- Caps **4** combos per call (`OUTFIT_DEFAULT_MAX_COMBOS`).
- Writes `users/{uid}/outfits/{cacheKey}.png` + `outfitComposites/{cacheKey}` matching `OutfitCompositeRecord`.
- Avatar from `users/{uid}/tryOn/profile` (`canonicalStoragePath` Storage path or HTTPS).
- Closet garment bytes from Firestore `items` `imagePath` (Storage path or HTTPS).

## `prefetchOutfitsOnClosetItemCreated` (Firestore trigger)

When a signed-in user saves a closet item to `users/{uid}/items/{itemId}` (via `ClosetCloudSync`),
**`prefetchOutfitsOnClosetItemCreated`** runs:

1. Loads the full closet + try-on avatar profile (`users/{uid}/tryOn/profile`).
2. Builds **all** outfit combinations that include the new item (one garment per slot: top / bottom / shoes / optional headwear).
3. Skips combos that already have `outfitComposites/{cacheKey}` with `status: ready`.
4. Calls OpenAI **in parallel** (`p-limit`, default **8** concurrent). Max wall time **540s** (Firestore trigger limit).
5. Writes every PNG to Storage + Firestore metadata + `outfitCacheIndex.cachedKeys` **as each job finishes** (not one big batch at the end).

## Secrets & environment

| Param | Where | Purpose |
| --- | --- | --- |
| `OPENAI_API_KEY` | Firebase secret | Images API |
| `OUTFIT_PARALLEL_LIMIT` | Functions env (optional) | Default `8` |
| `OUTFIT_MAX_COMBOS` | Functions env (optional) | `0` = no cap (all combinations); set e.g. `48` to limit cost |

## Client prerequisites

1. User **signed in** (`ClosetCloudSync` / `TryOnCloudSync`).
2. **Avatar** on try-on profile create (`TryOnCloudSync.syncCurrentLocalAvatar` → Storage `users/{uid}/tryOn/canonical.png` + `tryOn/profile` when Blaze scheme flag is set).
3. **Firebase Storage** enabled on the project.
4. Closet item: JPEG at `users/{uid}/items/{itemId}/original.jpg` + Firestore item row (Blaze sync path in `ClosetCloudSync`).
5. Scheme env: `FIREBASE_BLAZE_PREFETCH=1` (no ImgBB required for avatar/closet when using Storage).

## Cost / scale warning

“All combinations” is `|tops| × |bottoms| × |shoes| × |headwear?|` for combos containing the new piece.
Use `OUTFIT_MAX_COMBOS` in production until budget is approved.

The iOS client still prefetches up to 24 combos locally when offline from cloud; the function is the authoritative parallel batch for signed-in users.

## Catalog matching

`catalogMatchingConfiguration` controls rollout and `matchCatalogProducts` validates Firebase Auth, applies shared pilot limits, invokes a private FashionSigLIP worker using Google service identity, and filters results against active Firestore catalog records. No client API keys are required. Deploy only these callables when changing matching. See [setup, evaluation and rollback](../recognition/PRODUCT_MATCHING.md).
