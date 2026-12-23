import { Accounts } from './accounts.js';
import { databaseFile, photosDirectory, positiveInteger } from './config.js';
import { openDatabase } from './db.js';
import { ExtensionPackage } from './extension.js';
import { createGemini } from './gemini.js';
import { createApiServer } from './http.js';
import { createMcp } from './mcp.js';
import { Photos } from './photos.js';
import { Store } from './store.js';

const env = process.env;
// Facultatif : sans liste, toute extension est acceptée et seul le jeton d'accès authentifie.
const allowedOrigins = (env.ALLOWED_ORIGINS || '').split(',').map(value => value.trim()).filter(Boolean);
if (allowedOrigins.some(value => !/^chrome-extension:\/\/[a-p]{32}$/.test(value))) {
  throw new Error('ALLOWED_ORIGINS doit contenir des origines exactes chrome-extension://<identifiant>.');
}
const db = openDatabase(databaseFile(env));
const store = new Store(db, { dailyItemLimit: positiveInteger(env, 'IMPORT_DAILY_ITEM_LIMIT', 10000, 100000) });
const accounts = new Accounts(db);
const photos = new Photos(db, photosDirectory(env));
const mcp = createMcp({ store, photos });
const gemini = createGemini();
// À activer uniquement quand l'API n'est joignable que par un proxy qui écrase
// X-Forwarded-For et X-Forwarded-Proto : adresse réelle du client et cookie Secure en dépendent.
const trustProxy = env.TRUST_PROXY === 'true';
// Dossier de l'application web (flutter build web). L'image Docker le fournit ; vide, seule l'API répond.
const webDir = env.WEB_DIR || null;
// Dossier de l'extension du navigateur, que les paramètres proposent en téléchargement.
// L'image Docker le fournit ; vide, l'instance ne propose pas l'extension.
const extension = new ExtensionPackage(env.EXTENSION_DIR || null);
const server = createApiServer({ store, accounts, photos, mcp, extension, gemini }, {
  allowedOrigins, trustProxy, webDir, rateLimit: positiveInteger(env, 'RATE_LIMIT_PER_MINUTE', 120, 1000),
});
setInterval(() => accounts.purgeExpiredSessions(), 6 * 60 * 60 * 1000).unref();
// Fichiers restés sans photo en base après un arrêt brutal : retirés au démarrage, puis une fois par jour.
const sweep = () => photos.sweep().then(
  count => { if (count) console.info(`Photos : ${count} fichier(s) orphelin(s) supprimé(s).`); },
  error => console.error('Photos : balayage du dossier impossible.', error.code ?? 'internal'),
);
void sweep();
setInterval(sweep, 24 * 60 * 60 * 1000).unref();
server.listen(positiveInteger(env, 'PORT', 8080, 65535), '0.0.0.0', () => {
  console.info('VineNote API ready.');
  if (accounts.setupRequired()) {
    console.warn('Aucun compte : la première personne qui ouvre l’application crée le compte administrateur. Faites-le avant d’exposer cette instance sur Internet.');
  }
});
for (const signal of ['SIGTERM', 'SIGINT']) {
  process.on(signal, () => server.close(async () => {
    await mcp.close();
    db.close();
    process.exit(0);
  }));
}
