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
const outcomes = await Promise.allSettled([reserveSearch(db, 'one', now), reserveSearch(db, 'two', now)]);
assert.equal(outcomes.filter(o => o.status === 'fulfilled').length, 1, 'Concurrent requests share the quota');
assert.equal(outcomes.find(o => o.status === 'rejected').reason.code, 'resource-exhausted');
await assert.rejects(matchCatalogProducts.run({ data: {} }), { code: 'unauthenticated' });
await assert.rejects(matchCatalogProducts.run({ auth: { uid: 'owner' }, data: {} }), { code: 'failed-precondition' });
for (let i = 1; i <= 20; i++) await reserveSearch(db, 'daily-owner', now + i * 61000);
await assert.rejects(reserveSearch(db, 'daily-owner', now + 21 * 61000), { code: 'resource-exhausted' });
console.log('Emulator checks passed: guest denial, disabled config, concurrent global reservation, per-owner daily cap.');
await db.terminate();
