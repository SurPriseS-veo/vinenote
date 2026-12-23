import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { Accounts } from '../src/accounts.js';
import { openDatabase } from '../src/db.js';
import { ExtensionPackage } from '../src/extension.js';
import { createApiServer } from '../src/http.js';
import { Photos } from '../src/photos.js';
import { Store } from '../src/store.js';
import { jpeg, readZip } from './support.js';

// Vrai serveur HTTP, vraie base en mémoire, vrais fichiers dans un dossier temporaire ;
// seule la dérivation des mots de passe est allégée.
async function start(t, options = {}, services = {}) {
  const root = mkdtempSync(join(tmpdir(), 'vinenote-api-'));
  const db = openDatabase(':memory:');
  const store = new Store(db);
  const accounts = new Accounts(db, { scrypt: { N: 1024, r: 8, p: 1 } });
  const photos = new Photos(db, join(root, 'photos'));
  const server = createApiServer({ store, accounts, photos, ...services }, { logger: { error() {} }, ...options });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(async () => {
    await new Promise(resolve => server.close(resolve));
    rmSync(root, { recursive: true, force: true });
  });
  const origin = `http://127.0.0.1:${server.address().port}`;
  // Client qui se comporte comme un navigateur sur l'application : il garde le cookie
  // et annonce son origine sur tout ce qui n'est pas une lecture. Un corps binaire
  // (photo) part tel quel ; une réponse qui n'est pas du JSON revient en octets.
  const browser = () => {
    let cookie = null;
    return async (method, path, body, { from = method === 'GET' ? null : origin, headers = {} } = {}) => {
      const binary = Buffer.isBuffer(body);
      const response = await fetch(origin + path, {
        method,
        headers: { ...(cookie && { Cookie: cookie }), ...(from && { Origin: from }), ...(body !== undefined && !binary && { 'Content-Type': 'application/json' }), ...headers },
        ...(body !== undefined && { body: binary ? body : JSON.stringify(body) }),
      });
      const [setCookie = null] = response.headers.getSetCookie();
      if (setCookie) cookie = setCookie.startsWith('vinenote_session=;') ? null : setCookie.split(';')[0];
      const json = (response.headers.get('content-type') || '').startsWith('application/json');
      const result = { status: response.status, body: json ? await response.json() : Buffer.from(await response.arrayBuffer()), setCookie };
      // En-têtes hors des comparaisons d'objet entier.
      return Object.defineProperty(result, 'headers', { value: response.headers });
    };
  };
  return { origin, store, accounts, photos, browser };
}
const alice = { username: 'alice', displayName: 'Alice', password: 'correct horse battery' };
const bob = { username: 'bob', displayName: 'Bob', password: 'mot de passe de bob' };
const order = (asin, extra = {}) => ({ asin, title: `Article ${asin}`, orderDate: '2026-10-20T08:00:00Z', price: '19,00 €', ...extra });
/** Instance déjà créée : Alice administratrice et connectée. */
async function ready(t, options, services) {
  const instance = await start(t, options, services);
  const admin = instance.browser();
  assert.equal((await admin('POST', '/v1/setup', alice)).status, 200);
  return { ...instance, admin };
}

test('first launch: anyone can create the administrator, once', async t => {
  const { browser } = await start(t);
  const call = browser();
  assert.deepEqual((await call('GET', '/v1/status')).body, { setupRequired: true });
  assert.equal((await call('GET', '/v1/me')).status, 401);
  for (const bad of [{ username: 'al', password: alice.password }, { username: 'alice', password: 'court' }, { username: 'alice', password: 'alice' }, { ...alice, role: 'admin' }]) {
    assert.equal((await call('POST', '/v1/setup', bad)).status, 400, JSON.stringify(bad));
  }
  const setup = await call('POST', '/v1/setup', { ...alice, username: ' Alice ', householdName: 'Famille Martin' });
  assert.equal(setup.status, 200);
  assert.deepEqual(setup.body, { user: { id: 1, username: 'alice', displayName: 'Alice', role: 'admin', createdAt: setup.body.user.createdAt } });
  // Navigateur : le jeton de session voyage dans un cookie illisible par la page, jamais dans la réponse.
  assert.match(setup.setCookie, /^vinenote_session=vns_[a-f0-9]{64}; HttpOnly; SameSite=Strict; Path=\/; Max-Age=2592000$/);
  assert.deepEqual((await call('GET', '/v1/status')).body, { setupRequired: false });
  assert.deepEqual((await call('GET', '/v1/me')).body, {
    user: setup.body.user,
    household: {
      name: 'Famille Martin',
      aiReviewPrompt: '',
      geminiConfigured: false,
      geminiModel: 'gemini-2.5-flash',
      geminiKeyHint: '',
      accountStats: null,
    },
  });
  assert.deepEqual(await browser()('POST', '/v1/setup', { username: 'mallory', password: 'mot de passe long' }),
    { status: 409, body: { error: 'Cette instance a déjà un compte administrateur.' }, setCookie: null });
});

test('sessions: cookie for the browser, token for the installed app, logout ends both', async t => {
  const { browser, origin, accounts } = await ready(t);
  const call = browser();
  assert.deepEqual(await call('POST', '/v1/auth/login', { username: 'alice', password: 'mauvais mot de passe' }),
    { status: 401, body: { error: 'Identifiant ou mot de passe incorrect.' }, setCookie: null });
  assert.equal((await call('POST', '/v1/auth/login', { username: 'ALICE', password: alice.password })).status, 200);
  assert.equal((await call('GET', '/v1/me')).body.user.username, 'alice');
  const out = await call('POST', '/v1/auth/logout');
  assert.equal(out.status, 200);
  assert.match(out.setCookie, /^vinenote_session=; HttpOnly; SameSite=Strict; Path=\/; Max-Age=0$/);
  assert.equal((await call('GET', '/v1/me')).status, 401);

  // Application installée : elle reçoit le jeton et l'envoie en en-tête, sans cookie ni origine.
  const app = await call('POST', '/v1/auth/login', { username: 'alice', password: alice.password, mode: 'token', label: 'Android' }, { from: null });
  assert.equal(app.setCookie, null);
  assert.match(app.body.token, /^vns_[a-f0-9]{64}$/);
  const bearer = { Authorization: `Bearer ${app.body.token}` };
  const asApp = (method, path, body) => fetch(origin + path, { method, headers: { ...bearer, ...(body && { 'Content-Type': 'application/json' }) }, ...(body && { body: JSON.stringify(body) }) });
  assert.equal((await asApp('GET', '/v1/me')).status, 200);
  assert.equal((await asApp('PATCH', '/v1/me', { displayName: 'Alice M.' })).status, 200);
  assert.equal((await asApp('POST', '/v1/auth/logout')).status, 200);
  assert.equal((await asApp('GET', '/v1/me')).status, 401);
  // Un jeton d'accès (extension, MCP) n'ouvre pas l'application, même valide.
  const token = accounts.createToken({ name: 'Agent', scope: 'write' }).token;
  assert.equal(accounts.verifyToken(token, 'write').name, 'Agent');
  assert.equal((await fetch(origin + '/v1/me', { headers: { Authorization: `Bearer ${token}` } })).status, 401);
});

test('cookie is marked Secure only when a trusted proxy reports HTTPS', async t => {
  const login = async (options, headers) => {
    const { browser } = await ready(t, options);
    return (await browser()('POST', '/v1/auth/login', { username: 'alice', password: alice.password }, { headers })).setCookie;
  };
  assert.match(await login({ trustProxy: true }, { 'X-Forwarded-Proto': 'https' }), /; Secure$/);
  assert.doesNotMatch(await login({ trustProxy: true }, {}), /Secure/);
  assert.doesNotMatch(await login({ trustProxy: false }, { 'X-Forwarded-Proto': 'https' }), /Secure/);
});

test('another website cannot use the browser session', async t => {
  const { admin, origin } = await ready(t);
  // Lecture : le cookie suffit. Modification : il faut en plus l'origine de l'application.
  assert.equal((await admin('GET', '/v1/me')).status, 200);
  assert.deepEqual(await admin('PATCH', '/v1/me', { displayName: 'Pirate' }, { from: null }),
    { status: 403, body: { error: 'Origine de la requête absente.' }, setCookie: null });
  for (const from of ['https://evil.example', 'http://127.0.0.1:1', `${origin}.evil.example`, 'chrome-extension://' + 'a'.repeat(32), 'null']) {
    assert.equal((await admin('PATCH', '/v1/me', { displayName: 'Pirate' }, { from })).status, 403, from);
    assert.equal((await admin('GET', '/v1/me', undefined, { from })).status, 403, from);
  }
  assert.equal((await admin('POST', '/v1/auth/logout', undefined, { from: 'https://evil.example' })).status, 403);
  assert.equal((await admin('GET', '/v1/me')).body.user.displayName, 'Alice');
  // Un formulaire d'un autre site ne peut pas envoyer du JSON.
  const form = await fetch(origin + '/v1/auth/login', { method: 'POST', headers: { 'Content-Type': 'text/plain' }, body: JSON.stringify({ username: 'alice', password: alice.password }) });
  assert.equal(form.status, 415);
  assert.equal((await admin('PATCH', '/v1/me', { displayName: 'Alice M.' })).status, 200);
});

test('members: the administrator manages accounts, a member cannot', async t => {
  const { admin, browser } = await ready(t);
  const created = await admin('POST', '/v1/users', bob);
  assert.deepEqual(created.body.user, { id: 2, username: 'bob', displayName: 'Bob', role: 'member', createdAt: created.body.user.createdAt });
  assert.equal((await admin('POST', '/v1/users', bob)).status, 409);
  assert.equal((await admin('POST', '/v1/users', { ...bob, username: 'x' })).status, 400);
  assert.deepEqual((await admin('GET', '/v1/users')).body.users.map(user => user.username), ['alice', 'bob']);

  const member = browser();
  assert.equal((await member('POST', '/v1/auth/login', { username: 'bob', password: bob.password })).status, 200);
  for (const [method, path, body] of [['GET', '/v1/users'], ['POST', '/v1/users', { ...bob, username: 'carol' }], ['PATCH', '/v1/users/1', { role: 'member' }], ['DELETE', '/v1/users/1'], ['PATCH', '/v1/household', { name: 'À Bob' }]]) {
    assert.deepEqual(await member(method, path, body), { status: 403, body: { error: 'Réservé à l’administrateur.' }, setCookie: null }, path);
  }
  assert.deepEqual((await member('GET', '/v1/household')).body, {
    name: 'Mon foyer',
    aiReviewPrompt: '',
    geminiConfigured: false,
    geminiModel: 'gemini-2.5-flash',
    geminiKeyHint: '',
    accountStats: null,
  });
  assert.equal((await admin('PATCH', '/v1/household', { name: 'Famille Martin' })).body.name, 'Famille Martin');
  assert.equal((await member('PATCH', '/v1/household', { aiReviewPrompt: 'Court.' })).status, 403);
  assert.equal((await admin('PATCH', '/v1/household', { aiReviewPrompt: 'Ton naturel, 3 paragraphes.' })).body.aiReviewPrompt, 'Ton naturel, 3 paragraphes.');

  // Mot de passe changé par le membre : ses autres appareils sont déconnectés.
  const phone = browser();
  await phone('POST', '/v1/auth/login', { username: 'bob', password: bob.password });
  assert.equal((await member('POST', '/v1/me/password', { currentPassword: 'mauvais mot de passe', newPassword: 'nouvelle phrase de bob' })).status, 403);
  assert.equal((await member('POST', '/v1/me/password', { currentPassword: bob.password, newPassword: 'court' })).status, 400);
  assert.equal((await member('POST', '/v1/me/password', { currentPassword: bob.password, newPassword: 'nouvelle phrase de bob' })).status, 200);
  assert.equal((await member('GET', '/v1/me')).status, 200);
  assert.equal((await phone('GET', '/v1/me')).status, 401);

  assert.equal((await admin('PATCH', '/v1/users/1', { role: 'member' })).status, 409); // dernier administrateur
  assert.equal((await admin('DELETE', '/v1/users/1')).status, 409);                     // soi-même
  assert.equal((await admin('PATCH', '/v1/users/2', { displayName: 'Robert', password: 'remis par alice !' })).body.user.displayName, 'Robert');
  assert.equal((await member('GET', '/v1/me')).status, 401);
  assert.equal((await admin('DELETE', '/v1/users/2')).status, 200);
  assert.equal((await admin('DELETE', '/v1/users/2')).status, 404);
  assert.equal((await browser()('POST', '/v1/auth/login', { username: 'bob', password: 'remis par alice !' })).status, 401);
});

test('access tokens: each member manages theirs, and a new token drives the extension routes', async t => {
  const { admin, browser, origin } = await ready(t);
  await admin('POST', '/v1/users', bob);
  const member = browser();
  await member('POST', '/v1/auth/login', { username: 'bob', password: bob.password });

  assert.equal((await member('POST', '/v1/tokens', { name: 'Extension', scope: 'admin' })).status, 400);
  const created = (await member('POST', '/v1/tokens', { name: 'Extension de Bob', scope: 'import' })).body.token;
  assert.match(created.token, /^vnt_[a-f0-9]{64}$/);
  const mine = (await admin('POST', '/v1/tokens', { name: 'Claude Code', scope: 'write' })).body.token;
  // Les listes ne redonnent jamais le jeton ; un membre ne voit que les siens.
  const listed = (await member('GET', '/v1/tokens')).body.tokens;
  assert.deepEqual(listed, [{ id: created.id, name: 'Extension de Bob', scope: 'import', prefix: created.prefix, createdAt: listed[0].createdAt, lastUsedAt: null, owner: 'bob' }]);
  assert.deepEqual((await admin('GET', '/v1/tokens')).body.tokens.map(token => token.owner), ['bob', 'alice']);

  const importOrders = token => fetch(origin + '/v1/import/orders', {
    method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', Origin: 'chrome-extension://' + 'a'.repeat(32) },
    body: JSON.stringify({ items: [order('B000000001')] }),
  });
  assert.equal((await importOrders(created.token)).status, 200);
  assert.equal((await importOrders(mine.token)).status, 403); // jeton d'agent : pas d'import

  assert.equal((await member('DELETE', `/v1/tokens/${mine.id}`)).status, 404); // pas le sien
  assert.equal((await member('DELETE', `/v1/tokens/${created.id}`)).status, 200);
  assert.equal((await importOrders(created.token)).status, 401);
  assert.equal((await admin('DELETE', `/v1/tokens/${mine.id}`)).status, 200);
  assert.deepEqual((await admin('GET', '/v1/tokens')).body.tokens, []);
});

test('items for the application: pages, filters, counts and member edits', async t => {
  const { admin, store, browser } = await ready(t);
  store.importItems([1, 2, 3].map(n => ({ asin: `B00000000${n}`, title: `Lampe ${n}`, orderDate: `2026-10-0${n}T08:00:00.000Z` })), 'orders');
  assert.equal((await browser()('GET', '/v1/items')).status, 401);

  const first = (await admin('GET', '/v1/items?limit=2')).body;
  assert.deepEqual(first.items.map(item => item.asin), ['B000000003', 'B000000002']);
  const second = (await admin('GET', `/v1/items?limit=2&cursor=${first.nextCursor}`)).body;
  assert.deepEqual([second.items.map(item => item.asin), second.nextCursor], [['B000000001'], null]);
  for (const query of ['?foo=1', '?status=lost', '?limit=0', '?limit=201', '?pendingOnly=oui', '?cursor=%3F%3F', '?updatedSince=hier', '?updatedSince=2026-11-30']) {
    assert.equal((await admin('GET', `/v1/items${query}`)).status, 400, query);
  }
  // Relecture des seuls articles écrits depuis un repère. La borne est incluse : une écriture
  // tombée dans la même milliseconde que le repère ne peut pas être perdue.
  const since = async date => (await admin('GET', `/v1/items?updatedSince=${date}`)).body.items.map(item => [item.asin, item.status]);
  const marker = (await admin('GET', '/v1/items/counts')).body.updatedAt;
  assert.ok((await since(marker)).length >= 1, 'les articles écrits à la date du repère reviennent');
  assert.deepEqual(await since(new Date(Date.parse(marker) + 1).toISOString()), []);
  await new Promise(resolve => setTimeout(resolve, 5));
  store.updateStatus('B000000002', 'testing');
  assert.deepEqual(await since((await admin('GET', '/v1/items/counts')).body.updatedAt), [['B000000002', 'testing']]);
  store.updateStatus('B000000002', 'ordered');

  const reviewed = await admin('PATCH', '/v1/items/B000000001/review', { reviewDraft: 'Très bonne lampe.', rating: 5, pros: ['Lumineuse'] });
  assert.deepEqual([reviewed.status, reviewed.body.reviewDraft, reviewed.body.rating, reviewed.body.pros], [200, 'Très bonne lampe.', 5, ['Lumineuse']]);
  assert.equal((await admin('PATCH', '/v1/items/B000000001/status', { status: 'validated' })).body.status, 'validated');
  assert.equal((await admin('PATCH', '/v1/items/B000000002/status', { status: 'received' })).body.status, 'received');
  const sold = (await admin('PATCH', '/v1/items/B000000003/disposition', { disposition: 'sold', resalePrice: 8, resalePlatform: 'Vinted' })).body;
  assert.deepEqual([sold.disposition, sold.resalePrice, sold.resalePlatform], ['sold', 8, 'Vinted']);

  const counts = (await admin('GET', '/v1/items/counts')).body;
  assert.deepEqual(counts, { total: 3, ordered: 1, received: 1, testing: 0, reviewed: 0, validated: 1, aiReviewRequested: 0, aiReviewReady: 0, updatedAt: counts.updatedAt });
  // Repère de changement : il avance à chaque écriture d'un article, d'où qu'elle vienne.
  assert.equal(counts.updatedAt, store.lastChange());
  await new Promise(resolve => setTimeout(resolve, 5));
  store.updateStatus('B000000002', 'testing');
  assert.ok((await admin('GET', '/v1/items/counts')).body.updatedAt > counts.updatedAt);
  store.updateStatus('B000000002', 'received');
  assert.deepEqual((await admin('GET', '/v1/items?pendingOnly=true')).body.items.map(item => item.asin), ['B000000002']);
  assert.deepEqual((await admin('GET', '/v1/items?disposition=sold&search=lampe')).body.items.map(item => item.asin), ['B000000003']);
  assert.equal((await admin('GET', '/v1/items/B000000001')).body.reviewDraft, 'Très bonne lampe.');

  assert.equal((await admin('GET', '/v1/items/B999999999')).status, 404);
  assert.equal((await admin('PATCH', '/v1/items/B999999999/review', { rating: 1 })).status, 404);
  for (const [path, body] of [['review', { rating: 9 }], ['review', { title: 'x' }], ['status', { status: 'lost' }], ['status', { status: 'received', validatedAt: 'x' }], ['disposition', { disposition: 'sold', resalePrice: -1 }]]) {
    assert.equal((await admin('PATCH', `/v1/items/B000000001/${path}`, body)).status, 400, JSON.stringify(body));
  }
  assert.equal((await admin('DELETE', '/v1/items/B000000001')).status, 405);
  assert.equal((await admin('GET', '/v1/items/b000000001')).status, 404);
});

test('photos: uploaded as JPEG by members, served only to them, removed on request', async t => {
  const { admin, store, browser } = await ready(t);
  store.importItems([{ asin: 'B000000001', title: 'Lampe', orderDate: '2026-10-01T08:00:00.000Z' }], 'orders');
  const picture = jpeg(4096);
  const send = (bytes, type = 'image/jpeg', asin = 'B000000001', options = {}) =>
    admin('POST', `/v1/items/${asin}/photos`, bytes, { headers: { 'Content-Type': type }, ...options });

  const uploaded = await send(picture);
  assert.equal(uploaded.status, 200);
  const [photo] = uploaded.body.photos;
  assert.match(photo.id, /^[a-f0-9]{32}$/);
  assert.deepEqual(uploaded.body.photos, [{ id: photo.id, sizeBytes: 4096, createdAt: photo.createdAt }]);

  assert.equal((await send(picture, 'image/png')).status, 415);
  assert.equal((await send(Buffer.from('<html>pas une photo</html>'))).status, 400);
  assert.equal((await send(jpeg(5 * 1024 * 1024 + 1))).status, 413);
  assert.equal((await send(picture, 'image/jpeg', 'B999999999')).status, 404);
  assert.equal((await send(picture, 'image/jpeg', 'B000000001', { from: null })).status, 403); // sans origine : autre site
  assert.equal((await browser()('POST', '/v1/items/B000000001/photos', picture, { headers: { 'Content-Type': 'image/jpeg' } })).status, 401);
  assert.deepEqual((await admin('GET', '/v1/photos/usage')).body, { photos: 1, bytes: 4096 });

  const shown = await admin('GET', `/v1/photos/${photo.id}`);
  assert.deepEqual([shown.status, shown.body], [200, picture]);
  assert.equal(shown.headers.get('content-type'), 'image/jpeg');
  assert.equal(shown.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(shown.headers.get('cache-control'), 'private, max-age=31536000, immutable');
  assert.match(shown.headers.get('content-disposition'), /^inline; filename="B000000001-[a-f0-9]{8}\.jpg"$/);
  assert.match((await admin('GET', `/v1/photos/${photo.id}?download=1`)).headers.get('content-disposition'), /^attachment; /);
  assert.equal((await admin('GET', `/v1/photos/${photo.id}?size=big`)).status, 400);
  assert.equal((await browser()('GET', `/v1/photos/${photo.id}`)).status, 401);
  assert.equal((await admin('GET', `/v1/photos/${'0'.repeat(32)}`)).status, 404);
  assert.deepEqual((await admin('GET', '/v1/items?limit=1')).body.items[0].photos.map(entry => entry.id), [photo.id]);

  const removed = await admin('DELETE', `/v1/photos/${photo.id}`);
  assert.deepEqual([removed.status, removed.body.photos], [200, []]);
  assert.equal((await admin('GET', `/v1/photos/${photo.id}`)).status, 404);
  assert.equal((await admin('DELETE', `/v1/photos/${photo.id}`)).status, 404);
});

test('cleanup is previewed then run by the administrator; any member can export the household', async t => {
  const { admin, store, photos, browser } = await ready(t);
  const DAY = 24 * 60 * 60 * 1000;
  const longAgo = new Date(Date.now() - 200 * DAY);
  store.importItems(['B000000001', 'B000000002'].map(asin => ({ asin, title: `Article ${asin}`, orderDate: '2026-01-10T08:00:00.000Z' })), 'orders', longAgo);
  store.updateStatus('B000000001', 'validated', longAgo);
  store.updateStatus('B000000002', 'validated', new Date(Date.now() - DAY));
  const pictures = [jpeg(1000, 1), jpeg(2000, 2), jpeg(3000, 3)];
  const ids = [await photos.add('B000000001', pictures[0]), await photos.add('B000000001', pictures[1]), await photos.add('B000000002', pictures[2])];
  await admin('POST', '/v1/users', bob);
  const member = browser();
  await member('POST', '/v1/auth/login', { username: 'bob', password: bob.password });

  assert.equal((await member('GET', '/v1/photos/cleanup?days=180')).status, 403);
  assert.equal((await member('POST', '/v1/photos/cleanup', { days: 180 })).status, 403);
  for (const bad of ['', '?days=7', '?days=abc', '?days=180.5', '?days=180&force=1']) {
    assert.equal((await admin('GET', `/v1/photos/cleanup${bad}`)).status, 400, bad);
  }
  for (const bad of [{}, { days: 0 }, { days: '180' }, { days: 180, all: true }]) {
    assert.equal((await admin('POST', '/v1/photos/cleanup', bad)).status, 400, JSON.stringify(bad));
  }
  assert.deepEqual((await admin('GET', '/v1/photos/cleanup?days=180')).body, { days: 180, photos: 2, bytes: 3000, items: 1 });
  assert.deepEqual((await admin('GET', '/v1/photos/usage')).body, { photos: 3, bytes: 6000 }); // l'aperçu ne supprime rien

  const archive = await member('GET', '/v1/export');
  assert.equal(archive.status, 200);
  assert.equal(archive.headers.get('content-type'), 'application/zip');
  assert.match(archive.headers.get('content-disposition'), /^attachment; filename="vinenote-export-\d{4}-\d{2}-\d{2}\.zip"$/);
  const files = readZip(archive.body);
  assert.deepEqual([...files.keys()], ['export.json', 'foyer.json', 'articles.json',
    `photos/B000000002/01-${ids[2]}.jpg`, `photos/B000000001/01-${ids[0]}.jpg`, `photos/B000000001/02-${ids[1]}.jpg`]);
  assert.deepEqual(files.get(`photos/B000000001/02-${ids[1]}.jpg`), pictures[1]);
  assert.equal(JSON.parse(files.get('export.json')).exportedBy, 'bob');
  assert.doesNotMatch(Buffer.concat([...files.values()].slice(0, 3)).toString('utf8'), /scrypt|vns_|vnt_|password/);
  assert.equal((await browser()('GET', '/v1/export')).status, 401);

  assert.deepEqual((await admin('POST', '/v1/photos/cleanup', { days: 180 })).body, { days: 180, photos: 2, bytes: 3000, items: 1, leftover: 0 });
  const cleaned = (await admin('GET', '/v1/items/B000000001')).body;
  assert.deepEqual([cleaned.photos, typeof cleaned.photosPurgedAt], [[], 'string']);
  assert.equal((await admin('GET', '/v1/items/B000000002')).body.photos.length, 1);
  assert.deepEqual((await admin('GET', '/v1/photos/usage')).body, { photos: 1, bytes: 3000 });
  assert.equal((await admin('GET', `/v1/photos/${ids[0]}`)).status, 404);
});

test('temporary download links let an installed app hand a photo or the export to the system browser', async t => {
  const { admin, store, photos, browser, origin } = await ready(t);
  store.importItems([{ asin: 'B000000001', title: 'Lampe', orderDate: '2026-10-01T08:00:00.000Z' }], 'orders');
  const picture = jpeg(3000);
  const id = await photos.add('B000000001', picture);
  // Sans session, ni la photo ni la création d'un lien.
  assert.equal((await browser()('POST', `/v1/photos/${id}/download`)).status, 401);
  assert.equal((await admin('POST', `/v1/photos/${'0'.repeat(32)}/download`)).status, 404);

  const link = (await admin('POST', `/v1/photos/${id}/download`)).body;
  assert.match(link.path, /^\/v1\/downloads\/[a-f0-9]{64}$/);
  assert.equal(link.expiresInSeconds, 120);
  // Le lien suffit : aucune session, aucun en-tête.
  const fetched = await fetch(origin + link.path);
  assert.equal(fetched.status, 200);
  assert.deepEqual(Buffer.from(await fetched.arrayBuffer()), picture);
  assert.match(fetched.headers.get('content-disposition'), /^attachment; filename="B000000001-/);
  assert.equal(fetched.headers.get('referrer-policy'), 'no-referrer');
  assert.equal((await fetch(origin + link.path)).status, 200); // un gestionnaire de téléchargements peut redemander
  assert.equal((await fetch(`${origin}/v1/downloads/${'0'.repeat(64)}`)).status, 410);
  assert.equal((await fetch(`${origin}/v1/downloads/court`)).status, 404);

  const archive = (await admin('POST', '/v1/export/download')).body;
  const zip = await fetch(origin + archive.path);
  assert.deepEqual([zip.status, zip.headers.get('content-type')], [200, 'application/zip']);
  assert.ok(readZip(Buffer.from(await zip.arrayBuffer())).has('articles.json'));
  assert.equal((await fetch(origin + archive.path)).status, 410); // une archive par lien

  // Un membre ne peut pas accumuler les liens au détriment des autres.
  for (let count = 0; count < 29; count++) assert.equal((await admin('POST', `/v1/photos/${id}/download`)).status, 200);
  assert.equal((await admin('POST', `/v1/photos/${id}/download`)).status, 429);
  await admin('POST', '/v1/users', bob);
  const member = browser();
  await member('POST', '/v1/auth/login', { username: 'bob', password: bob.password });
  assert.equal((await member('POST', `/v1/photos/${id}/download`)).status, 200);
});

// Dossier d'extension jetable : ce que le navigateur charge, et ce qui traîne dans un dossier de développement.
function extensionFolder(t, manifest = { manifest_version: 3, name: 'VineNote', version: '2.1.0' }) {
  const dir = mkdtempSync(join(tmpdir(), 'vinenote-extension-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const write = (name, content) => { mkdirSync(dirname(join(dir, name)), { recursive: true }); writeFileSync(join(dir, name), content); };
  const shipped = {
    'manifest.json': typeof manifest === 'string' ? manifest : JSON.stringify(manifest),
    'icons/icon16.png': Buffer.from([0x89, 0x50, 0x4e, 0x47]),
    'popup/popup.html': '<!doctype html><title>VineNote</title>',
    'popup/popup.js': '// popup',
    'scripts/background.js': '// service worker',
    'scripts/shared.js': '// partagé',
  };
  for (const [name, content] of Object.entries(shipped)) write(name, content);
  // Dont un dossier qui porte un nom de fichier : il ne doit ni sortir ni faire échouer l'archive.
  for (const name of ['tests/popup.test.js', 'package.json', 'README.md', 'node_modules/x/index.js', 'scripts/.env', 'scripts/notes.txt', 'scripts/sub/deep.js', 'scripts/vendor.js/inner.js', 'popup/popup.js.map']) write(name, 'ne doit pas sortir');
  return { dir, shipped };
}

test('the instance hands out the extension it ships, and only what the browser loads', async t => {
  const { dir, shipped } = extensionFolder(t);
  const { admin, browser, origin } = await ready(t, {}, { extension: new ExtensionPackage(dir) });
  // Réservé aux membres : ni la version ni l'archive sans session.
  for (const [method, path] of [['GET', '/v1/extension'], ['GET', '/v1/extension/archive'], ['POST', '/v1/extension/download']]) {
    assert.equal((await browser()(method, path)).status, 401, path);
  }
  assert.deepEqual((await admin('GET', '/v1/extension')).body, { version: '2.1.0' });

  const direct = await admin('GET', '/v1/extension/archive');
  assert.deepEqual([direct.status, direct.headers.get('content-type'), direct.headers.get('content-disposition')],
    [200, 'application/zip', 'attachment; filename="vinenote-extension-2.1.0.zip"']);
  const files = readZip(direct.body);
  // À la racine de l'archive : le dossier décompressé est celui que le navigateur charge.
  assert.deepEqual([...files.keys()], ['manifest.json', 'icons/icon16.png', 'popup/popup.html', 'popup/popup.js', 'scripts/background.js', 'scripts/shared.js']);
  for (const [name, content] of Object.entries(shipped)) assert.deepEqual(files.get(name), Buffer.from(content), name);

  // Application installée : un lien temporaire, qui se suffit et peut resservir.
  const link = (await admin('POST', '/v1/extension/download')).body;
  assert.match(link.path, /^\/v1\/downloads\/[a-f0-9]{64}$/);
  for (let attempt = 0; attempt < 2; attempt++) {
    const fetched = await fetch(origin + link.path);
    assert.deepEqual([fetched.status, fetched.headers.get('content-disposition')], [200, 'attachment; filename="vinenote-extension-2.1.0.zip"']);
    assert.deepEqual([...readZip(Buffer.from(await fetched.arrayBuffer())).keys()], [...files.keys()]);
  }
});

test('an instance without the extension says so instead of serving an empty archive', async t => {
  const absent = join(tmpdir(), `vinenote-extension-absente-${process.pid}`);
  const unreadable = extensionFolder(t, '{ pas du JSON').dir;
  const unversioned = extensionFolder(t, { manifest_version: 3, name: 'VineNote', version: 'dernière' }).dir;
  for (const extension of [undefined, new ExtensionPackage(null), new ExtensionPackage(absent), new ExtensionPackage(unreadable), new ExtensionPackage(unversioned)]) {
    const { admin } = await ready(t, {}, { extension });
    for (const [method, path] of [['GET', '/v1/extension'], ['GET', '/v1/extension/archive'], ['POST', '/v1/extension/download']]) {
      const result = await admin(method, path);
      assert.deepEqual([result.status, result.body.error], [404, 'Cette instance ne fournit pas l’extension.'], path);
    }
  }
  // Manifeste lisible mais dossier incomplet : une erreur, jamais une archive tronquée.
  const incomplete = extensionFolder(t).dir;
  rmSync(join(incomplete, 'scripts'), { recursive: true });
  const { admin } = await ready(t, {}, { extension: new ExtensionPackage(incomplete) });
  const broken = await admin('GET', '/v1/extension/archive');
  assert.equal(broken.status, 500);
  assert.notEqual(broken.headers.get('content-type'), 'application/zip');
});

test('password guessing is slowed down, per address and per account', async t => {
  const { browser, origin } = await ready(t, { trustProxy: true });
  const login = (password, address, username = 'alice') => browser()('POST', '/v1/auth/login', { username, password }, { headers: { 'X-Forwarded-For': address } });
  for (let attempt = 0; attempt < 10; attempt++) assert.equal((await login('mauvais mot de passe', '203.0.113.9')).status, 401);
  // Même avec le bon mot de passe : l'adresse est bloquée, et le compte visé aussi depuis une autre adresse.
  assert.deepEqual(await login(alice.password, '203.0.113.9'), { status: 429, body: { error: 'Trop de tentatives. Réessayez dans un quart d’heure.' }, setCookie: null });
  assert.equal((await login(alice.password, '198.51.100.7')).status, 429);
  assert.equal((await login('mauvais mot de passe', '203.0.113.9', 'bob')).status, 429);
  // Un autre compte, depuis une autre adresse, n'est pas touché.
  assert.equal((await login('mauvais mot de passe', '198.51.100.7', 'bob')).status, 401);
  assert.equal((await fetch(origin + '/healthz')).status, 200);
});

test('extension import end to end with the real database', async t => {
  const { accounts, store, origin } = await start(t);
  const extension = accounts.createToken({ name: 'Extension', scope: 'import' });
  const agent = accounts.createToken({ name: 'Agent', scope: 'write' });
  const call = async (path, body, token = extension.token) => {
    const response = await fetch(`${origin}/v1/import${path}`, {
      method: body ? 'POST' : 'GET',
      headers: { Authorization: `Bearer ${token}`, ...(body && { 'Content-Type': 'application/json' }) },
      ...(body && { body: JSON.stringify(body) }),
    });
    return [response.status, await response.json()];
  };
  assert.deepEqual(await call('/status'), [200, { household: 'Mon foyer' }]); // adresse et jeton corrects
  assert.deepEqual(await call('/orders', { items: [order('B000000001'), order('B000000002')] }),
    [200, { insertedCount: 2, updatedCount: 0, unchangedCount: 0, acceptedCount: 2 }]);
  assert.deepEqual(await call('/orders', { items: [order('B000000001')] }),
    [200, { insertedCount: 0, updatedCount: 0, unchangedCount: 1, acceptedCount: 1 }]);
  assert.deepEqual(await call('/asins'), [200, { asins: ['B000000001', 'B000000002'], nextCursor: null }]);
  assert.deepEqual(await call('/asins?after=B000000001'), [200, { asins: ['B000000002'], nextCursor: null }]);
  assert.deepEqual(await call('/asins?apres=B000000001'), [400, { error: 'Curseur invalide.' }]);
  assert.deepEqual(await call('/pending', { asins: ['B000000002'] }), [200, { pendingCount: 1, receivedCount: 1, reviewedCount: 0 }]);
  assert.deepEqual(await call('/reviews', { items: [{ asin: 'B000000001', isApproved: true }] }),
    [200, { insertedCount: 0, updatedCount: 1, unchangedCount: 0, acceptedCount: 1 }]);
  assert.deepEqual(await call('/reviews', { items: [{ asin: 'B000000007', isApproved: true }] }),
    [409, { error: 'Importez d’abord les commandes pour ces avis.' }]);
  assert.deepEqual(await call('/stats', { stats: { tier: 'Or' } }), [200, { updated: true }]);
  assert.deepEqual(store.countByStatus(), { total: 2, ordered: 0, received: 1, testing: 0, reviewed: 0, validated: 1 });
  // Corps qui n'est pas de l'UTF-8 (« € » en Windows-1252) : refusé, pas enregistré abîmé.
  const latin1 = Buffer.from(JSON.stringify({ items: [order('B000000008', { price: '5,00 \u0080' })] }), 'latin1');
  const refused = await fetch(`${origin}/v1/import/orders`, { method: 'POST', headers: { Authorization: `Bearer ${extension.token}`, 'Content-Type': 'application/json' }, body: latin1 });
  assert.deepEqual([refused.status, await refused.json()], [400, { error: 'JSON invalide (UTF-8 attendu).' }]);
  assert.equal(store.getItem('B000000008'), null);
  assert.equal((await call('/orders', { items: [order('B000000008', { price: '5,00 €' })] }))[0], 200);
  assert.equal(store.getItem('B000000008').price, '5,00 €');
  assert.equal(store.deleteItem('B000000008'), true);
  // Un jeton d'agent n'importe pas ; un jeton révoqué ne fait plus rien.
  assert.equal((await call('/asins', null, agent.token))[0], 403);
  accounts.revokeToken(extension.id);
  assert.deepEqual(await call('/asins'), [401, { error: 'Jeton d’accès invalide ou révoqué.' }]);
});

test('AI review queue: member requests, cancels, filters and edits AI review', async t => {
  const { admin, store } = await ready(t);
  store.importItems([
    order('B000000001', { orderDate: '2026-10-20T08:00:00.000Z' }),
    order('B000000002', { orderDate: '2026-10-21T08:00:00.000Z' }),
  ], 'orders');

  const requested = await admin('PATCH', '/v1/items/B000000001/ai-review', { requested: true, prompt: 'Fais court.' });
  assert.equal(requested.status, 200);
  assert.ok(requested.body.aiReviewRequestedAt);
  assert.equal(requested.body.aiReviewPrompt, 'Fais court.');

  const filtered = await admin('GET', '/v1/items?aiReviewRequestedOnly=true');
  assert.equal(filtered.status, 200);
  assert.deepEqual(filtered.body.items.map(item => item.asin), ['B000000001']);

  const saved = await admin('PATCH', '/v1/items/B000000001/ai-review', { aiReview: 'Avis généré.' });
  assert.equal(saved.status, 200);
  assert.equal(saved.body.aiReview, 'Avis généré.');
  assert.ok(saved.body.aiReviewUpdatedAt);

  // Onglet « Avis IA prêts » : présent tant que l'article n'est ni « Avis rédigé » ni « Validé ».
  assert.deepEqual((await admin('GET', '/v1/items?aiReviewReadyOnly=true')).body.items.map(item => item.asin), ['B000000001']);
  assert.equal((await admin('GET', '/v1/items/counts')).body.aiReviewReady, 1);
  assert.equal((await admin('PATCH', '/v1/items/B000000001/status', { status: 'reviewed' })).status, 200);
  assert.deepEqual((await admin('GET', '/v1/items?aiReviewReadyOnly=true')).body.items, []);
  assert.equal((await admin('GET', '/v1/items/counts')).body.aiReviewReady, 0);

  const cancelled = await admin('PATCH', '/v1/items/B000000001/ai-review', { requested: false });
  assert.equal(cancelled.status, 200);
  assert.equal(cancelled.body.aiReviewRequestedAt, null);
  assert.deepEqual((await admin('GET', '/v1/items?aiReviewRequestedOnly=true')).body.items, []);

  for (const bad of [{}, { requested: 'oui' }, { prompt: 'x'.repeat(2001) }, { extra: 1 }]) {
    assert.equal((await admin('PATCH', '/v1/items/B000000001/ai-review', bad)).status, 400, JSON.stringify(bad));
  }
});
