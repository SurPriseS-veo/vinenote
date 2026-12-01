/* Secrets and scan checkpoints stay in the trusted extension context. */
importScripts('shared.js');
const { validateConfig, amazonUrl, pageNumber, validateNextUrl } = VineShared;
const ready = (async () => {
  await chrome.storage.local.setAccessLevel({ accessLevel: 'TRUSTED_CONTEXTS' });
  // Rien n'est écrit dans la synchronisation du navigateur ; elle est fermée aux pages par précaution.
  await chrome.storage.sync.setAccessLevel({ accessLevel: 'TRUSTED_CONTEXTS' });
})();
// Serialization prevents two tabs or an old countdown from advancing a scan.
let queue = ready;
chrome.runtime.onMessage.addListener((request, sender, sendResponse) => {
  const run = queue.then(() => dispatch(request, sender));
  queue = run.catch(() => undefined);
  run.then(result => sendResponse({ success: true, ...result }), error => {
    sendResponse({ success: false, error: error.publicMessage || 'Opération impossible. Vérifiez la configuration et réessayez.' });
  });
  return true;
});

function fail(message) { const error = new Error(message); error.publicMessage = message; throw error; }
function identifySender(sender) {
  if (sender.id !== chrome.runtime.id) fail('Origine refusée.');
  if (!sender.tab && sender.url === chrome.runtime.getURL('popup/popup.html')) return 'popup';
  if (sender.tab && (sender.frameId === 0 || sender.frameId === undefined) && amazonUrl(sender.url)) return 'amazon';
  fail('Origine refusée.');
}
async function config() {
  const { configuration = {} } = await chrome.storage.local.get(['configuration']);
  let cfg;
  try { cfg = validateConfig(configuration); } catch (e) { fail(e.message); }
  // Sans l'accord du navigateur pour cette adresse, aucune requête ne partirait vers le serveur.
  if (!await chrome.permissions.contains({ origins: [`${cfg.serverUrl}/*`] })) {
    fail('Le navigateur n’a pas encore autorisé l’accès à votre serveur. Ouvrez l’extension, cliquez sur « Enregistrer et vérifier », puis acceptez la demande.');
  }
  return cfg;
}
function publicScan(scanState) {
  if (!scanState) return null;
  const { knownAsins, scanAsins, pendingAsins, lastResult, ...state } = scanState;
  return state;
}
async function dispatch(request, sender) {
  await ready;
  const origin = identifySender(sender);
  const { scanState } = await chrome.storage.local.get(['scanState']);
  if (request.action === 'get_context') {
    let configured = false;
    try { await config(); configured = true; } catch { /* Optional before setup. */ }
    return { configured, scanState: origin === 'popup' || scanState?.tabId === sender.tab?.id ? publicScan(scanState) : null,
      busy: scanState?.status === 'running' && scanState.tabId !== sender.tab?.id };
  }
  if (origin === 'popup') {
    if (request.action === 'get_configuration') {
      const { configuration = {}, connectionChecked = false } = await chrome.storage.local.get(['configuration', 'connectionChecked']);
      return { configuration, connectionChecked };
    }
    // L'enregistrement précède l'accord du navigateur et la vérification : le popup, que la
    // demande d'autorisation referme, n'est plus là pour les attendre.
    if (request.action === 'save_configuration') {
      let configuration;
      try { configuration = validateConfig(request.configuration); } catch (e) { fail(e.message); }
      await chrome.storage.local.set({ configuration, connectionChecked: false, scanState: { status: 'idle' } });
      return {};
    }
    // Vérifie l'adresse et le jeton enregistrés, et nomme le foyer joint.
    if (request.action === 'check_connection') {
      const status = await api('status');
      if (typeof status?.household !== 'string') fail('Cette adresse ne répond pas comme un serveur VineNote.');
      await chrome.storage.local.set({ connectionChecked: true });
      return { household: status.household.slice(0, 120) };
    }
    if (request.action === 'start_scan') return startScan(request);
    if (request.action === 'resume_scan') {
      if (!scanState?.id || !['paused', 'running'].includes(scanState.status)) fail('Aucun scan à reprendre.');
      await config();
      const tab = await chrome.tabs.create({ url: scanState.currentUrl, active: false });
      await chrome.storage.local.set({ scanState: { ...scanState, tabId: tab.id, status: 'running', error: null } });
      await chrome.tabs.update(tab.id, { active: true });
      return {};
    }
  }
  if (request.action === 'stop_scan') {
    if (origin !== 'popup' && (scanState?.tabId !== sender.tab.id || scanState?.id !== request.scanId)) fail('Scan expiré.');
    await chrome.storage.local.set({ scanState: { status: 'idle' } });
    return {};
  }
  if (origin !== 'amazon') fail('Action refusée.');
  if (request.action === 'scan_error') {
    assertScan(scanState, request, sender);
    await pauseScan(scanState, 'Page non reconnue ou extraction incomplète. Rechargez la page puis reprenez le scan.');
    return {};
  }
  if (request.action === 'process_scan_page') {
    assertScan(scanState, request, sender);
    try { return await processScanPage(scanState, request, sender); }
    catch (e) { await pauseScan(scanState, e.publicMessage || 'Synchronisation échouée. Reprenez cette page depuis l’extension.'); throw e; }
  }
  if (['sync_orders', 'sync_completed_reviews_page', 'sync_account_stats'].includes(request.action)) {
    if (scanState?.status === 'running') fail('Un scan est en cours.');
    const url = new URL(sender.url);
    const route = request.action === 'sync_orders' ? 'orders' : request.action === 'sync_account_stats' ? 'stats' : 'reviews';
    if (!matchesRoute(url, route)) fail('Page incompatible avec cette synchronisation.');
    return route === 'stats' ? api('stats', { stats: request.stats }) : syncItems(route, request.items);
  }
  fail('Action inconnue.');
}
function matchesRoute(url, route) {
  if (route === 'orders') return /^\/vine\/(orders|vine-orders)\/?$/.test(url.pathname);
  if (route === 'stats') return /^\/vine\/account\/?$/.test(url.pathname);
  const reviewType = route === 'pending' ? 'pending_review' : 'completed';
  return /^\/vine\/vine-reviews\/?$/.test(url.pathname) && url.searchParams.get('review-type') === reviewType;
}
// Point de départ et page Amazon de chaque type de scan.
const scanTypes = {
  orders_full: { route: 'orders', path: '/vine/orders?page=1' },
  orders_quick: { route: 'orders', path: '/vine/orders?page=1' },
  completed_reviews: { route: 'reviews', path: '/vine/vine-reviews?page=1&review-type=completed' },
  reviews: { route: 'reviews', path: '/vine/vine-reviews?page=1&review-type=completed' },
  pending_reviews: { route: 'pending', path: '/vine/vine-reviews?page=1&review-type=pending_review' },
};
const plural = (count, word) => `${count} ${word}${count > 1 && !word.endsWith('s') ? 's' : ''}`;
function scanSummary(state, done) {
  const skipped = state.totalSkipped ? `, ${plural(state.totalSkipped, 'ligne')} sans article ignorée${state.totalSkipped > 1 ? 's' : ''}` : '';
  if (state.type === 'pending_reviews') {
    if (!done) return `Page ${state.currentPage}${state.lastPage ? '/' + state.lastPage : ''} lue : ${plural(state.pendingAsins.length, 'avis')} à rédiger relevés.`;
    return `${plural(state.pendingCount, 'avis')} à rédiger sur Amazon. ${plural(state.receivedCount, 'article')} passé${state.receivedCount > 1 ? 's' : ''} en « Reçu », ${state.reviewedCount} en « Avis rédigé ».`;
  }
  const what = state.type.startsWith('orders') ? 'commande' : 'avis';
  // Accord : « 3 commandes lues », « 3 avis lus ».
  const read = `${what === 'commande' ? 'lue' : 'lu'}${state.totalSynced > 1 ? 's' : ''}`;
  const counts = `${plural(state.totalSynced, what)} ${read}, ${plural(state.totalChanged, 'article')} créé${state.totalChanged > 1 ? 's' : ''} ou mis à jour${skipped}.`;
  return done ? `Terminé : ${counts}` : `Page ${state.currentPage}${state.lastPage ? '/' + state.lastPage : ''} : ${counts}`;
}
function assertScan(state, request, sender) {
  if (state?.status !== 'running' || state.id !== request.scanId || state.tabId !== sender.tab.id) fail('Scan arrêté ou expiré.');
}
async function startScan(request) {
  if (!Object.hasOwn(scanTypes, request.scanType)) fail('Type de scan inconnu.');
  let cfg = await config();
  try { cfg = validateConfig({ ...cfg, minDelay: request.minDelay ?? cfg.minDelay, maxDelay: request.maxDelay ?? cfg.maxDelay }); }
  catch (e) { fail(e.message); }
  await chrome.storage.local.set({ configuration: cfg });
  const [active] = await chrome.tabs.query({ active: true, currentWindow: true });
  const source = active?.url && amazonUrl(active.url) ? new URL(active.url).origin : 'https://www.amazon.fr';
  const currentUrl = source + scanTypes[request.scanType].path;
  const scanState = { id: crypto.randomUUID(), type: request.scanType, status: 'running', currentPage: 1,
    currentUrl, totalSynced: 0, totalChanged: 0, totalSkipped: 0, scanAsins: [], pendingAsins: [], minDelaySec: cfg.minDelay, maxDelaySec: cfg.maxDelay };
  const tab = await chrome.tabs.create({ url: currentUrl, active: false });
  scanState.tabId = tab.id;
  await chrome.storage.local.set({ scanState });
  await chrome.tabs.update(tab.id, { active: true });
  return {};
}
async function pauseScan(state, message) {
  await chrome.storage.local.set({ scanState: { ...state, status: 'paused', error: message } });
}
async function processScanPage(state, request, sender) {
  const current = new URL(sender.url);
  const route = scanTypes[state.type]?.route;
  if (!route) fail('Type de scan inconnu.');
  if (!matchesRoute(current, route) || current.origin !== new URL(state.currentUrl).origin) fail('Page inattendue : scan mis en pause.');
  const page = pageNumber(current.href);
  if (state.lastScannedPage === page && state.lastResult) return state.lastResult;
  if (page !== state.currentPage || request.complete !== true) fail('Extraction incomplète : scan mis en pause.');
  let nextUrl;
  try { nextUrl = request.nextUrl ? validateNextUrl(current.href, request.nextUrl) : null; }
  catch { fail('Pagination incohérente : scan mis en pause.'); }
  const items = request.items;
  if (Number.isSafeInteger(request.lastPage) && request.lastPage >= page && request.lastPage <= 10000) state.lastPage = request.lastPage;
  if (Number.isSafeInteger(request.skipped) && request.skipped >= 0 && request.skipped <= 100) state.totalSkipped += request.skipped;
  let result, proceed;
  if (route === 'pending') {
    // Rien n'est envoyé avant la dernière page : un scan interrompu ne modifie aucun article.
    if (!Array.isArray(items) || items.length > 100 || items.some(i => !i || !/^[A-Z0-9]{10}$/.test(i.asin))) fail('Articles extraits invalides.');
    state.pendingAsins = [...new Set([...state.pendingAsins, ...items.map(i => i.asin)])];
    if (state.pendingAsins.length > 5000) fail('Liste des avis à rédiger trop longue.');
    proceed = Boolean(nextUrl);
    result = {};
    if (!proceed) {
      const done = await api('pending', { asins: state.pendingAsins });
      if (!['pendingCount', 'receivedCount', 'reviewedCount'].every(key => Number.isSafeInteger(done[key]) && done[key] >= 0) || done.pendingCount !== state.pendingAsins.length) fail('Réponse du serveur invalide.');
      state.pendingCount = done.pendingCount; state.receivedCount = done.receivedCount; state.reviewedCount = done.reviewedCount;
      state.totalSynced = done.pendingCount; state.totalChanged = done.receivedCount + done.reviewedCount;
    }
  } else {
    const quick = state.type === 'orders_quick';
    // Une page déjà tentée a pu être importée sans que la réponse arrive : ses compteurs ne prouvent plus rien.
    const repeated = quick && state.attemptedPage === page;
    if (quick && !repeated) { state.attemptedPage = page; await chrome.storage.local.set({ scanState: state }); }
    const attempt = {};
    result = await syncItems(route, items, attempt);
    // Scan rapide : un article que le serveur connaissait déjà, hors ceux envoyés par ce scan
    // (Amazon décale ses pages quand une commande arrive), marque la fin des nouveautés.
    const sent = new Set(state.scanAsins || []);
    const known = result.updatedCount + result.unchangedCount - (Array.isArray(items) ? items.filter(item => sent.has(item.asin)).length : 0);
    const reachedKnown = quick && !repeated && !attempt.retried && known > 0;
    if (quick) state.scanAsins = [...new Set([...sent, ...items.map(item => item.asin)])];
    proceed = Boolean(nextUrl) && !reachedKnown;
    state.totalSynced += result.acceptedCount;
    state.totalChanged += result.insertedCount + result.updatedCount;
  }
  const summary = scanSummary(state, !proceed);
  const response = { ...result, continue: proceed, nextUrl: proceed ? nextUrl : null,
    totalSynced: state.totalSynced, totalChanged: state.totalChanged, summary,
    delayMs: Math.round((state.minDelaySec + Math.random() * (state.maxDelaySec - state.minDelaySec)) * 1000) };
  state.summary = summary;
  state.lastScannedPage = page; state.lastResult = response;
  if (proceed) { state.currentUrl = nextUrl; state.currentPage = pageNumber(nextUrl); }
  else { state.status = 'completed'; delete state.knownAsins; state.scanAsins = []; state.pendingAsins = []; }
  await chrome.storage.local.set({ scanState: state });
  return response;
}
async function syncItems(route, items, attempt) {
  if (!Array.isArray(items) || items.length > 100 || items.some(i => !i || !/^[A-Z0-9]{10}$/.test(i.asin))) fail('Articles extraits invalides.');
  if (!items.length) return { acceptedCount: 0, insertedCount: 0, updatedCount: 0, unchangedCount: 0 };
  const result = await api(route, { items }, attempt);
  if (!['acceptedCount', 'insertedCount', 'updatedCount', 'unchangedCount'].every(key => Number.isSafeInteger(result[key]) && result[key] >= 0) ||
      result.acceptedCount !== items.length || result.insertedCount + result.updatedCount + result.unchangedCount !== items.length) fail('Import incomplet : reprenez la page. Les articles déjà importés seront conservés.');
  return result;
}
async function api(route, body, info) {
  const cfg = await config();
  const url = `${cfg.serverUrl}/v1/import/${route}`;
  for (let attempt = 0; attempt < 3; attempt++) {
    let response;
    if (attempt && info) info.retried = true;
    try {
      response = await fetch(url, { method: body ? 'POST' : 'GET', redirect: 'error', cache: 'no-store', credentials: 'omit',
        headers: { Authorization: `Bearer ${cfg.token}`, ...(body ? { 'Content-Type': 'application/json' } : {}) },
        ...(body ? { body: JSON.stringify(body) } : {}), signal: AbortSignal.timeout(15000) });
    } catch { if (attempt === 2) fail('Serveur injoignable. Vérifiez son adresse dans les paramètres, puis reprenez.'); }
    if (response?.ok) {
      try { return await response.json(); } catch { fail('Réponse du serveur invalide.'); }
    }
    if (response && ![429, 500, 502, 503, 504].includes(response.status)) {
      if (response.status === 401) fail('Jeton refusé par le serveur. Créez-en un nouveau dans VineNote, puis collez-le dans les paramètres.');
      if (response.status === 403) fail('Le serveur refuse cet accès : il faut un jeton de portée « import ».');
      if (response.status === 409) fail('Importez d’abord les commandes, puis reprenez le scan des avis.');
      fail(`Import refusé par le serveur (HTTP ${response.status}). Vérifiez la configuration et les données de la page.`);
    }
    if (attempt === 2) fail(response?.status === 429 ? 'Limite du serveur atteinte. Reprenez le scan plus tard.' : 'Erreur du serveur. Reprenez la page plus tard.');
    await new Promise(resolve => setTimeout(resolve, 500 * 2 ** attempt));
  }
}
