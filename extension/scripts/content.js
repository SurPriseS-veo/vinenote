/* Amazon content scripts only send extracted public page data, never a key. */
(() => {
  let busy = false, lastSignature = '', currentUrl = location.href, countdown = null;
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
  async function send(message) {
    let response;
    try { response = await chrome.runtime.sendMessage(message); }
    catch { throw new Error('Extension rechargée ou indisponible. Rechargez cette page.'); }
    if (!response?.success) throw new Error(response?.error || 'Synchronisation interrompue.');
    return response;
  }
  function isAmazonAuthOrChallenge(doc) {
    return Boolean(doc.querySelector(
      'form[name="signIn"], input#ap_password, input#ap_email, form[action*="/ap/signin"], input#captchacharacters, form[action*="/errors/validateCaptcha"]'
    ));
  }
  async function extract(kind, requirePagination = true) {
    let error;
    for (let attempt = 0; attempt < 4; attempt++) {
      if (isAmazonAuthOrChallenge(document)) {
        const authErr = new Error('Amazon demande une reconnexion.');
        authErr.authRequired = true;
        throw authErr;
      }
      try { return VineParsers.extractPage(document, kind, location.href, requirePagination); }
      catch (e) { error = e; if (attempt < 3) await wait(1000); }
    }
    throw error;
  }
  async function extractStats(strict = false) {
    for (let attempt = 0; attempt < 5; attempt++) {
      if (isAmazonAuthOrChallenge(document)) {
        const authErr = new Error('Amazon demande une reconnexion.');
        authErr.authRequired = true;
        throw authErr;
      }
      const stats = VineAccountParser.extractAccountStatsFromDOM(document);
      if (stats.tier) return stats;
      if (attempt < 4) await wait(900);
    }
    if (strict) throw new Error('Statistiques du compte Amazon Vine non reconnues. Rechargez la page.');
    return {};
  }
  async function init() {
    if (busy || countdown) return;
    busy = true;
    const pageUrl = location.href;
    let scan;
    try {
      const context = await send({ action: 'get_context' });
      if (!context.configured || context.busy) return;
      scan = context.scanState;
      if (isAmazonAuthOrChallenge(document)) {
        await send({ action: 'auth_required', scanId: scan?.id });
        showHUD('Reconnexion Amazon requise', 'Les scans automatiques sont suspendus tant que vous n’êtes pas reconnecté.');
        return;
      }
      if (scan?.status === 'paused') { showHUD('Scan en pause', scan.error || 'Reprenez depuis l’extension.'); return; }
      const url = new URL(location.href);
      const kind = /^\/vine\/(orders|vine-orders)\/?$/.test(url.pathname) ? 'orders' :
        url.pathname.includes('/vine/vine-reviews') && url.searchParams.get('review-type') === 'completed' ? 'reviews' :
          url.pathname.includes('/vine/vine-reviews') && url.searchParams.get('review-type') === 'pending_review' ? 'pending' :
            /^\/vine\/account\/?$/.test(url.pathname) ? 'stats' : null;
      if (!kind) {
        if (scan?.status === 'running') throw new Error('Page inattendue. Reprenez le scan depuis l’extension.');
        return;
      }
      // La liste « avis à rédiger » n'est lue que pendant un scan lancé depuis l'extension.
      if (kind === 'pending' && scan?.status !== 'running') return;
      if (scan?.status === 'running') {
        const heading = scanHeading(scan);
        const readingText = kind === 'stats'
          ? 'Lecture des statistiques du compte…'
          : `Lecture de la page ${VineShared.pageNumber(location.href)}${scan.lastPage ? '/' + scan.lastPage : ''}…`;
        showHUD(heading, readingText, scan.id);
        const pagePayload = kind === 'stats'
          ? { complete: true, stats: await extractStats(true) }
          : await extract(kind);
        if (location.href !== pageUrl) throw new Error('La page a changé pendant son analyse.');
        const result = await send({ action: 'process_scan_page', scanId: scan.id, ...pagePayload });
        if (result.continue) {
          scheduleNavigation(scan, result);
        } else {
          const closingNote = result.closeTab ? ' Fermeture de cet onglet…' : '';
          showHUD(heading + ' : terminé', result.summary + closingNote);
          if (result.closeTab) {
            setTimeout(() => { send({ action: 'close_scan_tab', scanId: scan.id }).catch(() => {}); }, 1400);
          }
        }
      } else {
        const payload = kind === 'stats' ? { stats: await extractStats(false) } : { items: (await extract(kind, false)).items };
        if (kind === 'stats' && !payload.stats.tier) return;
        if (payload.items?.length === 0) return;
        if (location.href !== pageUrl) throw new Error('La page a changé pendant son analyse.');
        const signature = JSON.stringify({ kind, ...payload });
        if (signature === lastSignature) return;
        const action = kind === 'orders' ? 'sync_orders' : kind === 'reviews' ? 'sync_completed_reviews_page' : 'sync_account_stats';
        const result = await send({ action, ...payload });
        lastSignature = signature;
        showHUD('Synchronisation réussie', kind === 'stats' ? (result.updated ? 'Statistiques du compte mises à jour.' : 'Statistiques déjà à jour.') :
          `${result.acceptedCount} articles vérifiés, ${result.insertedCount + result.updatedCount} créés ou modifiés.`);
      }
    } catch (error) {
      if (error?.authRequired) {
        try { await send({ action: 'auth_required', scanId: scan?.id }); } catch { /* Déjà suspendu. */ }
        showHUD('Reconnexion Amazon requise', 'Les scans automatiques sont suspendus tant que vous n’êtes pas reconnecté.');
        return;
      }
      if (scan?.status === 'running') {
        try { await send({ action: 'scan_error', scanId: scan.id }); }
        catch { /* The background may have already paused or stopped the scan. */ }
      }
      showHUD('Synchronisation interrompue', error.message + ' Réessayez depuis l’extension ou rechargez la page.');
    } finally {
      busy = false;
      if (location.href !== pageUrl) setTimeout(init, 800);
    }
  }
  function scanTitle(type) {
    return {
      account_stats: 'Statistiques du compte',
      orders_full: 'Historique des commandes',
      orders_quick: 'Nouvelles commandes',
      pending_reviews: 'Avis à rédiger',
      completed_reviews_quick: 'Approbations récentes',
      completed_reviews: 'Approbation des avis',
      reviews: 'Approbation des avis',
    }[type] || 'Scan en cours';
  }
  function scanHeading(scan) {
    const base = scanTitle(scan.type);
    if (Array.isArray(scan.steps) && scan.steps.length > 1) {
      const prefix = scan.routine === 'full' ? 'Scan complet' : scan.routine === 'quick' ? 'Scan rapide' : 'Tournée';
      return `${prefix} (${(scan.stepIndex || 0) + 1}/${scan.steps.length}) · ${base}`;
    }
    return base;
  }
  function scheduleNavigation(scan, result) {
    const scanId = scan.id;
    const end = Date.now() + result.delayMs;
    const nextLabel = result.nextStep ? 'Étape suivante' : 'Page suivante';
    countdown = setInterval(async () => {
      const remaining = end - Date.now();
      showHUD(scanHeading(scan), `${result.summary} ${nextLabel} dans ${Math.max(0, remaining / 1000).toFixed(1)} s.`, scanId);
      if (remaining > 0) return;
      clearInterval(countdown); countdown = null;
      try {
        const { scanState } = await send({ action: 'get_context' });
        if (scanState?.status === 'running' && scanState.id === scanId) location.href = result.nextUrl;
        else showHUD('Scan arrêté', 'La navigation automatique est arrêtée.');
      } catch (e) { showHUD('Scan interrompu', e.message); }
    }, 250);
  }
  function showHUD(title, subtitle, scanId) {
    let hud = document.getElementById('vinenote-hud');
    if (!hud) {
      hud = document.createElement('div'); hud.id = 'vinenote-hud';
      hud.style.cssText = 'position:fixed;top:20px;right:20px;z-index:9999999;background:#0f172a;color:#f8fafc;padding:14px 18px;border-radius:14px;font:13px -apple-system,BlinkMacSystemFont,Segoe UI,sans-serif;box-shadow:0 12px 32px #0008;border:1.5px solid #10b981;min-width:280px;max-width:380px;';
      document.body.appendChild(hud);
    }
    const heading = document.createElement('strong'); heading.textContent = title;
    const detail = document.createElement('div'); detail.textContent = subtitle;
    detail.style.cssText = 'font-size:12px;color:#94a3b8;line-height:1.4;margin-top:8px;';
    const button = document.createElement('button'); button.textContent = scanId ? 'Arrêter' : 'Fermer';
    button.style.cssText = 'float:right;margin-left:10px;background:#ef444422;border:1px solid #ef4444;color:#f87171;border-radius:6px;cursor:pointer;';
    button.onclick = async () => {
      if (countdown) { clearInterval(countdown); countdown = null; }
      if (!scanId) { hud.remove(); return; }
      try { await send({ action: 'stop_scan', scanId }); showHUD('Scan arrêté', 'Vous pouvez relancer un scan depuis l’extension.'); }
      catch (e) { showHUD('Scan interrompu', e.message); }
    };
    hud.replaceChildren(button, heading, detail);
  }
  setTimeout(init, 800);
  setInterval(() => {
    if (location.href !== currentUrl) {
      currentUrl = location.href;
      if (countdown) { clearInterval(countdown); countdown = null; }
      lastSignature = '';
      setTimeout(init, 800);
    }
  }, 1000);
})();
