import { FieldValue } from "firebase-admin/firestore";
import pLimit from "p-limit";
import { alignedOutfitPrompt, ALIGNED_OUTFIT_PV, cacheKey, generateAlignedOutfit } from "./openai.js";
import { slotForItem } from "./combinations.js";

export { ALIGNED_OUTFIT_PV } from "./openai.js";

/**
 * The item's own unaltered photo. `reference-cutout.png` is only a fallback: person segmentation leaves
 * product photos (no person) fully transparent, and a blank reference makes OpenAI invent the garment.
 */
export async function referenceImageBytes(bucket, uid, item) {
  const path = item.imagePath;
  if (path) {
    try {
      const buf = await downloadImageBytes(bucket, path);
      if (buf?.length) return buf;
    } catch (err) {
      console.warn("Item photo unavailable, trying cutout", item.id, err?.message ?? err);
    }
  }
  try {
    const [buf] = await bucket.file(`users/${uid}/items/${item.id}/reference-cutout.png`).download();
    if (buf?.length) return buf;
  } catch {
    // no cutout either
  }
  return null;
}

export async function downloadImageBytes(bucket, pathOrUrl) {
  const trimmed = String(pathOrUrl ?? "").trim();
  if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
    const res = await fetch(trimmed);
    if (!res.ok) throw new Error(`HTTP ${res.status} fetching image`);
    return Buffer.from(await res.arrayBuffer());
  }
  const [buf] = await bucket.file(trimmed).download();
  return buf;
}

export async function loadCloset(db, uid) {
  const snap = await db.collection("users").doc(uid).collection("items").get();
  return snap.docs.map((d) => ({ id: d.id, ...d.data() }));
}

export async function loadAvatarProfile(db, uid) {
  const doc = await db.collection("users").doc(uid).collection("tryOn").doc("profile").get();
  return doc.exists ? doc.data() : null;
}

const PV_LOOKBACK = 4;

function garmentIdsEqual(a, b) {
  if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return false;
  const left = [...new Set(a)].sort();
  const right = [...new Set(b)].sort();
  return left.every((id, i) => id === right[i]);
}

async function storageHasOutfitPng(bucket, storagePath) {
  const path = String(storagePath ?? "").trim();
  if (!path) return false;
  try {
    const [meta] = await bucket.file(path).getMetadata();
    const size = Number(meta?.size ?? 0);
    return size > 128;
  } catch {
    return false;
  }
}

/**
 * Any ready composite for this garment set + avatar (pv in lookback window).
 * Records tagged with a different avatarId were rendered on an earlier avatar and do not count;
 * untagged legacy records are accepted.
 */
async function findReadyComposite(db, bucket, uid, sorted, avatarVersion, avatarId) {
  for (let version = avatarVersion; version >= Math.max(1, avatarVersion - 8); version -= 1) {
    for (let pv = ALIGNED_OUTFIT_PV; pv >= Math.max(1, ALIGNED_OUTFIT_PV - PV_LOOKBACK); pv -= 1) {
      const key = cacheKey(sorted, version, pv);
      const doc = await db.collection("users").doc(uid).collection("outfitComposites").doc(key).get();
      if (!doc.exists) continue;
      const data = doc.data();
      if (data?.status !== "ready") continue;
      if (!garmentIdsEqual(data.garmentIds, sorted)) continue;
      if (avatarId && data.avatarId && data.avatarId !== avatarId) continue;
      if (!data.storagePath) continue;
      if (await storageHasOutfitPng(bucket, data.storagePath)) {
        return { key, storagePath: data.storagePath };
      }
    }
  }
  return null;
}

export async function renderOne({ uid, garmentIds, closet, avatarBuf, avatarVersion, avatarId, apiKey, db, bucket }) {
  const sorted = [...new Set(garmentIds)].sort();
  if (sorted.length < 2) return { key: null, skipped: true };
  const key = cacheKey(sorted, avatarVersion);
  const existing = await findReadyComposite(db, bucket, uid, sorted, avatarVersion, avatarId);
  if (existing) return { key: existing.key, skipped: true };

  const missingIds = sorted.filter((id) => !closet.find((c) => c.id === id));
  if (missingIds.length > 0) {
    throw new Error(`closet missing Firestore items: ${missingIds.join(",")}`);
  }
  const items = sorted.map((id) => closet.find((c) => c.id === id)).filter(Boolean);
  // Only pieces whose image was attached are listed, so each image number names the right piece.
  const images = [avatarBuf];
  const wornPieces = [];
  for (const item of items) {
    if (images.length >= 5) break;
    const ref = await referenceImageBytes(bucket, uid, item);
    if (!ref) continue;
    images.push(ref);
    wornPieces.push({ slot: slotForItem(item), label: item.name || item.category, category: item.category });
  }
  if (wornPieces.length < items.length) {
    console.warn("Outfit render missing piece images", uid, sorted.join(","), `${wornPieces.length}/${items.length}`);
  }
  if (images.length < 2) {
    throw new Error(`garment reference images missing for ${sorted.join(",")}`);
  }
  const prompt = alignedOutfitPrompt(wornPieces, avatarVersion);

  const png = await generateAlignedOutfit(apiKey, prompt, images, uid);
  const storagePath = `users/${uid}/outfits/${key}.png`;
  await bucket.file(storagePath).save(png, {
    contentType: "image/png",
    resumable: false,
  });

  const meta = {
    id: key,
    cacheKey: key,
    ownerId: uid,
    garmentIds: sorted,
    avatarId: avatarId ?? null,
    avatarVersion,
    processingVersion: ALIGNED_OUTFIT_PV,
    storagePath,
    status: "ready",
    updatedAt: FieldValue.serverTimestamp(),
  };
  const ref = db.collection("users").doc(uid).collection("outfitComposites").doc(key);
  const prior = await ref.get();
  if (prior.exists) {
    await ref.update(meta);
  } else {
    await ref.set({ ...meta, createdAt: FieldValue.serverTimestamp() });
  }
  await db.collection("users").doc(uid).collection("outfitCacheIndex").doc("index").set(
    {
      id: "index",
      schemaVersion: 1,
      ownerId: uid,
      cachedKeys: FieldValue.arrayUnion(key),
      updatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true }
  );
  return { key, skipped: false };
}

function normalizeCombos(raw) {
  if (!Array.isArray(raw)) return [];
  const seen = new Set();
  const out = [];
  for (const row of raw) {
    if (!Array.isArray(row)) continue;
    const ids = row.filter((id) => typeof id === "string" && id.trim()).map((id) => id.trim());
    const sorted = [...new Set(ids)].sort();
    if (sorted.length < 2) continue;
    const key = sorted.join(",");
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(sorted);
  }
  return out;
}

/**
 * @param {object} opts
 * @param {string} opts.uid
 * @param {string[][]} opts.combos
 * @param {import('firebase-admin/firestore').Firestore} opts.db
 * @param {import('@google-cloud/storage').Bucket} opts.bucket
 * @param {string} opts.apiKey
 * @param {number} opts.parallelLimit
 * @param {number} opts.maxCombos
 */
export async function runComboPrefetch({ uid, combos, db, bucket, apiKey, parallelLimit, maxCombos }) {
  const profile = await loadAvatarProfile(db, uid);
  if (!profile?.canonicalStoragePath || profile.avatarVersion == null) {
    throw new Error("no tryOn profile");
  }
  const avatarBuf = await downloadImageBytes(bucket, profile.canonicalStoragePath);
  const avatarVersion = profile.avatarVersion;
  const avatarId = profile.avatarId;
  const closet = await loadCloset(db, uid);

  const normalizedAll = normalizeCombos(combos);
  const cap = Number(maxCombos);
  const normalized =
    Number.isFinite(cap) && cap > 0 ? normalizedAll.slice(0, cap) : normalizedAll;
  if (normalized.length === 0) {
    return { combos: 0, rendered: 0, skipped: 0, errors: 0 };
  }

  const limit = Math.max(1, parallelLimit);
  const gate = pLimit(limit);
  const results = await Promise.all(
    normalized.map((ids) =>
      gate(async () => {
        try {
          return await renderOne({
            uid,
            garmentIds: ids,
            closet,
            avatarBuf,
            avatarVersion,
            avatarId,
            apiKey,
            db,
            bucket,
          });
        } catch (err) {
          console.error("Combo failed", ids.join(","), err);
          return { error: `[${ids.join(",")}] ${err?.message ?? String(err)}` };
        }
      })
    )
  );

  const errorMessages = results
    .map((r) => r?.error)
    .filter((message) => typeof message === "string" && message.trim());

  return {
    combos: normalized.length,
    rendered: results.filter((r) => r?.key && !r.skipped).length,
    skipped: results.filter((r) => r?.skipped).length,
    errors: errorMessages.length,
    errorMessages: errorMessages.slice(0, 8),
  };
}