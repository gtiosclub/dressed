// Explicit operator-only role setup. Never exposed as a client API.
import { initializeApp, applicationDefault } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
const args = process.argv.slice(2);
const value = key => args[args.indexOf(key) + 1];
const project = value('--project'), uid = value('--uid');
const grant = args.includes('--grant'), revoke = args.includes('--revoke');
if (!args.includes('--project') || !args.includes('--uid') || !project || !uid || grant === revoke) {
  throw new Error('Usage: node manage-reviewer.mjs --project PROJECT --uid UID (--grant | --revoke) [--apply]');
}
initializeApp({ projectId: project, credential: applicationDefault() });
const user = await getAuth().getUser(uid);
const claims = { ...user.customClaims };
if (grant) claims.catalogReviewer = true;
else delete claims.catalogReviewer;
console.log(JSON.stringify({ project, uid, action: grant ? 'grant catalogReviewer' : 'revoke catalogReviewer', dryRun: !args.includes('--apply') }));
if (args.includes('--apply')) await getAuth().setCustomUserClaims(uid, claims);
