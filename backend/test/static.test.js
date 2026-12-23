import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Accounts } from '../src/accounts.js';
import { openDatabase } from '../src/db.js';
import { createApiServer } from '../src/http.js';
import { Store } from '../src/store.js';

// Dossier d'application factice, à côté d'un fichier qui ne doit jamais sortir.
function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'vinenote-web-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const web = join(root, 'web');
  mkdirSync(join(web, 'assets', 'fonts'), { recursive: true });
  writeFileSync(join(root, 'secret.txt'), 'hors du dossier');
  writeFileSync(join(web, 'index.html'), '<!DOCTYPE html><title>VineNote</title>');
  writeFileSync(join(web, 'main.dart.js'), 'console.log("app");');
  writeFileSync(join(web, 'flutter_service_worker.js'), '// sw');
  writeFileSync(join(web, 'assets', 'NOTICES'), 'licences');
  writeFileSync(join(web, 'assets', 'fonts', 'MaterialIcons-Regular.otf'), Buffer.from([0, 1, 2, 3]));
  return web;
}
async function start(t, options) {
  const db = openDatabase(':memory:');
  const server = createApiServer({ store: new Store(db), accounts: new Accounts(db) }, { logger: { error() {} }, ...options });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  return server.address().port;
}
// Requête au chemin exact : `fetch` simplifierait lui-même les « .. » avant l'envoi.
const raw = (port, path, method = 'GET') => new Promise((resolve, reject) => {
  const pending = request({ host: '127.0.0.1', port, path, method }, response => {
    const chunks = [];
    response.on('data', chunk => chunks.push(chunk));
    response.on('end', () => resolve({ status: response.statusCode, headers: response.headers, body: Buffer.concat(chunks).toString('utf8') }));
  });
  pending.on('error', reject);
  pending.end();
});

test('the web application is served from the API’s own origin, with revalidation and a strict content policy', async t => {
  const port = await start(t, { webDir: fixture(t) });
  const origin = `http://127.0.0.1:${port}`;

  const home = await fetch(origin + '/');
  assert.deepEqual([home.status, await home.text()], [200, '<!DOCTYPE html><title>VineNote</title>']);
  assert.equal(home.headers.get('content-type'), 'text/html; charset=utf-8');
  assert.equal(home.headers.get('cache-control'), 'no-cache');
  assert.equal(home.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(home.headers.get('x-frame-options'), 'DENY');
  assert.equal(home.headers.get('referrer-policy'), 'no-referrer');
  const policy = home.headers.get('content-security-policy');
  assert.match(policy, /default-src 'self'/);
  assert.match(policy, /script-src 'self' 'wasm-unsafe-eval'(;|$)/); // aucun script en ligne ni d'un autre site
  assert.match(policy, /connect-src 'self' blob:/); // requis par image_picker sur le web pour lire le Blob local
  assert.match(policy, /frame-ancestors 'none'/);

  const script = await fetch(origin + '/main.dart.js');
  assert.deepEqual([script.status, await script.text()], [200, 'console.log("app");']);
  assert.equal(script.headers.get('content-type'), 'text/javascript; charset=utf-8');
  assert.equal(script.headers.get('cache-control'), 'public, max-age=0, must-revalidate');
  assert.equal(script.headers.get('content-security-policy'), null);
  const again = await fetch(origin + '/main.dart.js', { headers: { 'If-None-Match': script.headers.get('etag') } });
  assert.deepEqual([again.status, await again.text()], [304, '']);
  assert.equal((await fetch(origin + '/flutter_service_worker.js')).headers.get('cache-control'), 'no-cache');

  const head = await raw(port, '/main.dart.js', 'HEAD');
  assert.deepEqual([head.status, head.body, head.headers['content-length']], [200, '', '19']);
  const font = await fetch(origin + '/assets/fonts/MaterialIcons-Regular.otf');
  assert.deepEqual([font.headers.get('content-type'), (await font.arrayBuffer()).byteLength], ['font/otf', 4]);
  // Fichier sans extension : servi tel quel, pas confondu avec une page de l'application.
  const notices = await fetch(origin + '/assets/NOTICES');
  assert.deepEqual([notices.headers.get('content-type'), await notices.text()], ['application/octet-stream', 'licences']);
  // Adresse d'une page de l'application : son point d'entrée.
  assert.match(await (await fetch(origin + '/articles/B000000001')).text(), /<title>VineNote<\/title>/);
  assert.equal((await fetch(origin + '/absent.js')).status, 404);
  assert.equal((await fetch(origin + '/', { method: 'POST' })).status, 404);
});

test('static files never reach outside their folder, and never shadow the API', async t => {
  const web = fixture(t);
  const open = await start(t, { webDir: web });
  for (const path of ['/../secret.txt', '/%2e%2e/secret.txt', '/..%2fsecret.txt', '/..%5csecret.txt', '/assets/../../secret.txt',
    '/assets/%2e%2e/%2e%2e/secret.txt', '//secret.txt', '/%00', '/%E0%A4%A', '/assets/..%2f..%2fsecret.txt']) {
    const response = await raw(open, path);
    assert.doesNotMatch(response.body, /hors du dossier/, path);
    assert.ok([404, 200].includes(response.status), `${path} → ${response.status}`);
    if (response.status === 200) assert.match(response.body, /<title>VineNote<\/title>/, path); // au pire, la page d'accueil
  }
  const port = await start(t, { webDir: web, rateLimit: 3 });
  // L'API garde ses adresses et son quota ; les fichiers de l'application n'entament pas ce quota.
  for (let count = 0; count < 3; count++) assert.equal((await raw(port, '/main.dart.js')).status, 200);
  const status = await raw(port, '/v1/status');
  assert.deepEqual([status.status, status.body, status.headers['content-type']], [200, '{"setupRequired":true}', 'application/json; charset=utf-8']);
  assert.equal((await raw(port, '/v1/inconnu')).status, 404);
  assert.equal((await raw(port, '/healthz')).status, 200);
  assert.equal((await raw(port, '/healthz')).status, 429);
  assert.equal((await raw(port, '/main.dart.js')).status, 200);
  // Une page d'un autre site ne peut pas lire ces fichiers par script.
  const foreign = await fetch(`http://127.0.0.1:${port}/main.dart.js`, { headers: { Origin: 'https://evil.example' } });
  assert.equal(foreign.status, 403);
});

test('without a web folder the server only offers the API', async t => {
  const port = await start(t, {});
  const home = await raw(port, '/');
  assert.deepEqual([home.status, home.body], [404, '{"error":"Route inconnue."}']);
  assert.equal((await raw(port, '/healthz')).status, 200);
});
