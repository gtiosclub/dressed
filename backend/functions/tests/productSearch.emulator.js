// Run only against the explicit local emulator: never connects to a real project.
import assert from 'node:assert/strict';
import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
if (process.env.FIRESTORE_EMULATOR_HOST !== '127.0.0.1:8180') throw new Error('Local emulator required');
initializeApp({ projectId: 'demo-dressed-matching' });
const { reserveSearch, matchCatalogProducts } = await import('../catalogMatching.js');
const db = getFirestore();
await db.recursiveDelete(db.collection('_productSearchUsage'));
const now = Date.UTC(2026, 11, 1, 12);
const outcomes = await Promise.allSettled([reserveSearch(db, 'one', now, 1000), reserveSearch(db, 'two', now, 1000)]);
assert.equal(outcomes.filter(o => o.status === 'fulfilled').length, 1, 'Concurrent requests share the quota');
assert.equal(outcomes.find(o => o.status === 'rejected').reason.code, 'resource-exhausted');
await assert.rejects(matchCatalogProducts.run({ data: {} }), { code: 'unauthenticated' });
await assert.rejects(matchCatalogProducts.run({ auth: { uid: 'owner' }, data: {} }), { code: 'failed-precondition' });
// Regression: a normal multi-garment session must continue past the old 20-search cap.
for (let i = 1; i <= 21; i++) await reserveSearch(db, 'daily-owner', now + i * 61000);
const { createHash } = await import('node:crypto');
const owner = createHash('sha256').update('daily-owner').digest('hex');
const later = now + 30 * 61000;
await db.doc(`_productSearchUsage/${owner}`).set({ day: '2026-12-01', count: 20000 });
await db.doc('_productSearchUsage/global').set({ day: '2026-12-01', count: 100000, lastRequest: later });
await reserveSearch(db, 'daily-owner', later);
// Optional future caps must still work when explicitly configured.
await assert.rejects(reserveSearch(db, 'daily-owner', later + 1000, 0,
  { userDailyLimit: 20, globalDailyLimit: 0 }), { code: 'resource-exhausted' });
await assert.rejects(reserveSearch(db, 'other-owner', later + 2000, 0,
  { userDailyLimit: 0, globalDailyLimit: 100 }), { code: 'resource-exhausted' });
await reserveSearch(db, 'daily-owner', now + 86400000, 0,
  { userDailyLimit: 20, globalDailyLimit: 100 });
await assert.rejects(reserveSearch(db, 'daily-owner', now, 0,
  { userDailyLimit: -1, globalDailyLimit: 0 }), { code: 'failed-precondition' });
console.log('Passed: 21-search recovery, disabled caps at high counts, optional caps, UTC reset, auth and concurrency.');
await db.terminate();
