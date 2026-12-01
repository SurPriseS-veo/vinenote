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
  function badge(cfg) {
    element('foyerBadge').textContent = cfg.serverUrl && cfg.token ? 'Serveur configuré ✓' : 'Non configuré';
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
      // Demandé pendant le clic : le navigateur n'affiche sa fenêtre d'autorisation que sur une action de l'utilisateur.
      if (!await chrome.permissions.request({ origins: [`${cfg.serverUrl}/*`] })) {
        throw new Error('Autorisez l’accès à cette adresse : sans cela, l’extension ne peut pas y envoyer vos commandes.');
      }
      await send({ action: 'save_configuration', configuration: cfg });
      element('serverUrl').value = cfg.serverUrl;
      badge(cfg);
      let household;
      try { ({ household } = await send({ action: 'check_connection' })); }
      catch (e) { showMessage(`Enregistré, mais la vérification échoue. ${e.message}`); return; }
      showMessage(`Connecté au foyer « ${household} ».`, 'success');
      showConfig(false);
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
    const { configuration: cfg } = await send({ action: 'get_configuration' });
    for (const key of fields) if (cfg[key] !== undefined) element(key).value = cfg[key];
    badge(cfg);
    hint();
    if (!cfg.serverUrl || !cfg.token) showConfig(true);
    await refresh();
    setInterval(() => refresh().catch(e => showMessage(e.message)), 1500);
  } catch (e) { showMessage(e.message); }
});
