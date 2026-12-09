(function (root) {
  const amazonHosts = /^(?:www\.)?amazon\.(fr|com|de|es|it|co\.uk|ca)$/;
  function amazonUrl(value) {
    try { const u = new URL(value); return u.protocol === 'https:' && amazonHosts.test(u.hostname) && u.pathname.startsWith('/vine/'); }
    catch { return false; }
  }
  // Adresse de l'instance VineNote saisie par l'utilisateur → son origine (« https://vinenote.exemple.fr »).
  function serverOrigin(value) {
    const text = String(value || '').trim();
    let url;
    try { url = new URL(/^[a-z][a-z0-9+.-]*:\/\//i.test(text) ? text : `https://${text}`); }
    catch { throw new Error('Saisissez l’adresse de votre serveur VineNote, par exemple https://vinenote.exemple.fr.'); }
    if (!text || !['https:', 'http:'].includes(url.protocol) || url.username || url.password || url.search || url.hash || url.pathname !== '/') {
      throw new Error('Saisissez seulement l’adresse du serveur, sans chemin ni identifiants : https://vinenote.exemple.fr.');
    }
    return url.origin;
  }
  // En HTTP hors du poste, le jeton circule en clair : acceptable sur un réseau local, à signaler.
  function unencrypted(origin) {
    const url = new URL(origin);
    return url.protocol === 'http:' && !/^(localhost|127(?:\.\d{1,3}){3}|\[::1\])$/.test(url.hostname);
  }
  function validateConfig(value = {}) {
    const serverUrl = serverOrigin(value.serverUrl);
    const token = String(value.token || '').trim();
    if (!/^vnt_[a-f0-9]{64}$/.test(token)) throw new Error('Collez le jeton d’accès créé dans VineNote : il commence par vnt_.');
    const minDelay = Number(value.minDelay ?? 3.2), maxDelay = Number(value.maxDelay ?? 6.2);
    if (!Number.isFinite(minDelay) || !Number.isFinite(maxDelay) || minDelay < 1.5 || maxDelay > 25 || minDelay > maxDelay) throw new Error('Choisissez des pauses entre 1,5 et 25 secondes, avec le maximum supérieur au minimum.');
    return { serverUrl, token, minDelay, maxDelay };
  }
  function pageNumber(value) {
    const number = Number(new URL(value).searchParams.get('page') || 1);
    if (!Number.isSafeInteger(number) || number < 1 || number > 10000) throw new Error('Numéro de page invalide.');
    return number;
  }
  function validateNextUrl(current, next) {
    const source = new URL(current), url = new URL(next, source);
    if (!amazonUrl(url.href) || url.origin !== source.origin || url.pathname !== source.pathname ||
        url.searchParams.get('review-type') !== source.searchParams.get('review-type') || pageNumber(url.href) !== pageNumber(source.href) + 1) throw new Error('Pagination incohérente.');
    return url.href;
  }

  // Étapes ordonnées possibles dans une tournée (rapide ou complète).
  const ROUTINE_STEPS = ['account_stats', 'orders_quick', 'orders_full', 'pending_reviews', 'completed_reviews_quick', 'completed_reviews'];
  const DEFAULT_SCHEDULE = Object.freeze({
    quickEnabled: false,
    quickHours: 4,
    quickSteps: Object.freeze(['account_stats', 'orders_quick', 'pending_reviews']),
    fullEnabled: false,
    fullHours: 24,
    fullSteps: Object.freeze(['account_stats', 'pending_reviews', 'completed_reviews']),
    openMode: 'tab',
    closeOnFinish: true,
    nightPause: false,
  });

  function normalizeSteps(list, fallback) {
    const raw = Array.isArray(list) ? list : fallback;
    const unique = [];
    for (const step of raw) {
      if (!ROUTINE_STEPS.includes(step)) throw new Error('Étape de synchronisation inconnue.');
      if (!unique.includes(step)) unique.push(step);
    }
    // Évite de cumuler deux scans de commandes ou deux scans d'avis envoyés dans la même tournée.
    if (unique.includes('orders_full') && unique.includes('orders_quick')) unique.splice(unique.indexOf('orders_quick'), 1);
    if (unique.includes('completed_reviews') && unique.includes('completed_reviews_quick')) unique.splice(unique.indexOf('completed_reviews_quick'), 1);
    // Ordre canonique : compte → commandes → avis à rédiger → approbations.
    return ROUTINE_STEPS.filter(step => unique.includes(step));
  }

  function validateSchedule(value = {}) {
    const quickEnabled = Boolean(value.quickEnabled);
    const fullEnabled = Boolean(value.fullEnabled);
    const quickHours = Number(value.quickHours ?? DEFAULT_SCHEDULE.quickHours);
    const fullHours = Number(value.fullHours ?? DEFAULT_SCHEDULE.fullHours);
    if (!Number.isFinite(quickHours) || quickHours < 1 || quickHours > 72) {
      throw new Error('Choisissez un intervalle de scan rapide entre 1 et 72 heures.');
    }
    if (!Number.isFinite(fullHours) || fullHours < 6 || fullHours > 336) {
      throw new Error('Choisissez un intervalle de scan complet entre 6 et 336 heures (14 jours).');
    }
    const quickSteps = normalizeSteps(value.quickSteps, [...DEFAULT_SCHEDULE.quickSteps]);
    const fullSteps = normalizeSteps(value.fullSteps, [...DEFAULT_SCHEDULE.fullSteps]);
    if (quickEnabled && !quickSteps.length) throw new Error('Cochez au moins une étape pour le scan rapide automatique.');
    if (fullEnabled && !fullSteps.length) throw new Error('Cochez au moins une étape pour le scan complet automatique.');
    const openMode = value.openMode ?? DEFAULT_SCHEDULE.openMode;
    if (!['tab', 'window'].includes(openMode)) throw new Error('Mode d’ouverture invalide.');
    return {
      quickEnabled,
      quickHours,
      quickSteps,
      fullEnabled,
      fullHours,
      fullSteps,
      openMode,
      closeOnFinish: value.closeOnFinish === undefined ? DEFAULT_SCHEDULE.closeOnFinish : Boolean(value.closeOnFinish),
      nightPause: Boolean(value.nightPause),
    };
  }

  // Calcule la prochaine exécution avec un aléa de ±20 % pour ne jamais interroger Amazon à heure fixe.
  // Si `nightPause` est activé, toute échéance tombant entre 23h00 et 07h59 est reportée après 08h05 (+ aléa).
  function deferOutOfNight(timestamp, random = Math.random) {
    const date = new Date(timestamp);
    const hour = date.getHours();
    if (hour < 23 && hour >= 8) return timestamp;
    const morning = new Date(date);
    if (hour >= 23) morning.setDate(morning.getDate() + 1);
    morning.setHours(8, 0, 0, 0);
    const offsetMs = Math.round((5 + random() * 35) * 60 * 1000);
    return morning.getTime() + offsetMs;
  }

  function computeNextRunAt(hours, now = Date.now(), options = {}) {
    const random = options.random || Math.random;
    const jitter = options.jitterRatio ?? 0.2;
    const baseMs = hours * 3600 * 1000;
    const factor = 1 + (random() * 2 - 1) * jitter;
    const target = now + Math.max(60 * 1000, Math.round(baseMs * factor));
    return options.nightPause ? deferOutOfNight(target, random) : target;
  }

  root.VineShared = {
    serverOrigin, unencrypted, validateConfig, amazonUrl, pageNumber, validateNextUrl,
    ROUTINE_STEPS, DEFAULT_SCHEDULE, validateSchedule, computeNextRunAt, deferOutOfNight,
  };
  if (typeof module === 'object') module.exports = root.VineShared;
})(globalThis);
