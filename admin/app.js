const $ = (id) => document.getElementById(id);
const state = { session: null, records: [], selected: null, cursor: null, view: 'submissions', detailVersion: 0, media: new Set(), mediaController: new AbortController(), busy: false };
let config;
function element(tag, attributes = {}, ...children) {
  const node = document.createElement(tag);
  for (const [key, value] of Object.entries(attributes)) {
    if (value === null || value === undefined || value === false) continue;
    if (key.startsWith('on')) node.addEventListener(key.slice(2).toLowerCase(), value);
    else if (key === 'class') node.className = value;
    else if (key === 'checked' || key === 'disabled') node[key] = Boolean(value);
    else node.setAttribute(key, String(value));
  }
  for (const child of children.flat()) if (child !== null && child !== undefined) node.append(child instanceof Node ? child : document.createTextNode(String(child)));
  return node;
}
const text = (value) => value || 'Not provided';
const statusName = (value) => ({ pending_review: 'In review', changes_requested: 'Changes requested', accepted: 'Accepted', published: 'Published', rejected: 'Not accepted', awaiting_cover: 'Awaiting cover' }[value] || value?.replaceAll('_', ' ') || 'Unknown');
const date = (value) => value ? new Date(typeof value === 'number' ? value * 1000 : value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : 'Date unavailable';
function notice(message, error = false) { $('notice').textContent = message; $('notice').classList.toggle('is-error', error); $('notice').hidden = !message; }
function clearMedia() { state.mediaController.abort(); state.mediaController = new AbortController(); for (const url of state.media) URL.revokeObjectURL(url); state.media.clear(); }
function cleanURL(value) { try { const url = new URL(value); return url.protocol === 'https:' ? url.href : null; } catch { return null; } }
function sourceLink(url, label = 'Open retailer source') { const safe = cleanURL(url); return safe ? element('a', { href: safe, target: '_blank', rel: 'noopener noreferrer', class: 'source-link' }, label) : element('p', { class: 'caption' }, 'No usable retailer link supplied.'); }
async function refreshToken() {
  if (!state.session || state.session.fixture) return;
  const response = await fetch(`https://securetoken.googleapis.com/v1/token?key=${encodeURIComponent(config.apiKey)}`, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({ grant_type: 'refresh_token', refresh_token: state.session.refreshToken }) });
  const result = await response.json();
  if (!response.ok) { signOut(); throw new Error('Your session expired. Sign in again.'); }
  state.session.idToken = result.id_token; state.session.refreshToken = result.refresh_token; state.session.expires = Date.now() + Number(result.expires_in) * 1000;
}
async function api(path, { method = 'GET', body, blob = false, signal, retry = true } = {}) {
  if (!state.session) throw new Error('Sign in to continue.');
  if (!path.startsWith('/v1/')) throw new Error('Invalid service path.');
  if (state.session.expires < Date.now() + 60000) await refreshToken();
  const response = await fetch(config.apiBase + path, { method, headers: { Authorization: `Bearer ${state.session.idToken}`, ...(body ? { 'Content-Type': 'application/json' } : {}) }, body: body ? JSON.stringify(body) : undefined, signal, cache: 'no-store', credentials: 'same-origin' });
  if (response.status === 401 && retry && !state.session?.fixture) { await refreshToken(); return api(path, { method, body, blob, signal, retry: false }); }
  if (!response.ok) {
    const data = await response.json().catch(() => ({}));
    if (response.status === 403) throw new Error('This action needs catalog reviewer access, and you cannot review your own submission.');
    if (response.status === 409 && data.error?.code === 'revision_conflict') throw new Error('This record changed while you were reviewing it. Refresh it before making another decision.');
    throw new Error(data.error?.message || `Couldn’t complete the request (${response.status}). Try again.`);
  }
  if (blob) return response.blob();
  if (response.status === 204) return {};
  return response.json();
}
function photoFrame(path, alt, cover = false) {
  const frame = element('div', { class: `image-frame${cover ? ' cover' : ''}` }, element('span', { class: 'image-placeholder' }, path ? 'Loading photo…' : cover ? 'No approved cover yet' : 'Photo unavailable'));
  if (!path) return frame;
  const version = state.detailVersion;
  const signal = state.mediaController.signal;
  (async () => {
    try {
      let url;
      if (path.startsWith('/v1/')) {
        const data = await api(path, { blob: true, signal });
        if (signal.aborted || state.detailVersion !== version) return;
        url = URL.createObjectURL(data); state.media.add(url);
      } else {
        url = cleanURL(path);
        if (!url) throw new Error('Invalid image path');
      }
      const image = element('img', { src: url, alt, loading: 'lazy', referrerpolicy: 'no-referrer' });
      image.addEventListener('error', () => { frame.replaceChildren(element('span', { class: 'image-placeholder' }, 'Photo unavailable')); });
      frame.replaceChildren(image);
    } catch (error) { if (!signal.aborted) frame.replaceChildren(element('span', { class: 'image-placeholder' }, 'Photo unavailable')); }
  })();
  return frame;
}
function signOut() {
  state.session = null; state.records = []; state.selected = null; state.detailVersion++; clearMedia();
  $('workspace').hidden = true; $('sign-in').hidden = false; $('sign-out').hidden = true; $('account-name').textContent = ''; $('queue').replaceChildren(); $('password').value = '';
}
async function enterWorkspace(session) {
  state.session = session; $('login-error').textContent = '';
  try {
    await loadQueue();
    $('sign-in').hidden = true; $('workspace').hidden = false; $('sign-out').hidden = false; $('account-name').textContent = session.email;
  } catch (error) { state.session = null; $('login-error').textContent = error.message; }
}
$('login-form').addEventListener('submit', async (event) => {
  event.preventDefault(); const button = event.submitter; button.disabled = true; $('login-error').textContent = '';
  try {
    const response = await fetch(`https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${encodeURIComponent(config.apiKey)}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ email: $('email').value.trim(), password: $('password').value, returnSecureToken: true }) });
    $('password').value = '';
    const data = await response.json();
    if (!response.ok) throw new Error('Couldn’t sign in. Check your email and password, then try again.');
    await enterWorkspace({ uid: data.localId, email: data.email, idToken: data.idToken, refreshToken: data.refreshToken, expires: Date.now() + Number(data.expiresIn) * 1000 });
  } catch (error) { $('login-error').textContent = error.message; }
  finally { button.disabled = false; }
});
$('sign-out').addEventListener('click', signOut);
$('fixture-login').addEventListener('click', () => enterWorkspace({ uid: 'reviewer-fixture', email: 'Local reviewer', idToken: 'fixture-reviewer', fixture: true, expires: Infinity }));
async function loadQueue(append = false) {
  if (state.view === 'reports') return loadReports();
  $('queue-status').textContent = 'Loading submissions…'; $('refresh').disabled = true;
  try {
    const query = new URLSearchParams({ state: $('queue-filter').value }); if (append && state.cursor) query.set('cursor', state.cursor);
    const result = await api(`/v1/admin/contributions?${query}`);
    state.records = append ? [...state.records, ...result.submissions] : result.submissions;
    state.cursor = result.nextCursor || null;
    $('queue-status').textContent = `${state.records.length} ${state.records.length === 1 ? 'submission' : 'submissions'}`;
    $('load-more').hidden = !state.cursor;
    renderQueue();
    if (!state.records.length) {
      state.selected = null; state.detailVersion++; clearMedia(); $('detail').replaceChildren(element('div', { class: 'empty' }, element('h2', {}, state.cursor ? 'More records to check.' : 'All clear for now.'), element('p', {}, state.cursor ? 'No matching submissions on this page. Load more to check the remaining records.' : 'There are no submissions in this view. Choose another status or refresh later.')));
    } else if (!append || !state.selected) await loadDetail(state.records.some((item) => item.id === state.selected) ? state.selected : state.records[0].id, false);
  } catch (error) { $('queue-status').textContent = 'Queue unavailable'; notice(error.message, true); throw error; }
  finally { $('refresh').disabled = false; }
}
function renderQueue() {
  $('queue').replaceChildren(...state.records.map((item) => element('button', { class: 'queue-item', 'aria-current': String(item.id === state.selected), onclick: () => loadDetail(item.id).catch((error) => notice(error.message, true)) }, element('strong', {}, item.title || 'Untitled product'), element('small', {}, [item.brand, item.category].filter(Boolean).join(' · ') || 'Details to review'), element('span', { class: `status ${item.state}` }, statusName(item.state)))));
}
async function loadDetail(id, focus = true) {
  state.selected = id; renderQueue(); const version = ++state.detailVersion; clearMedia();
  $('detail').setAttribute('aria-busy', 'true');
  $('detail').replaceChildren(element('p', { class: 'muted' }, 'Loading product evidence…'));
  try {
    const result = await api(`/v1/admin/contributions/${encodeURIComponent(id)}`);
    if (version !== state.detailVersion) return;
    renderDetail(result);
    if (focus) { $('detail-title').focus({ preventScroll: true }); if (innerWidth < 701) $('detail').scrollIntoView({ behavior: 'auto', block: 'start' }); }
  } catch (error) { if (version === state.detailVersion) $('detail').replaceChildren(element('div', { class: 'empty' }, element('h2', {}, 'Couldn’t load this submission'), element('p', {}, error.message), element('button', { class: 'secondary', onclick: () => loadDetail(id).catch((e) => notice(e.message, true)) }, 'Try again'))); }
  finally { if (version === state.detailVersion) $('detail').removeAttribute('aria-busy'); }
}
function section(title, ...children) { return element('section', { class: 'review-section' }, element('div', { class: 'section-heading' }, element('h3', {}, title)), ...children); }
function renderDetail({ submission: item, matches = [], history = [], productHistory = [], product }) {
  const audit = [...history, ...productHistory].sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0));
  let targetId = item.choice === 'same' ? item.targetId || '' : '';
  const evidence = element('div', { class: 'evidence-grid' }, ...item.photos.map((photo, index) => element('figure', {}, photoFrame(`/v1/contribution-photos/${encodeURIComponent(photo.id)}`, `Submitted product photo ${index + 1}`), element('figcaption', {}, photo.role || `Photo ${index + 1}`))));
  if (!item.photos.length) evidence.append(element('p', { class: 'muted' }, 'No photos supplied. Check the retailer source.'));
  const fields = element('dl', { class: 'detail-fields' }, ...[['Category', item.category], ['Brand', item.brand], ['Color', item.color], ['Style code', item.styleCode], ['Contributor', item.ownerId], ['Public credit', item.publicCredit ? 'Contributor requested credit' : 'Community contributor']].map(([label, value]) => element('div', {}, element('dt', {}, label), element('dd', {}, text(value)))));
  const reason = element('textarea', { id: 'review-reason', placeholder: 'Explain what was accepted, or what needs to change.', maxlength: 1000 });
  const gallery = element('input', { type: 'checkbox', id: 'approve-gallery', disabled: !item.shareGallery });
  const target = element('input', { id: 'target-id', value: targetId, placeholder: 'Leave blank for a new product', maxlength: 128 });
  const matchButtons = matches.map((match) => {
    const button = element('button', { class: 'match', 'aria-pressed': String(targetId === match.id), onclick: () => { targetId = targetId === match.id ? '' : match.id; target.value = targetId; for (const candidate of matchButtons) candidate.setAttribute('aria-pressed', String(candidate.dataset.id === targetId)); } }, photoFrame(match.imageURL, `Existing product: ${match.title}`), element('div', {}, element('strong', {}, match.title), element('p', {}, [match.brand, match.color].filter(Boolean).join(' · ')), element('p', {}, match.reason || 'Compare identity before matching.')));
    button.dataset.id = match.id; return button;
  });
  const selfReview = state.session.uid === item.ownerId;
  const reviewable = item.state === 'pending_review' && !selfReview;
  const panel = element('form', { class: 'decision-panel', onsubmit: (event) => { event.preventDefault(); review('accept'); } },
    element('h3', {}, 'Review decision'),
    element('p', { class: 'muted' }, selfReview ? 'Another reviewer must review your submission.' : 'Accept the useful contribution first. A new product stays out of Discovery until its cutout is approved.'),
    element('label', { for: 'target-id' }, 'Existing product ID (optional)', target),
    element('p', { class: 'caption' }, 'Choose a suggested match or enter its exact ID. Similar appearance alone is not a match.'),
    element('label', { for: 'review-reason' }, 'Decision notes', reason),
    element('label', { class: 'checkbox-row', for: 'approve-gallery' }, gallery, item.shareGallery ? 'Approve these moderated photos for the community gallery. The contributor opted in.' : 'Community gallery unavailable: the contributor did not opt in.'),
    item.ownershipConfirmed ? element('p', { class: 'caption' }, 'Contributor says they own this product. This is not purchase verification.') : null,
    element('button', { type: 'submit', class: 'primary', disabled: !reviewable }, 'Accept contribution'),
    element('div', { class: 'button-row' }, element('button', { type: 'button', class: 'secondary', disabled: !reviewable, onclick: () => review('request_changes') }, 'Request changes'), element('button', { type: 'button', class: 'danger', disabled: !reviewable, onclick: () => review('reject') }, 'Reject')));
  async function review(action) {
    if (!reason.value.trim()) { reason.setCustomValidity('Add a decision note before continuing.'); reason.reportValidity(); return; } reason.setCustomValidity('');
    if (action === 'reject' && !await confirmAction('Reject contribution?', 'The contributor will see your decision note. No points are awarded.', 'Reject contribution')) return;
    await mutation(panel, async () => {
      const receipt = await api(`/v1/admin/contributions/${encodeURIComponent(item.id)}/review`, { method: 'POST', body: { action, reason: reason.value.trim(), targetId: target.value.trim() || undefined, expectedRevision: item.revision, approveGallery: gallery.checked } });
      notice(action === 'accept' ? 'Contribution accepted. Review its cover before it appears in Discovery.' : action === 'request_changes' ? 'Changes requested. The contributor can revise their submission.' : 'Contribution rejected.');
      if (action === 'accept') { $('queue-filter').value = receipt.state === 'awaiting_cover' ? 'awaiting_cover' : 'accepted'; }
      await loadQueue();
    });
  }
  reason.addEventListener('input', () => reason.setCustomValidity(''));
  const left = element('div', {}, section('Submitted evidence', element('p', { class: 'caption' }, 'These photos are review evidence, not the public catalog cover.'), evidence), section('Product information', fields, sourceLink(item.url)), section('Possible matches', matches.length ? element('div', { class: 'match-list' }, ...matchButtons) : element('p', { class: 'muted' }, 'No suggested matches. Confirm the product identity before accepting a new record.')));
  const right = element('div', {}, reviewable || selfReview ? panel : section('Review outcome', element('p', {}, statusName(item.state)), element('p', { class: 'muted' }, item.reason || 'See the decision history for the reviewer’s notes.'), element('p', { class: 'caption' }, `${item.points || 0} contribution points awarded`)));
  const heading = element('div', { class: 'detail-top' }, element('div', {}, element('h2', { id: 'detail-title', tabindex: '-1' }, item.title || 'Untitled product'), element('p', {}, `Submitted ${date(item.createdAt)} · Revision ${item.revision}`)), element('span', { class: `status ${item.state}` }, statusName(item.state)));
  $('detail').replaceChildren(heading);
  if (product) $('detail').append(productControls(product, selfReview));
  $('detail').append(element('div', { class: 'review-layout' }, left, right));
  $('detail').append(section('Decision history', audit.length ? element('ol', { class: 'audit' }, ...audit.map((entry) => element('li', {}, element('strong', {}, statusName(entry.action)), element('p', {}, `${date(entry.createdAt)} · ${entry.actorId || 'Reviewer'}`), element('p', {}, entry.reason || 'No additional note.')))) : element('p', { class: 'muted' }, 'No review decisions yet.')));
}
async function mutation(container, operation) {
  if (state.busy) return; state.busy = true; container.classList.add('busy');
  const controls = [...container.querySelectorAll('button,input,textarea,select')]; const disabled = controls.map((node) => node.disabled); controls.forEach((node) => node.disabled = true);
  try { await operation(); }
  catch (error) { notice(error.message, true); }
  finally { controls.forEach((node, index) => node.disabled = disabled[index]); container.classList.remove('busy'); state.busy = false; }
}
function confirmAction(title, copy, action) {
  const dialog = $('confirm-dialog'); $('confirm-title').textContent = title; $('confirm-copy').textContent = copy; $('confirm-action').textContent = action; dialog.returnValue = 'cancel'; dialog.showModal();
  return new Promise((resolve) => dialog.addEventListener('close', () => resolve(dialog.returnValue === 'confirm'), { once: true }));
}
async function readCover(file) {
  if (!file || file.type !== 'image/png' || file.size > 4 * 1024 * 1024) throw new Error('Choose a PNG cutout no larger than 4 MB.');
  const bitmap = await createImageBitmap(file);
  try {
    if (bitmap.width < 512 || bitmap.height < 512 || bitmap.width * bitmap.height > 20000000) throw new Error('The cutout needs at least 512 pixels on each side and at most 20 megapixels.');
    const canvas = document.createElement('canvas'); canvas.width = bitmap.width; canvas.height = bitmap.height;
    const context = canvas.getContext('2d', { willReadFrequently: true }); context.drawImage(bitmap, 0, 0);
    const pixels = context.getImageData(0, 0, canvas.width, canvas.height).data;
    let transparent = false; for (let index = 3; index < pixels.length; index += 4) { if (pixels[index] < 250) { transparent = true; break; } }
    if (!transparent) throw new Error('This PNG has no transparent background. Upload a clean cutout, not a source photo.');
  } finally { bitmap.close(); }
  const bytes = new Uint8Array(await file.arrayBuffer()); let binary = ''; for (let index = 0; index < bytes.length; index += 8192) binary += String.fromCharCode(...bytes.subarray(index, index + 8192));
  return btoa(binary);
}
function productControls(product, selfReview) {
  let coverData = null;
  let selectionVersion = 0;
  const coverPreview = photoFrame(product.coverURL || product.cutoutImageURL, 'Approved public product cover', true);
  const upload = element('input', { id: 'cover-upload', type: 'file', accept: 'image/png', disabled: selfReview });
  const approved = element('input', { type: 'checkbox', id: 'cover-approved', required: true, disabled: selfReview });
  const uploadStatus = element('p', { class: 'caption', role: 'status' }, 'Transparent PNG, at least 512 × 512 pixels, up to 4 MB.');
  upload.addEventListener('change', async () => {
    const version = ++selectionVersion;
    coverData = null; approved.checked = false; uploadStatus.textContent = 'Checking cutout…';
    try { const file = upload.files[0]; const data = await readCover(file); if (version !== selectionVersion || !upload.isConnected) return; coverData = data; const url = URL.createObjectURL(file); state.media.add(url); coverPreview.replaceChildren(element('img', { src: url, alt: 'Proposed cutout awaiting approval' })); uploadStatus.textContent = 'Preview only. Review the edges and garment details before approving.'; }
    catch (error) { if (version === selectionVersion) uploadStatus.textContent = error.message; }
  });
  const coverForm = element('form', { onsubmit: (event) => { event.preventDefault(); if (!coverData) { uploadStatus.textContent = 'Choose a valid transparent PNG first.'; return; } if (!approved.checked) return; mutation(coverForm, async () => { await api(`/v1/admin/products/${encodeURIComponent(product.id)}/cover`, { method: 'POST', body: { image: coverData, approved: true, expectedRevision: product.revision } }); notice('Cover approved. The accepted product can appear in Discovery.'); await loadDetail(state.selected, false); }); } },
    element('label', { for: 'cover-upload' }, 'Choose a clean cutout', upload), uploadStatus,
    element('label', { class: 'checkbox-row', for: 'cover-approved' }, approved, 'I checked the full garment, clean edges, framing, resolution, and absence of people, text and watermarks.'),
    element('button', { type: 'submit', class: 'primary', disabled: selfReview }, 'Approve cover & publish'));
  const verifyURL = element('input', { id: 'verification-url', type: 'url', required: true, placeholder: 'https://retailer.example/product' });
  const evidenceTitle = element('input', { id: 'evidence-title', required: true, maxlength: 200, placeholder: 'Product title on the retailer page' });
  const variantNotes = element('textarea', { id: 'variant-notes', required: true, maxlength: 1000, placeholder: 'Identifiers, color and variant checked against this product' });
  const checked = element('input', { id: 'evidence-checked', type: 'checkbox', required: true });
  const verifyForm = element('form', { onsubmit: (event) => { event.preventDefault(); if (!cleanURL(verifyURL.value)) { verifyURL.setCustomValidity('Enter a public HTTPS product link.'); verifyURL.reportValidity(); return; } mutation(verifyForm, async () => { await api(`/v1/admin/products/${encodeURIComponent(product.id)}/verification`, { method: 'POST', body: { url: verifyURL.value.trim(), checked: checked.checked, evidenceTitle: evidenceTitle.value.trim(), variantNotes: variantNotes.value.trim(), expectedRevision: product.revision } }); notice('Retailer evidence recorded. This does not verify community photos or ownership.'); await loadDetail(state.selected, false); }); } },
    element('p', { class: 'muted' }, 'Open the retailer page and compare product identity and variant. A pasted link is not verification.'),
    element('label', { for: 'verification-url' }, 'Retailer URL', verifyURL), element('label', { for: 'evidence-title' }, 'Evidence title', evidenceTitle), element('label', { for: 'variant-notes' }, 'What matched', variantNotes),
    element('label', { class: 'checkbox-row', for: 'evidence-checked' }, checked, 'I checked this source against the product and variant.'), element('button', { type: 'submit', class: 'secondary', disabled: selfReview }, 'Record checked evidence'));
  verifyURL.addEventListener('input', () => verifyURL.setCustomValidity(''));
  const unpublishReason = element('textarea', { id: 'unpublish-reason', required: true, maxlength: 1000, placeholder: 'Why should this product leave the public catalog?' });
  const unpublishForm = element('form', { onsubmit: async (event) => { event.preventDefault(); if (!await confirmAction('Unpublish this product?', 'Its public cover will be removed from catalog results. The decision history is retained.', 'Unpublish product')) return; mutation(unpublishForm, async () => { await api(`/v1/admin/products/${encodeURIComponent(product.id)}/unpublish`, { method: 'POST', body: { reason: unpublishReason.value.trim(), expectedRevision: product.revision } }); notice('Product unpublished.'); await loadDetail(state.selected, false); }); } }, element('label', { for: 'unpublish-reason' }, 'Reason', unpublishReason), element('button', { type: 'submit', class: 'danger', disabled: selfReview }, 'Unpublish product'));
  return section('Public product', element('div', { class: 'review-layout' }, element('div', {}, element('figure', {}, coverPreview, element('figcaption', {}, `Public cover · ${statusName(product.state)} · revision ${product.revision}`)), element('p', { class: 'caption' }, product.verification?.state ? `Evidence: ${statusName(product.verification.state)}` : 'Retailer evidence not checked.')), element('div', { class: 'product-controls' }, element('details', { open: true }, element('summary', {}, 'Cover approval'), coverForm), element('details', {}, element('summary', {}, 'Retailer evidence'), verifyForm), element('details', {}, element('summary', {}, 'Remove from Discovery'), unpublishForm))));
}
async function loadReports() {
  state.detailVersion++; clearMedia(); $('queue-status').textContent = 'Loading reports…'; $('queue').replaceChildren(); $('load-more').hidden = true;
  const result = await api('/v1/admin/community-reports'); $('queue-status').textContent = `${result.reports.length} photo reports`;
  $('detail').replaceChildren(element('div', { class: 'detail-top' }, element('div', {}, element('h2', {}, 'Community photo reports'), element('p', {}, 'Review photos separately from clean catalog covers.'))));
  if (!result.reports.length) $('detail').append(element('div', { class: 'empty' }, element('h2', {}, 'No photo reports'), element('p', {}, 'Reported community photos will appear here.')));
  for (const report of result.reports) {
    const card = element('article', { class: 'report-card' }, photoFrame(`/v1/community-photos/${encodeURIComponent(report.photoId)}/image`, 'Reported community photo'), element('div', {}, element('h3', {}, 'Reported photo'), element('p', {}, report.reason), element('p', { class: 'caption' }, `${date(report.createdAt)} · ${report.state || 'open'}`), element('div', { class: 'button-row' }, element('button', { class: 'danger', disabled: report.state === 'resolved', onclick: async () => { if (!await confirmAction('Remove this community photo?', 'The photo will no longer appear in the product gallery.', 'Remove photo')) return; mutation(card, async () => { await api(`/v1/community-photos/${encodeURIComponent(report.photoId)}`, { method: 'DELETE' }); notice('Community photo removed.'); await loadReports(); }); } }, 'Remove photo'))));
    $('detail').append(card);
  }
}
function changeView(view) { state.view = view; $('submissions-tab').setAttribute('aria-pressed', String(view === 'submissions')); $('reports-tab').setAttribute('aria-pressed', String(view === 'reports')); $('filter-label').hidden = view !== 'submissions'; loadQueue().catch((error) => notice(error.message, true)); }
$('submissions-tab').addEventListener('click', () => changeView('submissions')); $('reports-tab').addEventListener('click', () => changeView('reports'));
$('refresh').addEventListener('click', () => loadQueue().catch((error) => notice(error.message, true)));
$('queue-filter').addEventListener('change', () => loadQueue().catch((error) => notice(error.message, true)));
$('load-more').addEventListener('click', () => loadQueue(true).catch((error) => notice(error.message, true)));
try {
  config = await fetch('config.json', { cache: 'no-store' }).then((response) => { if (!response.ok) throw new Error('Configuration unavailable.'); return response.json(); });
  if (config.apiBase !== '/api') throw new Error('The reviewer service must use the same-origin /api path.');
  const fixtures = config.fixture && ['localhost', '127.0.0.1', '[::1]'].includes(location.hostname);
  $('fixture-login').hidden = !fixtures; $('fixture-banner').hidden = !fixtures;
} catch (error) { $('login-error').textContent = `Couldn’t initialize the workspace. ${error.message}`; $('login-form').querySelector('button[type=submit]').disabled = true; }
