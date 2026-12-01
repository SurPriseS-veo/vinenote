document.addEventListener('DOMContentLoaded', async () => {
  const element = id => document.getElementById(id);
  const fields = ['serverUrl', 'token', 'minDelay', 'maxDelay'];
  const scanNames = { orders_full: 'Historique des commandes', orders_quick: 'Nouvelles commandes', pending_reviews: 'Avis à rédiger',
    completed_reviews: 'Approbation des avis', reviews: 'Approbation des avis' };
  function showConfig(open) {
    element('configSection').style.display = open ? 'block' : 'none';
    element('toggleConfig').setAttribute('aria-expanded', String(open));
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
  async function refresh() {
    const { scanState: state } = await send({ action: 'get_context' });
    const active = ['running', 'paused', 'completed'].includes(state?.status);
    element('activeScanBox').style.display = active ? 'block' : 'none';
    if (!active) return;
    const name = scanNames[state.type] || 'Scan';
    element('activeScanLabel').textContent = `${name} — ${state.status === 'paused' ? 'en pause' : state.status === 'completed' ? 'terminé' : 'en cours'}`;
    element('activeScanDesc').textContent = state.error || state.summary || `Lecture de la page ${state.currentPage}${state.lastPage ? '/' + state.lastPage : ''}…`;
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
  for (const [id, scanType] of Object.entries({ btnOrdersFull: 'orders_full', btnOrdersQuick: 'orders_quick', btnPendingReviewsScan: 'pending_reviews', btnCompletedReviewsScan: 'completed_reviews' })) {
    element(id).onclick = async () => {
      try {
        await send({ action: 'start_scan', scanType, minDelay: element('minDelay').value, maxDelay: element('maxDelay').value });
        window.close();
      }
      catch (e) { showMessage(e.message); showConfig(true); }
    };
  }
  element('stopScanBtn').onclick = async () => {
    try { await send({ action: 'stop_scan' }); await refresh(); } catch (e) { showMessage(e.message); }
  };
  element('resumeScanBtn').onclick = async () => {
    try { await send({ action: 'resume_scan' }); window.close(); } catch (e) { showMessage(e.message); }
  };
  try {
    const { configuration: cfg, connectionChecked } = await send({ action: 'get_configuration' });
    for (const key of fields) if (cfg[key] !== undefined) element(key).value = cfg[key];
    const configured = Boolean(cfg.serverUrl && cfg.token);
    badge(configured ? 'Serveur configuré ✓' : 'Non configuré');
    hint();
    if (!configured) showConfig(true);
    // Un enregistrement dont la vérification n'a pas pu s'afficher (popup refermé par la
    // demande d'autorisation) : elle se fait à cette ouverture.
    else if (!connectionChecked) await verify();
    await refresh();
    setInterval(() => refresh().catch(e => showMessage(e.message)), 1500);
  } catch (e) { showMessage(e.message); }
});
