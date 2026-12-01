# Studio cutout catalog

Builds the catalog the app ships in `dressed/Resources/CatalogPack.bundle`: clean product
cutouts on a transparent background, a matching vector and a colour for each, plus the
Firestore `catalogProducts` records. Account-owned posts are managed separately. The quality bar and the
decisions behind it are in [docs/cutout-catalog-plan.md](../../../docs/cutout-catalog-plan.md).

Runs on a Mac only (Apple Vision). Python needs Pillow, NumPy and SciPy, so use a
virtual environment, for example `python3.14 -m venv venv && venv/bin/pip install pillow numpy scipy`.
Keep downloaded feeds and images outside the repository.

## Pipeline

1. **Save feeds.** For each store in `build.py`'s `STORES`, save
   `https://<domain>/products.json?limit=250` as `FEEDS/<domain>.json`. The chosen stores
   publish studio packshots (flat lay or ghost mannequin); stores that only shoot on
   models are not used.
2. **Compile the Vision helper.**
   `xcrun swiftc -O -parse-as-library vision_tool.swift -o vision_tool`
3. **Cut out.** `venv/bin/python build.py FEEDS WORK --vision-tool ./vision_tool`
   - Picks, per product, the earliest gallery image with no face, body or hand, a uniform
     light backdrop and the whole product in frame.
   - Masks it with Apple's foreground-instance mask, fits the mask to the photo's real
     edges (guided filter), fades backdrop-coloured edge pixels, unmixes the backdrop from
     soft edges, removes stray specks, and centres the product at 84% of a 1024 px canvas,
     the same framing as the closet's reference pieces (`finish.py`).
   - Rejects automatically on: low resolution, product touching the frame, non-uniform
     backdrop, several separate regions, backdrop left on edges, tiny product. "Possible
     skin" is only a flag for review, because tan and brown fabrics trigger it.
4. **Review by eye.** `venv/bin/python sheet.py WORK --include-flagged` writes one sheet
   per category, with every cutout on the app's grey tile and on black (black shows halos).
   Record rejects and category fixes in `curation.json`. Nothing is published without this
   review.
5. **Pack.** `venv/bin/python pack.py WORK OUT/CatalogPack.bundle --vision-tool ./vision_tool`
   writes `index.json` (records, colours), `vectors.bin` (Vision feature print revision 2,
   identical to `CatalogEmbedding` in the app) and `cutouts/<id>.webp` (1024 px, quality 90,
   lossless alpha), plus `OUT/catalog-manifest.json`. Copy the bundle to
   `dressed/Resources/`.
6. **Publish to Firestore.** Dry run first, then `--apply` (uses your gcloud login):

   ```sh
   venv/bin/python publish_firestore.py --project out-fitted \
       --manifest OUT/catalog-manifest.json [--apply]
   ```

   Catalog records are upserted without deleting products outside the manifest.
   This command never creates, modifies or deletes posts. Existing demo posts remain
   unchanged until the owner provides real-author mappings; no arbitrary reassignment.

## Adding to the existing pack

The work directory is not kept in the repository, so a full `pack.py` run would need every
earlier product again. To grow the catalog, run steps 1–4 for the new products only, list the
approved ids in a JSON array, then:

```sh
venv/bin/python append.py WORK approved.json ../../../dressed/Resources/CatalogPack.bundle \
    --vision-tool ./vision_tool
```

For step 6, the manifest is the `products` array of the bundle's `index.json`.

## Why the images ship in the app

The `out-fitted` project is on the Spark plan with billing off, so it has no Cloud Storage
bucket (checked November 29, 2026). Cutouts and demo post photos are therefore bundled.
That also makes every tile appear instantly, with no loading placeholders. If the project
moves to Blaze, the same cutouts can be uploaded to Storage and `cutoutImageURL` set to
their https URLs; `RetailCatalogRecord` already accepts that.

## Image use

Product images come from public retailer feeds. The owner accepted this for the
prototype; review image-use rights before any public release.

## Firestore source of truth (December 1, 2026)

All 287 live catalog product IDs were verified against Firestore. Normal launches
read `catalogProducts` in bounded 200-document pages until exhausted. The bundled
287-product pack caches cutout pixels and matching vectors only; it cannot add a
product to the live catalog or keep a removed product in import suggestions.
Relative `cutouts/<id>.webp` references resolve to the bundled cache. Future hosted
HTTPS cutout URLs remain supported. Image bytes do not belong in Firestore documents.
The separate 100 unreviewed imports are not published catalog products.
