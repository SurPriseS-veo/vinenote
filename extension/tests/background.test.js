const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const extensionId = 'test-extension';
const token = 'vnt_' + 'a'.repeat(64);
const { validateConfig, unencrypted } = require('../scripts/shared.js');
const popup = { id: extensionId, url: `chrome-extension://${extensionId}/popup/popup.html` };
const amazon = page => ({ id: extensionId, frameId: 0, tab: { id: 10 }, url: `https://www.amazon.fr/vine/orders?page=${page}` });
// granted : le navigateur a-t-il accordé à l'extension l'accès à l'adresse du serveur ?
function worker(respond, initial = {}, granted = true) {
  const data = { configuration: { serverUrl: 'https://vinenote.example.invalid', token, minDelay: 2, maxDelay: 3 }, ...initial };
  const sync = {};
  const calls = [], restrictions = [], permissionChecks = [], badges = [], removedTabs = [], removedWindows = [];
  const alarms = new Map();
  let onMessage, onAlarm, onTabUpdated;
  const area = (values, name) => ({
    async get(keys) { return structuredClone(Object.fromEntries(keys.filter(key => key in values).map(key => [key, values[key]]))); },
    async set(valuesToSet) { Object.assign(values, structuredClone(valuesToSet)); },
    async remove(keys) { for (const key of keys) delete values[key]; },
    async setAccessLevel(level) { restrictions.push([name, level.accessLevel]); }
  });
  const context = vm.createContext({ URL, AbortSignal, console, crypto, setTimeout: callback => { callback(); return 1; },
    chrome: { storage: { local: area(data, 'local'), sync: area(sync, 'sync') },
      permissions: { contains: async request => { permissionChecks.push(structuredClone(request)); return granted; } },
      runtime: { id: extensionId, getURL: p => `chrome-extension://${extensionId}/${p}`, onMessage: { addListener(fn) { onMessage = fn; } }, onStartup: { addListener() {} } },
      alarms: {
        create: async (name, info) => { alarms.set(name, structuredClone(info)); },
        clear: async name => { alarms.delete(name); return true; },
        onAlarm: { addListener(fn) { onAlarm = fn; } },
      },
      action: {
        setBadgeText: async ({ text }) => { badges.push(text); },
        setBadgeBackgroundColor: async () => {},
      },
      windows: {
        create: async info => ({ id: 77, tabs: [{ id: 10, url: info.url }] }),
        remove: async id => { removedWindows.push(id); },
      },
      tabs: {
        query: async () => [{ id: 9, url: 'https://www.amazon.fr/vine/vine-items?queue=potluck' }],
        create: async () => ({ id: 10 }),
        update: async () => ({}),
        remove: async id => { removedTabs.push(id); },
        onUpdated: { addListener(fn) { onTabUpdated = fn; } },
      } },
    fetch: async (url, options) => { calls.push({ url, options }); const result = await respond(url, options, calls.length); return { ok: result.status < 300, status: result.status, json: async () => result.body }; }
  });
  context.importScripts = (...names) => { for (const name of names) vm.runInContext(fs.readFileSync(path.join(__dirname, '../scripts', name), 'utf8'), context); };
  vm.runInContext(fs.readFileSync(path.join(__dirname, '../scripts/background.js'), 'utf8'), context);
  return {
    data, calls, sync, restrictions, permissionChecks, alarms, badges, removedTabs, removedWindows,
    send: (request, sender = popup) => new Promise(resolve => onMessage(request, sender, resolve)),
    fireAlarm: async name => { onAlarm({ name }); await new Promise(resolve => setImmediate(resolve)); },
    updateTab: async (tabId, changeInfo, tab) => { onTabUpdated(tabId, changeInfo, tab); await new Promise(resolve => setImmediate(resolve)); },
  };
}
const unchanged = count => ({ status: 200, body: { acceptedCount: count, insertedCount: 0, updatedCount: 0, unchangedCount: count } });
const item = asin => ({ asin, title: 'Test', orderDate: '2026-09-24T12:00:00.000Z' });

test('secret remains in trusted local storage and never appears in content context', async () => {
  const w = worker(() => unchanged(1));
  const context = await w.send({ action: 'get_context' }, amazon(1));
  assert.equal(context.configured, true);
  assert.ok(!JSON.stringify(context).includes('vnt_'));
  assert.deepEqual(w.restrictions, [['local', 'TRUSTED_CONTEXTS'], ['sync', 'TRUSTED_CONTEXTS']]);
  assert.deepEqual(w.sync, {}, 'rien ne part dans la synchronisation du navigateur');
  assert.equal((await w.send({ action: 'get_configuration' }, amazon(1))).success, false);
  assert.equal((await w.send({ action: 'start_scan', scanType: 'orders_full' }, amazon(1))).success, false);
  assert.equal((await w.send({ action: 'sync_orders', items: [item('B000000001')] }, { ...amazon(1), url: 'https://evil.example/' })).success, false);
  assert.equal(w.calls.length, 0);
});
const counts = (inserted, existing) => ({ status: 200, body: { acceptedCount: inserted + existing, insertedCount: inserted, updatedCount: 0, unchangedCount: existing } });
const scanPage = (w, page, asins, next = page + 1) => w.send({ action: 'process_scan_page', scanId: w.data.scanState.id, complete: true,
  items: asins.map(item), nextUrl: next ? `?page=${next}` : null }, amazon(page));
test('quick scan never downloads the household ASIN list and stops on an article the server already had', async () => {
  const w = worker((url, options, call) => call === 1 ? counts(1, 0) : counts(0, 1));
  assert.equal((await w.send({ action: 'start_scan', scanType: 'orders_quick' })).success, true);
  assert.equal(w.calls.length, 0);
  let result = await scanPage(w, 1, ['B000000001']);
  assert.equal(result.continue, true); assert.equal(result.totalChanged, 1);
  result = await scanPage(w, 2, ['B000000099']);
  assert.equal(result.continue, false); assert.equal(result.totalSynced, 2);
  assert.ok(w.calls.every(call => call.url === 'https://vinenote.example.invalid/v1/import/orders'));
  assert.equal(w.data.scanState.status, 'completed'); assert.deepEqual(w.data.scanState.scanAsins, []);
  assert.equal(w.calls[0].options.headers.Authorization, 'Bearer ' + token);
  assert.ok(!w.calls[0].options.body.includes('vnt_'));
  assert.equal(w.calls[0].options.credentials, 'omit');
  assert.equal(w.calls[0].options.redirect, 'error');
});
test('known items on page one stop a quick scan without an unnecessary second page', async () => {
  const w = worker(() => counts(2, 1));
  await w.send({ action: 'start_scan', scanType: 'orders_quick' });
  assert.equal((await scanPage(w, 1, ['B000000001', 'B000000002', 'B000000099'])).continue, false);
  assert.equal(w.calls.length, 1);
});
test('an article shifted onto the next Amazon page by a new order does not end a quick scan', async () => {
  const w = worker((url, options, call) => call === 1 ? counts(2, 0) : call === 2 ? counts(1, 1) : counts(0, 1));
  await w.send({ action: 'start_scan', scanType: 'orders_quick' });
  assert.equal((await scanPage(w, 1, ['B000000001', 'B000000002'])).continue, true);
  assert.equal((await scanPage(w, 2, ['B000000002', 'B000000003'])).continue, true);
  assert.equal((await scanPage(w, 3, ['B000000099'])).continue, false);
  assert.ok(!JSON.stringify(await w.send({ action: 'get_context' })).includes('B000000001'));
});
test('a quick scan page whose first answer was lost continues instead of trusting its counts', async () => {
  // La première réponse se perd : le serveur a tout importé, le nouvel essai ne voit que du « déjà connu ».
  const retried = worker((url, options, call) => call === 1 ? { status: 503, body: {} } : counts(0, 1));
  await retried.send({ action: 'start_scan', scanType: 'orders_quick' });
  assert.equal((await scanPage(retried, 1, ['B000000001'])).continue, true);
  assert.equal((await scanPage(retried, 2, ['B000000099'])).continue, false);
  const resumed = worker((url, options, call) => call <= 3 ? { status: 503, body: {} } : counts(0, 1));
  await resumed.send({ action: 'start_scan', scanType: 'orders_quick' });
  assert.equal((await scanPage(resumed, 1, ['B000000001'])).success, false);
  assert.equal(resumed.data.scanState.status, 'paused');
  assert.equal((await resumed.send({ action: 'resume_scan' })).success, true);
  assert.equal((await scanPage(resumed, 1, ['B000000001'])).continue, true);
  assert.equal((await scanPage(resumed, 2, ['B000000099'])).continue, false);
});
test('a full history scan ignores known articles and reads every page', async () => {
  const w = worker(() => counts(0, 1));
  await w.send({ action: 'start_scan', scanType: 'orders_full' });
  assert.equal((await scanPage(w, 1, ['B000000001'])).continue, true);
  assert.equal((await scanPage(w, 2, ['B000000002'], null)).continue, false);
});
test('an already acknowledged page is not imported twice after a content reload', async () => {
  const w = worker(() => unchanged(1));
  await w.send({ action: 'start_scan', scanType: 'orders_full' });
  const request = { action: 'process_scan_page', scanId: w.data.scanState.id, complete: true, items: [item('B000000001')], nextUrl: '?page=2' };
  const first = await w.send(request, amazon(1));
  const second = await w.send(request, amazon(1));
  assert.equal(first.totalSynced, second.totalSynced);
  assert.equal(w.calls.length, 1);
});
test('401 and partial acknowledgements fail and preserve a resumable page', async () => {
  for (const response of [{ status: 401, body: { error: 'private detail' } }, unchanged(0)]) {
    const w = worker(() => response);
    await w.send({ action: 'start_scan', scanType: 'orders_full' });
    const result = await w.send({ action: 'process_scan_page', scanId: w.data.scanState.id, complete: true, items: [item('B000000001')], nextUrl: '?page=2' }, amazon(1));
    assert.equal(result.success, false); assert.equal(w.data.scanState.status, 'paused');
    assert.equal(w.data.scanState.currentPage, 1); assert.equal(w.data.scanState.totalSynced, 0);
    assert.ok(!result.error.includes('private detail'));
    assert.equal((await w.send({ action: 'resume_scan' })).success, true);
    assert.equal(w.data.scanState.status, 'running');
  }
});
test('server retries are bounded and never become a false success', async () => {
  const w = worker(() => ({ status: 503, body: {} }));
  const result = await w.send({ action: 'sync_orders', items: [item('B000000001')] }, amazon(1));
  assert.equal(result.success, false); assert.equal(w.calls.length, 3);
});
test('stopping scan rejects stale tabs and no negative reconciliation route exists', async () => {
  const w = worker(() => unchanged(1));
  await w.send({ action: 'start_scan', scanType: 'orders_full' });
  const scanId = w.data.scanState.id;
  const request = { action: 'process_scan_page', scanId, complete: true, items: [item('B000000001')], nextUrl: '?page=2' };
  assert.equal((await w.send(request, { ...amazon(1), tab: { id: 11 } })).success, false);
  await w.send({ action: 'stop_scan' });
  assert.equal((await w.send(request, amazon(1))).success, false);
  assert.equal((await w.send({ action: 'finalize_reviews_validation', pendingAsins: [] }, amazon(1))).success, false);
  assert.equal(w.calls.length, 0);
});
test('pending review scan sends the full list only after its last page', async () => {
  const w = worker((url, options) => ({ status: 200, body: { pendingCount: JSON.parse(options.body).asins.length, receivedCount: 4, reviewedCount: 1 } }));
  const reviews = page => ({ ...amazon(page), url: `https://www.amazon.fr/vine/vine-reviews?page=${page}&review-type=pending_review` });
  assert.equal((await w.send({ action: 'start_scan', scanType: 'pending_reviews' })).success, true);
  assert.match(w.data.scanState.currentUrl, /review-type=pending_review/);
  const scanId = w.data.scanState.id;
  let result = await w.send({ action: 'process_scan_page', scanId, complete: true, items: [item('B000000001'), item('B000000002')], nextUrl: '?page=2&review-type=pending_review', lastPage: 2 }, reviews(1));
  assert.equal(result.continue, true); assert.equal(w.calls.length, 0);
  assert.match(result.summary, /Page 1\/2 lue : 2 avis à rédiger/);
  assert.equal((await w.send({ action: 'process_scan_page', scanId, complete: true, items: [item('B000000003')], nextUrl: null }, amazon(2))).success, false);
  w.data.scanState.status = 'running'; w.data.scanState.error = null;
  result = await w.send({ action: 'process_scan_page', scanId, complete: true, items: [item('B000000002'), item('B000000003')], nextUrl: null, lastPage: 2 }, reviews(2));
  assert.equal(result.continue, false); assert.equal(w.calls.length, 1);
  assert.equal(w.calls[0].url, 'https://vinenote.example.invalid/v1/import/pending');
  assert.deepEqual(JSON.parse(w.calls[0].options.body), { asins: ['B000000001', 'B000000002', 'B000000003'] });
  assert.equal(result.summary, '3 avis à rédiger sur Amazon. 4 articles passés en « Reçu », 1 en « Avis rédigé ».');
  assert.equal(w.data.scanState.status, 'completed'); assert.deepEqual(w.data.scanState.pendingAsins, []);
});
test('an interrupted pending review scan never reconciles', async () => {
  const w = worker(() => ({ status: 200, body: { pendingCount: 1, receivedCount: 0, reviewedCount: 0 } }));
  const reviews = page => ({ ...amazon(page), url: `https://www.amazon.fr/vine/vine-reviews?page=${page}&review-type=pending_review` });
  await w.send({ action: 'start_scan', scanType: 'pending_reviews' });
  const scanId = w.data.scanState.id;
  await w.send({ action: 'process_scan_page', scanId, complete: true, items: [item('B000000001')], nextUrl: '?page=2&review-type=pending_review' }, reviews(1));
  await w.send({ action: 'stop_scan' });
  assert.equal((await w.send({ action: 'process_scan_page', scanId, complete: true, items: [], nextUrl: null }, reviews(2))).success, false);
  assert.equal(w.calls.length, 0);
});
test('visible delay settings apply when starting a scan and invalid intervals are rejected', async () => {
  const w = worker(() => unchanged(1));
  assert.equal((await w.send({ action: 'start_scan', scanType: 'orders_full', minDelay: '4', maxDelay: '5' })).success, true);
  assert.equal(w.data.scanState.minDelaySec, 4);
  assert.equal(w.data.scanState.maxDelaySec, 5);
  assert.equal(w.data.configuration.minDelay, 4);
  assert.equal((await w.send({ action: 'start_scan', scanType: 'orders_full', minDelay: '9', maxDelay: '5' })).success, false);
});
test('server address: any self-hosted origin, never a path, credentials or another scheme', () => {
  const valid = { serverUrl: 'https://vinenote.exemple.fr', token };
  const origin = serverUrl => validateConfig({ ...valid, serverUrl }).serverUrl;
  assert.equal(origin(' https://vinenote.exemple.fr/ '), 'https://vinenote.exemple.fr');
  assert.equal(origin('vinenote.exemple.fr'), 'https://vinenote.exemple.fr');          // sans schéma : HTTPS
  assert.equal(origin('http://192.168.1.20:8080'), 'http://192.168.1.20:8080');     // réseau local
  assert.equal(origin('http://localhost:8080/'), 'http://localhost:8080');
  for (const bad of ['', '   ', 'https://vinenote.exemple.fr/v1', 'https://user:pass@vinenote.exemple.fr', 'https://vinenote.exemple.fr/?a=1', 'https://vinenote.exemple.fr/#x', 'ftp://vinenote.exemple.fr', 'chrome-extension://abc', 'https://']) {
    assert.throws(() => origin(bad), /adresse/, JSON.stringify(bad));
  }
  for (const bad of ['', 's'.repeat(64), 'vnt_' + 'A'.repeat(64), 'vnt_' + 'a'.repeat(63), 'vns_' + 'a'.repeat(64)]) {
    assert.throws(() => validateConfig({ ...valid, token: bad }), /jeton/, JSON.stringify(bad));
  }
  assert.deepEqual(validateConfig(valid), { serverUrl: 'https://vinenote.exemple.fr', token, minDelay: 3.2, maxDelay: 6.2 });
  // Jeton en clair sur le réseau : signalé, sauf vers le poste lui-même.
  assert.deepEqual(['http://192.168.1.20:8080', 'http://nas.local', 'http://localhost:8080', 'http://127.0.0.1:8080', 'https://vinenote.exemple.fr'].map(unencrypted), [true, true, false, false, false]);
});
test('settings without a server address and a token leave the extension unconfigured', async () => {
  const w = worker(() => unchanged(1), { configuration: { serverUrl: '', token: '', minDelay: 2, maxDelay: 3 } });
  assert.equal((await w.send({ action: 'get_context' })).configured, false);
  const result = await w.send({ action: 'start_scan', scanType: 'orders_quick' });
  assert.equal(result.success, false);
  assert.match(result.error, /adresse de votre serveur/);
  assert.equal(w.calls.length, 0);
});
test('connection check names the household, and explains a refusal without server details', async () => {
  const ok = worker(() => ({ status: 200, body: { household: 'Famille Martin' } }));
  assert.deepEqual({ ...await ok.send({ action: 'check_connection' }) }, { success: true, household: 'Famille Martin' });
  assert.equal(ok.calls[0].url, 'https://vinenote.example.invalid/v1/import/status');
  assert.equal(ok.calls[0].options.method, 'GET');
  assert.equal(ok.calls[0].options.headers.Authorization, 'Bearer ' + token);
  assert.equal((await ok.send({ action: 'check_connection' }, amazon(1))).success, false); // réservé au popup
  const expected = { 401: /Jeton refusé/, 403: /portée « import »/, 404: /HTTP 404/ };
  for (const [status, message] of Object.entries(expected)) {
    const result = await worker(() => ({ status: Number(status), body: { error: 'private detail' } })).send({ action: 'check_connection' });
    assert.equal(result.success, false);
    assert.match(result.error, message);
    assert.ok(!result.error.includes('private detail'));
  }
  const other = await worker(() => ({ status: 200, body: { ok: true } })).send({ action: 'check_connection' });
  assert.match(other.error, /ne répond pas comme un serveur VineNote/);
});
test('without the browser permission for the server address, nothing leaves and the message says what to do', async () => {
  const w = worker(() => unchanged(1), {}, false);
  assert.equal((await w.send({ action: 'get_context' })).configured, false);
  for (const request of [{ action: 'check_connection' }, { action: 'start_scan', scanType: 'orders_quick' }]) {
    const result = await w.send(request);
    assert.equal(result.success, false, request.action);
    assert.match(result.error, /n’a pas encore autorisé l’accès à votre serveur/);
  }
  assert.equal((await w.send({ action: 'sync_orders', items: [item('B000000001')] }, amazon(1))).success, false);
  assert.equal(w.calls.length, 0);
  assert.equal(w.data.scanState, undefined, 'aucun scan n’est ouvert');
  // L'accord est demandé au navigateur pour l'adresse enregistrée, port compris.
  assert.deepEqual(w.permissionChecks.at(-1), { origins: ['https://vinenote.example.invalid/*'] });
});
test('saving comes before any check, and only a successful check is remembered', async () => {
  const cfg = { serverUrl: 'http://192.168.1.20:8012', token, minDelay: 2, maxDelay: 3 };
  const w = worker((url, options, call) => (call === 1 ? { status: 401, body: {} } : { status: 200, body: { household: 'Famille Martin' } }), { configuration: {}, connectionChecked: true });
  assert.equal((await w.send({ action: 'save_configuration', configuration: cfg })).success, true);
  assert.equal(w.calls.length, 0, 'l’enregistrement n’attend ni le navigateur ni le serveur');
  assert.deepEqual([w.data.configuration, w.data.connectionChecked], [cfg, false]);
  assert.deepEqual({ ...await w.send({ action: 'get_configuration' }) }, { success: true, configuration: cfg, connectionChecked: false });
  assert.equal((await w.send({ action: 'check_connection' })).success, false); // jeton refusé
  assert.equal(w.data.connectionChecked, false);
  assert.equal((await w.send({ action: 'check_connection' })).household, 'Famille Martin');
  assert.equal(w.data.connectionChecked, true);
  assert.deepEqual(w.permissionChecks.at(-1), { origins: ['http://192.168.1.20:8012/*'] });
  assert.equal((await w.send({ action: 'save_configuration', configuration: { ...cfg, token: 'mauvais' } })).success, false);
  assert.deepEqual(w.data.configuration, cfg);
});

test('account_stats scan reads /vine/account and sends stats once', async () => {
  const w = worker(() => ({ status: 200, body: { updated: true } }));
  assert.equal((await w.send({ action: 'start_scan', scanType: 'account_stats' })).success, true);
  assert.equal(w.data.scanState.currentUrl, 'https://www.amazon.fr/vine/account');
  const accountSender = { id: extensionId, frameId: 0, tab: { id: 10 }, url: 'https://www.amazon.fr/vine/account' };
  const result = await w.send({ action: 'process_scan_page', scanId: w.data.scanState.id, complete: true, stats: { tier: 'Or', totalReviews: 110 } }, accountSender);
  assert.equal(result.continue, false);
  assert.match(result.summary, /Statistiques du compte mises à jour \(Or\)/);
  assert.equal(w.calls.length, 1);
  assert.equal(w.calls[0].url, 'https://vinenote.example.invalid/v1/import/stats');
});

test('completed_reviews_quick continues past awaiting moderation and stops on an unchanged settled page', async () => {
  const w = worker((url, options, call) => call === 1 ? counts(0, 1) : counts(0, 1));
  const completedSender = page => ({ id: extensionId, frameId: 0, tab: { id: 10 }, url: `https://www.amazon.fr/vine/vine-reviews?page=${page}&review-type=completed` });
  await w.send({ action: 'start_scan', scanType: 'completed_reviews_quick' });
  const scanId = w.data.scanState.id;
  // Page 1 : un avis est encore « En attente d'approbation », on continue sur la page 2.
  let res = await w.send({
    action: 'process_scan_page', scanId, complete: true, nextUrl: '?page=2&review-type=completed',
    items: [{ asin: 'B000000001', isApproved: false, reviewStatusText: "En attente d'approbation" }],
  }, completedSender(1));
  assert.equal(res.continue, true);
  // Page 2 : uniquement des avis déjà approuvés et inchangés côté serveur → arrêt immédiat.
  res = await w.send({
    action: 'process_scan_page', scanId, complete: true, nextUrl: '?page=3&review-type=completed',
    items: [{ asin: 'B000000002', isApproved: true, reviewStatusText: 'Approuvé' }],
  }, completedSender(2));
  assert.equal(res.continue, false);
});

test('multi-step automatic routine chains steps in one dedicated window/tab and closes it on finish', async () => {
  const w = worker(url => {
    if (url.endsWith('/stats')) return { status: 200, body: { updated: true } };
    if (url.endsWith('/orders')) return counts(1, 1);
    if (url.endsWith('/pending')) return { status: 200, body: { pendingCount: 1, receivedCount: 1, reviewedCount: 0 } };
    return unchanged(1);
  });
  const saveRes = await w.send({
    action: 'save_schedule',
    schedule: {
      quickEnabled: true, quickHours: 4, quickSteps: ['account_stats', 'orders_quick', 'pending_reviews'],
      fullEnabled: false, fullHours: 24, fullSteps: ['account_stats', 'completed_reviews'],
      openMode: 'window', closeOnFinish: true, nightPause: false,
    },
  });
  assert.equal(saveRes.success, true);
  assert.ok(w.alarms.has('vinenote_auto_quick'));

  await w.fireAlarm('vinenote_auto_quick');
  assert.equal(w.data.scanState.status, 'running');
  assert.equal(w.data.scanState.createdWindowId, 77);
  assert.deepEqual(w.data.scanState.steps, ['account_stats', 'orders_quick', 'pending_reviews']);
  const scanId = w.data.scanState.id;

  // Étape 1/3 : statistiques du compte
  let stepRes = await w.send({ action: 'process_scan_page', scanId, complete: true, stats: { tier: 'Or' } },
    { id: extensionId, frameId: 0, tab: { id: 10 }, url: 'https://www.amazon.fr/vine/account' });
  assert.equal(stepRes.continue, true);
  assert.equal(stepRes.nextStep, true);
  assert.equal(stepRes.nextUrl, 'https://www.amazon.fr/vine/orders?page=1');

  // Étape 2/3 : nouvelles commandes (page 1 contient 1 connu → fin de l'étape, passage à l'étape 3/3)
  stepRes = await w.send({ action: 'process_scan_page', scanId, complete: true, items: [item('B000000001'), item('B000000002')], nextUrl: '?page=2' }, amazon(1));
  assert.equal(stepRes.continue, true);
  assert.equal(stepRes.nextStep, true);
  assert.equal(stepRes.nextUrl, 'https://www.amazon.fr/vine/vine-reviews?page=1&review-type=pending_review');

  // Étape 3/3 : avis à rédiger
  stepRes = await w.send({ action: 'process_scan_page', scanId, complete: true, items: [{ asin: 'B000000001' }], nextUrl: null },
    { id: extensionId, frameId: 0, tab: { id: 10 }, url: 'https://www.amazon.fr/vine/vine-reviews?page=1&review-type=pending_review' });
  assert.equal(stepRes.continue, false);
  assert.equal(stepRes.closeTab, true);
  assert.match(stepRes.summary, /Tournée terminée \(3\/3\)/);
  assert.equal(w.data.scheduleState.lastRun.ok, true);

  await w.send({ action: 'close_scan_tab', scanId }, { id: extensionId, frameId: 0, tab: { id: 10 }, url: 'https://www.amazon.fr/vine/vine-reviews?page=1&review-type=pending_review' });
  assert.deepEqual(w.removedWindows, [77]);
});

test('quick alarm yields when full scan is imminent, and Amazon password redirect trips the circuit breaker', async () => {
  const w = worker(() => ({ status: 200, body: { updated: false } }));
  await w.send({
    action: 'save_schedule',
    schedule: {
      quickEnabled: true, quickHours: 4, quickSteps: ['account_stats'],
      fullEnabled: true, fullHours: 24, fullSteps: ['account_stats', 'orders_quick'],
      openMode: 'tab', closeOnFinish: true, nightPause: false,
    },
  });
  // Place l'échéance du scan complet dans 10 minutes : le scan rapide s'efface sans lancer de doublon.
  w.data.scheduleState.fullNextAt = Date.now() + 10 * 60 * 1000;
  await w.fireAlarm('vinenote_auto_quick');
  assert.equal(w.data.scanState, undefined);

  // Déclenche le scan complet, puis simule une redirection Amazon vers `/ap/signin`.
  await w.fireAlarm('vinenote_auto_full');
  assert.equal(w.data.scanState.status, 'running');
  await w.updateTab(10, { status: 'complete' }, { id: 10, url: 'https://www.amazon.fr/ap/signin' });

  assert.equal(w.data.scheduleState.suspendedForAuth, true);
  assert.equal(w.data.scanState.status, 'paused');
  assert.equal(w.data.scanState.authRequired, true);
  assert.equal(w.alarms.size, 0);
  assert.equal(w.badges.at(-1), '!');

  // Tant que suspendu, aucune alarme ne relance de navigation.
  await w.fireAlarm('vinenote_auto_quick');
  assert.equal(w.data.scanState.status, 'paused');

  // Après reconnexion de l'utilisateur, la réactivation rétablit les deux alarmes et efface le badge.
  const resumed = await w.send({ action: 'resume_auto_after_auth' });
  assert.equal(resumed.success, true);
  assert.equal(w.data.scheduleState.suspendedForAuth, false);
  assert.ok(w.alarms.has('vinenote_auto_quick') && w.alarms.has('vinenote_auto_full'));
  assert.equal(w.badges.at(-1), '');
});
