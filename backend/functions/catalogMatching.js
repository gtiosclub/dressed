import { getFirestore } from 'firebase-admin/firestore';
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { defineString } from 'firebase-functions/params';
import { GoogleAuth } from 'google-auth-library';
import { createHash } from 'node:crypto';
import { searchCatalog, SearchError } from './catalogMatchingCore.js';

// Explicit server setting; the pilot threshold needs held-out outfit/no-match calibration.
const minimumScore = defineString('CATALOG_MATCHING_MIN_SCORE', { default: '' });
const enabled = defineString('CATALOG_MATCHING_ENABLED', { default: 'false' });
const encoderURL = defineString('CATALOG_MATCHING_URL', { default: '' });
const googleAuth = new GoogleAuth();

export const catalogMatchingConfiguration = onCall({ maxInstances: 2 }, async request => {
  if (!request.auth?.uid) throw new HttpsError('unauthenticated', 'Sign in required.');
  return { matchingEnabled: enabled.value() === 'true', provider: 'marqo-fashionSigLIP' };
});

export const matchCatalogProducts = onCall({ timeoutSeconds: 90, memory: '256MiB', maxInstances: 2 }, async request => {
  if (!request.auth?.uid) throw new HttpsError('unauthenticated', 'Sign in required.');
  if (enabled.value() !== 'true') throw new HttpsError('failed-precondition', 'Catalog matching is not enabled yet.');
  const db = getFirestore();
  try {
    return await searchCatalog(request, { minimumScore: minimumScore.value() }, {
      reserve: uid => reserveSearch(db, uid, Date.now(), 1000),
      query: async payload => {
        const endpoint = encoderURL.value();
        if (!/^https:\/\/[a-z0-9-]+(?:\.[a-z0-9-]+)*\.run\.app$/.test(endpoint)) throw new SearchError('failed-precondition', 'Fashion encoder is not configured.');
        const client = await googleAuth.getIdTokenClient(endpoint);
        const reply = await client.request({ url: endpoint + '/match', method: 'POST', data: payload, timeout: 60000 });
        return reply.data;
      },
      loadProducts: async ids => (await db.getAll(...ids.map(id => db.collection('catalogProducts').doc(id))))
        .filter(doc => doc.exists && doc.data().id === doc.id).map(doc => doc.data())
    });
  } catch (error) {
    if (error instanceof SearchError) throw new HttpsError(error.code, error.message);
    // Never expose tokens, provider request bodies, or private crop bytes.
    throw new HttpsError('unavailable', 'Could not search the catalog. Try again or find the item manually.');
  }
});

// Server-only bounded counters, shared by all instances. Existing catch-all rules deny client access.
// Fashion inference reserves one request/second globally; failures consume a reservation.
export async function reserveSearch(db, uid, now = Date.now(), interval = 60000) {
  const day = new Date(now).toISOString().slice(0, 10);
  const owner = createHash('sha256').update(uid).digest('hex');
  const global = db.doc('_productSearchUsage/global');
  const user = db.doc(`_productSearchUsage/${owner}`);
  await db.runTransaction(async tx => {
    const [g, u] = await tx.getAll(global, user);
    const globalData = g.data() ?? {}, userData = u.data() ?? {};
    const globalCount = globalData.day === day ? globalData.count : 0;
    const userCount = userData.day === day ? userData.count : 0;
    if (now - (globalData.lastRequest ?? 0) < interval || globalCount >= 100 || userCount >= 20) {
      throw new SearchError('resource-exhausted', 'Catalog search limit reached. Try later or find the item manually.');
    }
    tx.set(global, { day, count: globalCount + 1, lastRequest: now });
    tx.set(user, { day, count: userCount + 1, lastRequest: now });
  });
}
