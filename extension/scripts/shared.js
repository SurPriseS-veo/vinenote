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
  root.VineShared = { serverOrigin, unencrypted, validateConfig, amazonUrl, pageNumber, validateNextUrl };
  if (typeof module === 'object') module.exports = root.VineShared;
})(globalThis);
