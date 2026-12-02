import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";
import { onDocumentCreated, onDocumentDeleted } from "firebase-functions/v2/firestore";
import { onCall, HttpsError } from "firebase-functions/v2/https";
import { defineSecret, defineString } from "firebase-functions/params";
import pLimit from "p-limit";
import { combinationsIncluding } from "./combinations.js";
import {
  renderOne,
  loadCloset,
  loadAvatarProfile,
  downloadImageBytes,
  runComboPrefetch,
} from "./prefetchCore.js";

initializeApp();

const openAIKey = defineSecret("OPENAI_API_KEY");
const parallelLimit = defineString("OUTFIT_PARALLEL_LIMIT", { default: "4" });
const maxCombos = defineString("OUTFIT_MAX_COMBOS", { default: "4" });
const defaultParallel = defineString("OUTFIT_DEFAULT_PARALLEL", { default: "4" });
const defaultMaxCombos = defineString("OUTFIT_DEFAULT_MAX_COMBOS", { default: "4" });
const dailyUserLimit = defineString("OUTFIT_DAILY_USER_LIMIT", { default: "24" });

export const prefetchDefaultOutfits = onCall(
  {
    secrets: [openAIKey],
    timeoutSeconds: 540,
    memory: "1GiB",
  },
  async (request) => {
    const uid = request.auth?.uid;
    if (!uid) {
      throw new HttpsError("unauthenticated", "Sign in required");
    }
    const apiKey = openAIKey.value();
    if (!apiKey?.trim()) {
      throw new HttpsError("failed-precondition", "OPENAI_API_KEY secret missing");
    }

    const data = request.data ?? {};
    const combos = data.combos;
    if (!Array.isArray(combos)) {
      throw new HttpsError("invalid-argument", "combos must be an array of garment-id arrays");
    }

    const db = getFirestore();
    const bucket = getStorage().bucket();
    const parallel = Math.max(1, parseInt(defaultParallel.value(), 10) || 4);
    const capRaw = parseInt(defaultMaxCombos.value(), 10);
    const cap = Number.isFinite(capRaw) && capRaw > 0 ? capRaw : 4;
    const dailyCap = Math.max(1, parseInt(dailyUserLimit.value(), 10) || 24);

    try {
      const stats = await runComboPrefetch({
        uid,
        combos,
        db,
        bucket,
        apiKey,
        parallelLimit: parallel,
        maxCombos: cap,
        dailyLimit: dailyCap,
      });
      return { ok: true, ...stats };
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      if (message.includes("too many combos")) {
        throw new HttpsError("invalid-argument", message);
      }
      if (message.includes("daily render limit")) {
        throw new HttpsError("resource-exhausted", message);
      }
      if (message.includes("tryOn profile") || message.includes("owner scope")) {
        throw new HttpsError("failed-precondition", message);
      }
      console.error("prefetchDefaultOutfits failed", uid, err);
      throw new HttpsError("internal", message, { reason: message });
    }
  }
);

export const prefetchOutfitsOnClosetItemCreated = onDocumentCreated(
  {
    document: "users/{uid}/items/{itemId}",
    secrets: [openAIKey],
    timeoutSeconds: 540,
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

    const avatarBuf = await downloadImageBytes(bucket, uid, profile.canonicalStoragePath);
    const avatarVersion = profile.avatarVersion;
    const avatarId = profile.avatarId;
    const limit = Math.max(1, parseInt(parallelLimit.value(), 10) || 4);
    const cap = Math.max(1, parseInt(maxCombos.value(), 10) || 4);
    const dailyCap = Math.max(1, parseInt(dailyUserLimit.value(), 10) || 24);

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
              avatarId,
              apiKey,
              db,
              bucket,
              dailyLimit: dailyCap,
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
// Uses the same initialized Firebase app and server credentials as the other callables.
export { matchCatalogProducts, catalogMatchingConfiguration } from './catalogMatching.js';

export const cleanupDeletedPost = onDocumentDeleted(
  {
    document: "posts/{postId}",
    timeoutSeconds: 120,
    memory: "256MiB",
  },
  async (event) => {
    const postId = event.params.postId;
    const authorId = event.data?.data()?.authorId;
    const db = getFirestore();

    const commentsRef = db.collection("posts").doc(postId).collection("comments");
    while (true) {
      const snap = await commentsRef.limit(200).get();
      if (snap.empty) break;
      const batch = db.batch();
      for (const docSnap of snap.docs) batch.delete(docSnap.ref);
      await batch.commit();
    }

    if (typeof authorId === "string" && authorId && !authorId.includes("/") && !postId.includes("/")) {
      const bucket = getStorage().bucket();
      await bucket.deleteFiles({ prefix: `posts/${authorId}/${postId}/`, force: true });
    }
  }
);
