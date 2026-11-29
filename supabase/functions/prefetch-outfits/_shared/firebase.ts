import { cert, getApps, initializeApp, type App } from "npm:firebase-admin@12.7.0/app";
import { getAuth } from "npm:firebase-admin@12.7.0/auth";
import {
  FieldValue,
  getFirestore,
  type Firestore,
} from "npm:firebase-admin@12.7.0/firestore";
import { getStorage } from "npm:firebase-admin@12.7.0/storage";

export { FieldValue };

let app: App | null = null;
let firestore: Firestore | null = null;

function ensureFirebase() {
  if (app && firestore) return;
  if (getApps().length > 0) {
    app = getApps()[0]!;
    firestore = getFirestore(app);
    return;
  }
  const raw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  if (!raw?.trim()) throw new Error("FIREBASE_SERVICE_ACCOUNT_JSON secret missing");
  let serviceAccount: Record<string, unknown>;
  try {
    serviceAccount = JSON.parse(raw);
  } catch {
    throw new Error("FIREBASE_SERVICE_ACCOUNT_JSON is not valid JSON");
  }
  const projectId = serviceAccount.project_id as string | undefined;
  if (!projectId) throw new Error("FIREBASE_SERVICE_ACCOUNT_JSON missing project_id");
  const bucket = Deno.env.get("FIREBASE_STORAGE_BUCKET") ?? `${projectId}.firebasestorage.app`;
  app = initializeApp({ credential: cert(serviceAccount as never), storageBucket: bucket });
  firestore = getFirestore(app);
  // gRPC often fails on serverless/edge; REST uses HTTPS to firestore.googleapis.com.
  firestore.settings({ preferRest: true });
}

export function db() {
  ensureFirebase();
  return firestore!;
}

export function bucket() {
  ensureFirebase();
  return getStorage(app!).bucket();
}

function isTransientFirebaseError(err: unknown): boolean {
  const msg = err instanceof Error ? err.message : String(err);
  return (
    msg.includes("UNAVAILABLE") ||
    msg.includes("ECONNRESET") ||
    msg.includes("TLS connection") ||
    msg.includes("socket disconnected") ||
    msg.includes("DEADLINE_EXCEEDED")
  );
}

export async function withFirebaseRetry<T>(fn: () => Promise<T>, attempts = 4): Promise<T> {
  let last: unknown;
  for (let i = 0; i < attempts; i++) {
    try {
      return await fn();
    } catch (err) {
      last = err;
      if (!isTransientFirebaseError(err) || i === attempts - 1) throw err;
      await new Promise((resolve) => setTimeout(resolve, 250 * (i + 1)));
    }
  }
  throw last;
}

export async function verifyFirebaseBearer(authHeader: string | null): Promise<string> {
  if (!authHeader?.startsWith("Bearer ")) throw new Error("Missing Firebase ID token");
  const token = authHeader.slice("Bearer ".length).trim();
  ensureFirebase();
  return await withFirebaseRetry(async () => {
    const decoded = await getAuth(app!).verifyIdToken(token);
    return decoded.uid;
  });
}