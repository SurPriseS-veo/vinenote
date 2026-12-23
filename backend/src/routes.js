import { randomBytes } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { stat } from 'node:fs/promises';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { exportEntries } from './export.js';
import { MAX_PHOTO_BYTES } from './photos.js';
import { RateLimiter } from './rate-limiter.js';
import {
  ApiError, object, validAsin, validateAiReview, validateCleanupDays, validateDisposition, validateGeminiConfig,
  validateGenerateAiReview, validateHousehold, validateItemQuery, validateItems, validateLogin, validateNewUser,
  validatePasswordChange, validatePending, validateProfile, validateReview, validateSetup, validateStats,
  validateStatus, validateTokenRequest, validateUserUpdate,
} from './validation.js';
import { writeZip } from './zip.js';

const asin = suffix => new RegExp(`^/v1/items/([A-Z0-9]{10})${suffix}$`);
const numbered = resource => new RegExp(`^/v1/${resource}/([1-9][0-9]{0,9})$`);
const PHOTO = /^\/v1\/photos\/([a-f0-9]{32})$/;
const only = (url, name) => {
  if ([...url.searchParams.keys()].some(key => key !== name)) throw new ApiError(400, 'Paramètres non autorisés.');
  return url.searchParams.get(name);
};

/**
 * Table des routes. `access` : `public`, `import` (jeton de l'extension), `agent` (jeton
 * d'un agent MCP), `member` ou `admin` (session). `body` : `true` pour un corps JSON,
 * `{type, maximum}` pour des octets bruts, passé à `handle` ; `query` : la route valide
 * elle-même ses paramètres d'URL. `handle` renvoie l'objet de la réponse, sauf `raw` :
 * elle écrit alors elle-même dans `response`.
 */
export function buildRoutes({ store, accounts, photos, mcp, extension, gemini }) {
  // Une archive à la fois : l'export lit toutes les photos du disque.
  let exporting = false;
  // Un appel Gemini à la fois par article (évite les doubles générations sur double-clic).
  const generating = new Set();
  // Mots de passe : dix essais par quart d'heure, par adresse et par compte visé.
  const attempts = new RateLimiter(10, 15 * 60 * 1000);
  const guarded = async (keys, work) => {
    if (keys.some(key => attempts.blocked(key))) throw new ApiError(429, 'Trop de tentatives. Réessayez dans un quart d’heure.');
    try { return await work(); }
    catch (error) {
      // Seuls les mots de passe refusés comptent : se connecter souvent ne bloque personne.
      if (error instanceof ApiError && [401, 403].includes(error.status)) {
        for (const key of keys) { try { attempts.take(key); } catch { /* Limite atteinte : déjà comptée. */ } }
      }
      throw error;
    }
  };
  // Navigateur : cookie HttpOnly, le jeton ne passe jamais par le JavaScript de la page.
  // Application installée (`mode: token`) : elle reçoit le jeton et le garde elle-même.
  const openSession = (context, { user, token, expiresAt }, mode) => {
    if (mode === 'token') return { user, token, expiresAt };
    context.setSession(token);
    return { user };
  };
  const mine = user => (user.role === 'admin' ? {} : { userId: user.id });

  async function sendPhoto(id, download, response) {
    const photo = photos.find(id);
    let size;
    try { size = (await stat(photo.file)).size; }
    catch (error) {
      if (error.code !== 'ENOENT') throw error;
      throw new ApiError(404, 'Fichier de la photo introuvable sur le disque.');
    }
    response.setHeader('Content-Type', 'image/jpeg');
    response.setHeader('Content-Length', size);
    // Un identifiant ne désigne jamais un autre contenu : le navigateur peut garder la photo.
    response.setHeader('Cache-Control', 'private, max-age=31536000, immutable');
    response.setHeader('Content-Disposition', `${download ? 'attachment' : 'inline'}; filename="${photo.asin}-${photo.id.slice(0, 8)}.jpg"`);
    response.writeHead(200);
    await pipeline(createReadStream(photo.file), response);
  }

  async function sendExport(exportedBy, response) {
    if (exporting) throw new ApiError(429, 'Un export est déjà en cours. Réessayez dans un instant.');
    exporting = true;
    try {
      response.setHeader('Content-Type', 'application/zip');
      response.setHeader('Content-Disposition', `attachment; filename="vinenote-export-${new Date().toISOString().slice(0, 10)}.zip"`);
      response.setTimeout(15 * 60 * 1000);
      response.writeHead(200);
      await writeZip(response, exportEntries({ store, photos, exportedBy }));
    } finally { exporting = false; }
  }

  // Extension du navigateur embarquée par l'instance, dans sa propre version.
  async function extensionVersion() {
    const version = await extension?.version();
    if (!version) throw new ApiError(404, 'Cette instance ne fournit pas l’extension.');
    return version;
  }
  async function sendExtension(response) {
    const version = await extensionVersion();
    // Lue en entier avant le premier octet envoyé : un fichier illisible donne une erreur, pas une archive tronquée.
    const entries = [];
    for await (const entry of extension.entries()) entries.push(entry);
    response.setHeader('Content-Type', 'application/zip');
    response.setHeader('Content-Disposition', `attachment; filename="vinenote-extension-${version}.zip"`);
    response.writeHead(200);
    await writeZip(response, entries);
  }

  // Liens temporaires, gardés en mémoire : ils disparaissent au redémarrage du serveur.
  const tickets = new Map();
  function issue(user, target) {
    const now = Date.now();
    for (const [ticket, entry] of tickets) if (entry.expires <= now) tickets.delete(ticket);
    // Plafond par membre : personne ne peut épuiser les liens des autres.
    if ([...tickets.values()].filter(entry => entry.userId === user.id).length >= 30) {
      throw new ApiError(429, 'Trop de téléchargements demandés. Réessayez dans deux minutes.');
    }
    const ticket = randomBytes(32).toString('hex');
    tickets.set(ticket, { ...target, userId: user.id, expires: now + 2 * 60 * 1000 });
    return { path: `/v1/downloads/${ticket}`, expiresInSeconds: 120 };
  }

  return [
    // --- Extension du navigateur (jeton de portée import) ---
    // Vérification de l'adresse et du jeton saisis dans l'extension.
    { method: 'GET', path: /^\/v1\/import\/status$/, access: 'import', handle: () => ({ household: store.household().name }) },
    { method: 'GET', path: /^\/v1\/import\/asins$/, access: 'import', query: true, handle: ({ url }) => {
      const after = url.searchParams.get('after');
      if ([...url.searchParams.keys()].some(name => name !== 'after') || (after !== null && !validAsin(after))) throw new ApiError(400, 'Curseur invalide.');
      return store.asins(after);
    } },
    { method: 'POST', path: /^\/v1\/import\/(orders|reviews)$/, access: 'import', body: true,
      handle: ({ params: [kind], body }) => store.importItems(validateItems(body, kind), kind) },
    { method: 'POST', path: /^\/v1\/import\/pending$/, access: 'import', body: true,
      handle: ({ body }) => store.reconcilePending(validatePending(body)) },
    { method: 'POST', path: /^\/v1\/import\/stats$/, access: 'import', body: true,
      handle: ({ body }) => store.stats(validateStats(body)) },

    // --- Instance et connexion ---
    { method: 'GET', path: /^\/v1\/status$/, access: 'public', handle: () => ({ setupRequired: accounts.setupRequired() }) },
    // Ouvert tant qu'aucun compte n'existe : la première personne devient administrateur.
    { method: 'POST', path: /^\/v1\/setup$/, access: 'public', body: true, handle: async context => {
      const { householdName, ...admin } = validateSetup(context.body);
      await accounts.createFirstAdmin(admin);
      if (householdName) store.renameHousehold(householdName);
      return openSession(context, await accounts.login({ username: admin.username, password: admin.password }), 'cookie');
    } },
    { method: 'POST', path: /^\/v1\/auth\/login$/, access: 'public', body: true, handle: context => {
      const { mode, ...credentials } = validateLogin(context.body);
      return guarded([`ip:${context.address}`, `user:${credentials.username}`],
        async () => openSession(context, await accounts.login(credentials), mode));
    } },
    { method: 'POST', path: /^\/v1\/auth\/logout$/, access: 'member', handle: context => {
      accounts.logout(context.sessionToken);
      if (context.cookieSession) context.setSession('');
    } },

    // --- Mon compte ---
    { method: 'GET', path: /^\/v1\/me$/, access: 'member', handle: ({ user }) => ({ user, household: store.household() }) },
    { method: 'PATCH', path: /^\/v1\/me$/, access: 'member', body: true,
      handle: ({ user, body }) => ({ user: accounts.renameSelf(user.id, validateProfile(body).displayName) }) },
    { method: 'POST', path: /^\/v1\/me\/password$/, access: 'member', body: true, handle: ({ user, sessionToken, body }) => {
      const { currentPassword, newPassword } = validatePasswordChange(body, user.username);
      return guarded([`password:${user.id}`], () => accounts.changeOwnPassword(user.id, currentPassword, newPassword, sessionToken));
    } },

    // --- Membres du foyer (administrateur) ---
    { method: 'GET', path: /^\/v1\/users$/, access: 'admin', handle: () => ({ users: accounts.listUsers() }) },
    { method: 'POST', path: /^\/v1\/users$/, access: 'admin', body: true,
      handle: async ({ body }) => ({ user: await accounts.createUser(validateNewUser(body)) }) },
    { method: 'PATCH', path: numbered('users'), access: 'admin', body: true,
      handle: async ({ params: [id], body }) => ({ user: await accounts.updateUser(Number(id), validateUserUpdate(body)) }) },
    { method: 'DELETE', path: numbered('users'), access: 'admin', handle: ({ params: [id], user }) => {
      if (Number(id) === user.id) throw new ApiError(409, 'Un administrateur ne supprime pas son propre compte : demandez à un autre administrateur.');
      accounts.deleteUser(Number(id));
    } },

    // --- Jetons d'accès : chacun gère les siens, l'administrateur les voit tous ---
    { method: 'GET', path: /^\/v1\/tokens$/, access: 'member', handle: ({ user }) => ({ tokens: accounts.listTokens(mine(user)) }) },
    { method: 'POST', path: /^\/v1\/tokens$/, access: 'member', body: true,
      handle: ({ user, body }) => ({ token: accounts.createToken({ ...validateTokenRequest(body), userId: user.id }) }) },
    { method: 'DELETE', path: numbered('tokens'), access: 'member', handle: ({ params: [id], user }) => {
      if (!accounts.revokeToken(Number(id), mine(user))) throw new ApiError(404, 'Jeton introuvable.');
    } },

    // --- Foyer et articles ---
    { method: 'GET', path: /^\/v1\/household$/, access: 'member', handle: () => store.household() },
    { method: 'PATCH', path: /^\/v1\/household$/, access: 'admin', body: true,
      handle: ({ body }) => store.updateHousehold(validateHousehold(body)) },
    { method: 'GET', path: /^\/v1\/items$/, access: 'member', query: true,
      handle: ({ url }) => store.listItems(validateItemQuery(url.searchParams)) },
    // `updatedAt` : date de la dernière écriture d'un article. L'application relit ses listes quand elle change.
    { method: 'GET', path: /^\/v1\/items\/counts$/, access: 'member', handle: () => ({ ...store.countByStatus(), ...store.countAiReviews(), updatedAt: store.lastChange() }) },
    { method: 'GET', path: asin(''), access: 'member', handle: ({ params: [id] }) => {
      const item = store.getItem(id);
      if (!item) throw new ApiError(404, 'Article introuvable.');
      return item;
    } },
    { method: 'PATCH', path: asin('/review'), access: 'member', body: true,
      handle: ({ params: [id], body }) => store.updateReview(id, validateReview(body)) },
    { method: 'PATCH', path: asin('/ai-review'), access: 'member', body: true,
      handle: ({ params: [id], body }) => store.updateAiReview(id, validateAiReview(body)) },
    { method: 'POST', path: asin('/ai-review/generate'), access: 'member', body: true, timeout: 85_000,
      handle: async ({ params: [id], body }) => {
        if (!gemini) throw new ApiError(503, 'Génération Gemini indisponible sur ce serveur.');
        const { prompt } = validateGenerateAiReview(body);
        const { apiKey, model } = store.geminiSecretConfig();
        if (!apiKey) throw new ApiError(409, 'Aucune clé API Gemini configurée dans les paramètres.');
        if (generating.has(id)) throw new ApiError(429, 'Une génération est déjà en cours pour cet article.');
        if (prompt !== undefined) store.updateAiReview(id, { prompt });
        const item = store.getItem(id);
        if (!item) throw new ApiError(404, 'Article introuvable.');
        generating.add(id);
        try {
          const text = await gemini.generateReview({
            item, photos, householdPrompt: store.household().aiReviewPrompt, apiKey, model,
          });
          return store.updateReview(id, { aiReview: text });
        } finally {
          generating.delete(id);
        }
      } },
    // --- Configuration API Gemini (administrateur, facultative) ---
    { method: 'PATCH', path: /^\/v1\/ai-config$/, access: 'admin', body: true,
      handle: ({ body }) => {
        store.updateGeminiConfig(validateGeminiConfig(body));
        return store.household();
      } },
    { method: 'POST', path: /^\/v1\/ai-config\/test$/, access: 'admin', body: true, timeout: 85_000,
      handle: async ({ body }) => {
        if (!gemini) throw new ApiError(503, 'Génération Gemini indisponible sur ce serveur.');
        const overrides = validateGeminiConfig(body, { allowEmpty: true });
        const saved = store.geminiSecretConfig();
        const apiKey = overrides.apiKey !== undefined && overrides.apiKey !== '' ? overrides.apiKey : saved.apiKey;
        const model = overrides.model ?? saved.model;
        return gemini.testConnection({ apiKey, model });
      } },
    { method: 'POST', path: /^\/v1\/ai-config\/models$/, access: 'admin', body: true, timeout: 30_000,
      handle: async ({ body }) => {
        if (!gemini) throw new ApiError(503, 'Génération Gemini indisponible sur ce serveur.');
        const overrides = validateGeminiConfig(body, { allowEmpty: true });
        const saved = store.geminiSecretConfig();
        const apiKey = overrides.apiKey !== undefined && overrides.apiKey !== '' ? overrides.apiKey : saved.apiKey;
        return { models: await gemini.listModels({ apiKey }) };
      } },
    { method: 'PATCH', path: asin('/status'), access: 'member', body: true, handle: ({ params: [id], body }) => {
      object(body, ['status'], 'Corps');
      return store.updateStatus(id, validateStatus(body.status));
    } },
    { method: 'PATCH', path: asin('/disposition'), access: 'member', body: true,
      handle: ({ params: [id], body }) => store.updateDisposition(id, validateDisposition(body)) },

    // --- Photos : fichiers JPEG sur le disque de l'instance ---
    { method: 'POST', path: asin('/photos'), access: 'member', body: { type: 'image/jpeg', maximum: MAX_PHOTO_BYTES },
      handle: async ({ params: [id], body, user }) => {
        await photos.add(id, body, user.id);
        return store.getItem(id);
      } },
    { method: 'GET', path: /^\/v1\/photos\/usage$/, access: 'member', handle: () => photos.usage() },
    // Nettoyage : photos des articles validés depuis plus de `days` jours. GET montre ce que POST supprimerait.
    { method: 'GET', path: /^\/v1\/photos\/cleanup$/, access: 'admin', query: true,
      handle: ({ url }) => photos.cleanupPreview(validateCleanupDays(Number(only(url, 'days')))) },
    { method: 'POST', path: /^\/v1\/photos\/cleanup$/, access: 'admin', body: true, handle: ({ body }) => {
      object(body, ['days'], 'Corps');
      return photos.cleanup(validateCleanupDays(body.days));
    } },
    { method: 'GET', path: PHOTO, access: 'member', query: true, raw: true, handle: ({ params: [id], url, response }) => {
      const download = only(url, 'download');
      if (![null, '1'].includes(download)) throw new ApiError(400, 'Paramètres non autorisés.');
      return sendPhoto(id, Boolean(download), response);
    } },
    { method: 'DELETE', path: PHOTO, access: 'member', handle: async ({ params: [id] }) => store.getItem(await photos.remove(id)) },

    // --- Export : tout le foyer dans une archive ZIP écrite au fil de l'eau ---
    { method: 'GET', path: /^\/v1\/export$/, access: 'member', raw: true, handle: ({ user, response }) => sendExport(user.username, response) },

    // --- Extension du navigateur : l'instance la propose à ses membres, prête à charger ---
    { method: 'GET', path: /^\/v1\/extension$/, access: 'member', handle: async () => ({ version: await extensionVersion() }) },
    { method: 'GET', path: /^\/v1\/extension\/archive$/, access: 'member', raw: true, handle: ({ response }) => sendExtension(response) },

    // --- Liens de téléchargement temporaires, pour l'application installée ---
    // Le navigateur ou le gestionnaire de téléchargements du téléphone ne porte pas la session :
    // l'application demande un lien valable deux minutes, qui est à lui seul l'autorisation.
    { method: 'POST', path: /^\/v1\/photos\/([a-f0-9]{32})\/download$/, access: 'member', handle: ({ params: [id], user }) => {
      photos.find(id);
      return issue(user, { photoId: id });
    } },
    { method: 'POST', path: /^\/v1\/export\/download$/, access: 'member', handle: ({ user }) => issue(user, { exportedBy: user.username }) },
    { method: 'POST', path: /^\/v1\/extension\/download$/, access: 'member', handle: async ({ user }) => {
      await extensionVersion();
      return issue(user, { extension: true });
    } },
    { method: 'GET', path: /^\/v1\/downloads\/([a-f0-9]{64})$/, access: 'public', raw: true, handle: ({ params: [ticket], response }) => {
      const target = tickets.get(ticket);
      if (!target || target.expires <= Date.now()) throw new ApiError(410, 'Lien expiré. Relancez le téléchargement.');
      response.setHeader('Referrer-Policy', 'no-referrer');
      if (target.photoId) return sendPhoto(target.photoId, true, response);
      if (target.extension) return sendExtension(response);
      tickets.delete(ticket); // une archive du foyer par lien
      return sendExport(target.exportedBy, response);
    } },

    // --- Agents IA : serveur MCP (jeton de portée read ou write). GET et DELETE répondent 405. ---
    { method: 'POST', path: /^\/mcp$/, access: 'agent', body: { type: 'application/json', maximum: 256 * 1024 }, raw: true,
      handle: async ({ request, response, body, token }) => {
        if (!mcp) throw new ApiError(404, 'Route inconnue.');
        // L'appelant est déjà identifié : ni son jeton ni un cookie ne sont transmis au SDK.
        const { authorization, cookie, ...headers } = request.headers;
        const reply = await mcp.fetch(new Request(`http://${request.headers.host ?? 'localhost'}/mcp`, { method: 'POST', headers, body }), token);
        response.writeHead(reply.status, Object.fromEntries(reply.headers));
        if (reply.body) await pipeline(Readable.fromWeb(reply.body), response);
      } },
  ];
}
