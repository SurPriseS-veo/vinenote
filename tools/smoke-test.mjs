// Essai d'installation de zéro, joué contre une instance VineNote qui vient de démarrer
// (serveur + application web). Aucune dépendance : Node 24 suffit.
//
//   node tools/smoke-test.mjs install   première mise en service, puis usage courant
//   node tools/smoke-test.mjs verify    après redémarrage : les données sont toujours là
//
// SMOKE_URL       adresse de l'instance (http://127.0.0.1:8080 par défaut)
// SMOKE_PASSWORD  mot de passe du compte d'essai, le même pour les deux étapes
//
// Dans l'image Docker, il est joué depuis l'intérieur du conteneur par
// tools/docker-smoke-test.sh. N'utiliser que sur une instance jetable : il crée un compte.
import assert from 'node:assert/strict';

const phase = process.argv[2];
const base = (process.env.SMOKE_URL || 'http://127.0.0.1:8080').replace(/\/$/, '');
const password = process.env.SMOKE_PASSWORD;
if (!['install', 'verify'].includes(phase)) throw new Error('Étape attendue : install ou verify.');
if (!password || password.length < 10) throw new Error('SMOKE_PASSWORD requis (10 caractères au moins).');

const USERNAME = 'essai';
const ASIN = 'B0ESSAI001';
const DRAFT = 'Brouillon écrit pendant l’essai d’installation.';
// Plus petit fichier que le serveur accepte comme JPEG : son contenu doit revenir à l'identique.
const PHOTO = Uint8Array.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xff, 0xd9]);

let step = 0;
const done = label => console.log(`  ${String(++step).padStart(2)}. ${label}`);

/** Appel JSON. `expected` : code HTTP attendu ; renvoie le corps décodé. */
async function call(method, path, { token, body, expected = 200 } = {}) {
  const response = await fetch(base + path, {
    method,
    headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(body === undefined ? {} : { 'Content-Type': 'application/json' }) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  assert.equal(response.status, expected, `${method} ${path} : HTTP ${response.status} au lieu de ${expected} (${text.slice(0, 200)})`);
  return text ? JSON.parse(text) : null;
}

/** Fichier brut (page, script, photo, archive). */
async function file(path, { token, type } = {}) {
  const response = await fetch(base + path, { headers: token ? { Authorization: `Bearer ${token}` } : {} });
  const bytes = new Uint8Array(await response.arrayBuffer());
  assert.equal(response.status, 200, `GET ${path} : HTTP ${response.status}`);
  if (type) assert.match(response.headers.get('content-type') ?? '', type, `GET ${path} : type ${response.headers.get('content-type')}`);
  return { bytes, text: () => new TextDecoder().decode(bytes), headers: response.headers };
}

async function login() {
  const session = await call('POST', '/v1/auth/login', { body: { username: USERNAME, password, mode: 'token', label: 'Essai d’installation' } });
  assert.match(session.token, /^vns_[a-f0-9]{64}$/);
  return session.token;
}

async function install() {
  assert.deepEqual(await call('GET', '/healthz'), { ok: true });
  assert.deepEqual(await call('GET', '/v1/status'), { setupRequired: true });
  done('instance neuve : aucun compte, création du premier compte proposée');

  // --- L'application web est servie par le même serveur ---
  const page = await file('/', { type: /^text\/html/ });
  assert.match(page.text(), /flutter_bootstrap\.js/);
  assert.doesNotMatch(page.text(), /<script>/, 'la page ne doit contenir aucun script en ligne');
  const policy = page.headers.get('content-security-policy') ?? '';
  assert.match(policy, /script-src 'self'/);
  assert.match(policy, /frame-ancestors 'none'/);
  for (const [path, type] of [
    ['/flutter_bootstrap.js', /javascript/], ['/main.dart.js', /javascript/], ['/loading.js', /javascript/],
    ['/manifest.json', /json/], ['/canvaskit/chromium/canvaskit.wasm', /wasm/], ['/assets/FontManifest.json', /json/],
  ]) {
    assert.ok((await file(path, { type })).bytes.length > 0, `${path} est vide`);
  }
  // Une adresse de l'application (sans fichier) rend son point d'entrée ; une route inconnue de l'API, non.
  assert.match((await file('/articles/B000000000', { type: /^text\/html/ })).text(), /flutter_bootstrap\.js/);
  await call('GET', '/v1/inconnue', { expected: 404 });
  done('application web servie avec sa politique de sécurité, moteur compris (aucun CDN)');

  // --- Première mise en service ---
  const created = await call('POST', '/v1/setup', { body: { username: USERNAME, displayName: 'Compte d’essai', password, householdName: 'Foyer d’essai' } });
  assert.equal(created.user.role, 'admin');
  assert.deepEqual(await call('GET', '/v1/status'), { setupRequired: false });
  await call('POST', '/v1/setup', { body: { username: 'second', password, displayName: 'Second' }, expected: 409 });
  done('premier compte créé : il est administrateur, et l’écran de création se referme');

  await call('POST', '/v1/auth/login', { body: { username: USERNAME, password: `${password}-faux`, mode: 'token' }, expected: 401 });
  const session = await login();
  assert.equal((await call('GET', '/v1/me', { token: session })).user.username, USERNAME);
  await call('GET', '/v1/items', { expected: 401 });
  done('connexion par identifiant et mot de passe ; sans session, les articles sont refusés');

  // --- Extension : jeton d'accès puis import ---
  const importer = (await call('POST', '/v1/tokens', { token: session, body: { name: 'Extension (essai)', scope: 'import' } })).token.token;
  assert.match(importer, /^vnt_[a-f0-9]{64}$/);
  assert.deepEqual(await call('GET', '/v1/import/status', { token: importer }), { household: 'Foyer d’essai' });
  const imported = await call('POST', '/v1/import/orders', {
    token: importer,
    body: { items: [{ asin: ASIN, title: 'Article fictif de l’essai d’installation', orderDate: '2026-11-30T09:00:00.000Z', price: '12,50 €' }] },
  });
  assert.equal(imported.insertedCount, 1);
  await call('GET', '/v1/items', { token: importer, expected: 401 }); // un jeton d'extension n'ouvre pas l'application
  done('jeton d’accès créé, import d’un article par l’extension');

  // --- Application : liste, avis, photo, export ---
  const listed = await call('GET', '/v1/items', { token: session });
  assert.deepEqual(listed.items.map(item => item.asin), [ASIN]);
  const counts = await call('GET', '/v1/items/counts', { token: session });
  assert.equal(counts.total, 1);
  assert.match(counts.updatedAt, /^\d{4}-\d{2}-\d{2}T/);
  const reviewed = await call('PATCH', `/v1/items/${ASIN}/review`, { token: session, body: { reviewDraft: DRAFT, rating: 4 } });
  assert.deepEqual([reviewed.reviewDraft, reviewed.rating], [DRAFT, 4]);
  done('article listé, avis et note enregistrés (accents conservés)');

  const upload = await fetch(`${base}/v1/items/${ASIN}/photos`, {
    method: 'POST', headers: { Authorization: `Bearer ${session}`, 'Content-Type': 'image/jpeg' }, body: PHOTO,
  });
  assert.equal(upload.status, 200, `envoi de la photo : HTTP ${upload.status}`);
  const [photo] = (await upload.json()).photos;
  assert.deepEqual((await file(`/v1/photos/${photo.id}`, { token: session, type: /^image\/jpeg/ })).bytes, PHOTO);
  const refused = await fetch(`${base}/v1/photos/${photo.id}`);
  assert.equal(refused.status, 401, 'une photo ne doit pas être lisible sans session');
  await refused.arrayBuffer();
  done('photo écrite sur le volume de données et relue à l’identique, refusée sans session');

  const archive = (await file('/v1/export', { token: session, type: /^application\/zip/ })).bytes;
  assert.deepEqual([...archive.slice(0, 4)], [0x50, 0x4b, 0x03, 0x04]);
  done('export ZIP du foyer');

  // --- Extension du navigateur : l'instance la propose, dans la version qu'elle embarque ---
  const offered = await call('GET', '/v1/extension', { token: session });
  assert.match(offered.version, /^\d+\.\d+\.\d+$/);
  const packaged = Buffer.from((await file('/v1/extension/archive', { token: session, type: /^application\/zip/ })).bytes);
  assert.deepEqual([...packaged.subarray(0, 4)], [0x50, 0x4b, 0x03, 0x04]);
  // Archive sans compression : les noms des fichiers et le manifeste s'y lisent tels quels.
  for (const name of ['manifest.json', 'popup/popup.html', 'popup/popup.js', 'scripts/background.js', 'scripts/content.js', 'icons/icon48.png']) {
    assert.ok(packaged.includes(name), `l’archive de l’extension ne contient pas ${name}`);
  }
  assert.ok(packaged.includes(`"version": "${offered.version}"`), 'le manifeste de l’archive ne porte pas la version annoncée');
  const anonymous = await fetch(`${base}/v1/extension/archive`);
  assert.equal(anonymous.status, 401, 'l’extension ne doit pas être servie sans session');
  await anonymous.arrayBuffer();
  done(`extension ${offered.version} proposée en téléchargement aux membres`);

  // --- Agents IA : le serveur MCP répond avec un jeton de lecture (et renvoie la photo) ---
  const agent = (await call('POST', '/v1/tokens', { token: session, body: { name: 'Agent (essai)', scope: 'read' } })).token.token;
  const mcpHeaders = { Authorization: `Bearer ${agent}`, 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream' };
  const handshake = await fetch(`${base}/mcp`, {
    method: 'POST', headers: mcpHeaders,
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'essai-installation', version: '1' } } }),
  });
  const answer = await handshake.text();
  assert.equal(handshake.status, 200, `MCP : HTTP ${handshake.status} (${answer.slice(0, 200)})`);
  assert.match(answer, /"serverInfo"/);
  const photoCall = await fetch(`${base}/mcp`, {
    method: 'POST', headers: mcpHeaders,
    body: JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: 'get_item_photos', arguments: { asin: ASIN } } }),
  });
  const photoAnswer = await photoCall.text();
  assert.equal(photoCall.status, 200, `MCP get_item_photos : HTTP ${photoCall.status}`);
  assert.ok(photoAnswer.includes(Buffer.from(PHOTO).toString('base64')), 'MCP get_item_photos doit renvoyer la photo JPEG en base64');
  // File d'avis IA : demande depuis l'app, visible par l'agent via aiReviewRequestedOnly.
  const queued = await call('PATCH', `/v1/items/${ASIN}/ai-review`, { token: session, body: { requested: true, prompt: 'Court.' } });
  assert.ok(queued.aiReviewRequestedAt, 'aiReviewRequestedAt attendu');
  const queueCall = await fetch(`${base}/mcp`, {
    method: 'POST', headers: mcpHeaders,
    body: JSON.stringify({ jsonrpc: '2.0', id: 3, method: 'tools/call', params: { name: 'search_items', arguments: { aiReviewRequestedOnly: true } } }),
  });
  const queueAnswer = await queueCall.text();
  assert.equal(queueCall.status, 200, `MCP search_items(aiReviewRequestedOnly) : HTTP ${queueCall.status}`);
  assert.ok(queueAnswer.includes(ASIN), 'l’article demandé doit apparaître dans la file d’avis IA');
  done('serveur MCP joignable avec un jeton d’agent (photo et file d’avis IA vérifiées)');
}

async function verify() {
  assert.deepEqual(await call('GET', '/healthz'), { ok: true });
  assert.deepEqual(await call('GET', '/v1/status'), { setupRequired: false });
  const session = await login();
  done('après redémarrage : le compte existe toujours et son mot de passe ouvre une session');

  const [item] = (await call('GET', '/v1/items', { token: session })).items;
  assert.deepEqual([item?.asin, item?.reviewDraft, item?.rating, item?.photos.length], [ASIN, DRAFT, 4, 1]);
  assert.deepEqual((await file(`/v1/photos/${item.photos[0].id}`, { token: session })).bytes, PHOTO);
  assert.equal((await call('GET', '/v1/household', { token: session })).name, 'Foyer d’essai');
  assert.equal((await call('GET', '/v1/tokens', { token: session })).tokens.length, 2);
  done('article, avis, photo, foyer et jetons retrouvés dans le volume de données');
}

console.log(`VineNote, essai « ${phase} » sur ${base}`);
await (phase === 'install' ? install() : verify());
console.log(`Essai « ${phase} » réussi.`);
