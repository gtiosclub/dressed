# Supabase outfit prefetch (optional / not used by iOS today)

> **Current pipeline:** the iOS app prefetches aligned outfits **on device** (`AlignedOutfitPrefetchCoordinator` + L1 PNG cache). This edge function is retained for experiments; the app no longer calls it.

The iOS app can keep **Firestore + Firebase Storage** as an L2 cache (`outfitComposites`, PNGs under `users/{uid}/outfits/`). **Supabase** was intended only for parallel OpenAI renders after a closet upload.

## Flow

1. `ClosetCloudSync` uploads the closet JPEG to ImgBB (when `IMGBB_API_KEY` is set), stores the HTTPS URL in Firestore `imagePath`, then saves the item doc.
2. App `POST`s `prefetch-outfits` with **Firebase ID token** + `{ "itemId": "..." }`.
3. Edge function (Admin SDK) reads closet + tryOn profile from Firebase, runs combos in parallel, writes PNGs + Firestore metadata (same contract as `backend/functions`). Closet `imagePath` values may be legacy Storage paths or **HTTPS URLs** (ImgBB); garment bytes are fetched over HTTP when the path starts with `http`.

## Deploy

1. Linked project: **`khanavjbozyavakkndvr`** (`intranet`). `npx supabase link --project-ref khanavjbozyavakkndvr`.
2. Create a **Firebase service account** on `out-fitted` with Firestore + Storage access (IAM: Firebase Admin or custom roles). Download JSON; **never commit it**.
3. Set secrets:

```sh
npx supabase secrets set OPENAI_API_KEY="sk-..." \
  FIREBASE_SERVICE_ACCOUNT_JSON='{"type":"service_account",...}' \
  FIREBASE_STORAGE_BUCKET="out-fitted.firebasestorage.app" \
  OUTFIT_PARALLEL_LIMIT="8" \
  OUTFIT_MAX_COMBOS="0"
```

4. Deploy:

```sh
npx supabase functions deploy prefetch-outfits --no-verify-jwt
```

(`verify_jwt = false` in `config.toml` — auth is **Firebase** `verifyIdToken`, not Supabase Auth.)

## iOS configuration (Debug / scheme)

| Variable | Example |
|----------|---------|
| `OUTFIT_PREFETCH_URL` | `https://<ref>.supabase.co/functions/v1/prefetch-outfits` |
| `SUPABASE_ANON_KEY` | Project anon key (required `apikey` header for the gateway) |

Release: set the same via CI or Remote Config before shipping; no key in source.

## vs Firebase Function

`backend/functions/prefetchOutfitsOnClosetItemCreated` is the same logic for Blaze deploy.

## Cost

OpenAI dominates. Cap with `OUTFIT_MAX_COMBOS` until budget is approved. See `backend/schemas/outfit-composite.md`.