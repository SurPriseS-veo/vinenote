document.addEventListener('DOMContentLoaded', async () => {
  const element = id => document.getElementById(id);
  const fields = ['serverUrl', 'token', 'minDelay', 'maxDelay'];
  const scanNames = {
    account_stats: 'Statistiques du compte',
    orders_full: 'Historique des commandes',
    orders_quick: 'Nouvelles commandes',
    pending_reviews: 'Avis à rédiger',
    completed_reviews_quick: 'Approbations récentes',
    completed_reviews: 'Approbation des avis',
    reviews: 'Approbation des avis',
  };
  const quickStepBoxes = [
    ['quickStepStats', 'account_stats'],
    ['quickStepOrders', 'orders_quick'],
    ['quickStepPending', 'pending_reviews'],
    ['quickStepCompletedQuick', 'completed_reviews_quick'],
  ];
  const fullStepBoxes = [
    ['fullStepStats', 'account_stats'],
    ['fullStepPending', 'pending_reviews'],
    ['fullStepCompleted', 'completed_reviews'],
    ['fullStepOrdersFull', 'orders_full'],
  ];

  let autoDetailsOpen = false;

  function showConfig(open) {
    element('configSection').style.display = open ? 'block' : 'none';
    element('toggleConfig').setAttribute('aria-expanded', String(open));
  }
  function showAutoDetails(open) {
    autoDetailsOpen = open;
    const display = open ? 'block' : 'none';
    element('quickDetailsBox').style.display = display;
    element('fullDetailsBox').style.display = display;
    element('autoExtraBox').style.display = display;
    element('btnToggleAutoDetails').setAttribute('aria-expanded', String(open));
    element('btnToggleAutoDetails').textContent = open ? 'Replier ▴' : 'Configurer les étapes ▾';
  }
  function showMessage(message, type = 'error') {
    element('statusMsg').textContent = message;
    element('statusMsg').className = `status-msg ${type}`;
    element('statusMsg').style.display = 'block';
  }
  async function send(request) {
    const response = await chrome.runtime.sendMessage(request);
    if (!response?.success) throw new Error(response?.error || 'Extension indisponible.');
    return response;
  }
  function formatClock(timestamp) {
    if (!timestamp || !Number.isFinite(timestamp)) return '';
    const d = new Date(timestamp);
    const now = new Date();
    const hh = String(d.getHours()).padStart(2, '0');
    const mm = String(d.getMinutes()).padStart(2, '0');
    const sameDay = d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
    if (sameDay) return `${hh}h${mm}`;
    const tomorrow = new Date(now);
    tomorrow.setDate(now.getDate() + 1);
    const isTomorrow = d.getFullYear() === tomorrow.getFullYear() && d.getMonth() === tomorrow.getMonth() && d.getDate() === tomorrow.getDate();
    if (isTomorrow) return `demain ${hh}h${mm}`;
    return `${String(d.getDate()).padStart(2, '0')}/${String(d.getMonth() + 1).padStart(2, '0')} ${hh}h${mm}`;
  }
  function formatCadenceLabel(enabled, hours, nextAt, suspended) {
    if (!enabled) return 'Désactivé';
    if (suspended) return 'Suspendu (reconnexion Amazon requise)';
    const unit = hours >= 24 && hours % 24 === 0
      ? (hours === 24 ? 'Toutes les 24 h' : hours === 168 ? 'Chaque semaine' : `Tous les ${hours / 24} j`)
      : `Toutes les ${hours} h`;
    const nextText = nextAt ? ` · Prochain ~${formatClock(nextAt)}` : '';
    return `${unit} (± aléa)${nextText}`;
  }
  function applyScheduleToInputs(schedule) {
    const s = VineShared.validateSchedule(schedule || VineShared.DEFAULT_SCHEDULE);
    element('quickEnabled').checked = s.quickEnabled;
    element('quickHours').value = String(s.quickHours);
    for (const [id, step] of quickStepBoxes) element(id).checked = s.quickSteps.includes(step);
    element('fullEnabled').checked = s.fullEnabled;
    element('fullHours').value = String(s.fullHours);
    for (const [id, step] of fullStepBoxes) element(id).checked = s.fullSteps.includes(step);
    element('openMode').value = s.openMode;
    element('closeOnFinish').checked = s.closeOnFinish;
    element('nightPause').checked = s.nightPause;
  }
  function readScheduleFromInputs() {
    const quickSteps = quickStepBoxes.filter(([id]) => Boolean(element(id).checked)).map(([, step]) => step);
    const fullSteps = fullStepBoxes.filter(([id]) => Boolean(element(id).checked)).map(([, step]) => step);
    return VineShared.validateSchedule({
      quickEnabled: Boolean(element('quickEnabled').checked),
      quickHours: Number(element('quickHours').value || 4),
      quickSteps,
      fullEnabled: Boolean(element('fullEnabled').checked),
      fullHours: Number(element('fullHours').value || 24),
      fullSteps,
      openMode: element('openMode').value || 'tab',
      closeOnFinish: Boolean(element('closeOnFinish').checked),
      nightPause: Boolean(element('nightPause').checked),
    });
  }
  function renderScheduleStatus(schedule, scheduleState = {}) {
    const s = VineShared.validateSchedule(schedule || VineShared.DEFAULT_SCHEDULE);
    const suspended = Boolean(scheduleState.suspendedForAuth);
    element('authAlertBox').style.display = suspended ? 'block' : 'none';
    element('quickStatusText').textContent = formatCadenceLabel(s.quickEnabled, s.quickHours, scheduleState.quickNextAt, suspended);
    element('fullStatusText').textContent = formatCadenceLabel(s.fullEnabled, s.fullHours, scheduleState.fullNextAt, suspended);
    const last = scheduleState.lastRun;
    if (last?.at) {
      const label = last.kind === 'full' ? 'Complet' : 'Rapide';
      element('lastAutoRunText').textContent = `Dernier : ${formatClock(last.at)} (${label} · ${last.ok ? 'OK' : 'pause'})`;
    } else {
      element('lastAutoRunText').textContent = 'Aucun scan auto récent';
    }
  }
  async function persistSchedule() {
    try {
      const next = readScheduleFromInputs();
      const { schedule, scheduleState } = await send({ action: 'save_schedule', schedule: next });
      applyScheduleToInputs(schedule);
      renderScheduleStatus(schedule, scheduleState);
    } catch (e) {
      showMessage(e.message);
      showAutoDetails(true);
    }
  }
  function formatScanHeading(state) {
    const base = scanNames[state.type] || 'Scan';
    if (Array.isArray(state.steps) && state.steps.length > 1 && state.status !== 'completed') {
      const prefix = state.routine === 'full' ? 'Scan complet' : state.routine === 'quick' ? 'Scan rapide' : 'Tournée';
      return `${prefix} (${(state.stepIndex || 0) + 1}/${state.steps.length}) · ${base}`;
    }
    if (Array.isArray(state.steps) && state.steps.length > 1 && state.status === 'completed') {
      return state.routine === 'full' ? 'Scan complet' : 'Tournée rapide';
    }
    return base;
  }
  async function refresh(syncInputs = false) {
    const context = await send({ action: 'get_context' });
    if (context.schedule) {
      if (syncInputs) applyScheduleToInputs(context.schedule);
      renderScheduleStatus(context.schedule, context.scheduleState || {});
    }
    const state = context.scanState;
    const active = ['running', 'paused', 'completed'].includes(state?.status);
    element('activeScanBox').style.display = active ? 'block' : 'none';
    if (!active) return;
    const name = formatScanHeading(state);
    element('activeScanLabel').textContent = `${name} — ${state.status === 'paused' ? 'en pause' : state.status === 'completed' ? 'terminé' : 'en cours'}`;
    const defaultReading = state.type === 'account_stats'
      ? 'Lecture des statistiques du compte…'
      : `Lecture de la page ${state.currentPage}${state.lastPage ? '/' + state.lastPage : ''}…`;
    element('activeScanDesc').textContent = state.error || state.summary || defaultReading;
    element('resumeScanBtn').style.display = state.status === 'completed' ? 'none' : 'inline-block';
    element('stopScanBtn').textContent = state.status === 'completed' ? 'Fermer' : 'Arrêter';
  }
  function badge(text) {
    element('foyerBadge').textContent = text;
  }
  // Interroge le serveur avec ce qui est enregistré, et dit où en est la connexion.
  async function verify() {
    try {
      const { household } = await send({ action: 'check_connection' });
      badge('Serveur configuré ✓');
      showMessage(`Connecté au foyer « ${household} ».`, 'success');
      showConfig(false);
    } catch (e) {
      badge('Connexion à vérifier');
      showMessage(`Enregistré, mais la vérification échoue. ${e.message}`);
      showConfig(true);
    }
  }
  // Signale une adresse en HTTP hors du poste : le jeton y circulerait en clair.
  function hint() {
    let exposed = false;
    try { exposed = VineShared.unencrypted(VineShared.serverOrigin(element('serverUrl').value)); }
    catch { /* Adresse encore incomplète : rien à signaler pendant la saisie, l'enregistrement la refusera. */ }
    element('serverHint').style.display = exposed ? 'block' : 'none';
  }

  element('serverUrl').oninput = hint;
  element('toggleConfig').onclick = () => {
    showConfig(element('configSection').style.display === 'none');
  };
  element('toggleHistoryScans').onclick = () => {
    const open = element('historyScansSection').style.display === 'none';
    element('historyScansSection').style.display = open ? 'block' : 'none';
    element('toggleHistoryScans').setAttribute('aria-expanded', String(open));
    element('toggleHistoryScans').textContent = open ? '🗂️ Scans complets d’historique ▴' : '🗂️ Scans complets d’historique ▾';
  };
  element('btnToggleAutoDetails').onclick = () => {
    showAutoDetails(!autoDetailsOpen);
  };

  for (const id of [
    'quickEnabled', 'quickHours', 'quickStepStats', 'quickStepOrders', 'quickStepPending', 'quickStepCompletedQuick',
    'fullEnabled', 'fullHours', 'fullStepStats', 'fullStepPending', 'fullStepCompleted', 'fullStepOrdersFull',
    'openMode', 'closeOnFinish', 'nightPause',
  ]) {
    element(id).onchange = persistSchedule;
  }

  element('btnResumeAutoAuth').onclick = async () => {
    try {
      const { schedule, scheduleState } = await send({ action: 'resume_auto_after_auth' });
      applyScheduleToInputs(schedule);
      renderScheduleStatus(schedule, scheduleState);
      showMessage('Programmation automatique réactivée.', 'success');
    } catch (e) { showMessage(e.message); }
  };

  element('btnRunRoutineQuick').onclick = async () => {
    try {
      const steps = quickStepBoxes.filter(([id]) => Boolean(element(id).checked)).map(([, step]) => step);
      await send({ action: 'start_routine', routine: 'quick', steps, minDelay: element('minDelay').value, maxDelay: element('maxDelay').value });
      window.close();
    } catch (e) { showMessage(e.message); }
  };

  element('saveBtn').onclick = async () => {
    try {
      const cfg = VineShared.validateConfig(Object.fromEntries(fields.map(key => [key, element(key).value])));
      // La demande d'autorisation du navigateur referme ce popup dès qu'elle s'affiche : ce qui
      // la suit ne s'exécute alors jamais ici. L'enregistrement part donc avant elle, dans le
      // même clic (le navigateur n'affiche sa demande que sur une action de l'utilisateur) ;
      // à sa réouverture, le popup vérifie la connexion et dit où elle en est.
      const saved = send({ action: 'save_configuration', configuration: cfg });
      const granted = chrome.permissions.request({ origins: [`${cfg.serverUrl}/*`] });
      granted.catch(() => { /* relevé par l'attente plus bas, si le popup est encore là */ });
      await saved;
      element('serverUrl').value = cfg.serverUrl;
      await granted;
      await verify();
    } catch (e) { showMessage(e.message); }
  };

  const singleScans = {
    btnAccountStatsScan: 'account_stats',
    btnOrdersFull: 'orders_full',
    btnOrdersQuick: 'orders_quick',
    btnPendingReviewsScan: 'pending_reviews',
    btnCompletedReviewsQuickScan: 'completed_reviews_quick',
    btnCompletedReviewsScan: 'completed_reviews',
  };
  for (const [id, scanType] of Object.entries(singleScans)) {
    element(id).onclick = async () => {
      try {
        await send({ action: 'start_scan', scanType, minDelay: element('minDelay').value, maxDelay: element('maxDelay').value });
        window.close();
      } catch (e) { showMessage(e.message); showConfig(true); }
    };
  }

  element('stopScanBtn').onclick = async () => {
    try { await send({ action: 'stop_scan' }); await refresh(false); } catch (e) { showMessage(e.message); }
  };
  element('resumeScanBtn').onclick = async () => {
    try { await send({ action: 'resume_scan' }); window.close(); } catch (e) { showMessage(e.message); }
  };

  try {
    applyScheduleToInputs(VineShared.DEFAULT_SCHEDULE);
    const { configuration: cfg, connectionChecked } = await send({ action: 'get_configuration' });
    for (const key of fields) if (cfg[key] !== undefined) element(key).value = cfg[key];
    const configured = Boolean(cfg.serverUrl && cfg.token);
    badge(configured ? 'Serveur configuré ✓' : 'Non configuré');
    hint();
    if (!configured) showConfig(true);
    // Un enregistrement dont la vérification n'a pas pu s'afficher (popup refermé par la
    // demande d'autorisation) : elle se fait à cette ouverture.
    else if (!connectionChecked) await verify();
    await refresh(true);
    setInterval(() => refresh(false).catch(e => showMessage(e.message)), 1500);
  } catch (e) { showMessage(e.message); }
});
