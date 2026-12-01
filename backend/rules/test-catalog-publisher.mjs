import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { doc, getDoc, setDoc, deleteDoc } from 'firebase/firestore';
const env = await initializeTestEnvironment({projectId:'demo-dressed',firestore:{rules:readFileSync('firestore.rules','utf8')}});
const publisher = env.authenticatedContext('3LxV8qDZAJaiKPWymXy6bH3lPx53').firestore();
const user = env.authenticatedContext('regular-user').firestore();
const record = {id:'fixture',category:'tops',retailer:'Fixture',productURL:'https://shop.example/fixture',title:'Fixture shirt',source:'shop.example',status:'active',retailProduct:{},cutoutImageURL:'https://admin.example/catalog-media/abcdef-123456.png'};
try {
  await env.withSecurityRulesDisabled(async context => {
    await setDoc(doc(context.firestore(),'users/alice/items/private'),{ownerId:'alice',name:'Private'});
  });
  await assertSucceeds(setDoc(doc(publisher,'catalogProducts/fixture'),record));
  await assertSucceeds(getDoc(doc(publisher,'catalogProducts/fixture')));
  await assertFails(setDoc(doc(user,'catalogProducts/fixture'),record));
  await assertFails(setDoc(doc(publisher,'catalogProducts/fixture'),{...record,cutoutImageURL:'http://unsafe.example/photo.jpg'}));
  await assertFails(setDoc(doc(publisher,'catalogProducts/other'),record));
  await assertFails(deleteDoc(doc(publisher,'catalogProducts/fixture')));
  await assertFails(getDoc(doc(publisher,'users/alice/items/private')));
  await assertFails(setDoc(doc(publisher,'users/alice/items/private'),{ownerId:'alice',name:'Changed'}));
  await assertFails(setDoc(doc(publisher,'posts/impersonation'),{authorId:'alice'}));
  assert.equal((await getDoc(doc(publisher,'catalogProducts/fixture'))).data().title,'Fixture shirt');
  console.log('Catalog-only publisher: 10 authorization/validation checks passed.');
} finally { await env.cleanup(); }
