import test from 'node:test';
import assert from 'node:assert/strict';
import { searchCatalog, rankCatalogResults } from '../catalogMatchingCore.js';

const productSet = 'projects/test-project/locations/us-east1/productSets/catalog';
const config = { productSet, minimumScore: 0.6 };
const imageBase64 = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 1, 2]).toString('base64');
const request = { auth: { uid: 'owner' }, data: { imageBase64, category: 'tops' } };
const result = (id, score) => ({ id, score });
const record = (id, status = 'active', category = 'tops') => ({ id, status, category, cutoutImageURL: `cutouts/${id}.png` });
function deps(overrides = {}) {
  return { reserve: async () => {}, query: async () => ({
    indexTime: '2026-12-01T00:00:00Z', results: [result('shirt', 0.9)]
  }), loadProducts: async ids => ids.map(id => record(id)), ...overrides };
}

test('guest cannot use paid search or read catalog', async () => {
  let called = false;
  await assert.rejects(searchCatalog({ data: request.data }, config, deps({ reserve: async () => { called = true; } })), { code: 'unauthenticated' });
  assert.equal(called, false);
});
test('missing configuration and invalid images fail before paid calls', async () => {
  await assert.rejects(searchCatalog(request, { ...config, minimumScore: '' }, deps()), { code: 'failed-precondition' });
  for (const data of [{ imageBase64: 'bad', category: 'tops' }, { imageBase64, category: 'tops OR color=red' }, { imageBase64: 'a'.repeat(3000000), category: 'tops' }]) {
    await assert.rejects(searchCatalog({ ...request, data }, config, deps()), { code: 'invalid-argument' });
  }
});
test('search sends an apparel crop and returns only current active catalog IDs', async () => {
  let payload;
  const response = await searchCatalog(request, config, deps({ query: async p => {
    payload = p;
    return { indexTime: '2026-12-01T00:00:00Z', results: [result('shirt', 0.9), result('deleted', 0.99), result('shoe', 0.95), result('weak', 0.2)] };
  }, loadProducts: async () => [record('shirt'), record('deleted', 'removed'), record('shoe', 'active', 'shoes'), record('weak')] }));
  assert.equal(payload.imageBase64, imageBase64);
  assert.equal(payload.category, 'tops');
  assert.deepEqual(response.matches, [{ id: 'shirt', score: 0.9 }]);
});
test('deduplicates products, rejects foreign resource paths and malformed scores', () => {
  const rows = [result('a', 0.7), result('a', 0.9), result('b', NaN), result('c', 1.5), result('d', 0.1), { product: { name: 'projects/foreign/locations/us-east1/products/e' }, score: 1 }];
  assert.deepEqual(rankCatalogResults(rows, ['a','b','c','d','e'].map(id => record(id)), config, 'tops'), [{ id: 'a', score: 0.9 }]);
});
test('empty, unindexed and provider-error responses never invent matches', async () => {
  const empty = await searchCatalog(request, config, deps({ query: async () => ({ indexTime: '2026-12-01T00:00:00Z', results: [] }) }));
  assert.deepEqual(empty.matches, []);
  await assert.rejects(searchCatalog(request, config, deps({ query: async () => ({ error: { message: 'private' } }) })), { code: 'unavailable' });
  await assert.rejects(searchCatalog(request, config, deps({ query: async () => ({}) })), { code: 'failed-precondition' });
});
test('quota refusal prevents provider invocation', async () => {
  let calls = 0;
  await assert.rejects(searchCatalog(request, config, deps({ reserve: async () => { throw new Error('quota'); }, query: async () => { calls++; } })), /quota/);
  assert.equal(calls, 0);
});

test('fashion encoder uses the same active-catalog boundary without Google product sets', async () => {
  let payload;
  const response = await searchCatalog(request, { provider: 'fashion', minimumScore: 0.6 }, deps({
    query: async p => { payload = p; return { indexTime: '2026-12-01T00:00:00Z', results: [{ id: 'shirt', score: 0.8 }, { id: 'gone', score: 0.95 }] }; },
    loadProducts: async () => [record('shirt')]
  }));
  assert.equal(payload.imageBase64, imageBase64);
  assert.equal(payload.category, 'tops');
  assert.deepEqual(response.matches, [{ id: 'shirt', score: 0.8 }]);
});
