/** Reviewed community catalog API. No client writes to canonical products or points. */
import { createHash, randomUUID } from 'node:crypto';
import { isIP } from 'node:net';
import { getAuth } from 'firebase-admin/auth';
import { getFirestore, FieldValue } from 'firebase-admin/firestore';
import { getStorage } from 'firebase-admin/storage';
import { onRequest } from 'firebase-functions/v2/https';
import { onSchedule } from 'firebase-functions/v2/scheduler';
import sharp from 'sharp';

const MAX_PHOTOS = 8;
const MAX_UPLOAD = 2_000_000;
const MAX_COVER = 4 * 1024 * 1024;
const categories = new Set(['tops', 'pants', 'skirts', 'dresses', 'shoes', 'outerwear', 'accessories', 'other']);
const roles = new Set(['front', 'back', 'detail', 'tag', 'on-body', 'other']);
const choices = new Set(['same', 'variant', 'new', 'unsure']);
const states = new Set(['pending_review', 'changes_requested', 'awaiting_cover', 'accepted', 'rejected']);
const sha = value => createHash('sha256').update(value).digest('hex');
const now = () => Math.floor(Date.now() / 1000);
const fold = value => String(value || '').normalize('NFKC').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
export const tokens = value => [...new Set(fold(value).split(' ').filter(v => v.length > 1))].slice(0, 40);
const idFor = (uid, requestId) => sha(`${uid}\0${requestId}`);
const reviewer = auth => auth.catalogReviewer === true || auth.admin === true;

class ApiError extends Error {
  constructor(status, code, message) { super(message); this.status = status; this.code = code; }
}
function fail(status, code, message) { throw new ApiError(status, code, message); }
function text(value, max = 300, required = false) {
  if (typeof value !== 'string' || value.length > max || (required && !value.trim())) fail(400, 'invalid_input', 'Check the submitted fields.');
  return value.trim();
}
function safeId(value) {
  const result = text(value, 128, true);
  if (!/^[A-Za-z0-9_-]+$/.test(result)) fail(400, 'invalid_id', 'Invalid identifier.');
  return result;
}
function requestId(value) { return text(value, 100, true); }
function exactFields(body, allowed) {
  if (!body || typeof body !== 'object' || Array.isArray(body) || Object.keys(body).some(k => !allowed.includes(k))) {
    fail(400, 'invalid_input', 'Unexpected request fields.');
  }
}
function boolean(value, fallback = false) {
  if (value === undefined) return fallback;
  if (typeof value !== 'boolean') fail(400, 'invalid_input', 'Expected a true or false choice.');
  return value;
}
function revision(value) {
  if (!Number.isSafeInteger(value) || value < 1) fail(400, 'revision_required', 'Refresh this record before saving.');
  return value;
}
export function canonicalProductURL(value) {
  if (!value) return '';
  let url;
  try { url = new URL(text(value, 2000, true)); } catch { fail(400, 'invalid_url', 'Enter a public HTTPS product link.'); }
  if (url.protocol !== 'https:' || url.username || url.password || isIP(url.hostname.replace(/[\[\]]/g, '')) || !url.hostname.includes('.') || /\.(local|internal|localhost)$/.test(url.hostname)) {
    fail(400, 'invalid_url', 'Enter a public HTTPS product link.');
  }
  url.hash = '';
  for (const key of [...url.searchParams.keys()]) if (/^(utm_|fbclid$|gclid$)/i.test(key)) url.searchParams.delete(key);
  url.searchParams.sort();
  return url.toString();
}
function payload(body, { submitting = false, revising = false } = {}) {
  exactFields(body, ['clientRequestId', 'title', 'category', 'brand', 'styleCode', 'color', 'url', 'photos', 'choice', 'targetId', 'publicCredit', 'confirmSharedCatalog', 'shareGallery', 'ownershipConfirmed', ...(revising ? ['expectedRevision'] : [])]);
  const result = {
    clientRequestId: requestId(body.clientRequestId), title: text(body.title ?? '', 300, true),
    category: text(body.category ?? '', 40, true), brand: text(body.brand ?? '', 120),
    styleCode: text(body.styleCode ?? '', 120), color: text(body.color ?? '', 120),
    url: canonicalProductURL(body.url), photos: [], choice: text(body.choice ?? '', 20),
    targetId: body.targetId ? safeId(body.targetId) : '', publicCredit: boolean(body.publicCredit),
    shareGallery: boolean(body.shareGallery), ownershipConfirmed: boolean(body.ownershipConfirmed),
    confirmSharedCatalog: boolean(body.confirmSharedCatalog),
  };
  if (!categories.has(result.category) || !Array.isArray(body.photos) || body.photos.length > MAX_PHOTOS) fail(400, 'invalid_input', 'Choose a category and at most eight photos.');
  for (const photo of body.photos) {
    exactFields(photo, ['id', 'role']);
    const id = safeId(photo.id); const role = text(photo.role ?? 'other', 20);
    if (!roles.has(role) || result.photos.some(p => p.id === id)) fail(400, 'invalid_input', 'Check the selected photos.');
    result.photos.push({ id, role });
  }
  if (!result.photos.length && !result.url) fail(400, 'evidence_required', 'Add photos or a product link.');
  if (result.ownershipConfirmed && !result.shareGallery) fail(400, 'consent_required', 'Ownership attribution requires gallery sharing consent.');
  if (submitting && (!result.confirmSharedCatalog || !choices.has(result.choice))) fail(400, 'consent_required', 'Review the match and confirm sharing before submitting.');
  if (submitting && ['same', 'variant'].includes(result.choice) && !result.targetId) fail(400, 'target_required', 'Select the existing product.');
  if (revising) result.expectedRevision = revision(body.expectedRevision);
  return result;
}
function decodeImage(value, max) {
  if (typeof value !== 'string' || value.length > Math.ceil(max / 3) * 4 || !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/.test(value)) fail(400, 'invalid_image', 'Choose a valid image within the size limit.');
  const bytes = Buffer.from(value, 'base64');
  if (!bytes.length || bytes.length > max) fail(400, 'invalid_image', 'Choose a valid image within the size limit.');
  return bytes;
}
export async function normalizeContributionPhoto(encoded) {
  try {
    const bytes = decodeImage(encoded, MAX_UPLOAD);
    const output = await sharp(bytes, { limitInputPixels: 20_000_000, animated: false }).rotate().flatten({ background: '#ffffff' }).resize(1600, 1600, { fit: 'inside', withoutEnlargement: true }).jpeg({ quality: 85 }).toBuffer();
    const pixels = await sharp(output).resize(9, 8, { fit: 'fill' }).greyscale().raw().toBuffer();
    let bits = 0n;
    for (let y = 0; y < 8; y++) for (let x = 0; x < 8; x++) if (pixels[y * 9 + x] > pixels[y * 9 + x + 1]) bits |= 1n << BigInt(y * 8 + x);
    return { bytes: output, hash: sha(output), visualHash: bits.toString(16).padStart(16, '0') };
  } catch (error) { if (error instanceof ApiError) throw error; fail(400, 'invalid_image', 'This photo could not be processed.'); }
}
export async function normalizeCatalogCover(encoded) {
  try {
    const bytes = decodeImage(encoded, MAX_COVER);
    const meta = await sharp(bytes, { limitInputPixels: 20_000_000 }).metadata();
    if (meta.format !== 'png' || !meta.hasAlpha || meta.width < 512 || meta.height < 512 || (meta.pages ?? 1) > 1) fail(400, 'invalid_cover', 'Choose a transparent PNG at least 512 × 512 pixels.');
    const { data, info } = await sharp(bytes, { limitInputPixels: 20_000_000 }).rotate().resize(1600, 1600, { fit: 'inside', withoutEnlargement: true }).ensureAlpha().raw().toBuffer({ resolveWithObject: true });
    let transparent = 0; let opaque = 0;
    for (let i = info.channels - 1; i < data.length; i += info.channels) { if (data[i] < 16) transparent++; if (data[i] > 200) opaque++; }
    const pixels = info.width * info.height;
    if (transparent / pixels < 0.02 || opaque / pixels < 0.05) fail(400, 'invalid_cover', 'The cover needs a visible garment and a genuinely transparent background.');
    return await sharp(data, { raw: info }).png().toBuffer();
  } catch (error) { if (error instanceof ApiError) throw error; fail(400, 'invalid_cover', 'This PNG could not be processed.'); }
}
function receipt(s) { return { id: s.id, state: s.state, productId: s.productId || null, points: s.points || 0, reason: s.reason || null, title: s.title, revision: s.revision }; }
function submissionView(s) {
  const { payloadHash, initialPayloadHash, ...safe } = s;
  return { ...safe, photos: s.photos.map(p => ({ ...p, imageURL: `/v1/contribution-photos/${p.id}` })) };
}
export function identityKeys(p) {
  const keys = [];
  if (p.url) keys.push(p.variantURLKey || `url:${p.url}`);
  if (p.brand && p.styleCode) keys.push(`style:${fold(p.brand)}|${fold(p.styleCode)}|${fold(p.color)}`);
  return keys;
}
function seedProduct(record, id) {
  if (!record || !record.title || !categories.has(record.category)) return null;
  const r = record.retailProduct || {};
  let cutout = null;
  try { if (typeof record.cutoutImageURL === 'string' && new URL(record.cutoutImageURL).protocol === 'https:') cutout = record.cutoutImageURL; } catch { /* No approved remote cover. */ }
  let url = ''; try { url = canonicalProductURL(record.productURL || r.productURL || ''); } catch { /* Invalid old source stays absent. */ }
  const p = { id, title: record.title, category: record.category, brand: r.brand || record.brand || '',
    styleCode: r.identifiers?.styleCode || '', color: r.attributes?.color || '', url, urls: url ? [url] : [],
    accepted: true, state: cutout ? 'published' : 'awaiting_cover', revision: 0, createdAt: now(), updatedAt: now(),
    ownerIds: [], photoHashes: [], contributions: record.contributions || [],
    ...(cutout ? { cover: { revision: 'seed', externalURL: cutout, approvedBy: 'reviewed-catalog-seed', approvedAt: now() } } : {}) };
  p.searchTokens = tokens([p.title, p.brand, p.category, p.styleCode, p.color].join(' '));
  return p;
}
function conflictingIdentity(a, b) {
  return ['brand', 'styleCode', 'color'].some(k => a[k] && b[k] && fold(a[k]) !== fold(b[k]));
}
function imagePath(p, origin = '') { return p.cover && p.state === 'published' ? `${origin}/v1/catalog-images/${p.id}/${p.cover.revision}` : null; }
function productView(p, origin = '') { return { ...p, coverURL: imagePath(p, origin) }; }
function catalogRecord(p, origin) {
  const photo = imagePath(p, origin);
  const verification = p.verification && p.verification.expiresAt > now() ? p.verification : { ...p.verification, state: p.verification ? 'needs_recheck' : 'community_submitted' };
  return {
    id: p.id, title: p.title, category: p.category, retailer: p.retailer || 'Community', productURL: p.url || null,
    imageURL: photo, cutoutImageURL: photo, source: p.source || 'community', status: 'active', contributions: p.contributions || [], verification,
    retailProduct: {
      id: p.id, schemaVersion: 1, sourceURL: p.url || null, productURL: p.url || null, title: p.title,
      brand: p.brand || null, description: null, sourceCategory: p.category,
      identifiers: p.styleCode ? { styleCode: p.styleCode } : {}, attributes: p.color ? { color: p.color } : {},
      photos: photo ? [{ url: photo, sourceURL: null, role: 'front', reuseStatus: 'approved' }] : [],
      variants: [], variantOptions: {}, offers: [], evidence: {}, warnings: [],
      observedAt: new Date(p.updatedAt * 1000).toISOString(), requiresReview: false,
    },
  };
}

export function createContributionHandler({ db, bucket, verifyToken = token => getAuth().verifyIdToken(token, true), clock = now } = {}) {
  const col = name => db.collection(name);
  const uploads = () => col('contributionUploads');
  const submissions = () => col('contributionSubmissions');
  const products = () => col('contributionProducts');
  const quotaRef = (uid, kind) => col('contributionQuotas').doc(idFor(uid, `${new Date(clock() * 1000).toISOString().slice(0, 10)}:${kind}`));
  function requireReviewer(auth, ownerId) {
    if (!reviewer(auth)) fail(403, 'reviewer_required', 'Reviewer access required.');
    if (ownerId === auth.uid) fail(403, 'self_review', 'A different reviewer must review your submission.');
  }
  async function existingProduct(id, tx = null) {
    const ref = products().doc(id);
    const row = await (tx ? tx.get(ref) : ref.get());
    if (row.exists) return row.data();
    const seed = col('catalogProducts').doc(id);
    const old = await (tx ? tx.get(seed) : seed.get());
    return old.exists ? seedProduct(old.data(), id) : null;
  }
  async function ownedPhotos(auth, draft, tx = null) {
    const refs = draft.photos.map(p => uploads().doc(p.id));
    const snapshots = refs.length ? await (tx ? tx.getAll(...refs) : db.getAll(...refs)) : [];
    return snapshots.map(s => {
      const photo = s.data();
      if (!photo || photo.ownerId !== auth.uid || photo.state !== 'ready') fail(403, 'photo_unavailable', 'One or more photos are unavailable.');
      return photo;
    });
  }
  async function findMatches(auth, draft) {
    const photos = await ownedPhotos(auth, draft);
    const found = new Map();
    const visible = p => p && (p.state === 'published' || reviewer(auth));
    for (const photo of photos) {
      const identity = await col('contributionPhotoIdentities').doc(photo.hash).get();
      for (const id of (identity.data()?.productIds || []).slice(0, 5)) {
        const p = await existingProduct(id);
        if (visible(p)) found.set(p.id, { p, reason: 'Same submitted image — confirm the product identity', rank: 90 });
      }
    }
    // Legacy Firestore rows may not yet be materialized by the reviewed-pack seed.
    const seedQueries = [];
    if (draft.url) seedQueries.push(col('catalogProducts').where('productURL', '==', draft.url).limit(5));
    if (draft.title) seedQueries.push(col('catalogProducts').where('title', '==', draft.title).limit(5));
    for (const query of seedQueries) {
      const snapshot = await query.get();
      for (const row of snapshot.docs) {
        const p = await existingProduct(row.id);
        if (visible(p)) found.set(p.id, { p, reason: draft.url === p.url ? 'Same product link' : 'Same product name — compare the details', rank: draft.url === p.url ? 100 : 10 });
      }
    }
    for (const key of identityKeys(draft)) {
      const lock = await col('contributionIdentities').doc(sha(key)).get();
      if (lock.exists) {
        const p = (await products().doc(lock.data().productId).get()).data();
        if (visible(p)) found.set(p.id, { p, reason: key.startsWith('url:') ? 'Same product link' : 'Same brand and style code', rank: 100 });
      }
    }
    const term = tokens(draft.brand + ' ' + draft.title)[0];
    let query = products().where('state', '==', 'published');
    if (term) query = query.where('searchTokens', 'array-contains', term);
    const snapshot = await query.limit(40).get();
    for (const row of snapshot.docs) {
      const p = row.data();
      if (found.has(p.id)) continue;
      const sameHash = photos.some(photo => (p.photoHashes || []).includes(photo.hash));
      const overlap = tokens(draft.title).filter(t => (p.searchTokens || []).includes(t)).length;
      if (sameHash || overlap) found.set(p.id, { p, reason: sameHash ? 'Previously submitted photo' : 'Similar name or details', rank: sameHash ? 80 : overlap });
    }
    return [...found.values()].sort((a, b) => b.rank - a.rank).slice(0, 5).map(({ p, reason }) => ({ id: p.id, title: p.title, brand: p.brand || '', color: p.color || '', imageURL: imagePath(p), reason }));
  }
  async function upload(auth, body) {
    exactFields(body, ['clientRequestId', 'image']);
    const request = requestId(body.clientRequestId);
    const preflightRef = uploads().doc(idFor(auth.uid, request));
    const [preflightUpload, preflightQuota] = await db.getAll(preflightRef, quotaRef(auth.uid, 'uploads'));
    if (!preflightUpload.exists && (preflightQuota.data()?.count || 0) >= 80) fail(429, 'daily_limit', 'Today’s photo upload limit has been reached.');
    const photo = await normalizeContributionPhoto(body.image);
    const id = idFor(auth.uid, request); const ref = uploads().doc(id); const quota = quotaRef(auth.uid, 'uploads');
    const storagePath = `contributionEvidence/${auth.uid}/${id}.jpg`;
    const existing = await db.runTransaction(async tx => {
      const [previous, usage] = await tx.getAll(ref, quota);
      if (previous.exists) {
        if (previous.data().hash !== photo.hash || previous.data().state === 'deleting') fail(409, 'id_conflict', 'This upload identifier was already used.');
        return previous.data();
      }
      const count = usage.data()?.count || 0;
      if (count >= 80) fail(429, 'daily_limit', 'Today’s photo upload limit has been reached.');
      tx.set(quota, { count: count + 1, ownerId: auth.uid, expiresAt: clock() + 172800 });
      tx.create(ref, { id, ownerId: auth.uid, hash: photo.hash, visualHash: photo.visualHash, state: 'uploading', storagePath, createdAt: clock(), references: [], referenced: false });
      return null;
    });
    if (existing?.state === 'ready') return { id };
    // Deterministic name and normalized hash make an interrupted upload safe to retry.
    await bucket.file(storagePath).save(photo.bytes, { resumable: false, contentType: 'image/jpeg', metadata: { cacheControl: 'private, no-store' } });
    await ref.update({ state: 'ready' });
    return { id };
  }
  async function submit(auth, body, reviseId = null) {
    const draft = payload(body, { submitting: true, revising: !!reviseId });
    const content = { ...draft }; delete content.expectedRevision;
    const digest = sha(JSON.stringify(content));
    const id = reviseId || idFor(auth.uid, draft.clientRequestId); const ref = submissions().doc(id);
    const revisionRef = ref.collection('revisions').doc(idFor(auth.uid, draft.clientRequestId));
    const quota = quotaRef(auth.uid, 'submissions');
    return db.runTransaction(async tx => {
      const [existing, previousRevision, usage] = await tx.getAll(ref, revisionRef, quota);
      const old = existing.data();
      if (old && old.ownerId !== auth.uid) fail(404, 'not_found', 'Submission not found.');
      if (!reviseId && old) {
        if (old.initialPayloadHash !== digest) fail(409, 'id_conflict', 'This submission identifier was already used.');
        return receipt(old);
      }
      if (reviseId && previousRevision.exists) {
        if (previousRevision.data().payloadHash !== digest) fail(409, 'id_conflict', 'This revision identifier was already used.');
        return previousRevision.data().receipt;
      }
      if (reviseId && (!old || old.state !== 'changes_requested' || old.revision !== draft.expectedRevision)) fail(409, 'revision_conflict', 'Refresh the submission before revising it.');
      const media = await ownedPhotos(auth, draft, tx);
      if (draft.targetId) {
        const target = await existingProduct(draft.targetId, tx);
        if (!target) fail(400, 'target_unavailable', 'The selected product is unavailable.');
      }
      const count = usage.data()?.count || 0;
      if (count >= 20) fail(429, 'daily_limit', 'Today’s submission limit has been reached.');
      const revisionNumber = (old?.revision || 0) + 1;
      const next = { ...content, id, ownerId: auth.uid, state: 'pending_review', revision: revisionNumber, points: 0,
        productId: null, reason: null, createdAt: old?.createdAt || clock(), updatedAt: clock(), consentAt: clock(), payloadHash: digest,
        initialPayloadHash: old?.initialPayloadHash || digest };
      tx.set(ref, next);
      tx.set(quota, { count: count + 1, ownerId: auth.uid, expiresAt: clock() + 172800 });
      for (const photo of media) tx.update(uploads().doc(photo.id), { references: FieldValue.arrayUnion(id), referenced: true });
      const response = receipt(next);
      tx.create(revisionRef, { payloadHash: digest, receipt: response, createdAt: clock() });
      tx.create(ref.collection('history').doc(), { action: reviseId ? 'resubmitted' : 'submitted', actorId: auth.uid, revision: revisionNumber, createdAt: clock() });
      return response;
    });
  }
  async function review(auth, id, body) {
    requireReviewer(auth);
    exactFields(body, ['action', 'reason', 'targetId', 'expectedRevision', 'approveGallery']);
    const action = text(body.action, 30, true); const expected = revision(body.expectedRevision);
    const reason = text(body.reason ?? '', 1000, action !== 'accept');
    const targetId = body.targetId ? safeId(body.targetId) : '';
    const approveGallery = boolean(body.approveGallery);
    if (!['accept', 'request_changes', 'reject'].includes(action)) fail(400, 'invalid_action', 'Choose a review action.');
    const ref = submissions().doc(id);
    return db.runTransaction(async tx => {
      const snapshot = await tx.get(ref); const s = snapshot.data();
      if (!s) fail(404, 'not_found', 'Submission not found.');
      requireReviewer(auth, s.ownerId);
      if (s.revision !== expected || s.state !== 'pending_review') fail(409, 'revision_conflict', 'This submission has changed. Refresh it.');
      const nextRevision = s.revision + 1;
      if (action !== 'accept') {
        const next = { ...s, state: action === 'request_changes' ? 'changes_requested' : 'rejected', reason, revision: nextRevision, updatedAt: clock() };
        tx.update(ref, { state: next.state, reason, revision: nextRevision, updatedAt: next.updatedAt });
        tx.create(ref.collection('history').doc(), { action, actorId: auth.uid, reason, revision: nextRevision, createdAt: clock() });
        return receipt(next);
      }
      const explicit = targetId || (s.choice === 'same' ? s.targetId : '');
      const explicitProduct = explicit ? await existingProduct(explicit, tx) : null;
      let variantURLKey = explicitProduct?.variantURLKey || '';
      if (s.choice === 'variant' && !explicit) {
        const parent = await existingProduct(s.targetId, tx);
        if (!parent) fail(400, 'target_unavailable', 'The parent product is unavailable.');
        const distinguishing = ['color', 'styleCode'].some(k => s[k] && fold(s[k]) !== fold(parent[k]));
        if (!distinguishing) fail(409, 'variant_details_required', 'A variant needs a distinguishing color or style code.');
        variantURLKey = `variant-url:${s.url}|parent:${s.targetId}|style:${fold(s.styleCode)}|color:${fold(s.color)}`;
      }
      const keys = identityKeys({ ...s, variantURLKey }); const lockRefs = keys.map(key => col('contributionIdentities').doc(sha(key)));
      const locks = lockRefs.length ? await tx.getAll(...lockRefs) : [];
      const lockedIds = [...new Set(locks.filter(l => l.exists).map(l => l.data().productId))];
      if (lockedIds.length > 1) fail(409, 'identity_conflict', 'The source identifiers point to different products. Resolve the catalog identity first.');
      if (explicit && lockedIds[0] && explicit !== lockedIds[0]) fail(409, 'identity_conflict', 'The selected product conflicts with the source evidence.');
      const productId = explicit || lockedIds[0] || `p_${sha(id).slice(0, 32)}`;
      const productRef = products().doc(productId); const rewardRef = col('contributionRewards').doc(idFor(s.ownerId, productId));
      const totalRef = col('contributionTotals').doc(sha(s.ownerId));
      const [productSnap, rewardSnap, totalSnap] = await tx.getAll(productRef, rewardRef, totalRef);
      const old = productSnap.data() || explicitProduct;
      if (explicit && !old) fail(400, 'target_unavailable', 'The selected product is unavailable.');
      if (old && conflictingIdentity(old, s)) fail(409, 'identity_conflict', 'Brand, style or color conflicts with this product. Request corrected details or review it as a variant.');
      const photos = s.photos.length ? (await tx.getAll(...s.photos.map(p => uploads().doc(p.id)))).map(p => p.data()) : [];
      if (photos.some(p => !p || p.ownerId !== s.ownerId || p.state !== 'ready')) fail(409, 'photo_unavailable', 'A submitted photo is no longer available.');
      const photoIdentityRefs = [...new Set(photos.map(p => p.hash))].map(hash => col('contributionPhotoIdentities').doc(hash));
      const photoIdentities = photoIdentityRefs.length ? await tx.getAll(...photoIdentityRefs) : [];
      if (!old && !keys.length && s.choice !== 'variant' && photoIdentities.some(row => (row.data()?.productIds || []).length)) {
        fail(409, 'possible_duplicate', 'These exact photos already identify an accepted product. Confirm a matching product or request variant details before creating another.');
      }
      const communityRefs = approveGallery && s.shareGallery ? photos.map(photo => col('contributionCommunityPhotos').doc(idFor(s.ownerId, `${productId}:${photo.hash}`))) : [];
      const communityExisting = communityRefs.length ? await tx.getAll(...communityRefs) : [];
      const hashList = [...new Set([...(old?.photoHashes || []), ...photos.map(p => p.hash)])].slice(-200);
      const changedPhoto = photos.some(p => !(old?.photoHashes || []).includes(p.hash));
      const changedInfo = ['brand', 'styleCode', 'color', 'url'].some(k => !old?.[k] && s[k]);
      const useful = !old || changedPhoto || changedInfo;
      const points = rewardSnap.exists || !useful ? 0 : !old ? 10 : s.choice === 'same' ? 5 : !old.url && s.url ? 5 : 3;
      if (old?.ownerIds?.length >= 200 && !old.ownerIds.includes(s.ownerId)) fail(409, 'review_limit', 'This product needs an archive review before accepting more contributions.');
      const contribution = { id: s.id, kind: old ? 'details' : s.url ? 'imported' : 'added', userId: s.publicCredit ? s.ownerId : null, createdAt: clock() };
      const p = { ...(old || {}), id: productId, title: old?.title || s.title, category: old?.category || s.category,
        brand: old?.brand || s.brand, styleCode: old?.styleCode || s.styleCode, color: old?.color || s.color,
        url: old?.url || s.url, urls: [...new Set([...(old?.urls || []), ...(s.url ? [s.url] : [])])].slice(-50),
        accepted: true, state: old?.state === 'published' && old.cover ? 'published' : old?.state === 'unpublished' ? 'unpublished' : 'awaiting_cover',
        revision: (old?.revision || 0) + 1, createdAt: old?.createdAt || clock(), updatedAt: clock(),
        ownerIds: [...new Set([...(old?.ownerIds || []), s.ownerId])],
        photoHashes: hashList, contributions: useful ? [...(old?.contributions || []), contribution].slice(-100) : old?.contributions || [],
        ...(s.choice === 'variant' && s.targetId && !explicit ? { relatedProductId: s.targetId, variantURLKey } : {}) };
      p.searchTokens = tokens([p.title, p.brand, p.category, p.styleCode, p.color].join(' '));
      const next = { ...s, state: p.state === 'published' ? 'accepted' : 'awaiting_cover', productId, points, reason: reason || null, revision: nextRevision, updatedAt: clock() };
      tx.set(productRef, p);
      for (const lockRef of lockRefs) tx.set(lockRef, { productId, createdAt: clock() });
      for (let i = 0; i < photoIdentityRefs.length; i++) {
        const ids = [...new Set([...(photoIdentities[i].data()?.productIds || []), productId])];
        if (ids.length > 100) fail(409, 'review_limit', 'This image needs a catalog identity review.');
        tx.set(photoIdentityRefs[i], { productIds: ids, updatedAt: clock() });
      }
      if (points) {
        tx.create(rewardRef, { ownerId: s.ownerId, productId, submissionId: id, points, createdAt: clock() });
        tx.set(totalRef, { ownerId: s.ownerId, points: (totalSnap.data()?.points || 0) + points });
      }
      if (approveGallery && s.shareGallery) for (let i = 0; i < photos.length; i++) {
        const photo = photos[i]; const previous = communityExisting[i].data();
        // An already-pending submission cannot undo a later owner/moderator removal.
        if (previous?.state === 'revoked' && (s.consentAt || s.createdAt) <= previous.revokedAt) continue;
        tx.set(communityRefs[i], { id: communityRefs[i].id, productId, ownerId: s.ownerId,
          storagePath: photo.storagePath, sourcePhotoId: photo.id, ownershipConfirmed: s.ownershipConfirmed === true,
          approvedBy: auth.uid, createdAt: previous?.createdAt || clock(), state: 'approved' });
      }
      tx.update(ref, { state: next.state, productId, points, reason: next.reason, revision: nextRevision, updatedAt: next.updatedAt });
      tx.create(ref.collection('history').doc(), { action: useful ? 'accepted' : 'matched_no_change', actorId: auth.uid, reason, revision: nextRevision, productId, points, galleryApproved: approveGallery && s.shareGallery, createdAt: clock() });
      return receipt(next);
    });
  }
  async function updateProduct(auth, id, body, action) {
    requireReviewer(auth); const ref = products().doc(id); const expected = revision(body.expectedRevision);
    let cover = null;
    if (action === 'cover') {
      exactFields(body, ['image', 'approved', 'expectedRevision']);
      if (body.approved !== true) fail(400, 'approval_required', 'Confirm that this cover meets the image standard.');
      const current = (await ref.get()).data();
      if (!current) fail(404, 'not_found', 'Product not found.');
      if (current.revision !== expected) fail(409, 'revision_conflict', 'This product has changed. Refresh it.');
      if ((current.ownerIds || []).includes(auth.uid)) fail(403, 'self_review', 'A different reviewer must approve your product image.');
      const bytes = await normalizeCatalogCover(body.image);
      const version = randomUUID(); const path = `contributionCovers/${id}/${version}.png`;
      const staged = col('contributionCoverUploads').doc(version);
      await staged.create({ productId: id, storagePath: path, state: 'uploading', referenced: false, createdAt: clock() });
      await bucket.file(path).save(bytes, { resumable: false, contentType: 'image/png', metadata: { cacheControl: 'private, no-store' } });
      await staged.update({ state: 'ready' });
      cover = { revision: version, storagePath: path, approvedBy: auth.uid, approvedAt: clock() };
    } else if (action === 'verification') {
      exactFields(body, ['url', 'checked', 'evidenceTitle', 'variantNotes', 'expectedRevision']);
      if (body.checked !== true) fail(400, 'evidence_required', 'Confirm the source evidence has been reviewed.');
      body.url = canonicalProductURL(body.url); text(body.evidenceTitle, 300, true); text(body.variantNotes, 1000, true);
      if (!body.url) fail(400, 'evidence_required', 'A source URL is required.');
    } else { exactFields(body, ['reason', 'expectedRevision']); text(body.reason, 1000, true); }
    // If a network error makes commit status ambiguous, retain the immutable cover;
    // never delete an image that might now be referenced by the committed product.
    return db.runTransaction(async tx => {
      const snap = await tx.get(ref); const p = snap.data();
      if (!p) fail(404, 'not_found', 'Product not found.');
      if (p.revision !== expected) fail(409, 'revision_conflict', 'This product has changed. Refresh it.');
      if ((p.ownerIds || []).includes(auth.uid)) fail(403, 'self_review', 'A different reviewer must review this product.');
      if (cover) {
        const staged = await tx.get(col('contributionCoverUploads').doc(cover.revision));
        if (staged.data()?.state !== 'ready') fail(409, 'cover_unavailable', 'Upload the cover again.');
      }
      const changes = { revision: p.revision + 1, updatedAt: clock() };
      if (action === 'cover') { changes.cover = cover; changes.state = 'published'; }
      else if (action === 'verification') {
        if (body.url !== p.url && !(p.urls || []).includes(body.url)) fail(409, 'evidence_conflict', 'The evidence URL must match an accepted product source.');
        if (fold(body.evidenceTitle) !== fold(p.title)) fail(409, 'evidence_conflict', 'The reviewed source title must match the accepted product.');
        changes.verification = { state: 'retailer_link_checked', url: body.url, checkedAt: clock(), expiresAt: clock() + 30 * 86400 };
      } else { changes.state = 'unpublished'; changes.cover = null; }
      tx.update(ref, changes);
      if (cover) tx.update(col('contributionCoverUploads').doc(cover.revision), { referenced: true });
      if ((cover || action === 'unpublish') && p.cover?.storagePath) {
        tx.set(col('contributionCoverUploads').doc(p.cover.revision), { productId: id, storagePath: p.cover.storagePath, state: 'ready', referenced: false, createdAt: clock() }, { merge: true });
      }
      tx.create(ref.collection('history').doc(), { action, actorId: auth.uid, createdAt: clock(), revision: changes.revision,
        reason: body.reason || '', ...(action === 'verification' ? { evidenceTitle: body.evidenceTitle, variantNotes: body.variantNotes, sourceURL: body.url } : {}) });
      return { product: productView({ ...p, ...changes }) };
    });
  }
  async function readSubmission(auth, id, admin = false) {
    if (admin) requireReviewer(auth);
    const snap = await submissions().doc(id).get(); const s = snap.data();
    if (!s || (!admin && s.ownerId !== auth.uid)) fail(404, 'not_found', 'Submission not found.');
    if (['accepted', 'awaiting_cover'].includes(s.state) && s.productId) {
      const p = (await products().doc(s.productId).get()).data();
      s.state = p?.state === 'published' && p.cover ? 'accepted' : 'awaiting_cover';
    }
    const result = { submission: submissionView(s), receipt: receipt(s) };
    if (admin) {
      const history = await snap.ref.collection('history').orderBy('createdAt', 'desc').limit(50).get();
      result.history = history.docs.map(d => ({ id: d.id, ...d.data() }));
      // Reviewer can inspect candidates using the submitter's ownership scope.
      result.matches = await findMatches({ uid: s.ownerId, catalogReviewer: true }, s);
      result.product = s.productId ? productView((await products().doc(s.productId).get()).data() || {}) : null;
      result.productHistory = s.productId ? (await products().doc(s.productId).collection('history').orderBy('createdAt', 'desc').limit(50).get()).docs.map(d => ({ id: d.id, ...d.data() })) : [];
    }
    return result;
  }
  async function bytes(res, path, type, cache = 'private, no-store') {
    const [data] = await bucket.file(path).download();
    res.set('Content-Type', type); res.set('Cache-Control', cache); res.status(200).send(data);
  }
  return async function handler(req, res) {
    res.set('X-Content-Type-Options', 'nosniff'); res.set('Cache-Control', 'no-store');
    try {
      const path = (req.path || new URL(req.url, 'https://local.invalid').pathname).replace(/^\/api(?=\/)/, '').replace(/\/$/, '');
      const parts = path.split('/').filter(Boolean); const method = req.method;
      if (parts[0] !== 'v1') fail(404, 'not_found', 'Route not found.');
      if (req.rawBody?.length > 6 * 1024 * 1024) fail(413, 'too_large', 'This request is too large.');
      // Only reviewed cutouts are public, and revocation is checked on every request.
      if (method === 'GET' && parts[0] === 'v1' && parts[1] === 'catalog-images' && parts.length === 4) {
        const p = (await products().doc(safeId(parts[2])).get()).data();
        if (!p || p.state !== 'published' || !p.cover || p.cover.revision !== parts[3]) fail(404, 'not_found', 'Image not found.');
        if (p.cover.externalURL) { res.set('Cache-Control', 'no-store'); return res.redirect(302, p.cover.externalURL); }
        return await bytes(res, p.cover.storagePath, p.cover.contentType || 'image/png', 'public, max-age=0, must-revalidate');
      }
      const bearer = /^Bearer (\S+)$/.exec(req.get?.('Authorization') || req.headers?.authorization || '');
      if (!bearer) fail(401, 'authentication_required', 'Sign in to continue.');
      let auth;
      try { auth = await verifyToken(bearer[1]); } catch { fail(401, 'authentication_required', 'Sign in again to continue.'); }
      if (!auth?.uid) fail(401, 'authentication_required', 'Sign in again to continue.');
      const body = req.body || {}; let result;
      const origin = `${req.protocol === 'http' ? 'http' : 'https'}://${req.get?.('host') || req.headers?.host || 'localhost'}${(req.path || '').startsWith('/api/') ? '/api' : ''}`;
      if (path === '/v1/contribution-photos' && method === 'POST') result = await upload(auth, body);
      else if (parts[1] === 'contribution-photos' && parts.length === 3 && method === 'GET') {
        const p = (await uploads().doc(safeId(parts[2])).get()).data();
        if (!p || p.state !== 'ready' || (p.ownerId !== auth.uid && !reviewer(auth))) fail(404, 'not_found', 'Photo not found.');
        return await bytes(res, p.storagePath, 'image/jpeg');
      } else if (path === '/v1/contribution-matches' && method === 'POST') result = { matches: await findMatches(auth, payload(body)) };
      else if (path === '/v1/contributions' && method === 'POST') result = await submit(auth, body);
      else if (path === '/v1/contributions' && method === 'GET') {
        const snapshots = await submissions().where('ownerId', '==', auth.uid).orderBy('updatedAt', 'desc').limit(100).get();
        const records = await Promise.all(snapshots.docs.map(d => readSubmission(auth, d.id)));
        result = { contributions: records.map(r => r.receipt), points: (await col('contributionTotals').doc(sha(auth.uid)).get()).data()?.points || 0 };
      } else if (parts[1] === 'contributions' && parts.length === 3 && method === 'GET') result = await readSubmission(auth, safeId(parts[2]));
      else if (parts[1] === 'contributions' && parts[3] === 'revise' && parts.length === 4 && method === 'POST') result = await submit(auth, body, safeId(parts[2]));
      else if (path === '/v1/products' && method === 'GET') {
        const q = text(req.query?.q || '', 120); const category = req.query?.category ? text(req.query.category, 40) : '';
        const count = Math.min(100, Math.max(1, Number(req.query?.limit) || 50)); const offset = Math.min(1000, Math.max(0, Number(req.query?.offset) || 0));
        let query = products().where('state', '==', 'published');
        if (category) query = query.where('category', '==', category);
        const first = tokens(q)[0]; if (first) query = query.where('searchTokens', 'array-contains', first);
        const snap = await query.orderBy('updatedAt', 'desc').offset(offset).limit(count + 1).get();
        const rows = snap.docs.slice(0, count).map(d => d.data()).filter(p => p.cover);
        const suppressed = await products().where('state', 'in', ['unpublished', 'awaiting_cover']).limit(1000).get();
        result = { suppressedIds: suppressed.docs.map(d => d.id), products: rows.map(p => catalogRecord(p, origin)), total: offset + rows.length + (snap.size > count ? 1 : 0), nextOffset: snap.size > count ? offset + count : null };
      } else if (parts[1] === 'products' && parts[3] === 'community-photos' && parts.length === 4 && method === 'GET') {
        const id = safeId(parts[2]); const product = await existingProduct(id);
        if (product?.state !== 'published') fail(404, 'not_found', 'Product not found.');
        const photos = await col('contributionCommunityPhotos').where('productId', '==', id).where('state', '==', 'approved').orderBy('createdAt', 'desc').limit(60).get();
        result = { photos: photos.docs.map(d => { const p = d.data(); return { id: p.id, productId: p.productId, ownerId: p.ownerId, ownershipConfirmed: p.ownershipConfirmed, createdAt: p.createdAt, imageURL: `/v1/community-photos/${p.id}/image` }; }) };
      } else if (parts[1] === 'community-photos' && parts.length >= 3) {
        const id = safeId(parts[2]); const ref = col('contributionCommunityPhotos').doc(id); const snap = await ref.get(); const p = snap.data();
        if (!p) fail(404, 'not_found', 'Community photo not found.');
        if (method === 'DELETE' && parts.length === 3) {
          if (p.ownerId !== auth.uid && !reviewer(auth)) fail(403, 'owner_required', 'Only the owner or reviewer can remove this photo.');
          await ref.update({ state: 'revoked', revokedAt: clock(), revokedBy: auth.uid }); result = { removed: true };
        } else if (method === 'GET' && parts[3] === 'image' && parts.length === 4) {
          const product = (await products().doc(p.productId).get()).data();
          if (p.state !== 'approved' || product?.state !== 'published') fail(404, 'not_found', 'Community photo not found.');
          return await bytes(res, p.storagePath, 'image/jpeg');
        } else if (method === 'POST' && parts[3] === 'report' && parts.length === 4) {
          exactFields(body, ['reason']); const reason = text(body.reason, 1000, true);
          if (p.state !== 'approved') fail(404, 'not_found', 'Community photo not found.');
          await col('contributionCommunityReports').doc(idFor(auth.uid, id)).set({ photoId: id, productId: p.productId, reporterId: auth.uid, reason, state: 'open', createdAt: clock() }); result = { reported: true };
        } else fail(404, 'not_found', 'Route not found.');
      } else if (parts[1] === 'admin') {
        requireReviewer(auth);
        if (path === '/v1/admin/contributions' && method === 'GET') {
          const state = req.query?.state || 'pending_review';
          if (!states.has(state)) fail(400, 'invalid_state', 'Choose a valid review state.');
          const joinedState = ['accepted', 'awaiting_cover'].includes(state);
          let query = submissions().where('state', joinedState ? 'in' : '==', joinedState ? ['accepted', 'awaiting_cover'] : state).orderBy('updatedAt', 'desc').orderBy('__name__').limit(51);
          if (req.query?.cursor) { const cursor = await submissions().doc(safeId(req.query.cursor)).get(); if (cursor.exists) query = query.startAfter(cursor); }
          const snap = await query.get();
          const rows = await Promise.all(snap.docs.slice(0, 50).map(async d => {
            const s = d.data();
            if (joinedState && s.productId) {
              const p = (await products().doc(s.productId).get()).data();
              s.state = p?.state === 'published' && p.cover ? 'accepted' : 'awaiting_cover';
            }
            return submissionView(s);
          }));
          result = { submissions: rows.filter(s => s.state === state), nextCursor: snap.size > 50 ? snap.docs[49].id : null };
        } else if (parts[2] === 'contributions' && parts.length === 4 && method === 'GET') result = await readSubmission(auth, safeId(parts[3]), true);
        else if (parts[2] === 'contributions' && parts[4] === 'review' && parts.length === 5 && method === 'POST') result = await review(auth, safeId(parts[3]), body);
        else if (parts[2] === 'products' && parts.length === 5 && method === 'POST' && ['cover', 'verification', 'unpublish'].includes(parts[4])) result = await updateProduct(auth, safeId(parts[3]), body, parts[4]);
        else if (path === '/v1/admin/community-reports' && method === 'GET') {
          const reports = await col('contributionCommunityReports').where('state', '==', 'open').orderBy('createdAt', 'desc').limit(100).get();
          result = { reports: reports.docs.map(d => ({ id: d.id, ...d.data() })) };
        } else fail(404, 'not_found', 'Route not found.');
      } else fail(404, 'not_found', 'Route not found.');
      res.status(200).json(result);
    } catch (error) {
      const known = error instanceof ApiError;
      if (!known) console.error('Contribution API failure', { code: String(error.code || 'internal') });
      res.status(known ? error.status : 503).json({ error: { code: known ? error.code : 'service_unavailable', message: known ? error.message : 'The service could not finish. Please retry.' } });
    }
  };
}

export const contributionApi = onRequest({ region: 'us-central1', minInstances: 0, maxInstances: 2, concurrency: 8, memory: '512MiB', cpu: 1, timeoutSeconds: 60, cors: false }, (req, res) => createContributionHandler({ db: getFirestore(), bucket: getStorage().bucket() })(req, res));

/** Deletes only abandoned, never-submitted evidence; no accepted/private media is swept. */
export async function cleanupContributionUploads(db, bucket, timestamp = now()) {
  const snapshot = await db.collection('contributionUploads').where('referenced', '==', false).where('createdAt', '<', timestamp - 7 * 86400).limit(100).get();
  let deleted = 0;
  for (const row of snapshot.docs) {
    const photo = await db.runTransaction(async tx => {
      const current = (await tx.get(row.ref)).data();
      if (!current || current.references?.length) return null;
      tx.update(row.ref, { state: 'deleting' }); return current;
    });
    if (!photo) continue;
    await bucket.file(photo.storagePath).delete({ ignoreNotFound: true });
    await row.ref.delete(); deleted++;
  }
  const covers = await db.collection('contributionCoverUploads').where('referenced', '==', false).where('createdAt', '<', timestamp - 7 * 86400).limit(100).get();
  for (const row of covers.docs) {
    const cover = await db.runTransaction(async tx => {
      const current = (await tx.get(row.ref)).data();
      if (!current || current.referenced) return null;
      const product = (await tx.get(db.collection('contributionProducts').doc(current.productId))).data();
      if (product?.cover?.storagePath === current.storagePath) return null;
      tx.update(row.ref, { state: 'deleting' }); return current;
    });
    if (!cover) continue;
    await bucket.file(cover.storagePath).delete({ ignoreNotFound: true });
    await row.ref.delete(); deleted++;
  }
  return deleted;
}
export const cleanupAbandonedContributionUploads = onSchedule({ schedule: 'every day 03:00', timeZone: 'Etc/UTC', region: 'us-central1', memory: '256MiB', maxInstances: 1 }, () => cleanupContributionUploads(getFirestore(), getStorage().bucket()));
