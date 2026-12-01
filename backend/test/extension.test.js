import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { posix } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Accounts } from '../src/accounts.js';
import { openDatabase } from '../src/db.js';
import { ExtensionPackage } from '../src/extension.js';
import { createApiServer } from '../src/http.js';
import { Store } from '../src/store.js';

// L'archive que l'instance propose est faite du vrai dossier de l'extension : tout ce que son
// manifeste et son popup chargent doit s'y trouver, et rien de ce qui sert à la développer.
test('the archive of the real extension holds every file it loads, and no development file', async () => {
  const extension = new ExtensionPackage(fileURLToPath(new URL('../../extension', import.meta.url)));
  const manifest = JSON.parse(readFileSync(new URL('../../extension/manifest.json', import.meta.url), 'utf8'));
  assert.equal(await extension.version(), manifest.version);
  const names = [];
  for await (const entry of extension.entries()) names.push(entry.name);
  const loaded = [manifest.action.default_popup, manifest.background.service_worker,
    ...manifest.content_scripts.flatMap(script => script.js), ...Object.values(manifest.icons), ...Object.values(manifest.action.default_icon)];
  const popup = readFileSync(new URL(`../../extension/${manifest.action.default_popup}`, import.meta.url), 'utf8');
  for (const [, source] of popup.matchAll(/<script src="([^"]+)"/g)) loaded.push(posix.join(posix.dirname(manifest.action.default_popup), source));
  // Le service worker charge ses scripts voisins par leur nom.
  const worker = readFileSync(new URL(`../../extension/${manifest.background.service_worker}`, import.meta.url), 'utf8');
  for (const [, source] of worker.matchAll(/importScripts\('([^']+)'\)/g)) loaded.push(posix.join(posix.dirname(manifest.background.service_worker), source));
  assert.ok(loaded.length >= 10, 'le manifeste et le popup désignent bien des fichiers');
  for (const file of new Set(loaded)) assert.ok(names.includes(file), `${file} manque dans l’archive`);
  assert.deepEqual(names.filter(name => !/^(?:manifest\.json|(?:icons|popup|scripts)\/[A-Za-z0-9._-]+\.(?:js|html|png))$/.test(name)), []);
});

// Le vrai service worker de l'extension (extension/scripts), exécuté hors du navigateur,
// parle au vrai serveur par HTTP : les deux côtés du contrat d'import sont testés ensemble.
const script = name => readFileSync(new URL(`../../extension/scripts/${name}`, import.meta.url), 'utf8');
const extensionId = 'a'.repeat(32);
function serviceWorker(configuration) {
  const data = { configuration };
  let onMessage;
  const area = values => ({
    async get(keys) { return structuredClone(Object.fromEntries(keys.filter(key => key in values).map(key => [key, values[key]]))); },
    async set(next) { Object.assign(values, structuredClone(next)); },
    async remove(keys) { for (const key of keys) delete values[key]; },
    async setAccessLevel() {},
  });
  const context = vm.createContext({
    URL, AbortSignal, console, crypto, setTimeout,
    // Comme le navigateur : chaque requête de l'extension porte son origine.
    fetch: (url, options) => fetch(url, { ...options, headers: { ...options.headers, Origin: `chrome-extension://${extensionId}` } }),
    chrome: {
      storage: { local: area(data), sync: area({}) },
      // L'utilisateur a accordé à l'extension l'accès à l'adresse de son serveur.
      permissions: { contains: async () => true },
      runtime: { id: extensionId, getURL: path => `chrome-extension://${extensionId}/${path}`, onMessage: { addListener(listener) { onMessage = listener; } } },
      tabs: { query: async () => [{ id: 9, url: 'https://www.amazon.fr/vine/orders' }], create: async () => ({ id: 10 }), update: async () => ({}) },
    },
  });
  context.importScripts = (...names) => { for (const name of names) vm.runInContext(script(name), context); };
  vm.runInContext(script('background.js'), context);
  const popup = { id: extensionId, url: `chrome-extension://${extensionId}/popup/popup.html` };
  // Copie dans ce contexte : les objets créés dans la machine virtuelle ont un autre prototype.
  const send = (request, sender = popup) => new Promise(resolve => onMessage(request, sender, resolve)).then(response => structuredClone(response));
  return { data, send };
}
const amazon = (path, page) => ({ id: extensionId, frameId: 0, tab: { id: 10 }, url: `https://www.amazon.fr/vine/${path}${path.includes('?') ? '&' : '?'}page=${page}` });
const order = (asin, title) => ({ asin, title, orderDate: '2026-10-12T09:00:00.000Z', price: '19,99 €', imageUrl: 'https://m.media-amazon.com/images/I/x.jpg' });

test('the extension and the server speak the same contract, from first connection to revocation', async t => {
  const db = openDatabase(':memory:');
  const store = new Store(db);
  const accounts = new Accounts(db, { scrypt: { N: 1024, r: 8, p: 1 } });
  const server = createApiServer({ store, accounts }, { logger: { error() {} } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  store.renameHousehold('Famille Martin');
  const token = accounts.createToken({ name: 'Extension', scope: 'import' });
  const worker = serviceWorker({ serverUrl: `http://127.0.0.1:${server.address().port}`, token: token.token, minDelay: 2, maxDelay: 3 });
  const page = (path, number, items, next) => worker.send({
    action: 'process_scan_page', scanId: worker.data.scanState.id, complete: true, items, nextUrl: next,
  }, amazon(path, number));

  assert.deepEqual(await worker.send({ action: 'check_connection' }), { success: true, household: 'Famille Martin' });

  // Historique complet des commandes, sur deux pages Amazon.
  assert.equal((await worker.send({ action: 'start_scan', scanType: 'orders_full' })).success, true);
  let result = await page('orders', 1, [order('B000000001', 'Lampe'), order('B000000002', 'Câble')], '?page=2');
  assert.deepEqual([result.success, result.continue, result.insertedCount], [true, true, 2]);
  result = await page('orders', 2, [order('B000000003', 'Support')], null);
  assert.deepEqual([result.continue, result.summary], [false, 'Terminé : 3 commandes lues, 3 articles créés ou mis à jour.']);
  assert.deepEqual(store.listItems().items.map(item => [item.asin, item.title, item.price, item.status]),
    [['B000000003', 'Support', '19,99 €', 'ordered'], ['B000000002', 'Câble', '19,99 €', 'ordered'], ['B000000001', 'Lampe', '19,99 €', 'ordered']]);

  // Nouvelles commandes : rien de neuf, le scan s'arrête dès la première page.
  await worker.send({ action: 'start_scan', scanType: 'orders_quick' });
  result = await page('orders', 1, [order('B000000003', 'Support')], '?page=2');
  assert.deepEqual([result.continue, result.unchangedCount], [false, 1]);

  // Avis à rédiger : l'article listé passe en « Reçu ».
  await worker.send({ action: 'start_scan', scanType: 'pending_reviews' });
  result = await page('vine-reviews?review-type=pending_review', 1, [{ asin: 'B000000001' }], null);
  assert.deepEqual([result.success, result.summary], [true, '1 avis à rédiger sur Amazon. 1 article passé en « Reçu », 0 en « Avis rédigé ».']);
  assert.equal(store.getItem('B000000001').status, 'received');

  // Page d'avis visitée à la main : un avis approuvé valide l'article.
  result = await worker.send({ action: 'sync_completed_reviews_page', items: [{ asin: 'B000000002', isApproved: true, reviewStatusText: 'Approuvé' }] },
    amazon('vine-reviews?review-type=completed', 1));
  assert.deepEqual([result.success, result.updatedCount], [true, 1]);
  assert.deepEqual([store.getItem('B000000002').status, store.getItem('B000000002').reviewStatusText], ['validated', 'Approuvé']);
  // Avis d'un article jamais importé : le serveur refuse, l'extension explique quoi faire.
  result = await worker.send({ action: 'sync_completed_reviews_page', items: [{ asin: 'B000000009', isApproved: true }] }, amazon('vine-reviews?review-type=completed', 1));
  assert.deepEqual(result, { success: false, error: 'Importez d’abord les commandes, puis reprenez le scan des avis.' });

  // Statistiques du compte Vine.
  result = await worker.send({ action: 'sync_account_stats', stats: { tier: 'Or', totalReviews: 80 } }, { ...amazon('account', 1), url: 'https://www.amazon.fr/vine/account' });
  assert.deepEqual(result, { success: true, updated: true });
  assert.equal(store.accountStats().tier, 'Or');
  assert.deepEqual(store.countByStatus(), { total: 3, ordered: 1, received: 1, testing: 0, reviewed: 0, validated: 1 });

  // Jeton révoqué dans VineNote : la vérification et les imports échouent avec un message clair.
  accounts.revokeToken(token.id);
  assert.deepEqual(await worker.send({ action: 'check_connection' }),
    { success: false, error: 'Jeton refusé par le serveur. Créez-en un nouveau dans VineNote, puis collez-le dans les paramètres.' });
  // Jeton d'agent MCP collé par erreur dans l'extension.
  const agent = serviceWorker({ serverUrl: `http://127.0.0.1:${server.address().port}`, token: accounts.createToken({ name: 'Agent', scope: 'write' }).token, minDelay: 2, maxDelay: 3 });
  assert.deepEqual(await agent.send({ action: 'check_connection' }), { success: false, error: 'Le serveur refuse cet accès : il faut un jeton de portée « import ».' });
});
