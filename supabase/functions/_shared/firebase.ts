import { cert, getApps, initializeApp } from "npm:firebase-admin@12.7.0/app";
import { getAuth } from "npm:firebase-admin@12.7.0/auth";
import { FieldValue, getFirestore } from "npm:firebase-admin@12.7.0/firestore";
import { getStorage } from "npm:firebase-admin@12.7.0/storage";

export { FieldValue };

let ready = false;

function ensureFirebase() {
  if (ready || getApps().length > 0) {
    ready = true;
    return;
  }
  const raw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  if (!raw?.trim()) throw new Error("FIREBASE_SERVICE_ACCOUNT_JSON secret missing");
  const serviceAccount = JSON.parse(raw);
  const bucket = Deno.env.get("FIREBASE_STORAGE_BUCKET") ?? `${serviceAccount.project_id}.firebasestorage.app`;
  initializeApp({ credential: cert(serviceAccount), storageBucket: bucket });
  ready = true;
}

export function db() {
  ensureFirebase();
  return getFirestore();
}

export function bucket() {
  ensureFirebase();
  return getStorage().bucket();
}

export async function verifyFirebaseBearer(authHeader: string | null): Promise<string> {
  if (!authHeader?.startsWith("Bearer ")) throw new Error("Missing Firebase ID token");
  const token = authHeader.slice("Bearer ".length).trim();
  ensureFirebase();
  const decoded = await getAuth().verifyIdToken(token);
  return decoded.uid;
}