/**
 * Mirrors TryOnBodySlot / OutfitCombinationPlanner — full Cartesian product, optional cap.
 */

const SLOTS = ["top", "bottom", "shoes", "headwear"];

export function scarfLikeName(name) {
  const words = name.toLowerCase().split(/[^a-z]+/).filter(Boolean);
  return words.includes("scarf") || words.includes("shawl");
}

export function headwearLikeName(name) {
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

export function slotForItem(item) {
  const cat = item.category;
  const name = item.name || "";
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

export const DEFAULT_MAX_COMBOS = 4;

/**
 * All outfit combinations that include `newItemId`, one garment per active slot.
 * @param {Array<{id:string,name:string,category:string}>} closet
 * @param {string} newItemId
 * @param {number} maxCombos non-positive values fall back to DEFAULT_MAX_COMBOS
 */
export function combinationsIncluding(closet, newItemId, maxCombos = DEFAULT_MAX_COMBOS) {
  const cap = Number.isFinite(maxCombos) && maxCombos > 0 ? Math.floor(maxCombos) : DEFAULT_MAX_COMBOS;
  const newItem = closet.find((i) => i.id === newItemId);
  if (!newItem) return [];
  const anchor = slotForItem(newItem);
  if (!anchor) return [];

  const pools = {};
  for (const slot of SLOTS) {
    pools[slot] = closet.filter((i) => slotForItem(i) === slot);
    if (slot === anchor) pools[slot] = [newItem];
  }
  const active = SLOTS.filter((s) => pools[s]?.length);
  if (active.length < 2) return [];

  const results = [];
  const seen = new Set();

  function walk(idx, picked) {
    if (results.length >= cap) return;
    if (idx >= active.length) {
      const ids = picked.map((i) => i.id).sort();
      const key = ids.join(",");
      if (seen.has(key)) return;
      seen.add(key);
      results.push(ids);
      return;
    }
    const slot = active[idx];
    for (const item of pools[slot]) {
      walk(idx + 1, [...picked, item]);
    }
  }
  walk(0, []);
  return results;
}