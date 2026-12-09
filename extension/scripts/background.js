/* Secrets and scan checkpoints stay in the trusted extension context. */
importScripts('shared.js');
const {
  validateConfig, amazonUrl, pageNumber, validateNextUrl,
  DEFAULT_SCHEDULE, validateSchedule, computeNextRunAt, deferOutOfNight,
} = VineShared;

const ALARM_QUICK = 'vinenote_auto_quick';
const ALARM_FULL = 'vinenote_auto_full';
const ALARM_WATCHDOG = 'vinenote_scan_watchdog';

const ready = (async () => {
  await chrome.storage.local.setAccessLevel({ accessLevel: 'TRUSTED_CONTEXTS' });
  // Rien n'est écrit dans la synchronisation du navigateur ; elle est fermée aux pages par précaution.
  await chrome.storage.sync.setAccessLevel({ accessLevel: 'TRUSTED_CONTEXTS' });
  await restoreSchedulerOnWake();
})();

// Serialization prevents two tabs or an old countdown from advancing a scan.
let queue = ready;
function enqueue(work) {
  const run = queue.then(work);
  queue = run.catch(() => undefined);
  return run;
}

chrome.runtime.onMessage.addListener((request, sender, sendResponse) => {
  enqueue(() => dispatch(request, sender)).then(
    result => sendResponse({ success: true, ...result }),
    error => sendResponse({ success: false, error: error.publicMessage || 'Opération impossible. Vérifiez la configuration et réessayez.' })
  );
  return true;
});

chrome.alarms?.onAlarm?.addListener(alarm => {
  if ([ALARM_QUICK, ALARM_FULL, ALARM_WATCHDOG].includes(alarm?.name)) {
    enqueue(() => handleAlarm(alarm.name));
  }
});

chrome.runtime.onStartup?.addListener(() => {
  enqueue(() => restoreSchedulerOnWake(true));
});

// Détecte une redirection d'Amazon hors de `/vine/*` (ex. `/ap/signin` ou CAPTCHA) sur l'onglet du scan.
chrome.tabs?.onUpdated?.addListener((tabId, changeInfo, tab) => {
  if (changeInfo?.status !== 'complete') return;
  enqueue(async () => {
    const { scanState } = await chrome.storage.local.get(['scanState']);
    if (scanState?.status !== 'running' || scanState.tabId !== tabId) return;
    if (tab?.url === 'about:blank' && Date.now() - (scanState.startedAt || 0) < 1500) return;
    if (!tab?.url || !amazonUrl(tab.url)) {
      await tripAuthBreaker(scanState);
    }
  });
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
function currentSchedule(stored) {
  try { return validateSchedule(stored || DEFAULT_SCHEDULE); }
  catch { return validateSchedule(DEFAULT_SCHEDULE); }
}
async function updateBadge(scanState, scheduleState) {
  if (!chrome.action?.setBadgeText) return;
  if (scheduleState?.suspendedForAuth) {
    await chrome.action.setBadgeBackgroundColor?.({ color: '#d97706' });
    await chrome.action.setBadgeText({ text: '!' });
    return;
  }
  if (scanState?.status === 'running' && Array.isArray(scanState.steps) && scanState.steps.length > 1) {
    await chrome.action.setBadgeBackgroundColor?.({ color: '#0284c7' });
    await chrome.action.setBadgeText({ text: `${(scanState.stepIndex || 0) + 1}/${scanState.steps.length}` });
    return;
  }
  await chrome.action.setBadgeText({ text: '' });
}

async function tripAuthBreaker(scanState) {
  const { schedule, scheduleState = {} } = await chrome.storage.local.get(['schedule', 'scheduleState']);
  const message = 'Amazon demande une reconnexion ou une vérification. Les scans automatiques sont suspendus jusqu’à votre reconnexion.';
  const nextScheduleState = {
    ...scheduleState,
    suspendedForAuth: true,
    quickNextAt: null,
    fullNextAt: null,
    lastRun: { at: Date.now(), kind: scanState?.routine || 'auto', auto: Boolean(scanState?.auto), ok: false, summary: 'Suspendu : reconnexion Amazon requise.' },
  };
  await chrome.alarms?.clear?.(ALARM_QUICK);
  await chrome.alarms?.clear?.(ALARM_FULL);
  await chrome.alarms?.clear?.(ALARM_WATCHDOG);
  const updates = { scheduleState: nextScheduleState };
  if (scanState?.status === 'running') {
    updates.scanState = { ...scanState, status: 'paused', authRequired: true, error: message };
  }
  if (schedule || scanState) await chrome.storage.local.set(updates);
  await updateBadge(updates.scanState || scanState, nextScheduleState);
}

async function syncAlarms(schedule, prevState = {}, resetTimers = false) {
  const nextState = { ...prevState };
  const now = Date.now();
  if (nextState.suspendedForAuth) {
    nextState.quickNextAt = null;
    nextState.fullNextAt = null;
    await chrome.alarms?.clear?.(ALARM_QUICK);
    await chrome.alarms?.clear?.(ALARM_FULL);
    return nextState;
  }
  if (schedule.quickEnabled) {
    if (resetTimers || !nextState.quickNextAt || nextState.quickNextAt <= now) {
      nextState.quickNextAt = computeNextRunAt(schedule.quickHours, now, schedule);
    }
    await chrome.alarms?.create?.(ALARM_QUICK, { when: nextState.quickNextAt });
  } else {
    nextState.quickNextAt = null;
    await chrome.alarms?.clear?.(ALARM_QUICK);
  }
  if (schedule.fullEnabled) {
    if (resetTimers || !nextState.fullNextAt || nextState.fullNextAt <= now) {
      nextState.fullNextAt = computeNextRunAt(schedule.fullHours, now, schedule);
    }
    await chrome.alarms?.create?.(ALARM_FULL, { when: nextState.fullNextAt });
  } else {
    nextState.fullNextAt = null;
    await chrome.alarms?.clear?.(ALARM_FULL);
  }
  return nextState;
}

async function restoreSchedulerOnWake(isBrowserStartup = false) {
  const stored = await chrome.storage.local.get(['schedule', 'scheduleState', 'scanState']);
  if (!stored.schedule && !stored.scheduleState) return;
  const schedule = currentSchedule(stored.schedule);
  const state = { ...(stored.scheduleState || {}) };
  await updateBadge(stored.scanState, state);
  if (state.suspendedForAuth || (!schedule.quickEnabled && !schedule.fullEnabled)) return;

  const now = Date.now();
  // Si une échéance est tombée pendant que le navigateur était fermé, on la rattrape après 45 à 90 s.
  const catchupDelay = () => now + Math.round((45 + Math.random() * 45) * 1000);
  if (schedule.fullEnabled && state.fullNextAt && state.fullNextAt <= now) {
    state.fullNextAt = schedule.nightPause ? deferOutOfNight(catchupDelay()) : catchupDelay();
    await chrome.alarms?.create?.(ALARM_FULL, { when: state.fullNextAt });
    if (schedule.quickEnabled) {
      state.quickNextAt = computeNextRunAt(schedule.quickHours, state.fullNextAt, schedule);
      await chrome.alarms?.create?.(ALARM_QUICK, { when: state.quickNextAt });
    }
    await chrome.storage.local.set({ scheduleState: state });
    return;
  }
  if (schedule.quickEnabled && state.quickNextAt && state.quickNextAt <= now) {
    state.quickNextAt = schedule.nightPause ? deferOutOfNight(catchupDelay()) : catchupDelay();
    await chrome.alarms?.create?.(ALARM_QUICK, { when: state.quickNextAt });
    if (schedule.fullEnabled && state.fullNextAt && state.fullNextAt > now) {
      await chrome.alarms?.create?.(ALARM_FULL, { when: state.fullNextAt });
    }
    await chrome.storage.local.set({ scheduleState: state });
    return;
  }
  if (isBrowserStartup || state.quickNextAt || state.fullNextAt) {
    const synced = await syncAlarms(schedule, state, false);
    await chrome.storage.local.set({ scheduleState: synced });
  }
}

async function handleAlarm(alarmName) {
  const { schedule: rawSchedule, scheduleState = {}, scanState } = await chrome.storage.local.get(['schedule', 'scheduleState', 'scanState']);
  if (alarmName === ALARM_WATCHDOG) {
    if (scanState?.status === 'running' && Date.now() - (scanState.lastActivityAt || scanState.startedAt || 0) > 90 * 1000) {
      await pauseScan(scanState, 'La page Amazon n’a pas répondu à temps. Vérifiez l’onglet ou reprenez le scan.');
    } else if (scanState?.status === 'running') {
      await chrome.alarms?.create?.(ALARM_WATCHDOG, { delayInMinutes: 1.5 });
    }
    return;
  }

  const schedule = currentSchedule(rawSchedule);
  if (scheduleState.suspendedForAuth) return;
  try { await config(); } catch { return; }

  const isFull = alarmName === ALARM_FULL;
  if ((isFull && !schedule.fullEnabled) || (!isFull && !schedule.quickEnabled)) return;

  const now = Date.now();
  // En cas de pause nocturne active au moment du réveil, reporte au matin.
  if (schedule.nightPause) {
    const deferred = deferOutOfNight(now);
    if (deferred > now) {
      const key = isFull ? 'fullNextAt' : 'quickNextAt';
      const nextState = { ...scheduleState, [key]: deferred };
      await chrome.alarms?.create?.(alarmName, { when: deferred });
      await chrome.storage.local.set({ scheduleState: nextState });
      return;
    }
  }

  // Un scan est déjà en cours : on décale cette alarme de 15 à 25 minutes sans interférer.
  if (scanState?.status === 'running') {
    const retryAt = now + Math.round((15 + Math.random() * 10) * 60 * 1000);
    const key = isFull ? 'fullNextAt' : 'quickNextAt';
    await chrome.alarms?.create?.(alarmName, { when: retryAt });
    await chrome.storage.local.set({ scheduleState: { ...scheduleState, [key]: retryAt } });
    return;
  }

  // Si le scan rapide tombe à moins de 20 min d'un scan complet prévu, le scan complet prend le relais.
  if (!isFull && schedule.fullEnabled && scheduleState.fullNextAt && scheduleState.fullNextAt - now <= 20 * 60 * 1000) {
    const nextQuick = computeNextRunAt(schedule.quickHours, scheduleState.fullNextAt, schedule);
    await chrome.alarms?.create?.(ALARM_QUICK, { when: nextQuick });
    await chrome.storage.local.set({ scheduleState: { ...scheduleState, quickNextAt: nextQuick } });
    return;
  }

  const nextState = { ...scheduleState };
  if (isFull) {
    nextState.fullNextAt = computeNextRunAt(schedule.fullHours, now, schedule);
    await chrome.alarms?.create?.(ALARM_FULL, { when: nextState.fullNextAt });
    if (schedule.quickEnabled) {
      nextState.quickNextAt = computeNextRunAt(schedule.quickHours, now, schedule);
      await chrome.alarms?.create?.(ALARM_QUICK, { when: nextState.quickNextAt });
    }
  } else {
    nextState.quickNextAt = computeNextRunAt(schedule.quickHours, now, schedule);
    await chrome.alarms?.create?.(ALARM_QUICK, { when: nextState.quickNextAt });
  }
  await chrome.storage.local.set({ scheduleState: nextState });

  const steps = isFull ? schedule.fullSteps : schedule.quickSteps;
  await launchSteps({
    steps,
    routine: isFull ? 'full' : 'quick',
    auto: true,
    openMode: schedule.openMode,
    closeOnFinish: schedule.closeOnFinish,
  });
}

async function closeCreatedTarget(scanState) {
  if (!scanState?.createdTab) return;
  try {
    if (scanState.createdWindowId && chrome.windows?.remove) {
      await chrome.windows.remove(scanState.createdWindowId);
    } else if (scanState.tabId && chrome.tabs?.remove) {
      await chrome.tabs.remove(scanState.tabId);
    }
  } catch { /* Déjà fermé par l'utilisateur. */ }
}

async function dispatch(request, sender) {
  await ready;
  const origin = identifySender(sender);
  const { scanState, schedule: rawSchedule, scheduleState = {} } = await chrome.storage.local.get(['scanState', 'schedule', 'scheduleState']);
  if (request.action === 'get_context') {
    let configured = false;
    try { await config(); configured = true; } catch { /* Optional before setup. */ }
    const base = {
      configured,
      scanState: origin === 'popup' || scanState?.tabId === sender.tab?.id ? publicScan(scanState) : null,
      busy: scanState?.status === 'running' && scanState.tabId !== sender.tab?.id,
    };
    if (origin === 'popup') {
      base.schedule = currentSchedule(rawSchedule);
      base.scheduleState = scheduleState;
    }
    return base;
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
    if (request.action === 'save_schedule') {
      let nextSchedule;
      try { nextSchedule = validateSchedule(request.schedule); } catch (e) { fail(e.message); }
      const previous = currentSchedule(rawSchedule);
      const resetQuick = nextSchedule.quickEnabled !== previous.quickEnabled || nextSchedule.quickHours !== previous.quickHours || nextSchedule.nightPause !== previous.nightPause;
      const resetFull = nextSchedule.fullEnabled !== previous.fullEnabled || nextSchedule.fullHours !== previous.fullHours || nextSchedule.nightPause !== previous.nightPause;
      let nextState = { ...scheduleState };
      if (resetQuick) nextState.quickNextAt = null;
      if (resetFull) nextState.fullNextAt = null;
      nextState = await syncAlarms(nextSchedule, nextState, false);
      await chrome.storage.local.set({ schedule: nextSchedule, scheduleState: nextState });
      await updateBadge(scanState, nextState);
      return { schedule: nextSchedule, scheduleState: nextState };
    }
    if (request.action === 'resume_auto_after_auth') {
      const schedule = currentSchedule(rawSchedule);
      const cleared = { ...scheduleState, suspendedForAuth: false };
      const nextState = await syncAlarms(schedule, cleared, true);
      const nextScan = scanState?.authRequired ? { status: 'idle' } : scanState;
      await chrome.storage.local.set({ scheduleState: nextState, ...(nextScan ? { scanState: nextScan } : {}) });
      await updateBadge(nextScan, nextState);
      return { schedule, scheduleState: nextState };
    }
    if (request.action === 'start_routine') {
      const schedule = currentSchedule(rawSchedule);
      const kind = request.routine === 'full' ? 'full' : 'quick';
      const steps = request.steps ? validateSchedule({ ...schedule, [`${kind}Enabled`]: true, [`${kind}Steps`]: request.steps })[`${kind}Steps`]
        : (kind === 'full' ? schedule.fullSteps : schedule.quickSteps);
      if (!steps.length) fail('Cochez au moins une étape pour lancer cette tournée.');
      return launchSteps({
        steps,
        routine: kind,
        auto: false,
        minDelay: request.minDelay,
        maxDelay: request.maxDelay,
        openMode: schedule.openMode,
        closeOnFinish: schedule.closeOnFinish,
      });
    }
    if (request.action === 'start_scan') return startScan(request);
    if (request.action === 'resume_scan') {
      if (!scanState?.id || !['paused', 'running'].includes(scanState.status)) fail('Aucun scan à reprendre.');
      await config();
      const tab = await chrome.tabs.create({ url: scanState.currentUrl, active: false });
      const resumed = { ...scanState, tabId: tab.id, createdTab: true, createdWindowId: null, status: 'running', authRequired: false, error: null, lastActivityAt: Date.now() };
      await chrome.storage.local.set({ scanState: resumed });
      await chrome.tabs.update(tab.id, { active: true });
      await chrome.alarms?.create?.(ALARM_WATCHDOG, { delayInMinutes: 1.5 });
      await updateBadge(resumed, scheduleState);
      return {};
    }
  }
  if (request.action === 'stop_scan') {
    if (origin !== 'popup' && (scanState?.tabId !== sender.tab.id || scanState?.id !== request.scanId)) fail('Scan expiré.');
    await chrome.alarms?.clear?.(ALARM_WATCHDOG);
    const idle = { status: 'idle' };
    await chrome.storage.local.set({ scanState: idle });
    await updateBadge(idle, scheduleState);
    return {};
  }
  if (origin !== 'amazon') fail('Action refusée.');
  if (request.action === 'auth_required') {
    await tripAuthBreaker(scanState?.tabId === sender.tab?.id ? scanState : null);
    return {};
  }
  if (request.action === 'close_scan_tab') {
    if (scanState?.id === request.scanId && scanState?.tabId === sender.tab?.id && scanState?.status === 'completed') {
      await closeCreatedTarget(scanState);
    }
    return {};
  }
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
  account_stats: { route: 'stats', path: '/vine/account', label: 'Compte' },
  orders_full: { route: 'orders', path: '/vine/orders?page=1', label: 'Historique commandes' },
  orders_quick: { route: 'orders', path: '/vine/orders?page=1', label: 'Nouvelles commandes' },
  completed_reviews: { route: 'reviews', path: '/vine/vine-reviews?page=1&review-type=completed', label: 'Approbation des avis' },
  completed_reviews_quick: { route: 'reviews', path: '/vine/vine-reviews?page=1&review-type=completed', label: 'Approbations récentes' },
  reviews: { route: 'reviews', path: '/vine/vine-reviews?page=1&review-type=completed', label: 'Approbation des avis' },
  pending_reviews: { route: 'pending', path: '/vine/vine-reviews?page=1&review-type=pending_review', label: 'Avis à rédiger' },
};
const plural = (count, word) => `${count} ${word}${count > 1 && !word.endsWith('s') ? 's' : ''}`;
function scanSummary(state, done) {
  if (state.type === 'account_stats') {
    const tierText = state.lastStatsTier ? ` (${state.lastStatsTier})` : '';
    return state.statsUpdated ? `Statistiques du compte mises à jour${tierText}.` : `Statistiques du compte vérifiées${tierText}.`;
  }
  const skipped = state.stepSkipped ? `, ${plural(state.stepSkipped, 'ligne')} sans article ignorée${state.stepSkipped > 1 ? 's' : ''}` : '';
  if (state.type === 'pending_reviews') {
    if (!done) return `Page ${state.currentPage}${state.lastPage ? '/' + state.lastPage : ''} lue : ${plural(state.pendingAsins.length, 'avis')} à rédiger relevés.`;
    return `${plural(state.pendingCount, 'avis')} à rédiger sur Amazon. ${plural(state.receivedCount, 'article')} passé${state.receivedCount > 1 ? 's' : ''} en « Reçu », ${state.reviewedCount} en « Avis rédigé ».`;
  }
  const what = state.type.startsWith('orders') ? 'commande' : 'avis';
  const synced = state.stepSynced ?? state.totalSynced;
  const changed = state.stepChanged ?? state.totalChanged;
  // Accord : « 3 commandes lues », « 3 avis lus ».
  const read = `${what === 'commande' ? 'lue' : 'lu'}${synced > 1 ? 's' : ''}`;
  const counts = `${plural(synced, what)} ${read}, ${plural(changed, 'article')} créé${changed > 1 ? 's' : ''} ou mis à jour${skipped}.`;
  return done ? `Terminé : ${counts}` : `Page ${state.currentPage}${state.lastPage ? '/' + state.lastPage : ''} : ${counts}`;
}
function compactStepSummary(state) {
  if (state.type === 'account_stats') return state.lastStatsTier ? `Compte ${state.lastStatsTier} OK` : 'Compte OK';
  if (state.type === 'pending_reviews') return `${state.pendingCount ?? 0} à rédiger (${state.receivedCount ?? 0} reçu, ${state.reviewedCount ?? 0} rédigé)`;
  const what = state.type.startsWith('orders') ? 'cmd' : 'avis';
  const changed = state.stepChanged ?? 0;
  return `${state.stepSynced ?? 0} ${what} (${changed ? '+' + changed + ' maj' : 'à jour'})`;
}
function assertScan(state, request, sender) {
  if (state?.status !== 'running' || state.id !== request.scanId || state.tabId !== sender.tab.id) fail('Scan arrêté ou expiré.');
}
async function startScan(request) {
  if (!Object.hasOwn(scanTypes, request.scanType)) fail('Type de scan inconnu.');
  return launchSteps({
    steps: [request.scanType],
    routine: null,
    auto: false,
    minDelay: request.minDelay,
    maxDelay: request.maxDelay,
    openMode: 'tab',
    closeOnFinish: false,
  });
}
async function launchSteps({ steps, routine, auto, minDelay, maxDelay, openMode = 'tab', closeOnFinish = false }) {
  let cfg = await config();
  if (minDelay !== undefined || maxDelay !== undefined) {
    try { cfg = validateConfig({ ...cfg, minDelay: minDelay ?? cfg.minDelay, maxDelay: maxDelay ?? cfg.maxDelay }); }
    catch (e) { fail(e.message); }
    await chrome.storage.local.set({ configuration: cfg });
  }
  const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
  const active = tabs?.[0];
  const source = active?.url && amazonUrl(active.url) ? new URL(active.url).origin : 'https://www.amazon.fr';
  const firstType = steps[0];
  const currentUrl = source + scanTypes[firstType].path;
  // En mode automatique, les pauses sont légèrement plus posées par défaut pour cohabiter avec une autre extension.
  const effectiveMin = auto ? Math.max(cfg.minDelay, 4.2) : cfg.minDelay;
  const effectiveMax = auto ? Math.max(cfg.maxDelay, effectiveMin + 3.5) : cfg.maxDelay;
  const now = Date.now();
  const scanState = {
    id: crypto.randomUUID(),
    type: firstType,
    steps,
    stepIndex: 0,
    stepSummaries: [],
    routine: routine || null,
    auto: Boolean(auto),
    closeOnFinish: Boolean(closeOnFinish),
    createdTab: true,
    createdWindowId: null,
    startedAt: now,
    lastActivityAt: now,
    status: 'running',
    currentPage: 1,
    currentUrl,
    totalSynced: 0,
    totalChanged: 0,
    totalSkipped: 0,
    stepSynced: 0,
    stepChanged: 0,
    stepSkipped: 0,
    scanAsins: [],
    pendingAsins: [],
    minDelaySec: effectiveMin,
    maxDelaySec: effectiveMax,
  };
  // Toujours ouvrir un onglet ou une fenêtre séparée : ne jamais détourner l'onglet existant d'une autre extension.
  if (openMode === 'window' && chrome.windows?.create) {
    const win = await chrome.windows.create({ url: currentUrl, focused: false, type: 'normal', width: 1120, height: 820 });
    scanState.tabId = win.tabs?.[0]?.id;
    scanState.createdWindowId = win.id ?? null;
    await chrome.storage.local.set({ scanState });
  } else {
    const tab = await chrome.tabs.create({ url: currentUrl, active: false });
    scanState.tabId = tab.id;
    await chrome.storage.local.set({ scanState });
    await chrome.tabs.update(tab.id, { active: true });
  }
  await chrome.alarms?.create?.(ALARM_WATCHDOG, { delayInMinutes: 1.5 });
  const { scheduleState } = await chrome.storage.local.get(['scheduleState']);
  await updateBadge(scanState, scheduleState);
  return {};
}
async function pauseScan(state, message) {
  await chrome.alarms?.clear?.(ALARM_WATCHDOG);
  const paused = { ...state, status: 'paused', error: message };
  const { scheduleState = {} } = await chrome.storage.local.get(['scheduleState']);
  const updates = { scanState: paused };
  if (state?.routine) {
    updates.scheduleState = {
      ...scheduleState,
      lastRun: { at: Date.now(), kind: state.routine, auto: Boolean(state.auto), ok: false, summary: message },
    };
  }
  await chrome.storage.local.set(updates);
  await updateBadge(paused, updates.scheduleState || scheduleState);
}
async function processScanPage(state, request, sender) {
  const current = new URL(sender.url);
  const route = scanTypes[state.type]?.route;
  if (!route) fail('Type de scan inconnu.');
  if (!matchesRoute(current, route) || current.origin !== new URL(state.currentUrl).origin) fail('Page inattendue : scan mis en pause.');
  const page = route === 'stats' ? 1 : pageNumber(current.href);
  const stepKey = `${state.stepIndex || 0}:${page}`;
  if (state.lastScannedKey === stepKey && state.lastResult) return state.lastResult;
  if (page !== state.currentPage || request.complete !== true) fail('Extraction incomplète : scan mis en pause.');

  state.lastActivityAt = Date.now();
  await chrome.alarms?.create?.(ALARM_WATCHDOG, { delayInMinutes: 1.5 });

  let nextUrl = null;
  if (route !== 'stats') {
    try { nextUrl = request.nextUrl ? validateNextUrl(current.href, request.nextUrl) : null; }
    catch { fail('Pagination incohérente : scan mis en pause.'); }
  }

  if (Number.isSafeInteger(request.lastPage) && request.lastPage >= page && request.lastPage <= 10000) state.lastPage = request.lastPage;
  if (Number.isSafeInteger(request.skipped) && request.skipped >= 0 && request.skipped <= 100) {
    state.totalSkipped += request.skipped;
    state.stepSkipped = (state.stepSkipped || 0) + request.skipped;
  }

  let result, proceed;
  if (route === 'stats') {
    if (!request.stats || typeof request.stats !== 'object' || !request.stats.tier) fail('Statistiques du compte invalides.');
    const done = await api('stats', { stats: request.stats });
    if (typeof done?.updated !== 'boolean') fail('Réponse du serveur invalide.');
    state.statsUpdated = done.updated;
    state.lastStatsTier = String(request.stats.tier).slice(0, 30);
    state.totalSynced += 1;
    if (done.updated) state.totalChanged += 1;
    result = done;
    proceed = false;
  } else if (route === 'pending') {
    const items = request.items;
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
      state.stepSynced = done.pendingCount; state.stepChanged = done.receivedCount + done.reviewedCount;
      state.totalSynced += done.pendingCount; state.totalChanged += done.receivedCount + done.reviewedCount;
    }
  } else {
    const items = request.items;
    const quickOrders = state.type === 'orders_quick';
    const quickReviews = state.type === 'completed_reviews_quick';
    const quick = quickOrders || quickReviews;
    // Une page déjà tentée a pu être importée sans que la réponse arrive : ses compteurs ne prouvent plus rien.
    const repeated = quick && state.attemptedPage === page;
    if (quick && !repeated) { state.attemptedPage = page; await chrome.storage.local.set({ scanState: state }); }
    const attempt = {};
    result = await syncItems(route, items, attempt);
    let reachedKnown = false;
    if (quickOrders) {
      // Scan rapide : un article que le serveur connaissait déjà, hors ceux envoyés par ce scan
      // (Amazon décale ses pages quand une commande arrive), marque la fin des nouveautés.
      const sent = new Set(state.scanAsins || []);
      const known = result.updatedCount + result.unchangedCount - (Array.isArray(items) ? items.filter(item => sent.has(item.asin)).length : 0);
      reachedKnown = !repeated && !attempt.retried && known > 0;
      state.scanAsins = [...new Set([...sent, ...items.map(item => item.asin)])];
    } else if (quickReviews) {
      // Approbations récentes : s'arrête dès qu'une page n'apporte aucun changement et ne contient plus d'avis en attente (plafond 5 pages).
      const hasAwaitingModeration = Array.isArray(items) && items.some(item => !item.isApproved && /attente/i.test(item.reviewStatusText || ''));
      const changed = result.insertedCount + result.updatedCount > 0;
      reachedKnown = page >= 5 || (!repeated && !attempt.retried && !changed && !hasAwaitingModeration);
    }
    proceed = Boolean(nextUrl) && !reachedKnown;
    state.stepSynced = (state.stepSynced || 0) + result.acceptedCount;
    state.stepChanged = (state.stepChanged || 0) + result.insertedCount + result.updatedCount;
    state.totalSynced += result.acceptedCount;
    state.totalChanged += result.insertedCount + result.updatedCount;
  }

  const steps = Array.isArray(state.steps) ? state.steps : [state.type];
  const currentIndex = state.stepIndex || 0;
  const hasNextStep = !proceed && currentIndex + 1 < steps.length;
  const stepDoneSummary = scanSummary(state, !proceed);

  let response;
  if (proceed) {
    const delayMs = Math.round((state.minDelaySec + Math.random() * (state.maxDelaySec - state.minDelaySec)) * 1000);
    response = { ...result, continue: true, nextStep: false, nextUrl, totalSynced: state.totalSynced, totalChanged: state.totalChanged, summary: stepDoneSummary, delayMs };
    state.summary = stepDoneSummary;
    state.lastScannedKey = stepKey; state.lastResult = response;
    state.currentUrl = nextUrl; state.currentPage = pageNumber(nextUrl);
    await chrome.storage.local.set({ scanState: state });
    return response;
  }

  if (hasNextStep) {
    const nextIndex = currentIndex + 1;
    const nextType = steps[nextIndex];
    const nextStepUrl = current.origin + scanTypes[nextType].path;
    const stepSummaries = [...(state.stepSummaries || []), compactStepSummary(state)];
    const transitionSummary = `${compactStepSummary(state)} → ${scanTypes[nextType].label}.`;
    // Respiration légèrement plus longue entre deux sections Amazon qu'entre deux pages.
    const interMin = state.minDelaySec + 1.2;
    const interMax = state.maxDelaySec + 2.5;
    const delayMs = Math.round((interMin + Math.random() * (interMax - interMin)) * 1000);
    response = { ...result, continue: true, nextStep: true, nextUrl: nextStepUrl, totalSynced: state.totalSynced, totalChanged: state.totalChanged, summary: transitionSummary, delayMs };
    state.lastScannedKey = stepKey; state.lastResult = response;
    state.stepSummaries = stepSummaries;
    state.stepIndex = nextIndex;
    state.type = nextType;
    state.currentPage = 1;
    state.currentUrl = nextStepUrl;
    state.lastPage = null;
    state.attemptedPage = null;
    state.stepSynced = 0;
    state.stepChanged = 0;
    state.stepSkipped = 0;
    state.scanAsins = [];
    state.pendingAsins = [];
    state.summary = transitionSummary;
    await chrome.storage.local.set({ scanState: state });
    const { scheduleState } = await chrome.storage.local.get(['scheduleState']);
    await updateBadge(state, scheduleState);
    return response;
  }

  // Fin complète du scan ou de la tournée.
  await chrome.alarms?.clear?.(ALARM_WATCHDOG);
  const allSummaries = [...(state.stepSummaries || []), compactStepSummary(state)];
  const finalSummary = steps.length > 1
    ? `Tournée terminée (${steps.length}/${steps.length}) : ${allSummaries.join(' · ')}.`
    : stepDoneSummary;
  const closeTab = Boolean(state.closeOnFinish && state.createdTab);
  const delayMs = Math.round((state.minDelaySec + Math.random() * (state.maxDelaySec - state.minDelaySec)) * 1000);
  response = { ...result, continue: false, nextStep: false, nextUrl: null, closeTab, totalSynced: state.totalSynced, totalChanged: state.totalChanged, summary: finalSummary, delayMs };
  state.summary = finalSummary;
  state.lastScannedKey = stepKey; state.lastResult = response;
  state.status = 'completed';
  delete state.knownAsins; state.scanAsins = []; state.pendingAsins = [];

  const { scheduleState = {} } = await chrome.storage.local.get(['scheduleState']);
  const updates = { scanState: state };
  if (state.routine) {
    updates.scheduleState = {
      ...scheduleState,
      lastRun: { at: Date.now(), kind: state.routine, auto: Boolean(state.auto), ok: true, summary: finalSummary },
    };
  }
  await chrome.storage.local.set(updates);
  await updateBadge(state, updates.scheduleState || scheduleState);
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
