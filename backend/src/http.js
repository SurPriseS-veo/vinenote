import { createServer } from 'node:http';
import { isIP } from 'node:net';
import { SESSION_TTL_MS, TOKEN_PATTERN } from './accounts.js';
import { createGemini } from './gemini.js';
import { RateLimiter } from './rate-limiter.js';
import { buildRoutes } from './routes.js';
import { createStaticHandler } from './static.js';
import { ApiError } from './validation.js';

export { RateLimiter };
export const SESSION_COOKIE = 'vinenote_session';
const EXTENSION_ORIGIN = /^chrome-extension:\/\/[a-p]{32}$/;
const WEB_ORIGIN = /^https?:\/\/(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\])(?::[0-9]{1,5})?$/;

// Corps borné : la taille annoncée est refusée d'emblée, la taille réelle pendant la lecture.
async function readBody(request, maximum) {
  if (request.headers['content-encoding'] && request.headers['content-encoding'] !== 'identity') throw new ApiError(415, 'Compression non acceptée.');
  if (Number(request.headers['content-length']) > maximum) throw new ApiError(413, 'Corps trop volumineux.');
  const chunks = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > maximum) throw new ApiError(413, 'Corps trop volumineux.');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

async function readJson(request) {
  if (!/^application\/json(?:\s*;|$)/i.test(request.headers['content-type'] || '')) throw new ApiError(415, 'Content-Type application/json requis.');
  const bytes = await readBody(request, 256 * 1024);
  // Décodage strict : un corps dans un autre encodage est refusé, pas enregistré avec des caractères abîmés.
  try { return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)); }
  catch { throw new ApiError(400, 'JSON invalide (UTF-8 attendu).'); }
}

// Fichier envoyé tel quel (photo) : un seul type accepté, taille bornée par la route.
function readFile(request, { type, maximum }) {
  // Type seul, sans ses paramètres (« application/json; charset=utf-8 »).
  if ((request.headers['content-type'] || '').split(';')[0].trim().toLowerCase() !== type) throw new ApiError(415, `Content-Type ${type} requis.`);
  return readBody(request, maximum);
}

// Derrière un proxy, le socket ne montre que l'adresse du proxy : sans l'en-tête,
// tous les clients partageraient un seul compteur. L'en-tête n'est lu que si
// le déploiement garantit que seul le proxy joint l'API (il l'écrase à chaque requête).
export function clientAddress(request, trustProxy = false) {
  const peer = request.socket.remoteAddress;
  if (!trustProxy) return peer;
  const forwarded = request.headers['x-forwarded-for'];
  const value = typeof forwarded === 'string' ? forwarded.split(',').at(-1).trim() : '';
  return isIP(value) ? value : peer;
}

function cookieValue(header, name) {
  for (const part of (header || '').split(';')) {
    const [key, ...value] = part.trim().split('=');
    if (key === name) return value.join('=');
  }
  return null;
}

/**
 * Serveur de l'instance. Chaque route (routes.js) déclare qui peut l'appeler :
 * `public`, `import` (jeton de l'extension), `agent` (jeton d'un agent MCP), `member` ou
 * `admin` (session de l'application).
 */
export function createApiServer({ store, accounts, photos, mcp, extension, gemini }, { allowedOrigins = [], rateLimit = 120, logger = console, trustProxy = false, webDir = null } = {}) {
  if (allowedOrigins.includes('*')) throw new Error('Origines CORS explicites requises.');
  const limiter = new RateLimiter(rateLimit);
  // Application web servie depuis la même origine que l'API ; sans dossier, le serveur n'offre que l'API.
  const serveStatic = webDir ? createStaticHandler(webDir) : null;
  const routes = buildRoutes({ store, accounts, photos, mcp, extension, gemini: gemini ?? createGemini({ logger }) });
  const server = createServer(async (request, response) => {
    response.setHeader('Content-Type', 'application/json; charset=utf-8');
    response.setHeader('Cache-Control', 'no-store');
    response.setHeader('X-Content-Type-Options', 'nosniff');
    const send = (status, value) => {
      response.writeHead(status);
      response.end(JSON.stringify(value));
    };
    try {
      const url = new URL(request.url, 'http://localhost');
      const origin = request.headers.origin;
      // Même hôte que l'API (la PWA), en HTTPS ou en HTTP pour une installation sur réseau local.
      const sameOrigin = Boolean(origin) && WEB_ORIGIN.test(origin)
        && [`https://${request.headers.host}`, `http://${request.headers.host}`].includes(origin);
      if (origin && !sameOrigin) {
        // Seul l'import accepte une autre origine : l'extension. Sans liste configurée, toute
        // extension passe, car c'est le jeton qui authentifie.
        const extension = url.pathname.startsWith('/v1/import/')
          && (allowedOrigins.length ? allowedOrigins.includes(origin) : EXTENSION_ORIGIN.test(origin));
        if (!extension) throw new ApiError(403, 'Origine non autorisée.');
      }
      if (origin) {
        response.setHeader('Access-Control-Allow-Origin', origin);
        response.setHeader('Vary', 'Origin');
      }
      const address = clientAddress(request, trustProxy);
      // Fichiers de l'application : hors du quota de l'API, une page en charge des dizaines d'un coup.
      const api = url.pathname.startsWith('/v1/') || url.pathname === '/mcp' || url.pathname === '/healthz';
      if (!api && serveStatic && ['GET', 'HEAD'].includes(request.method) && await serveStatic(request, response, url.pathname)) return;
      limiter.take(`ip:${address}`);
      if (url.pathname === '/healthz' && request.method === 'GET') return send(200, { ok: true });

      const matching = routes.filter(candidate => candidate.path.test(url.pathname));
      if (!matching.length) throw new ApiError(404, 'Route inconnue.');
      if (request.method === 'OPTIONS') {
        response.setHeader('Access-Control-Allow-Methods', [...new Set(matching.map(candidate => candidate.method)), 'OPTIONS'].join(', '));
        response.setHeader('Access-Control-Allow-Headers', 'Authorization, Content-Type');
        response.writeHead(204);
        return response.end();
      }
      const route = matching.find(candidate => candidate.method === request.method);
      if (!route) throw new ApiError(405, 'Méthode non autorisée.');

      // HTTPS n'est visible qu'à travers le proxy : le cookie n'est marqué Secure que s'il le déclare.
      const secure = trustProxy && request.headers['x-forwarded-proto'] === 'https';
      const context = {
        url, address, params: route.path.exec(url.pathname).slice(1),
        // Chaîne vide : efface le cookie.
        setSession: token => response.setHeader('Set-Cookie',
          `${SESSION_COOKIE}=${token}; HttpOnly; SameSite=Strict; Path=/; Max-Age=${token ? SESSION_TTL_MS / 1000 : 0}${secure ? '; Secure' : ''}`),
      };
      const bearer = /^Bearer (\S+)$/.exec(request.headers.authorization || '')?.[1];
      // Jeton d'accès : portée « import » pour l'extension, « read » au moins pour un agent MCP.
      const scope = { import: 'import', agent: 'read' }[route.access];
      if (scope) {
        if (!bearer || !TOKEN_PATTERN.test(bearer)) throw new ApiError(401, 'Jeton d’accès requis.');
        // Le jeton est vérifié avant de lire le corps : un inconnu ne fait rien analyser au serveur.
        context.token = accounts.verifyToken(bearer, scope);
        // Après le jeton seulement : un jeton faux ne consomme pas le quota d'un jeton valide.
        limiter.take(`token:${context.token.id}`);
      } else if (route.access !== 'public') {
        const cookie = bearer ? null : cookieValue(request.headers.cookie, SESSION_COOKIE);
        const session = accounts.resolveSession(bearer ?? cookie);
        if (!session) throw new ApiError(401, 'Connexion requise.');
        // Le navigateur joint le cookie de lui-même : une modification doit prouver qu'elle
        // vient de l'application, pas d'un autre site ouvert dans le même navigateur.
        if (cookie && request.method !== 'GET' && !sameOrigin) throw new ApiError(403, 'Origine de la requête absente.');
        if (route.access === 'admin' && session.user.role !== 'admin') throw new ApiError(403, 'Réservé à l’administrateur.');
        Object.assign(context, { user: session.user, sessionToken: bearer ?? cookie, cookieSession: Boolean(cookie) });
        if (cookie && session.renewed) context.setSession(cookie);
      }
      if (route.timeout) response.setTimeout(route.timeout);
      if (url.search && !route.query) throw new ApiError(400, 'Paramètres non autorisés.');
      if (route.body) context.body = await (route.body === true ? readJson(request) : readFile(request, route.body));
      // `raw` : la route écrit elle-même sa réponse (photo, archive ZIP, échange MCP).
      if (route.raw) {
        await route.handle({ ...context, request, response });
        if (!response.writableEnded) response.end();
        return;
      }
      send(200, await route.handle(context) ?? {});
    } catch (error) {
      const status = error instanceof ApiError ? error.status : 500;
      if (status === 429) response.setHeader('Retry-After', '60');
      // Codes seulement (Node, SQLite) : jamais le message, qui peut contenir des données.
      if (status === 500) logger.error('VineNote API: internal failure', { code: typeof error.code === 'string' ? error.code : 'internal', sqlite: error.errcode });
      if (!response.headersSent) send(status, { error: status === 500 ? 'Service indisponible, réessayez plus tard.' : error.message });
      else response.destroy(error);
    }
  });
  // Deux minutes pour recevoir une requête entière : une photo de 5 Mio sur une connexion mobile lente.
  server.requestTimeout = 120000;
  server.headersTimeout = 10000;
  server.timeout = 20000;
  server.maxRequestsPerSocket = 100;
  return server;
}
