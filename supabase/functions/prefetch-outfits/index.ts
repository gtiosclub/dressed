import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { combinationsIncluding, slotForItem, type ClosetItem } from "./_shared/combinations.ts";
import { alignedOutfitPrompt, ALIGNED_OUTFIT_PV, cacheKey, generateAlignedOutfit } from "./_shared/openai.ts";
import { bucket, db, FieldValue, verifyFirebaseBearer, withFirebaseRetry } from "./_shared/firebase.ts";
import { uploadPNG as uploadImgBB } from "./_shared/imgbb.ts";
import { mapWithConcurrency } from "./_shared/parallel.ts";

const DEPLOY_TAG = "v9";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

async function downloadImageBytes(pathOrUrl: string): Promise<Uint8Array> {
  const trimmed = pathOrUrl.trim();
  if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
    const res = await fetch(trimmed);
    if (!res.ok) throw new Error(`HTTP ${res.status} fetching closet image`);
    return new Uint8Array(await res.arrayBuffer());
  }
  const [buf] = await bucket().file(trimmed).download();
  return new Uint8Array(buf);
}

async function loadCloset(uid: string): Promise<ClosetItem[]> {
  const snap = await withFirebaseRetry(() =>
    db().collection("users").doc(uid).collection("items").get()
  );
  return snap.docs.map((d) => d.data() as ClosetItem);
}

async function compositeReady(uid: string, key: string): Promise<boolean> {
  const doc = await withFirebaseRetry(() =>
    db().collection("users").doc(uid).collection("outfitComposites").doc(key).get()
  );
  if (!doc.exists) return false;
  const data = doc.data();
  return data?.status === "ready" && data?.processingVersion === ALIGNED_OUTFIT_PV;
}

async function renderOne(
  uid: string,
  garmentIds: string[],
  closet: ClosetItem[],
  avatarBuf: Uint8Array,
  avatarVersion: number,
  avatarId: string | undefined,
  apiKey: string,
): Promise<{ key?: string; skipped?: boolean; error?: string }> {
  try {
    const key = await cacheKey(garmentIds, avatarVersion);
    if (await compositeReady(uid, key)) return { key, skipped: true };

    const items = garmentIds.map((id) => closet.find((c) => c.id === id)).filter(Boolean) as ClosetItem[];
    const wornPieces = items.map((item) => ({
      slot: slotForItem(item) ?? "top",
      label: item.name ?? item.id,
      category: item.category,
    }));
    const prompt = alignedOutfitPrompt(wornPieces, avatarVersion);

    const images: Uint8Array[] = [avatarBuf];
    for (const item of items) {
      const path = item.imagePath;
      if (!path) continue;
      images.push(await downloadImageBytes(path));
      if (images.length >= 4) break;
    }

    const png = await generateAlignedOutfit(apiKey, prompt, images);
    const storagePath = `users/${uid}/outfits/${key}.png`;
    let savedPath = storagePath;
    try {
      await bucket().file(storagePath).save(png, {
        contentType: "image/png",
        resumable: false,
      });
    } catch (storageErr) {
      const imgbbKey = Deno.env.get("IMGBB_API_KEY")?.trim();
      if (!imgbbKey) throw storageErr;
      savedPath = await uploadImgBB(imgbbKey, png);
    }

    const meta = {
      id: key,
      cacheKey: key,
      ownerId: uid,
      garmentIds: [...garmentIds].sort(),
      avatarId: avatarId ?? null,
      avatarVersion,
      processingVersion: ALIGNED_OUTFIT_PV,
      storagePath: savedPath,
      status: "ready",
      updatedAt: FieldValue.serverTimestamp(),
    };
    const ref = db().collection("users").doc(uid).collection("outfitComposites").doc(key);
    const existing = await ref.get();
    if (existing.exists) await ref.update(meta);
    else await ref.set({ ...meta, createdAt: FieldValue.serverTimestamp() });

    await db().collection("users").doc(uid).collection("outfitCacheIndex").doc("index").set(
      {
        id: "index",
        schemaVersion: 1,
        ownerId: uid,
        cachedKeys: FieldValue.arrayUnion(key),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return { key, skipped: false };
  } catch (err) {
    return { error: err instanceof Error ? err.message : String(err) };
  }
}

serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });

  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "POST only" }), { status: 405, headers: cors });
  }

  try {
    console.log("prefetch-outfits", DEPLOY_TAG, "POST");
    const uid = await verifyFirebaseBearer(req.headers.get("Authorization"));
    const apiKey = Deno.env.get("OPENAI_API_KEY")?.trim();
    if (!apiKey) {
      return new Response(JSON.stringify({ error: "OPENAI_API_KEY not configured" }), {
        status: 503,
        headers: { ...cors, "Content-Type": "application/json" },
      });
    }

    const body = await req.json().catch(() => ({}));
    const itemId = typeof body.itemId === "string" ? body.itemId.trim() : "";
    const wornGarmentIds = Array.isArray(body.wornGarmentIds)
      ? body.wornGarmentIds.filter((id: unknown): id is string => typeof id === "string" && id.trim().length > 0)
      : undefined;
    if (!itemId) {
      return new Response(JSON.stringify({ error: "itemId required" }), {
        status: 400,
        headers: { ...cors, "Content-Type": "application/json" },
      });
    }

    const itemDoc = await withFirebaseRetry(() =>
      db().collection("users").doc(uid).collection("items").doc(itemId).get()
    );
    if (!itemDoc.exists) {
      return new Response(JSON.stringify({ error: "item not found" }), {
        status: 404,
        headers: { ...cors, "Content-Type": "application/json" },
      });
    }

    const profile = await withFirebaseRetry(() =>
      db().collection("users").doc(uid).collection("tryOn").doc("profile").get()
    );
    if (!profile.exists) {
      return new Response(JSON.stringify({ error: "no tryOn profile" }), {
        status: 412,
        headers: { ...cors, "Content-Type": "application/json" },
      });
    }
    const profileData = profile.data()!;
    const canonicalPath = profileData.canonicalStoragePath as string;
    const avatarVersion = profileData.avatarVersion as number;
    const avatarId = profileData.avatarId as string | undefined;
    if (!canonicalPath || avatarVersion == null) {
      return new Response(JSON.stringify({ error: "incomplete tryOn profile" }), {
        status: 412,
        headers: { ...cors, "Content-Type": "application/json" },
      });
    }

    const closet = await loadCloset(uid);
    const parallel = Math.max(1, parseInt(Deno.env.get("OUTFIT_PARALLEL_LIMIT") ?? "4", 10) || 4);
    const maxCombos = Math.max(1, parseInt(Deno.env.get("OUTFIT_MAX_COMBOS") ?? "24", 10) || 24);
    const combos = combinationsIncluding(closet, itemId, maxCombos, wornGarmentIds);

    if (combos.length === 0) {
      return new Response(JSON.stringify({ ok: true, combos: 0, rendered: 0 }), {
        headers: { ...cors, "Content-Type": "application/json" },
      });
    }

    let avatarBuf: Uint8Array;
    try {
      avatarBuf = await downloadImageBytes(canonicalPath);
    } catch (err) {
      const detail = err instanceof Error ? err.message : String(err);
      console.error(
        "prefetch-outfits: avatar download failed",
        JSON.stringify({ uid, canonicalPath, detail }),
      );
      return new Response(
        JSON.stringify({
          error: "avatar image unavailable",
          detail,
          canonicalPath,
        }),
        {
          status: 412,
          headers: { ...cors, "Content-Type": "application/json" },
        },
      );
    }

    const results = await mapWithConcurrency(combos, parallel, (ids) =>
      renderOne(uid, ids, closet, avatarBuf, avatarVersion, avatarId, apiKey)
    );

    const rendered = results.filter((r) => r.key && !r.skipped).length;
    const skipped = results.filter((r) => r.skipped).length;
    const errors = results.filter((r) => r.error).length;

    return new Response(
      JSON.stringify({ ok: true, combos: combos.length, rendered, skipped, errors }),
      { headers: { ...cors, "Content-Type": "application/json" } },
    );
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    console.error("prefetch-outfits: unhandled", message);
    const status = message.includes("token") ? 401 : 500;
    return new Response(JSON.stringify({ error: message }), {
      status,
      headers: { ...cors, "Content-Type": "application/json" },
    });
  }
});