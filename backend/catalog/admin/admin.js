'use strict';
const $ = s => document.querySelector(s);
let token = '', overview, offset = 0, nextOffset = null, selected = null, searchTimer, queueVersion = 0, detailVersion = 0;
const notice = message => { $('#notice').textContent = message; };
const el = (tag, text, cls) => { const n = document.createElement(tag); if (text != null) n.textContent = text; if (cls) n.className = cls; return n; };
const host = value => { try { return new URL(value).hostname; } catch { return 'Unknown source'; } };
function safeURL(value) { try { const u = new URL(value); return u.protocol === 'https:' && !u.username && !u.password ? u.href : null; } catch { return null; } }
function lock() { token = ''; selected = null; queueVersion++; detailVersion++; $('#workspace').hidden = true; $('#login').hidden = false; $('#logout').hidden = true; $('#token').value = ''; $('#detail').replaceChildren(); $('#list').replaceChildren(); }
async function api(path, data) {
  const response = await fetch('/admin/api/' + path, {method: data === undefined ? 'GET' : 'POST', headers: {'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'}, ...(data === undefined ? {} : {body: JSON.stringify(data)})});
  const value = await response.json();
  if (!response.ok) { if (response.status === 401) lock(); throw new Error(value.error || 'Request failed.'); }
  return value;
}
async function run(action) { try { await action(); } catch (e) { notice(e.message || 'Unable to connect. Try again.'); } }
async function loadOverview() {
  overview = await api('overview');
  $('#summary').replaceChildren();
  const usage = overview.usage.find(u => u.bucket === overview.currentMonth)?.attempts || 0;
  for (const [label, value] of [['Awaiting review', overview.states.needs_review || 0], ['Approved locally', overview.states.approved || 0], ['Search attempts this month (UTC)', usage], ['Data mode', overview.mode]]) {
    const n = el('div', null, 'metric'); n.append(el('strong', String(value)), el('span', label)); $('#summary').append(n);
  }
}
async function loadQueue() {
  const version = ++queueVersion;
  const data = await api(`candidates?state=${encodeURIComponent($('#state').value)}&q=${encodeURIComponent($('#search').value)}&offset=${offset}`);
  if (version !== queueVersion || !token) return;
  nextOffset = data.nextOffset;
  $('#count').textContent = `${data.total} ${data.total === 1 ? 'product' : 'products'}${data.total ? ` · ${offset + 1}–${offset + data.items.length}` : ''}`;
  $('#previous').disabled = offset === 0; $('#next').disabled = nextOffset === null;
  $('#list').replaceChildren();
  for (const item of data.items) {
    const b = el('button', null, 'product' + (selected?.id === item.id ? ' selected' : ''));
    b.append(el('strong', item.title), el('small', host(item.url))); b.onclick = () => run(() => loadDetail(item.id));
    b.dataset.id = item.id; $('#list').append(b);
  }
  if (!data.items.length) $('#list').append(el('p', 'No products match. Try another search or status.', 'muted'));
}
function input(label, id, value = '', type = 'text') {
  const l = el('label', label); const field = el('input'); field.id = id; field.type = type; field.value = value; field.required = true; field.maxLength = 300; l.append(field); return l;
}
function checkbox(label, id) { const l = el('label', null, 'check'); const c = el('input'); c.type = 'checkbox'; c.id = id; c.required = true; l.append(c, document.createTextNode(label)); return l; }
async function loadDetail(id) {
  const version = ++detailVersion;
  selected = null;
  $('#detail').replaceChildren(el('p', 'Loading product…', 'muted'));
  const record = await api('candidates/' + id);
  if (version !== detailVersion || !token) return;
  selected = record; renderDetail(record);
  document.querySelectorAll('.product').forEach(b => b.classList.toggle('selected', b.dataset.id === id));
}
function renderDetail(record) {
  const p = record.product;
  const root = $('#detail'); root.replaceChildren(el('span', record.state.replaceAll('_', ' '), 'status'), el('h2', p.title || 'Untitled product'));
  const grid = el('div', null, 'review-layout'), left = el('div'), form = el('form', null, 'review-form');
  const photo = el('div', null, 'photo'); left.append(photo, el('p', 'Original source image. No cutout has been generated.', 'photo-caption'));
  const imageLabel = el('label', 'Source image'), images = el('select'); images.id = 'review-image'; images.required = true;
  const placeholder = el('option', 'Select an image to inspect'); placeholder.value = ''; images.append(placeholder);
  (p.photos || []).forEach((image, i) => { if (safeURL(image.url)) { const o = el('option', `Image ${i + 1}`); o.value = image.url; images.append(o); } });
  imageLabel.append(images); left.append(imageLabel);
  const paint = () => {
    photo.replaceChildren();
    if (!images.value) { photo.append(el('p', 'Choose a source image to preview it.')); return; }
    const img = el('img'), loading = el('p', 'Loading source image…');
    img.alt = p.title || 'Product source'; img.referrerPolicy = 'no-referrer'; img.hidden = true;
    const failed = () => { if (photo.contains(img)) photo.replaceChildren(el('p', 'Image unavailable. Open the source page or choose another image.')); };
    const timeout = setTimeout(failed, 12000);
    img.onload = () => { clearTimeout(timeout); if (photo.contains(img)) { loading.remove(); img.hidden = false; } };
    img.onerror = () => { clearTimeout(timeout); failed(); };
    photo.append(loading, img); img.src = images.value;
  };
  images.onchange = () => { paint(); const c = $('#image-confirm'); if (c) c.checked = false; }; paint();
  const source = el('a', 'Open retailer product page'); source.href = safeURL(record.url) || '#'; source.target = '_blank'; source.rel = 'noopener noreferrer'; form.append(source);
  form.append(input('Product name', 'review-title', p.title || ''), input('Retailer', 'review-retailer', host(record.url)));
  const categoryLabel = el('label', 'Reviewed category'), category = el('select'); category.id = 'review-category'; category.required = true;
  const empty = el('option', 'Choose a category'); empty.value = ''; category.append(empty);
  overview.categories.forEach(c => { const o = el('option', c[0].toUpperCase() + c.slice(1)); o.value = c; category.append(o); }); categoryLabel.append(category); form.append(categoryLabel);
  form.append(checkbox('I checked the product destination and details.', 'source-confirm'), checkbox('I reviewed and approved use of the selected image.', 'image-confirm'));
  form.append(el('p', 'Approval updates the local review catalog only. It does not publish to Firestore.', 'muted'));
  const actions = el('div', null, 'actions'), approve = el('button', 'Approve locally', 'primary'), remove = el('button', 'Remove from catalog'); approve.type = 'submit'; remove.type = 'button'; remove.disabled = record.state === 'removed'; actions.append(approve, remove); form.append(actions);
  form.onsubmit = e => { e.preventDefault(); run(async () => {
    if (!images.value) { notice('Choose and inspect an image before approving.'); images.focus(); return; }
    approve.disabled = remove.disabled = true;
    try { await api(`candidates/${record.id}/approve`, {revision: record.revision, title: $('#review-title').value, retailer: $('#review-retailer').value, category: category.value, imageURL: images.value, sourceVerified: $('#source-confirm').checked, imageUseApproved: $('#image-confirm').checked}); await refreshRecord(record.id); notice('Approved in the local catalog. Firestore was not changed.'); }
    finally { approve.disabled = false; remove.disabled = record.state === 'removed'; }
  }); };
  remove.onclick = () => { if (confirm('Remove this product from the local catalog? Firestore is not changed.')) run(async () => { remove.disabled = true; try { await api(`candidates/${record.id}/remove`, {revision: record.revision}); await refreshRecord(record.id); notice('Removed from the local catalog.'); } finally { remove.disabled = false; } }); };
  grid.append(left, form); root.append(grid);
  const evidence = el('details', null, 'evidence'); evidence.append(el('summary', 'Source evidence and offers'), el('pre', JSON.stringify({brand: p.brand, description: p.description, offers: p.offers, evidence: p.evidence}, null, 2))); root.append(evidence, el('h3', 'Review history'));
  const history = el('div', null, 'history'); if (!record.events.length) history.textContent = 'No operator decisions yet.';
  record.events.forEach(e => history.append(el('div', `${e.actor} · ${e.action} · ${new Date(e.created * 1000).toLocaleString()}`))); root.append(history);
}
async function refreshRecord(id) { await loadOverview(); await loadQueue(); await loadDetail(id); }
async function loadSubmissions() {
  const data = await api('submissions'); $('#submissions').replaceChildren();
  if (!data.items.length) $('#submissions').append(el('p', 'No submitted links yet.', 'muted'));
  data.items.forEach(s => { const n = el('div', null, 'submission'); n.append(el('strong', s.state.replaceAll('_', ' ')), el('p', s.url)); if (s.error) n.append(el('p', s.error, 'muted')); if (s.state === 'failed') { const b = el('button', 'Retry import'); b.onclick = () => run(async () => { b.disabled = true; try { await api(`submissions/${s.id}/retry`, {}); await loadSubmissions(); notice('Import queued for the acquisition worker.'); } finally { b.disabled = false; } }); n.append(b); } $('#submissions').append(n); });
}
$('#login-form').onsubmit = e => { e.preventDefault(); run(async () => { token = $('#token').value.trim(); await loadOverview(); $('#token').value = ''; $('#login').hidden = true; $('#workspace').hidden = false; $('#logout').hidden = false; notice(''); await loadQueue(); }); };
$('#logout').onclick = () => { lock(); notice('Studio locked.'); };
$('#refresh').onclick = () => run(async () => { await loadOverview(); await loadQueue(); await loadSubmissions(); if (selected) await loadDetail(selected.id); notice('Queue refreshed.'); });
$('#state').onchange = () => { offset = 0; run(loadQueue); };
$('#search').oninput = () => { clearTimeout(searchTimer); searchTimer = setTimeout(() => { offset = 0; run(loadQueue); }, 250); };
$('#previous').onclick = () => { offset = Math.max(0, offset - 24); run(loadQueue); };
$('#next').onclick = () => { if (nextOffset !== null) { offset = nextOffset; run(loadQueue); } };
for (const tab of ['queue', 'intake']) $('#' + tab + '-tab').onclick = () => { for (const name of ['queue', 'intake']) { $('#' + name).hidden = name !== tab; $('#' + name + '-tab').classList.toggle('active', name === tab); $('#' + name + '-tab').setAttribute('aria-pressed', String(name === tab)); } if (tab === 'intake') run(loadSubmissions); };
let pendingLink;
$('#submit-link').onsubmit = e => { e.preventDefault(); run(async () => { const url = $('#url').value.trim(); if (!pendingLink || pendingLink.url !== url) pendingLink = {url, clientRequestId: crypto.randomUUID()}; const b = $('#submit-link button'); b.disabled = true; try { await api('submissions', {...pendingLink, confirmSharedCatalog: $('#contribution').checked}); pendingLink = null; $('#submit-link').reset(); await loadSubmissions(); notice('Link queued. A configured acquisition worker processes it separately.'); } finally { b.disabled = false; } }); };
