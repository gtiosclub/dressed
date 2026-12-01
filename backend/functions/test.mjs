import assert from "node:assert/strict";
import test from "node:test";
import { combinationsIncluding, DEFAULT_MAX_COMBOS } from "./combinations.js";
import { assertOwnedStoragePath, downloadImageBytes, runComboPrefetch } from "./prefetchCore.js";

function makeMockDb({ profile, closet = [], existingComposites = {}, initialQuota = null } = {}) {
  const store = new Map();
  if (profile) store.set("users/alice/tryOn/profile", { ...profile });
  if (initialQuota) store.set("users/alice/tryOn/quota", { ...initialQuota });
  for (const [key, value] of Object.entries(existingComposites)) {
    store.set(`users/alice/outfitComposites/${key}`, { ...value });
  }
  const docRef = (path) => ({
    path,
    async get() {
      const val = store.get(path);
      return { exists: val !== undefined, data: () => val };
    },
    async set(data) {
      store.set(path, { ...data });
    },
    async update(data) {
      store.set(path, { ...(store.get(path) ?? {}), ...data });
    },
  });
  return {
    store,
    collection(name) {
      return {
        doc(uid) {
          return {
            collection(sub) {
              return {
                doc(id) {
                  return docRef(`${name}/${uid}/${sub}/${id}`);
                },
                async get() {
                  if (sub === "items") {
                    return { docs: closet.map((item) => ({ id: item.id, data: () => item })) };
                  }
                  return { docs: [] };
                },
              };
            },
          };
        },
      };
    },
    async runTransaction(fn) {
      const tx = {
        get: (ref) => ref.get(),
        set: (ref, data) => { store.set(ref.path, { ...data }); },
      };
      return await fn(tx);
    },
  };
}

function makeMockBucket(files = {}) {
  const saved = new Map(Object.entries(files));
  return {
    saved,
    file(path) {
      return {
        async download() {
          if (!saved.has(path)) throw new Error(`missing ${path}`);
          return [saved.get(path)];
        },
        async getMetadata() {
          if (!saved.has(path)) throw new Error(`missing ${path}`);
          return [{ size: saved.get(path).length }];
        },
        async save(buf) {
          saved.set(path, buf);
        },
      };
    },
  };
}

test("combinationsIncluding never runs unbounded when maxCombos is 0", () => {
  const closet = [
    { id: "t1", name: "Tee", category: "tops" },
    ...Array.from({ length: 6 }, (_, i) => ({ id: `b${i}`, name: `Pants ${i}`, category: "pants" })),
    ...Array.from({ length: 3 }, (_, i) => ({ id: `s${i}`, name: `Shoes ${i}`, category: "shoes" })),
  ];
  const combos = combinationsIncluding(closet, "t1", 0);
  assert.equal(combos.length, DEFAULT_MAX_COMBOS);
});

test("assertOwnedStoragePath blocks cross-user paths, traversal, and HTTP URLs", async () => {
  assert.equal(assertOwnedStoragePath("alice", "users/alice/tryOn/canonical.png"), "users/alice/tryOn/canonical.png");
  for (const bad of [
    "users/bob/tryOn/canonical.png",
    "users/alice/../bob/tryOn/canonical.png",
    "https://example.com/image.png",
    "http://169.254.169.254/latest/meta-data/",
    "posts/alice/post_1/composite.jpg",
    "",
  ]) {
    assert.throws(() => assertOwnedStoragePath("alice", bad), /owner scope/);
    await assert.rejects(() => downloadImageBytes(makeMockBucket(), "alice", bad), /owner scope/);
  }
});

test("runComboPrefetch rejects oversized combo batches instead of truncating", async () => {
  const db = makeMockDb({ profile: { canonicalStoragePath: "users/alice/tryOn/canonical.png", avatarVersion: 1 } });
  const bucket = makeMockBucket({ "users/alice/tryOn/canonical.png": Buffer.alloc(256, 1) });
  await assert.rejects(
    () => runComboPrefetch({
      uid: "alice",
      combos: [["a", "b"], ["a", "c"], ["a", "d"], ["a", "e"], ["a", "f"]],
      db,
      bucket,
      apiKey: "test",
      parallelLimit: 2,
      maxCombos: 4,
      generateFn: async () => Buffer.alloc(256, 2),
    }),
    /too many combos/
  );
});

test("runComboPrefetch enforces daily user render quota and does not write outfitCacheIndex", async () => {
  const png = Buffer.alloc(256, 7);
  const closet = [
    { id: "t1", name: "Shirt", category: "tops", imagePath: "users/alice/items/t1/original.jpg" },
    { id: "p1", name: "Jeans", category: "pants", imagePath: "users/alice/items/p1/original.jpg" },
    { id: "p2", name: "Chinos", category: "pants", imagePath: "users/alice/items/p2/original.jpg" },
  ];
  const db = makeMockDb({
    profile: { canonicalStoragePath: "users/alice/tryOn/canonical.png", avatarVersion: 1 },
    closet,
  });
  const bucket = makeMockBucket({
    "users/alice/tryOn/canonical.png": png,
    "users/alice/items/t1/original.jpg": png,
    "users/alice/items/p1/original.jpg": png,
    "users/alice/items/p2/original.jpg": png,
  });
  let calls = 0;
  const stats = await runComboPrefetch({
    uid: "alice",
    combos: [["t1", "p1"], ["t1", "p2"]],
    db,
    bucket,
    apiKey: "test",
    parallelLimit: 1,
    maxCombos: 4,
    dailyLimit: 1,
    generateFn: async () => {
      calls += 1;
      return png;
    },
  });
  assert.equal(calls, 1);
  assert.equal(stats.rendered, 1);
  assert.equal(stats.errors, 1);
  assert.match(stats.errorMessages[0], /daily render limit/);
  assert.equal(db.store.has("users/alice/outfitCacheIndex/index"), false);
});
