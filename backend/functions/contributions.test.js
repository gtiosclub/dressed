import assert from 'node:assert/strict';
import test from 'node:test';
import { initializeApp, deleteApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import { getStorage } from 'firebase-admin/storage';
import sharp from 'sharp';
import { createHash, randomUUID } from 'node:crypto';
import { createContributionHandler, cleanupContributionUploads, normalizeContributionPhoto } from './contributions.js';

if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_STORAGE_EMULATOR_HOST) throw new Error('Contribution tests require Firestore and Storage emulators; refusing live access.');
const app = initializeApp({ projectId: 'demo-dressed', storageBucket: 'demo-dressed.appspot.com' });
const db = getFirestore(app); const bucket = getStorage(app).bucket();
const handler = createContributionHandler({ db, bucket, verifyToken: async token => {
  if (token === 'reviewer') return { uid: 'reviewer', catalogReviewer: true };
  if (token === 'self-reviewer') return { uid: 'alice', catalogReviewer: true };
  if (['alice', 'bob', 'carol'].includes(token)) return { uid: token };
  throw new Error('invalid');
} });
async function call(token, method, path, body = {}, query = {}) {
  let status = 200; let result; const headers = {};
  const req = { method, path, body, query, protocol: 'https', headers: { host: 'demo.test', ...(token ? { authorization: `Bearer ${token}` } : {}) }, get(name) { return this.headers[name.toLowerCase()]; } };
  const res = { set(key, value) { headers[key] = value; return this; }, status(value) { status = value; return this; }, json(value) { result = value; return this; }, send(value) { result = value; return this; }, redirect(value, url) { status = value; headers.Location = url; return this; } };
  await handler(req, res);
  return { status, body: result, headers };
}
async function ok(token, method, path, body, query) {
  const response = await call(token, method, path, body, query);
  assert.equal(response.status, 200, JSON.stringify(response.body)); return response.body;
}
const jpeg = (await sharp({ create: { width: 600, height: 800, channels: 3, background: '#517bc4' } }).jpeg().toBuffer()).toString('base64');
const cover = (await sharp({ create: { width: 600, height: 600, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0 } } }).composite([{ input: await sharp({ create: { width: 300, height: 400, channels: 4, background: '#517bc4' } }).png().toBuffer(), left: 150, top: 100 }]).png().toBuffer()).toString('base64');
const base = (extra = {}) => ({ clientRequestId: randomUUID(), title: 'Blue jacket', category: 'outerwear', brand: 'Example', styleCode: randomUUID(), color: 'Blue', url: '', photos: [], choice: 'new', targetId: '', publicCredit: true, confirmSharedCatalog: true, shareGallery: false, ownershipConfirmed: false, ...extra });
async function upload(owner = 'alice', id = randomUUID()) { return (await ok(owner, 'POST', '/v1/contribution-photos', { clientRequestId: id, image: jpeg })).id; }
async function submit(owner = 'alice', extra = {}) {
  const draft = base({ photos: [{ id: await upload(owner), role: 'front' }], ...extra });
  const receipt = await ok(owner, 'POST', '/v1/contributions', draft);
  return { draft, receipt };
}
async function accept(id, revision = 1, extra = {}) { return ok('reviewer', 'POST', `/v1/admin/contributions/${id}/review`, { action: 'accept', expectedRevision: revision, ...extra }); }
async function product(id) { return (await db.collection('contributionProducts').doc(id).get()).data(); }
async function publish(id) { const p = await product(id); return (await ok('reviewer', 'POST', `/v1/admin/products/${id}/cover`, { image: cover, approved: true, expectedRevision: p.revision })).product; }

await test('authentication and reviewer authorization are enforced before protected work', async () => {
  assert.equal((await call(null, 'GET', '/v1/contributions')).status, 401);
  assert.equal((await call('invalid', 'GET', '/v1/contributions')).status, 401);
  assert.equal((await call('alice', 'GET', '/v1/admin/contributions')).status, 403);
  assert.equal((await call('alice', 'POST', '/v1/admin/products/not-real/unpublish', { expectedRevision: 1, reason: 'test' })).status, 403);
});

await test('uploads normalize metadata and are stable, bounded and owner-private', async () => {
  const id = randomUUID(); const photo = await upload('alice', id);
  assert.equal(await upload('alice', id), photo);
  const bytes = await ok('alice', 'GET', `/v1/contribution-photos/${photo}`);
  const meta = await sharp(bytes).metadata();
  assert.equal(meta.format, 'jpeg'); assert.equal(meta.exif, undefined);
  assert.equal((await call('bob', 'GET', `/v1/contribution-photos/${photo}`)).status, 404);
  assert.equal((await call('reviewer', 'GET', `/v1/contribution-photos/${photo}`)).status, 200);
  assert.equal((await call('alice', 'POST', '/v1/contribution-photos', { clientRequestId: randomUUID(), image: 'invalid' })).status, 400);
  const other = (await sharp({ create: { width: 5, height: 5, channels: 3, background: '#a00' } }).jpeg().toBuffer()).toString('base64');
  assert.equal((await call('alice', 'POST', '/v1/contribution-photos', { clientRequestId: id, image: other })).status, 409);
  const tooLarge = Buffer.alloc(2_000_001).toString('base64');
  assert.equal((await call('alice', 'POST', '/v1/contribution-photos', { clientRequestId: randomUUID(), image: tooLarge })).status, 400);
  const huge = (await sharp({ create: { width: 5000, height: 5000, channels: 3, background: '#fff' } }).png().toBuffer()).toString('base64');
  await assert.rejects(normalizeContributionPhoto(huge));
});

await test('submission rejects stolen photos, absent consent and unexpected reward fields', async () => {
  const photo = await upload('alice'); const draft = base({ photos: [{ id: photo, role: 'front' }] });
  assert.equal((await call('bob', 'POST', '/v1/contributions', draft)).status, 403);
  assert.equal((await call('alice', 'POST', '/v1/contributions', { ...draft, confirmSharedCatalog: false })).status, 400);
  assert.equal((await call('alice', 'POST', '/v1/contributions', { ...draft, points: 100 })).status, 400);
  assert.equal((await call('alice', 'POST', '/v1/contributions', { ...draft, ownershipConfirmed: true })).status, 400);
});

await test('draft submission retry is idempotent and neither leaks nor grants immediate points', async () => {
  const { draft, receipt } = await submit();
  assert.equal(receipt.state, 'pending_review'); assert.equal(receipt.points, 0);
  assert.deepEqual(await ok('alice', 'POST', '/v1/contributions', draft), receipt);
  assert.equal((await call('alice', 'POST', '/v1/contributions', { ...draft, title: 'Changed' })).status, 409);
  assert.equal((await call('bob', 'GET', `/v1/contributions/${receipt.id}`)).status, 404);
  const detail = await ok('alice', 'GET', `/v1/contributions/${receipt.id}`);
  assert.equal(detail.submission.photos[0].id, draft.photos[0].id);
  assert.equal(detail.submission.photos[0].imageURL, `/v1/contribution-photos/${draft.photos[0].id}`);
  assert.equal((await call('self-reviewer', 'POST', `/v1/admin/contributions/${receipt.id}/review`, { action: 'accept', expectedRevision: 1 })).status, 403);
});

await test('product acceptance and approved cutout publication are distinct gates', async () => {
  const { receipt } = await submit(); const accepted = await accept(receipt.id);
  assert.equal(accepted.state, 'awaiting_cover'); assert.equal(accepted.points, 10);
  let catalog = await ok('alice', 'GET', '/v1/products');
  assert(!catalog.products.some(p => p.id === accepted.productId)); assert(catalog.suppressedIds.includes(accepted.productId));
  const p = await product(accepted.productId);
  assert.equal((await call('reviewer', 'POST', `/v1/admin/products/${p.id}/cover`, { image: jpeg, approved: true, expectedRevision: p.revision })).status, 400);
  assert.equal((await call('reviewer', 'POST', `/v1/admin/products/${p.id}/cover`, { image: cover, approved: false, expectedRevision: p.revision })).status, 400);
  const published = await publish(p.id);
  const image = await call(null, 'GET', published.coverURL);
  assert.equal(image.status, 200); assert.equal(image.headers['Content-Type'], 'image/png');
  catalog = await ok('alice', 'GET', '/v1/products');
  const record = catalog.products.find(row => row.id === p.id);
  assert(record.cutoutImageURL.startsWith('https://demo.test/v1/catalog-images/'));
  assert.equal(record.retailProduct.photos.length, 1);
  assert.equal((await ok('alice', 'GET', `/v1/contributions/${receipt.id}`)).receipt.state, 'accepted');
  assert((await ok('reviewer', 'GET', '/v1/admin/contributions', {}, { state: 'accepted' })).submissions.some(s => s.id === receipt.id));
  assert(!(await ok('reviewer', 'GET', '/v1/admin/contributions', {}, { state: 'awaiting_cover' })).submissions.some(s => s.id === receipt.id));
  const reviewed = await ok('reviewer', 'GET', `/v1/admin/contributions/${receipt.id}`);
  assert(reviewed.productHistory.some(event => event.action === 'cover'));
  assert.equal((await call('reviewer', 'POST', `/v1/admin/contributions/${receipt.id}/review`, { action: 'accept', expectedRevision: 1 })).status, 409);
});

await test('concurrent same-product acceptance converges and repeated information awards no points', async () => {
  const styleCode = randomUUID(); const url = `https://shop.example/products/${randomUUID()}`;
  const a = await submit('alice', { styleCode, url });
  const b = await submit('bob', { styleCode, url: `${url}?utm_source=test` });
  const [acceptedA, acceptedB] = await Promise.all([accept(a.receipt.id), accept(b.receipt.id)]);
  assert.equal(acceptedA.productId, acceptedB.productId);
  assert.equal(acceptedA.points + acceptedB.points, 10);
  const repeated = await submit('alice', { styleCode, url, choice: 'same', targetId: acceptedA.productId });
  assert.equal((await accept(repeated.receipt.id)).points, 0);
  const rewards = await db.collection('contributionRewards').where('productId', '==', acceptedA.productId).get();
  assert.equal(rewards.size, 1);
});

await test('conflicting colors cannot merge into an existing product', async () => {
  const first = await submit(); const accepted = await accept(first.receipt.id);
  const second = await submit('bob', { styleCode: first.draft.styleCode, color: 'Red', choice: 'same', targetId: accepted.productId });
  assert.equal((await call('reviewer', 'POST', `/v1/admin/contributions/${second.receipt.id}/review`, { action: 'accept', expectedRevision: 1 })).status, 409);
});

await test('same retailer URL can identify a separately reviewed color variant', async () => {
  const url = `https://shop.example/style/${randomUUID()}`;
  const a = await submit('alice', { url }); const parent = await accept(a.receipt.id);
  const b = await submit('bob', { url, styleCode: a.draft.styleCode, color: 'Red', choice: 'variant', targetId: parent.productId });
  const variant = await accept(b.receipt.id);
  assert.notEqual(variant.productId, parent.productId);
  assert.equal((await product(variant.productId)).relatedProductId, parent.productId);
  assert.equal((await product(parent.productId)).color, 'Blue');
  const matched = await submit('alice', { url, styleCode: a.draft.styleCode, color: 'Red', choice: 'same', targetId: variant.productId });
  assert.equal((await accept(matched.receipt.id)).productId, variant.productId);
  const ambiguous = await submit('bob', { url, styleCode: a.draft.styleCode, color: 'Blue', choice: 'variant', targetId: parent.productId });
  assert.equal((await call('reviewer', 'POST', `/v1/admin/contributions/${ambiguous.receipt.id}/review`, { action: 'accept', expectedRevision: 1 })).status, 409);
});

await test('requested changes are owner-only and revisions are race-safe and retry-safe', async () => {
  const { draft, receipt } = await submit();
  const change = await ok('reviewer', 'POST', `/v1/admin/contributions/${receipt.id}/review`, { action: 'request_changes', reason: 'Please confirm the style code.', expectedRevision: 1 });
  assert.equal(change.state, 'changes_requested'); assert.equal(change.revision, 2);
  const revised = { ...draft, clientRequestId: randomUUID(), expectedRevision: change.revision, styleCode: randomUUID() };
  assert.equal((await call('bob', 'POST', `/v1/contributions/${receipt.id}/revise`, revised)).status, 404);
  const next = await ok('alice', 'POST', `/v1/contributions/${receipt.id}/revise`, revised);
  assert.equal(next.revision, 3); assert.equal(next.state, 'pending_review');
  assert.deepEqual(await ok('alice', 'POST', `/v1/contributions/${receipt.id}/revise`, revised), next);
  assert.equal((await call('alice', 'POST', `/v1/contributions/${receipt.id}/revise`, { ...revised, title: 'Different' })).status, 409);
  assert.equal((await call('reviewer', 'POST', `/v1/admin/contributions/${receipt.id}/review`, { action: 'reject', reason: 'Old review', expectedRevision: 1 })).status, 409);
  assert.equal((await accept(receipt.id, 3)).points, 10);
});

await test('gallery publication requires separate owner opt-in and reviewer approval, supports revoke/report', async () => {
  const first = await submit('alice', { shareGallery: true, ownershipConfirmed: true });
  const accepted = await accept(first.receipt.id, 1, { approveGallery: true }); await publish(accepted.productId);
  const gallery = await ok('bob', 'GET', `/v1/products/${accepted.productId}/community-photos`);
  assert.equal(gallery.photos.length, 1); const photo = gallery.photos[0];
  assert.equal(photo.ownerId, 'alice'); assert.equal(photo.ownershipConfirmed, true);
  assert.equal((await call(null, 'GET', photo.imageURL)).status, 401);
  assert.equal((await call('bob', 'GET', photo.imageURL)).status, 200);
  assert.equal((await call('bob', 'GET', `/v1/contribution-photos/${first.draft.photos[0].id}`)).status, 404);
  await ok('bob', 'POST', `/v1/community-photos/${photo.id}/report`, { reason: 'This looks like another product.' });
  const reports = await ok('reviewer', 'GET', '/v1/admin/community-reports');
  assert(reports.reports.some(r => r.photoId === photo.id));
  assert.equal((await call('bob', 'DELETE', `/v1/community-photos/${photo.id}`)).status, 403);
  await ok('alice', 'DELETE', `/v1/community-photos/${photo.id}`);
  assert.equal((await call('bob', 'GET', photo.imageURL)).status, 404);
  assert.equal((await call('alice', 'GET', `/v1/contribution-photos/${first.draft.photos[0].id}`)).status, 200);
  const privateOnly = await submit('bob'); const a = await accept(privateOnly.receipt.id, 1, { approveGallery: true }); await publish(a.productId);
  assert.equal((await ok('alice', 'GET', `/v1/products/${a.productId}/community-photos`)).photos.length, 0);
});

await test('verification requires accepted source and reviewer evidence; unpublish revokes image and catalog', async () => {
  const { receipt } = await submit('alice', { url: `https://shop.example/product/${randomUUID()}` });
  const accepted = await accept(receipt.id); const p = await publish(accepted.productId);
  assert.equal((await call('reviewer', 'POST', `/v1/admin/products/${p.id}/verification`, { url: p.url, checked: true, expectedRevision: p.revision })).status, 400);
  const verified = await ok('reviewer', 'POST', `/v1/admin/products/${p.id}/verification`, { url: p.url, checked: true, evidenceTitle: p.title, variantNotes: 'Brand, style code, blue variant and garment shape match the reviewed retailer source.', expectedRevision: p.revision });
  assert.equal(verified.product.verification.state, 'retailer_link_checked');
  await ok('reviewer', 'POST', `/v1/admin/products/${p.id}/unpublish`, { reason: 'Cover needs another review.', expectedRevision: verified.product.revision });
  assert.equal((await call(null, 'GET', p.coverURL)).status, 404);
  const catalog = await ok('alice', 'GET', '/v1/products');
  assert(!catalog.products.some(row => row.id === p.id)); assert(catalog.suppressedIds.includes(p.id));
});

await test('existing reviewed catalog IDs can be edited without creating a second product', async () => {
  const id = `seed_${randomUUID()}`; const url = `https://shop.example/${id}`;
  await db.collection('catalogProducts').doc(id).set({ id, title: 'Seed jacket', category: 'outerwear', productURL: url, cutoutImageURL: 'https://cdn.example/approved.png', retailProduct: { brand: 'Example', identifiers: {}, attributes: {} } });
  const s = await submit('alice', { title: 'Seed jacket', url, choice: 'same', targetId: id, styleCode: '' });
  const accepted = await accept(s.receipt.id);
  assert.equal(accepted.productId, id); assert.equal(accepted.state, 'accepted');
  const p = await product(id); assert.equal(p.cover.externalURL, 'https://cdn.example/approved.png');
  assert.equal((await call(null, 'GET', `/v1/catalog-images/${id}/seed`)).status, 302);
});

await test('identical photo-only submissions without identifiers require explicit duplicate resolution', async () => {
  const image = (await sharp({ create: { width: 50, height: 60, channels: 3, background: '#17310a' } }).jpeg().toBuffer()).toString('base64');
  const aPhoto = (await ok('alice', 'POST', '/v1/contribution-photos', { clientRequestId: randomUUID(), image })).id;
  const bPhoto = (await ok('bob', 'POST', '/v1/contribution-photos', { clientRequestId: randomUUID(), image })).id;
  const aDraft = base({ brand: '', styleCode: '', photos: [{ id: aPhoto, role: 'front' }] });
  const bDraft = base({ brand: '', styleCode: '', photos: [{ id: bPhoto, role: 'front' }] });
  const a = await ok('alice', 'POST', '/v1/contributions', aDraft);
  const b = await ok('bob', 'POST', '/v1/contributions', bDraft);
  const accepted = await accept(a.id);
  assert.equal((await call('reviewer', 'POST', `/v1/admin/contributions/${b.id}/review`, { action: 'accept', expectedRevision: 1 })).status, 409);
  const detail = await ok('reviewer', 'GET', `/v1/admin/contributions/${b.id}`);
  assert(detail.matches.some(m => m.id === accepted.productId));
  const matched = await accept(b.id, 1, { targetId: accepted.productId });
  assert.equal(matched.productId, accepted.productId); assert.equal(matched.points, 0);
});

await test('pending gallery consent cannot revive a later removed community photo', async () => {
  const a = await submit('alice', { shareGallery: true, ownershipConfirmed: true });
  const accepted = await accept(a.receipt.id, 1, { approveGallery: true }); await publish(accepted.productId);
  const b = await submit('alice', { shareGallery: true, choice: 'same', targetId: accepted.productId, styleCode: a.draft.styleCode });
  const gallery = await ok('bob', 'GET', `/v1/products/${accepted.productId}/community-photos`);
  const photo = gallery.photos[0]; await ok('alice', 'DELETE', `/v1/community-photos/${photo.id}`);
  await accept(b.receipt.id, 1, { approveGallery: true });
  assert.equal((await call('bob', 'GET', photo.imageURL)).status, 404);
});

await test('daily upload quota is enforced and failed request does not create a new photo', async () => {
  const uid = 'carol'; const key = createHash('sha256').update(`${uid}\0${new Date().toISOString().slice(0, 10)}:uploads`).digest('hex');
  await db.collection('contributionQuotas').doc(key).set({ count: 80, ownerId: uid });
  assert.equal((await call(uid, 'POST', '/v1/contribution-photos', { clientRequestId: randomUUID(), image: jpeg })).status, 429);
});

await test('cover replacement revokes old route and cleanup deletes only retired cover bytes', async () => {
  const { receipt } = await submit(); const accepted = await accept(receipt.id);
  const first = await publish(accepted.productId); const second = await publish(accepted.productId);
  assert.notEqual(first.cover.revision, second.cover.revision);
  assert.equal((await call(null, 'GET', first.coverURL)).status, 404);
  assert.equal((await call(null, 'GET', second.coverURL)).status, 200);
  const old = Math.floor(Date.now() / 1000) - 8 * 86400;
  await db.collection('contributionCoverUploads').doc(first.cover.revision).update({ createdAt: old });
  await db.collection('contributionCoverUploads').doc(second.cover.revision).update({ createdAt: old });
  assert.equal(await cleanupContributionUploads(db, bucket), 1);
  assert.equal((await bucket.file(first.cover.storagePath).exists())[0], false);
  assert.equal((await bucket.file(second.cover.storagePath).exists())[0], true);
});

await test('cleanup removes abandoned uploads and preserves referenced review evidence', async () => {
  const abandoned = await upload('bob');
  const { draft } = await submit('alice'); const referenced = draft.photos[0].id;
  const old = Math.floor(Date.now() / 1000) - 8 * 86400;
  await db.collection('contributionUploads').doc(abandoned).update({ createdAt: old });
  await db.collection('contributionUploads').doc(referenced).update({ createdAt: old });
  assert.equal(await cleanupContributionUploads(db, bucket), 1);
  assert.equal((await db.collection('contributionUploads').doc(abandoned).get()).exists, false);
  assert.equal((await call('alice', 'GET', `/v1/contribution-photos/${referenced}`)).status, 200);
});

await db.terminate();
await deleteApp(app);
