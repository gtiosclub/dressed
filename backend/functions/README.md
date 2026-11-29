# Firebase Functions — parallel outfit composite prefetch (optional; requires Blaze)

**Preferred path without Blaze:** [`supabase/README.md`](../../supabase/README.md) — Edge Function writes the same Firestore/Storage cache; iOS calls it after `ClosetCloudSync`.

When a signed-in user saves a closet item to `users/{uid}/items/{itemId}` (via `ClosetCloudSync`),
**`prefetchOutfitsOnClosetItemCreated`** runs:

1. Loads the full closet + try-on avatar profile (`users/{uid}/tryOn/profile`).
2. Builds **all** outfit combinations that include the new item (one garment per slot: top / bottom / shoes / optional headwear).
3. Skips combos that already have `outfitComposites/{cacheKey}` with `status: ready`.
4. Calls OpenAI **in parallel** (`p-limit`, default **8** concurrent).
5. Writes every PNG to Storage + Firestore metadata + `outfitCacheIndex.cachedKeys` **as each job finishes** (not one big batch at the end).

## Secrets & environment

| Param | Where | Purpose |
| --- | --- | --- |
| `OPENAI_API_KEY` | Firebase secret | Images API |
| `OUTFIT_PARALLEL_LIMIT` | Functions env (optional) | Default `8` |
| `OUTFIT_MAX_COMBOS` | Functions env (optional) | `0` = no cap (all combinations); set e.g. `48` to limit cost |

Set the secret before deploy:

```sh
cd backend/functions && npm install
firebase functions:secrets:set OPENAI_API_KEY --project out-fitted
firebase deploy --only functions:prefetchOutfitsOnClosetItemCreated --project out-fitted
```

Also deploy **Firestore**, **Storage** rules (try-on profile + canonical PNG paths).

## Client prerequisites

1. User **signed in** (`ClosetCloudSync` / `TryOnCloudSync`).
2. **Avatar** created once (uploads `users/{uid}/tryOn/canonical.png` + profile doc).
3. **Firebase Storage** enabled on the project.
4. Closet item: JPEG at `users/{uid}/items/{itemId}/original.jpg` + Firestore item row.

## Cost / scale warning

“All combinations” is `|tops| × |bottoms| × |shoes| × |headwear?|` for combos containing the new piece.
Use `OUTFIT_MAX_COMBOS` in production until budget is approved.

The iOS client still prefetches up to 24 combos locally when offline from cloud; the function is the authoritative parallel batch for signed-in users.