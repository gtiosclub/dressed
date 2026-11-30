import { initializeApp } from "firebase-admin/app";
import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { defineSecret, defineString } from "firebase-functions/params";
import pLimit from "p-limit";
import { combinationsIncluding, slotForItem } from "./combinations.js";
import { alignedOutfitPrompt, cacheKey, generateAlignedOutfit } from "./openai.js";

initializeApp();

const openAIKey = defineSecret("OPENAI_API_KEY");
const parallelLimit = defineString("OUTFIT_PARALLEL_LIMIT", { default: "8" });
const maxCombos = defineString("OUTFIT_MAX_COMBOS", { default: "0" });
const ALIGNED_OUTFIT_PV = 16;

async function downloadImageBytes(bucket, pathOrUrl) {
  const trimmed = String(pathOrUrl ?? "").trim();
  if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
    const res = await fetch(trimmed);
    if (!res.ok) throw new Error(`HTTP ${res.status} fetching closet image`);
    return Buffer.from(await res.arrayBuffer());
  }
  const [buf] = await bucket.file(trimmed).download();
  return buf;
}

async function loadCloset(db, uid) {
  const snap = await db.collection("users").doc(uid).collection("items").get();
  return snap.docs.map((d) => d.data());
}

async function loadAvatarProfile(db, uid) {
  const doc = await db.collection("users").doc(uid).collection("tryOn").doc("profile").get();
  return doc.exists ? doc.data() : null;
}

async function compositeReady(db, uid, key) {
  const doc = await db.collection("users").doc(uid).collection("outfitComposites").doc(key).get();
  return doc.exists && doc.data()?.status === "ready" && doc.data()?.processingVersion === ALIGNED_OUTFIT_PV;
}

async function renderOne({ uid, garmentIds, closet, avatarBuf, avatarVersion, apiKey, db, bucket }) {
  const key = cacheKey(garmentIds, avatarVersion);
  if (await compositeReady(db, uid, key)) return { key, skipped: true };

  const items = garmentIds.map((id) => closet.find((c) => c.id === id)).filter(Boolean);
  const wornPieces = items.map((item) => ({
    slot: slotForItem(item),
    label: item.name,
    category: item.category,
  }));
  const prompt = alignedOutfitPrompt(wornPieces, avatarVersion);

  const images = [avatarBuf];
  for (const item of items) {
    const path = item.imagePath;
    if (!path) continue;
    images.push(await downloadImageBytes(bucket, path));
    if (images.length >= 4) break;
  }

  const png = await generateAlignedOutfit(apiKey, prompt, images);
  const storagePath = `users/${uid}/outfits/${key}.png`;
  await bucket.file(storagePath).save(png, {
    contentType: "image/png",
    resumable: false,
  });

  const meta = {
    id: key,
    cacheKey: key,
    ownerId: uid,
    garmentIds: [...garmentIds].sort(),
    avatarVersion,
    processingVersion: ALIGNED_OUTFIT_PV,
    storagePath,
    status: "ready",
    updatedAt: FieldValue.serverTimestamp(),
  };
  const ref = db.collection("users").doc(uid).collection("outfitComposites").doc(key);
  const existing = await ref.get();
  if (existing.exists) {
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

export const prefetchOutfitsOnClosetItemCreated = onDocumentCreated(
  {
    document: "users/{uid}/items/{itemId}",
    secrets: [openAIKey],
    timeoutSeconds: 3600,
    memory: "1GiB",
  },
  async (event) => {
    const uid = event.params.uid;
    const itemId = event.params.itemId;
    const apiKey = openAIKey.value();
    if (!apiKey?.trim()) {
      console.error("OPENAI_API_KEY secret missing");
      return;
    }

    const db = getFirestore();
    const bucket = getStorage().bucket();
    const closet = await loadCloset(db, uid);
    const profile = await loadAvatarProfile(db, uid);
    if (!profile?.canonicalStoragePath || profile.avatarVersion == null) {
      console.warn("No tryOn profile for", uid, "— skip prefetch");
      return;
    }

    const avatarBuf = await downloadBuffer(bucket, profile.canonicalStoragePath);
    const avatarVersion = profile.avatarVersion;
    const limit = Math.max(1, parseInt(parallelLimit.value(), 10) || 8);
    const cap = parseInt(maxCombos.value(), 10) || 0;

    const combos = combinationsIncluding(closet, itemId, cap);
    console.log(`Prefetch ${combos.length} outfit combos for item ${itemId} (parallel ${limit})`);

    const gate = pLimit(limit);
    const results = await Promise.all(
      combos.map((ids) =>
        gate(async () => {
          try {
            return await renderOne({
              uid,
              garmentIds: ids,
              closet,
              avatarBuf,
              avatarVersion,
              apiKey,
              db,
              bucket,
            });
          } catch (err) {
            console.error("Combo failed", ids.join(","), err);
            return { error: err.message };
          }
        })
      )
    );

    const rendered = results.filter((r) => r?.key && !r.skipped).length;
    const skipped = results.filter((r) => r?.skipped).length;
    console.log(`Prefetch done: rendered=${rendered} skipped=${skipped} errors=${results.filter((r) => r?.error).length}`);
  }
);
// Community catalog endpoints and bounded media cleanup. Deploy these explicitly.
export { contributionApi, cleanupAbandonedContributionUploads } from "./contributions.js";
