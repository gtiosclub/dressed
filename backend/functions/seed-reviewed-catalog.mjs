// Import the already-reviewed app catalog. Default dry run; no runtime crawl or paid model.
import { readFile } from 'node:fs/promises';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { Firestore } from '@google-cloud/firestore';
import { Storage } from '@google-cloud/storage';
import { GoogleAuth, OAuth2Client } from 'google-auth-library';
import path from 'node:path';
import { createHash, randomUUID } from 'node:crypto';
import { initializeApp, applicationDefault } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import { getStorage } from 'firebase-admin/storage';
import sharp from 'sharp';
import { canonicalProductURL } from './contributions.js';

// Avoid dumping HTTP request objects (which can contain auth headers) on errors.
process.on('uncaughtException', error => {
  console.error(JSON.stringify({ error: 'catalog_seed_failed', code: error.code || error.name || 'unknown' }));
  process.exit(1);
});
const args = process.argv.slice(2);
const value = key => args.includes(key) ? args[args.indexOf(key) + 1] : undefined;
const project = value('--project'), bucketName = value('--bucket'), pack = value('--pack');
if (!project || !bucketName || !pack) throw new Error('Usage: node seed-reviewed-catalog.mjs --project PROJECT --bucket BUCKET --pack /path/to/CatalogPack.bundle [--gcloud] [--apply]');
const root = path.resolve(pack);
const index = JSON.parse(await readFile(path.join(root, 'index.json'), 'utf8'));
if (!Array.isArray(index.products) || index.products.length > 10000) throw new Error('Invalid catalog pack');
const fold = v => String(v || '').normalize('NFKC').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
const hash = v => createHash('sha256').update(v).digest('hex');
const items = [];
for (const record of index.products) {
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(record.id)) throw new Error('Invalid catalog product ID');
  const file = path.resolve(root, record.cutoutImageURL || '');
  if (!file.startsWith(root + path.sep) || !record.cutoutImageURL?.startsWith('cutouts/')) throw new Error('Invalid cutout path');
  const png = await sharp(await readFile(file), { limitInputPixels: 20_000_000 }).rotate()
    .resize(1600, 1600, { fit: 'inside', withoutEnlargement: true }).png().toBuffer();
  const meta = await sharp(png).metadata();
  if (!meta.hasAlpha || meta.width < 512 || meta.height < 512) throw new Error(`Cutout ${record.id} must be transparent and at least 512px each side`);
  items.push({ record, png });
}
console.log(JSON.stringify({ project, bucket: bucketName, reviewedProducts: items.length, dryRun: !args.includes('--apply') }));
if (!args.includes('--apply')) process.exit(0);
let db, bucket;
if (args.includes('--gcloud')) {
  // Use the operator's existing gcloud login. No credential file, key, or token is
  // written to disk or logged; refresh obtains another short-lived access token.
  const run = promisify(execFile);
  async function freshToken() {
    try {
      const { stdout } = await run('gcloud', ['auth', 'print-access-token'], { maxBuffer: 64 * 1024 });
      const access_token = stdout.trim();
      if (!access_token) throw new Error('empty token');
      return { access_token, expiry_date: Date.now() + 50 * 60 * 1000 };
    } catch { throw new Error('Could not obtain an access token from the existing gcloud login.'); }
  }
  const authClient = new OAuth2Client();
  authClient.setCredentials(await freshToken());
  authClient.refreshHandler = freshToken;
  const auth = new GoogleAuth({ projectId: project, authClient });
  db = new Firestore({ projectId: project, auth });
  bucket = new Storage({ projectId: project, authClient }).bucket(bucketName);
} else {
  initializeApp({ projectId: project, storageBucket: bucketName, credential: applicationDefault() });
  db = getFirestore(); bucket = getStorage().bucket();
}
let imported = 0, skipped = 0;
for (const { record, png } of items) {
  const ref = db.collection('contributionProducts').doc(record.id);
  if ((await ref.get()).exists) { skipped++; if ((imported + skipped) % 25 === 0) console.log(JSON.stringify({ processed: imported + skipped, imported, skipped })); continue; } // Never overwrite community edits or revocations.
  const url = canonicalProductURL(record.productURL || '');
  const brand = record.retailProduct?.brand || '';
  const styleCode = record.retailProduct?.identifiers?.styleCode || '';
  const color = record.retailProduct?.attributes?.color || '';
  const keys = [url ? `url:${url}` : null, brand && styleCode ? `style:${fold(brand)}|${fold(styleCode)}|${fold(color)}` : null].filter(Boolean);
  const identities = keys.map(key => db.collection('contributionIdentities').doc(hash(key)));
  const revision = randomUUID(), storagePath = `contributionCovers/${record.id}/${revision}.png`;
  await bucket.file(storagePath).save(png, { resumable: false, contentType: 'image/png', metadata: { cacheControl: 'private, max-age=60' } });
  const accepted = await db.runTransaction(async tx => {
    const current = await tx.get(ref);
    const locks = await Promise.all(identities.map(lock => tx.get(lock)));
    if (current.exists || locks.some(lock => lock.exists && lock.data().productId !== record.id)) return false;
    const stamp = Math.floor(Date.now() / 1000);
    tx.create(ref, {
      id: record.id, title: record.title, category: record.category, brand, styleCode, color, url, urls: url ? [url] : [],
      source: record.source || 'catalog', retailer: record.retailer || 'Catalog',
      accepted: true, state: 'published', revision: 1, createdAt: stamp, updatedAt: stamp,
      ownerIds: [], photoHashes: [], contributions: [],
      searchTokens: [...new Set(fold([record.title, brand, record.category, styleCode, color].join(' ')).split(' ').filter(t => t.length > 1))].slice(0, 40),
      cover: { revision, storagePath, approvedBy: 'catalog-seed', approvedAt: stamp }
    });
    for (const lock of identities) tx.set(lock, { productId: record.id, createdAt: stamp });
    return true;
  });
  if (accepted) imported++;
  else { skipped++; await bucket.file(storagePath).delete({ ignoreNotFound: true }); }
  if ((imported + skipped) % 25 === 0) console.log(JSON.stringify({ processed: imported + skipped, imported, skipped }));
}
await db.terminate();
console.log(JSON.stringify({ imported, skipped }));
