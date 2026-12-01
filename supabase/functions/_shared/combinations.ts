/** Mirrors backend/functions/combinations.js and OutfitCombinationPlanner. */

export const SLOTS = ["top", "bottom", "shoes", "headwear"] as const;

export type ClosetItem = {
  id: string;
  name?: string;
  category: string;
  imagePath?: string;
  createdAt?: { toMillis?: () => number; _seconds?: number };
};

function scarfLikeName(name: string) {
  const words = name.toLowerCase().split(/[^a-z]+/).filter(Boolean);
  return words.includes("scarf") || words.includes("shawl");
}

function headwearLikeName(name: string) {
  const words = new Set(name.toLowerCase().split(/[^a-z]+/).filter(Boolean));
  const jewelry = new Set([
    "pendant", "necklace", "chain", "locket", "earring", "earrings", "bracelet",
    "ring", "brooch", "anklet", "jewelry", "jewellery", "choker", "bangle", "cuff",
  ]);
  for (const w of jewelry) {
    if (words.has(w)) return false;
  }
  const hats = new Set([
    "hat", "cap", "beanie", "beret", "visor", "fedora", "bucket", "snapback",
    "trucker", "headband", "turban", "bonnet", "toque",
  ]);
  for (const h of hats) {
    if (words.has(h)) return true;
  }
  return false;
}

export function slotForItem(item: ClosetItem): string | null {
  const cat = item.category;
  const name = item.name ?? "";
  if (cat === "tops" || cat === "outerwear") return "top";
  if (cat === "pants" || cat === "skirts" || cat === "dresses") return "bottom";
  if (cat === "shoes") return "shoes";
  if (cat === "accessories") {
    if (scarfLikeName(name)) return "top";
    if (headwearLikeName(name)) return "headwear";
    return "top";
  }
  return null;
}

function createdAtMs(item: ClosetItem): number {
  const raw = item.createdAt;
  if (!raw) return 0;
  if (typeof raw.toMillis === "function") return raw.toMillis();
  if (typeof raw._seconds === "number") return raw._seconds * 1000;
  return 0;
}

function referenceWornIds(
  closet: ClosetItem[],
  newItemId: string,
  wornGarmentIds: string[] | undefined,
): Set<string> {
  const newItem = closet.find((i) => i.id === newItemId);
  if (!newItem) return new Set();
  const anchor = slotForItem(newItem);
  if (!anchor) return new Set();
  if (wornGarmentIds?.length) {
    const bySlot: Record<string, string> = {};
    for (const id of wornGarmentIds) {
      if (id === newItemId) continue;
      const item = closet.find((i) => i.id === id);
      if (!item) continue;
      const slot = slotForItem(item);
      if (slot) bySlot[slot] = id;
    }
    bySlot[anchor] = newItemId;
    if (Object.keys(bySlot).length >= 2) return new Set(Object.values(bySlot));
  }
  const picks: string[] = [newItemId];
  for (const slot of SLOTS) {
    if (slot === anchor) continue;
    const first = closet.find((i) => slotForItem(i) === slot);
    if (first) picks.push(first.id);
  }
  return new Set(picks);
}

function sortCombos(
  combos: string[][],
  closet: ClosetItem[],
  newItemId: string,
  wornGarmentIds: string[] | undefined,
): string[][] {
  const byId = new Map(closet.map((i) => [i.id, i]));
  const reference = referenceWornIds(closet, newItemId, wornGarmentIds);
  const rank = (combo: string[]) => {
    const set = new Set(combo);
    const exact = set.size === reference.size && [...set].every((id) => reference.has(id)) ? 0 : 1;
    let overlap = 0;
    for (const id of combo) if (reference.has(id)) overlap++;
    const overlapPenalty = -overlap;
    const times = combo.map((id) => createdAtMs(byId.get(id) ?? { id })).filter((t) => t > 0);
    const minCreated = times.length ? Math.min(...times) : 0;
    return [exact, overlapPenalty, minCreated] as const;
  };
  return [...combos].sort((a, b) => {
    const ra = rank(a);
    const rb = rank(b);
    for (let i = 0; i < 3; i++) {
      if (ra[i] !== rb[i]) return ra[i] - rb[i];
    }
    return 0;
  });
}

export function combinationsIncluding(
  closet: ClosetItem[],
  newItemId: string,
  maxCombos = 0,
  wornGarmentIds?: string[],
): string[][] {
  const newItem = closet.find((i) => i.id === newItemId);
  if (!newItem) return [];
  const anchor = slotForItem(newItem);
  if (!anchor) return [];

  const pools: Record<string, ClosetItem[]> = {};
  for (const slot of SLOTS) {
    let pool = closet.filter((i) => slotForItem(i) === slot);
    pool.sort((a, b) => createdAtMs(b) - createdAtMs(a));
    pools[slot] = pool;
    if (slot === anchor) pools[slot] = [newItem];
  }
  const active = SLOTS.filter((s) => pools[s]?.length);
  if (active.length < 2) return [];

  const results: string[][] = [];
  const seen = new Set<string>();

  function walk(idx: number, picked: ClosetItem[]) {
    if (idx >= active.length) {
      const ids = picked.map((i) => i.id).sort();
      const key = ids.join(",");
      if (seen.has(key)) return;
      seen.add(key);
      results.push(ids);
      return;
    }
    const slot = active[idx];
    for (const item of pools[slot] ?? []) {
      walk(idx + 1, [...picked, item]);
    }
  }
  walk(0, []);
  const ordered = sortCombos(results, closet, newItemId, wornGarmentIds);
  if (maxCombos > 0) return ordered.slice(0, maxCombos);
  return ordered;
}