import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import {
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  limit,
  orderBy,
  documentId,
  startAfter,
  query,
  runTransaction,
  setDoc,
  updateDoc,
  serverTimestamp,
} from 'firebase/firestore';
import { deleteObject, getBytes, getMetadata, ref, uploadBytes } from 'firebase/storage';

const env = await initializeTestEnvironment({
  projectId: 'demo-dressed',
  firestore: { rules: readFileSync('firestore.rules', 'utf8') },
  storage: { rules: readFileSync('storage.rules', 'utf8') },
});

const alice = env.authenticatedContext('alice');
const bob = env.authenticatedContext('bob');
const guest = env.unauthenticatedContext();
const itemPath = 'users/alice/items/item_001';
const imagePath = 'users/alice/items/item_001/original.jpg';
const bucket = 'gs://demo-dressed.appspot.com';
const createdAt = new Date('2026-09-28T19:00:00Z');
const item = {
  id: 'item_001', ownerId: 'alice', name: 'Blue shirt', category: 'tops',
  imagePath, createdAt,
};
const outfit = {
  id: 'outfit_001', schemaVersion: 1, ownerId: 'alice', name: 'Monday',
  placementSchemaVersion: 1, placements: [], createdAt, updatedAt: createdAt,
};
const publicPost = {
  id: 'post_002', schemaVersion: 1, authorId: 'alice', caption: 'Soft layers',
  outfitSnapshot: { name: 'Soft layers', items: [{ sourceItemId: 'item_001', name: 'Blue shirt', category: 'tops',
    mediaPath: 'posts/alice/post_002/items/item_001.jpg' }] },
  mediaPath: 'posts/alice/post_002/composite.jpg', createdAt, likeCount: 0,
};
const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xd9]);

try {
  await test('profile photos allow owner uploads and member reads, rejecting other writes', async () => {
    const path = 'profilePhotos/alice/12345678-1234-1234-1234-123456789abc.jpg';
    const own = ref(alice.storage(bucket), path);
    await assertSucceeds(uploadBytes(own, jpeg, { contentType: 'image/jpeg' }));
    await assertSucceeds(getBytes(ref(bob.storage(bucket), path)));
    await assertFails(getBytes(ref(guest.storage(bucket), path)));
    await assertFails(uploadBytes(ref(bob.storage(bucket), path), jpeg, { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(ref(guest.storage(bucket), path), jpeg, { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(own, jpeg, { contentType: 'image/png' }));
    await assertFails(uploadBytes(own, new Uint8Array(0), { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(own, new Uint8Array(2 * 1024 * 1024 + 1), { contentType: 'image/jpeg' }));
    await assertFails(deleteObject(ref(bob.storage(bucket), path)));
    await assertSucceeds(deleteObject(own));
  });
  await test('catalog allows bounded signed-in reads but no client writes', async () => {
    await env.clearFirestore();
    const path = 'catalogProducts/catalog_test';
    await env.withSecurityRulesDisabled(async context => {
      await setDoc(doc(context.firestore(), path), { title: 'Test retailer product' });
    });
    await assertSucceeds(getDoc(doc(alice.firestore(), path)));
    await assertSucceeds(getDocs(query(collection(alice.firestore(), 'catalogProducts'), limit(200))));
    await assertFails(getDoc(doc(guest.firestore(), path)));
    await assertFails(getDocs(query(collection(guest.firestore(), 'catalogProducts'), limit(200))));
    await assertFails(getDocs(collection(alice.firestore(), 'catalogProducts')));
    await assertFails(getDocs(query(collection(alice.firestore(), 'catalogProducts'), limit(201))));
    await assertFails(setDoc(doc(alice.firestore(), 'catalogProducts/new'), { title: 'Fake' }));
    await assertFails(updateDoc(doc(alice.firestore(), path), { title: 'Changed' }));
    await assertFails(deleteDoc(doc(alice.firestore(), path)));
    await assertFails(setDoc(doc(guest.firestore(), 'catalogProducts/new'), { title: 'Fake' }));
  });

  await test('catalog pagination reads beyond 200 without expanding access', async () => {
    await env.clearFirestore();
    await env.withSecurityRulesDisabled(async context => {
      await Promise.all(Array.from({ length: 287 }, (_, index) => {
        const id = String(index).padStart(3, '0');
        return setDoc(doc(context.firestore(), 'catalogProducts', id), { id, title: `Item ${id}` });
      }));
    });
    const catalog = collection(alice.firestore(), 'catalogProducts');
    const first = await assertSucceeds(getDocs(query(catalog, orderBy(documentId()), limit(200))));
    const second = await assertSucceeds(getDocs(query(catalog, orderBy(documentId()), startAfter(first.docs.at(-1)), limit(200))));
    assert.equal(first.size + second.size, 287);
    assert.equal(second.docs.at(-1).id, '286');
    await assertFails(getDocs(query(collection(guest.firestore(), 'catalogProducts'), orderBy(documentId()), startAfter('199'), limit(200))));
  });

  await test('an owner can save, read, update, list, and delete a clothing item', async () => {
    await env.clearFirestore();
    const own = doc(alice.firestore(), itemPath);
    await assertSucceeds(setDoc(own, item));
    assert.equal((await assertSucceeds(getDoc(own))).data().name, 'Blue shirt');
    await assertSucceeds(getDocs(collection(alice.firestore(), 'users/alice/items')));
    await assertSucceeds(setDoc(own, { ...item, name: 'Navy shirt' }));
    await assertSucceeds(deleteDoc(own));
  });

  await test('another user and a guest cannot access private clothing', async () => {
    await env.clearFirestore();
    await assertSucceeds(setDoc(doc(alice.firestore(), itemPath), item));
    await assertFails(getDoc(doc(bob.firestore(), itemPath)));
    await assertFails(getDocs(collection(bob.firestore(), 'users/alice/items')));
    await assertFails(setDoc(doc(bob.firestore(), itemPath), item));
    await assertFails(deleteDoc(doc(bob.firestore(), itemPath)));
    await assertFails(getDoc(doc(guest.firestore(), itemPath)));
  });

  await test('clothing writes reject wrong IDs, fields, categories, paths, and changed creation time', async () => {
    await env.clearFirestore();
    const own = doc(alice.firestore(), itemPath);
    await assertFails(setDoc(own, { ...item, ownerId: 'bob' }));
    await assertFails(setDoc(own, { ...item, id: 'other' }));
    await assertFails(setDoc(own, { ...item, category: 'hats' }));
    await assertFails(setDoc(own, { ...item, imagePath: 'posts/alice/post_001/photo.jpg' }));
    await assertFails(setDoc(own, { ...item, imagePath: 'https://i.ibb.co/public/photo.jpg' }));
    await assertFails(setDoc(own, { ...item, extra: 'unexpected' }));
    await assertSucceeds(setDoc(own, item));
    await assertFails(setDoc(own, { ...item, createdAt: new Date('2026-09-29T19:00:00Z') }));
  });

  await test('outfits are private and tied to the owner and document ID', async () => {
    await env.clearFirestore();
    const path = 'users/alice/outfits/outfit_001';
    await assertSucceeds(setDoc(doc(alice.firestore(), path), outfit));
    await assertSucceeds(getDoc(doc(alice.firestore(), path)));
    await assertFails(getDoc(doc(bob.firestore(), path)));
    await assertFails(setDoc(doc(bob.firestore(), path), outfit));
    await assertFails(setDoc(doc(alice.firestore(), path), { ...outfit, ownerId: 'bob' }));
  });

  await test('clothing detail updates preserve identity and reject other users', async () => {
    await env.clearFirestore();
    const own = doc(alice.firestore(), itemPath);
    await assertSucceeds(setDoc(own, item));
    await assertSucceeds(updateDoc(own, { name: 'Navy shirt', category: 'outerwear' }));
    const saved = (await getDoc(own)).data();
    assert.equal(saved.name, 'Navy shirt');
    assert.equal(saved.category, 'outerwear');
    assert.equal(saved.imagePath, item.imagePath);
    assert.equal(saved.createdAt.toMillis(), createdAt.getTime());
    await assertFails(updateDoc(doc(bob.firestore(), itemPath), { name: 'Wrong owner' }));
    await assertFails(updateDoc(doc(guest.firestore(), itemPath), { name: 'Guest' }));
  });

  await test('outfit deletion is repeatable, scoped, and owner-only', async () => {
    await env.clearFirestore();
    const path = 'users/alice/outfits/outfit_001';
    const other = 'users/alice/outfits/outfit_002';
    await assertSucceeds(setDoc(doc(alice.firestore(), path), outfit));
    await assertSucceeds(setDoc(doc(alice.firestore(), other), { ...outfit, id: 'outfit_002' }));
    await assertSucceeds(setDoc(doc(alice.firestore(), itemPath), item));
    await assertFails(deleteDoc(doc(bob.firestore(), path)));
    await assertFails(deleteDoc(doc(guest.firestore(), path)));
    await assertSucceeds(deleteDoc(doc(alice.firestore(), path)));
    await assertSucceeds(deleteDoc(doc(alice.firestore(), path)));
    assert.equal((await getDoc(doc(alice.firestore(), path))).exists(), false);
    assert.equal((await getDoc(doc(alice.firestore(), other))).exists(), true);
    assert.equal((await getDoc(doc(alice.firestore(), itemPath))).exists(), true);
  });

  await test('an authenticated author can publish and signed-in users can read the post', async () => {
    await env.clearFirestore();
    await env.withSecurityRulesDisabled(async (admin) => {
      await setDoc(doc(admin.firestore(), 'posts/post_001'), { authorId: 'alice' });
      await setDoc(doc(admin.firestore(), 'CLOTHING/legacy_001'), { id: 'legacy_001' });
    });
    await assertSucceeds(getDoc(doc(bob.firestore(), 'posts/post_001')));
    await assertFails(getDoc(doc(guest.firestore(), 'posts/post_001')));
    await assertSucceeds(setDoc(doc(alice.firestore(), 'posts/post_002'), publicPost));
    assert.equal((await assertSucceeds(getDoc(doc(bob.firestore(), 'posts/post_002')))).data().caption, 'Soft layers');
    await assertFails(setDoc(doc(guest.firestore(), 'posts/post_003'), {
      ...publicPost, id: 'post_003', authorId: 'guest',
    }));
    await assertFails(getDoc(doc(alice.firestore(), 'CLOTHING/legacy_001')));
  });

  await test('post publication rejects impersonation, private media, unsafe fields, and initial likes', async () => {
    await env.clearFirestore();
    const target = doc(alice.firestore(), 'posts/post_002');
    await assertFails(setDoc(target, { ...publicPost, authorId: 'bob' }));
    await assertFails(setDoc(target, { ...publicPost, id: 'different' }));
    await assertFails(setDoc(target, { ...publicPost, mediaPath: 'users/alice/items/item_001/original.jpg' }));
    await assertFails(setDoc(target, { ...publicPost, outfitSnapshot: { items: [{ sourceItemId: 'private' }] } }));
    await assertFails(setDoc(target, { ...publicPost, likeCount: 1 }));
    await assertFails(setDoc(target, { ...publicPost, unexpected: true }));
    await assertFails(setDoc(target, { ...publicPost, caption: 'x'.repeat(501) }));
  });

  await test('published snapshots validate every item and stay immutable', async () => {
    await env.clearFirestore();
    const target = doc(alice.firestore(), 'posts/post_002');
    for (const invalid of [
      { ...publicPost, mediaPath: '' },
      { ...publicPost, outfitSnapshot: { items: [] } },
      { ...publicPost, outfitSnapshot: { items: Array(11).fill(publicPost.outfitSnapshot.items[0]) } },
      ...[
        { name: '' }, { category: 'unknown' }, { sourceItemId: '../private' },
        { mediaPath: imagePath }, { mediaPath: 'posts/bob/post_002/items/item_001.jpg' },
        { mediaPath: 'posts/alice/other_post/items/item_001.jpg' }, { privatePath: imagePath },
        { productURL: 'file:///private.jpg' },
      ].map(changes => ({ ...publicPost, outfitSnapshot: {
        items: [{ ...publicPost.outfitSnapshot.items[0], ...changes }],
      } })),
    ]) { await assertFails(setDoc(target, invalid)); }
    const ten = Array.from({ length: 10 }, (_, i) => ({
      ...publicPost.outfitSnapshot.items[0], sourceItemId: `piece_${i}`,
      mediaPath: `posts/alice/post_002/items/piece_${i}.jpg`,
    }));
    await assertFails(setDoc(target, { ...publicPost, outfitSnapshot: { items: [
      ...ten.slice(0, 9), { ...ten[9], mediaPath: imagePath },
    ] } }));
    await assertSucceeds(setDoc(target, { ...publicPost, outfitSnapshot: { items: ten } }));
    await assertFails(updateDoc(target, { caption: 'Changed after publication' }));
    await assertFails(deleteDoc(doc(bob.firestore(), 'posts/post_002')));
    const readBack = (await assertSucceeds(getDoc(doc(bob.firestore(), 'posts/post_002')))).data();
    assert.equal(readBack.outfitSnapshot.items.length, 10);
    assert.equal(readBack.outfitSnapshot.items[9].name, 'Blue shirt');
    await assertSucceeds(deleteDoc(target));
  });

  await test('pending media stays private; published copies survive deletion of the private original', async () => {
    await env.clearFirestore();
    const root = 'posts/alice/media_post';
    const cover = ref(alice.storage(bucket), `${root}/composite.jpg`);
    const piece = ref(alice.storage(bucket), `${root}/items/item_001.jpg`);
    await assertFails(uploadBytes(ref(bob.storage(bucket), `${root}/composite.jpg`), jpeg, { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(ref(guest.storage(bucket), `${root}/composite.jpg`), jpeg, { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(cover, jpeg, { contentType: 'image/png' }));
    await assertFails(uploadBytes(cover, new Uint8Array(0), { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(cover, new Uint8Array(10 * 1024 * 1024 + 1), { contentType: 'image/jpeg' }));
    await assertSucceeds(uploadBytes(cover, jpeg, { contentType: 'image/jpeg' }));
    await assertSucceeds(uploadBytes(piece, jpeg, { contentType: 'image/jpeg' }));
    await assertSucceeds(getBytes(cover));
    await assertFails(getBytes(ref(bob.storage(bucket), `${root}/composite.jpg`)));
    // Pending upload rollback is allowed.
    await assertSucceeds(deleteObject(piece));
    await assertSucceeds(uploadBytes(piece, jpeg, { contentType: 'image/jpeg' }));
    const record = { ...publicPost, id: 'media_post', mediaPath: `${root}/composite.jpg`, outfitSnapshot: {
      name: 'Soft layers', items: [{ ...publicPost.outfitSnapshot.items[0], mediaPath: `${root}/items/item_001.jpg` }],
    } };
    await assertSucceeds(setDoc(doc(alice.firestore(), 'posts/media_post'), record));
    assert.deepEqual(new Uint8Array(await assertSucceeds(getBytes(ref(bob.storage(bucket), `${root}/composite.jpg`)))), jpeg);
    await assertSucceeds(getBytes(ref(bob.storage(bucket), `${root}/items/item_001.jpg`)));
    await assertFails(getBytes(ref(guest.storage(bucket), `${root}/composite.jpg`)));
    await assertFails(uploadBytes(cover, jpeg, { contentType: 'image/jpeg' }));
    await assertFails(deleteObject(cover));
    await assertFails(deleteObject(ref(bob.storage(bucket), `${root}/items/item_001.jpg`)));
    const privatePhoto = ref(alice.storage(bucket), imagePath);
    await assertSucceeds(uploadBytes(privatePhoto, jpeg, { contentType: 'image/jpeg' }));
    await assertFails(getBytes(ref(bob.storage(bucket), imagePath)));
    await assertSucceeds(deleteObject(privatePhoto));
    await assertSucceeds(getBytes(ref(bob.storage(bucket), `${root}/items/item_001.jpg`)));
  });

  await test('saved-post writes stay closed until owner rules are reviewed', async () => {
    await env.clearFirestore();
    const savedPath = 'users/bob/savedPosts/post_001';
    const saved = {
      id: 'post_001', schemaVersion: 1, ownerId: 'bob', postId: 'post_001', createdAt,
    };
    await assertFails(setDoc(doc(alice.firestore(), savedPath), saved));
    await assertFails(getDoc(doc(alice.firestore(), savedPath)));
    await assertFails(setDoc(doc(bob.firestore(), savedPath), saved));
    await assertFails(getDoc(doc(bob.firestore(), savedPath)));
    await assertFails(getDoc(doc(guest.firestore(), savedPath)));
  });

  await test('comments persist across users, bounded refreshes, and idempotent retries', async () => {
    await env.clearFirestore();
    await env.withSecurityRulesDisabled(async (admin) => {
      await setDoc(doc(admin.firestore(), 'posts/comment_test'), { authorId: 'bob' });
    });
    const path = 'posts/comment_test/comments/stable_id';
    const record = { id: 'stable_id', authorId: 'alice', text: 'Nice fit', createdAt: serverTimestamp() };
    const send = () => runTransaction(alice.firestore(), async (transaction) => {
      const target = doc(alice.firestore(), path);
      if (!(await transaction.get(target)).exists()) transaction.set(target, record);
    });
    await assertSucceeds(send());
    const first = await assertSucceeds(getDoc(doc(bob.firestore(), path)));
    await assertSucceeds(send());
    const comments = query(collection(bob.firestore(), 'posts/comment_test/comments'),
      orderBy('createdAt', 'desc'), orderBy('__name__', 'desc'), limit(50));
    const loaded = await assertSucceeds(getDocs(comments));
    assert.equal(loaded.size, 1);
    assert.equal(loaded.docs[0].data().text, 'Nice fit');
    assert.ok(loaded.docs[0].data().createdAt.isEqual(first.data().createdAt));
    await assertFails(getDoc(doc(guest.firestore(), path)));
    await assertFails(getDocs(query(collection(guest.firestore(), 'posts/comment_test/comments'), limit(50))));
    await assertFails(getDocs(collection(alice.firestore(), 'posts/comment_test/comments')));
    await assertFails(getDocs(query(collection(alice.firestore(), 'posts/comment_test/comments'), limit(51))));
    await assertFails(setDoc(doc(bob.firestore(), path), { ...record, text: 'Edited' }));
    await assertFails(deleteDoc(doc(bob.firestore(), path)));
    await assertSucceeds(deleteDoc(doc(alice.firestore(), path)));
    await env.withSecurityRulesDisabled(async (admin) => {
      await deleteDoc(doc(admin.firestore(), 'posts/comment_test'));
    });
    await assertFails(getDoc(doc(alice.firestore(), path)));
    await assertFails(getDocs(comments));
    await assertFails(setDoc(doc(alice.firestore(), 'posts/comment_test/comments/new'), { ...record, id: 'new' }));
  });

  await test('comments reject impersonation, malformed content, client time, and missing posts', async () => {
    await env.clearFirestore();
    await env.withSecurityRulesDisabled(async (admin) => {
      await setDoc(doc(admin.firestore(), 'posts/comment_test'), { authorId: 'bob' });
    });
    const target = doc(alice.firestore(), 'posts/comment_test/comments/check');
    const record = { id: 'check', authorId: 'alice', text: 'Hello', createdAt: serverTimestamp() };
    for (const invalid of [
      { ...record, authorId: 'bob' }, { ...record, id: 'wrong' },
      { ...record, text: '' }, { ...record, text: ' \n\t ' },
      { ...record, text: 'a'.repeat(1001) }, { ...record, text: 123 },
      { ...record, email: 'private@example.invalid' }, { ...record, createdAt },
    ]) await assertFails(setDoc(target, invalid));
    await assertFails(setDoc(doc(guest.firestore(), 'posts/comment_test/comments/check'), record));
    await assertFails(setDoc(doc(alice.firestore(), 'posts/missing/comments/check'), record));
    await assertSucceeds(setDoc(target, { ...record, text: 'a'.repeat(1000) }));
    await assertFails(setDoc(target, { ...record, text: 'Replacement' }));
    await assertFails(getDoc(doc(alice.firestore(), 'COMMENTS/legacy')));
  });

  await test('a like transaction updates the private relationship and public count exactly once', async () => {
    await env.clearFirestore();
    await env.withSecurityRulesDisabled(async (admin) => {
      await setDoc(doc(admin.firestore(), 'posts/post_001'), { authorId: 'alice', likeCount: 0 });
    });
    const post = doc(alice.firestore(), 'posts/post_001');
    const like = doc(alice.firestore(), 'users/alice/postLikes/post_001');
    const setLike = async (desired) => runTransaction(alice.firestore(), async (transaction) => {
      const [postSnapshot, likeSnapshot] = await Promise.all([
        transaction.get(post), transaction.get(like),
      ]);
      if (likeSnapshot.exists() === desired) return;
      if (desired) {
        transaction.set(like, {
          id: 'post_001', schemaVersion: 1, ownerId: 'alice', postId: 'post_001', createdAt,
        });
      } else {
        transaction.delete(like);
      }
      transaction.update(post, { likeCount: postSnapshot.data().likeCount + (desired ? 1 : -1) });
    });

    await assertSucceeds(setLike(true));
    assert.equal((await getDoc(post)).data().likeCount, 1);
    assert.equal((await getDoc(like)).data().ownerId, 'alice');
    await assertSucceeds(setLike(true));
    assert.equal((await getDoc(post)).data().likeCount, 1);
    await assertSucceeds(setLike(false));
    assert.equal((await getDoc(post)).data().likeCount, 0);
    assert.equal((await getDoc(like)).exists(), false);
    // Orphaned like cleanup succeeds once the parent post is gone.
    await assertSucceeds(setLike(true));
    await env.withSecurityRulesDisabled(async (admin) => {
      await deleteDoc(doc(admin.firestore(), 'posts/post_001'));
    });
    await assertSucceeds(deleteDoc(like));
  });

  await test('like identity is owner-only and clients cannot change a count by itself', async () => {
    await env.clearFirestore();
    await env.withSecurityRulesDisabled(async (admin) => {
      await setDoc(doc(admin.firestore(), 'posts/post_001'), { authorId: 'alice', likeCount: 0 });
    });
    const aliceLike = doc(alice.firestore(), 'users/alice/postLikes/post_001');
    const record = {
      id: 'post_001', schemaVersion: 1, ownerId: 'alice', postId: 'post_001', createdAt,
    };
    await assertFails(setDoc(aliceLike, record));
    await assertFails(setDoc(doc(bob.firestore(), 'users/alice/postLikes/post_001'), record));
    await assertFails(getDoc(doc(bob.firestore(), 'users/alice/postLikes/post_001')));
    await assertFails(getDoc(doc(guest.firestore(), 'users/alice/postLikes/post_001')));
    await assertFails(setDoc(doc(alice.firestore(), 'posts/post_001'), {
      authorId: 'alice', likeCount: 1,
    }));
  });

  await test('private JPEG media is owner-only and size/type-limited', async () => {
    await env.clearStorage();
    const own = ref(alice.storage(bucket), imagePath);
    const other = ref(bob.storage(bucket), imagePath);
    const anonymous = ref(guest.storage(bucket), imagePath);
    await assertFails(uploadBytes(other, jpeg, { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(anonymous, jpeg, { contentType: 'image/jpeg' }));
    await assertFails(uploadBytes(own, jpeg, { contentType: 'image/png' }));
    await assertFails(uploadBytes(own, new Uint8Array(0), { contentType: 'image/jpeg' }));
    await assertSucceeds(uploadBytes(own, jpeg, { contentType: 'image/jpeg' }));
    await assertSucceeds(getMetadata(own));
    await assertFails(getMetadata(other));
    await assertFails(deleteObject(other));
    await assertFails(uploadBytes(ref(alice.storage(bucket), 'posts/alice/post_001/photo.jpg'), jpeg, { contentType: 'image/jpeg' }));
    await assertSucceeds(deleteObject(own));
  });

  await test('recent posts returns an empty result when there are no posts', async () => {
    await env.clearFirestore();

    const recentPosts = query(
      collection(alice.firestore(), 'posts'),
      orderBy('createdAt', 'desc'),
      limit(20)
    );

    const snapshot = await assertSucceeds(getDocs(recentPosts));

    assert.equal(snapshot.docs.length, 0);
  });

  await test('recent posts are ordered newest first', async () => {
    await env.clearFirestore();

    await env.withSecurityRulesDisabled(async (admin) => {
      await setDoc(doc(admin.firestore(), 'posts/post_001'), {
        createdAt: new Date('2026-10-01T12:00:00Z'),
      });
      await setDoc(doc(admin.firestore(), 'posts/post_002'), {
        createdAt: new Date('2026-10-03T12:00:00Z'),
      });
      await setDoc(doc(admin.firestore(), 'posts/post_003'), {
        createdAt: new Date('2026-10-02T12:00:00Z'),
      });
    });

    const recentPosts = query(
      collection(alice.firestore(), 'posts'),
      orderBy('createdAt', 'desc'),
      limit(20)
    );

    const snapshot = await assertSucceeds(getDocs(recentPosts));

    assert.deepEqual(
      snapshot.docs.map((document) => document.id),
      ['post_002', 'post_003', 'post_001']
    );
  });

  await test('recent posts returns at most 20 posts', async () => {
    await env.clearFirestore();

    await env.withSecurityRulesDisabled(async (admin) => {
      for (let i = 0; i < 25; i += 1) {
        await setDoc(doc(admin.firestore(), `posts/post_${i}`), {
          createdAt: new Date(Date.UTC(2026, 9, 1, 0, 0, i)),
        });
      }
    });

    const recentPosts = query(
      collection(alice.firestore(), 'posts'),
      orderBy('createdAt', 'desc'),
      limit(20)
    );

    const snapshot = await assertSucceeds(getDocs(recentPosts));

    assert.equal(snapshot.docs.length, 20);
  });

  await test('the worn avatar outfit is owner-only and shape-checked', async () => {
    const path = 'users/alice/tryOn/worn';
    const worn = {
      schemaVersion: 1, ownerId: 'alice',
      itemIdsByCategory: { tops: 'item_001', pants: 'item_002' },
      updatedAt: new Date('2026-12-01T19:00:00Z'),
    };
    await assertSucceeds(setDoc(doc(alice.firestore(), path), worn));
    await assertSucceeds(setDoc(doc(alice.firestore(), path), { ...worn, itemIdsByCategory: {} }));
    await assertSucceeds(getDoc(doc(alice.firestore(), path)));
    await assertFails(getDoc(doc(bob.firestore(), path)));
    await assertFails(getDoc(doc(guest.firestore(), path)));
    await assertFails(setDoc(doc(bob.firestore(), path), { ...worn, ownerId: 'bob' }));
    await assertFails(setDoc(doc(guest.firestore(), path), worn));
    await assertFails(setDoc(doc(alice.firestore(), 'users/alice/tryOn/other'), worn));
    await assertFails(setDoc(doc(alice.firestore(), path), { ...worn, ownerId: 'bob' }));
    await assertFails(setDoc(doc(alice.firestore(), path), { ...worn, itemIdsByCategory: { hats: 'x' } }));
    await assertFails(setDoc(doc(alice.firestore(), path), { ...worn, extra: true }));
    await assertFails(setDoc(doc(alice.firestore(), path), { ...worn, updatedAt: 'now' }));
    await assertFails(deleteDoc(doc(alice.firestore(), path)));
    const profilePath = 'users/alice/tryOn/profile';
    await assertSucceeds(setDoc(doc(alice.firestore(), profilePath), { avatarVersion: 1 }, { merge: true }));
    await assertSucceeds(setDoc(doc(alice.firestore(), profilePath), {
      avatarVersion: 1,
      canonicalStoragePath: 'users/alice/tryOn/canonical.png',
      avatarJSONStoragePath: 'users/alice/tryOn/avatar.json',
      updatedAt: createdAt,
    }));
    await assertFails(setDoc(doc(alice.firestore(), profilePath), {
      avatarVersion: 1,
      canonicalStoragePath: 'users/bob/tryOn/canonical.png',
    }));
    await assertFails(setDoc(doc(alice.firestore(), profilePath), {
      avatarVersion: 1,
      canonicalStoragePath: 'https://example.com/avatar.png',
    }));
    await assertFails(setDoc(doc(alice.firestore(), profilePath), { avatarVersion: 1, extra: true }));
    await assertFails(setDoc(doc(alice.firestore(), 'users/alice/outfitCacheIndex/index'), {
      id: 'index', schemaVersion: 1, ownerId: 'alice', cachedKeys: [], updatedAt: createdAt,
    }));
  });

  await test('follows enforce ownership, block self-follow, and allow target to remove a follower', async () => {
    await env.clearFirestore();
    const charlie = env.authenticatedContext('charlie');
    const followingPath = 'users/alice/following/bob';
    const followerPath = 'users/bob/followers/alice';
    const followingRecord = {
      id: 'bob', schemaVersion: 1, ownerId: 'alice', targetUserId: 'bob', createdAt,
    };
    const followerRecord = {
      id: 'alice', schemaVersion: 1, ownerId: 'alice', targetUserId: 'bob', createdAt,
    };

    // Alice can follow Bob.
    await assertSucceeds(setDoc(doc(alice.firestore(), followingPath), followingRecord));
    await assertSucceeds(setDoc(doc(alice.firestore(), followerPath), followerRecord));

    // Signed-in members can read/list follows; guests cannot.
    await assertSucceeds(getDoc(doc(charlie.firestore(), followingPath)));
    await assertSucceeds(getDocs(collection(charlie.firestore(), 'users/alice/following')));
    await assertSucceeds(getDocs(collection(charlie.firestore(), 'users/bob/followers')));
    await assertFails(getDoc(doc(guest.firestore(), followingPath)));
    await assertFails(getDocs(collection(guest.firestore(), 'users/bob/followers')));

    // Reject self-follow, impersonation, and bad fields.
    await assertFails(setDoc(doc(alice.firestore(), 'users/alice/following/alice'), {
      id: 'alice', schemaVersion: 1, ownerId: 'alice', targetUserId: 'alice', createdAt,
    }));
    await assertFails(setDoc(doc(bob.firestore(), 'users/alice/following/charlie'), {
      id: 'charlie', schemaVersion: 1, ownerId: 'alice', targetUserId: 'charlie', createdAt,
    }));
    await assertFails(setDoc(doc(alice.firestore(), 'users/alice/following/charlie'), {
      id: 'wrong', schemaVersion: 1, ownerId: 'alice', targetUserId: 'charlie', createdAt,
    }));
    await assertFails(setDoc(doc(alice.firestore(), 'users/alice/following/charlie'), {
      id: 'charlie', schemaVersion: 1, ownerId: 'alice', targetUserId: 'charlie', createdAt, extra: true,
    }));

    // Third party cannot delete either side of Alice -> Bob follow.
    await assertFails(deleteDoc(doc(charlie.firestore(), followingPath)));
    await assertFails(deleteDoc(doc(charlie.firestore(), followerPath)));
    await assertFails(deleteDoc(doc(guest.firestore(), followingPath)));

    // Alice can unfollow Bob.
    await assertSucceeds(deleteDoc(doc(alice.firestore(), followingPath)));
    await assertSucceeds(deleteDoc(doc(alice.firestore(), followerPath)));

    // Re-follow, then Bob (the target) can remove Alice as a follower from both collections.
    await assertSucceeds(setDoc(doc(alice.firestore(), followingPath), followingRecord));
    await assertSucceeds(setDoc(doc(alice.firestore(), followerPath), followerRecord));
    await assertSucceeds(deleteDoc(doc(bob.firestore(), followerPath)));
    await assertSucceeds(deleteDoc(doc(bob.firestore(), followingPath)));
    assert.equal((await getDoc(doc(alice.firestore(), followingPath))).exists(), false);
    assert.equal((await getDoc(doc(bob.firestore(), followerPath))).exists(), false);
  });

  await test('recent posts query fails for an unauthenticated user', async () => {
    await env.clearFirestore();

    await env.withSecurityRulesDisabled(async (admin) => {
      await setDoc(doc(admin.firestore(), 'posts/post_001'), {
        createdAt: new Date('2026-10-01T12:00:00Z'),
      });
    });

    const recentPosts = query(
      collection(guest.firestore(), 'posts'),
      orderBy('createdAt', 'desc'),
      limit(20)
    );

    await assertFails(getDocs(recentPosts));
  });

} finally {
  await env.cleanup();
}
