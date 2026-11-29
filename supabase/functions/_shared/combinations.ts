/** Mirrors backend/functions/combinations.js and OutfitCombinationPlanner. */

export const SLOTS = ["top", "bottom", "shoes", "headwear"] as const;

export type ClosetItem = { id: string; name?: string; category: string; imagePath?: string };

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

export function combinationsIncluding(
  closet: ClosetItem[],
  newItemId: string,
  maxCombos = 0,
): string[][] {
  const newItem = closet.find((i) => i.id === newItemId);
  if (!newItem) return [];
  const anchor = slotForItem(newItem);
  if (!anchor) return [];

  const pools: Record<string, ClosetItem[]> = {};
  for (const slot of SLOTS) {
    pools[slot] = closet.filter((i) => slotForItem(i) === slot);
    if (slot === anchor) pools[slot] = [newItem];
  }
  const active = SLOTS.filter((s) => pools[s]?.length);
  if (active.length < 2) return [];

  const results: string[][] = [];
  const seen = new Set<string>();

  function walk(idx: number, picked: ClosetItem[]) {
    if (maxCombos > 0 && results.length >= maxCombos) return;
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
  return results;
}