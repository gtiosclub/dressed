// Pure request/ranking boundary. Provider scores are ranking signals, never exact identity.
const categories = new Set(['tops', 'pants', 'skirts', 'dresses', 'shoes', 'outerwear', 'accessories', 'other']);
export class SearchError extends Error {
  constructor(code, message) { super(message); this.code = code; }
}
export function validateConfig(config) {
  if (config.minimumScore === '' || config.minimumScore == null || !Number.isFinite(Number(config.minimumScore)) ||
      Number(config.minimumScore) < 0 || Number(config.minimumScore) > 1) {
    throw new SearchError('failed-precondition', 'Catalog matching needs a configured minimum score.');
  }
}
function productID(row) {
  return /^[A-Za-z0-9_-]{1,128}$/.test(row?.id ?? '') ? row.id : null;
}
export function rankCatalogResults(rows, products, config, category) {
  const active = new Map(products.filter(p => p?.status === 'active' && p.cutoutImageURL &&
    (category === 'other' || p.category === category)).map(p => [p.id, p]));
  const scores = new Map();
  for (const row of rows) {
    const id = productID(row, config), score = row?.score;
    if (!id || !active.has(id) || typeof score !== 'number' || !Number.isFinite(score) ||
        score < Number(config.minimumScore) || score > 1) continue;
    scores.set(id, Math.max(scores.get(id) ?? 0, score));
  }
  return [...scores].map(([id, score]) => ({ id, score })).sort((a, b) => b.score - a.score || a.id.localeCompare(b.id)).slice(0, 5);
}
export async function searchCatalog(request, config, { reserve, query, loadProducts }) {
  const uid = request.auth?.uid;
  if (!uid) throw new SearchError('unauthenticated', 'Sign in required.');
  validateConfig(config);
  const { imageBase64, category } = request.data ?? {};
  if (typeof imageBase64 !== 'string' || imageBase64.length > 2800000 || !categories.has(category) ||
      !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(imageBase64)) {
    throw new SearchError('invalid-argument', 'Send one garment JPEG or PNG and a valid category.');
  }
  const image = Buffer.from(imageBase64, 'base64');
  const jpeg = image.length >= 4 && image[0] === 255 && image[1] === 216 && image[2] === 255;
  const png = image.length >= 8 && image.subarray(0, 8).equals(Buffer.from([137,80,78,71,13,10,26,10]));
  if ((!jpeg && !png) || image.length > 2000000) throw new SearchError('invalid-argument', 'Invalid or oversized garment image.');
  await reserve(uid);
  const search = await query({ imageBase64, category });
  if (!search || search.error) throw new SearchError('unavailable', 'Catalog matching is temporarily unavailable.');
  if (!search.indexTime || !Number.isFinite(Date.parse(search.indexTime))) throw new SearchError('failed-precondition', 'The product catalog has not finished indexing.');
  // Input is already a single Core ML garment crop. Whole-crop results are intentional.
  const rows = Array.isArray(search.results) ? search.results.slice(0, 50) : [];
  const ids = [...new Set(rows.map(row => productID(row, config)).filter(Boolean))];
  const products = ids.length ? await loadProducts(ids) : [];
  return { matches: rankCatalogResults(rows, products, config, category), indexTime: search.indexTime };
}
