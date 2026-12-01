import test from 'node:test';
import assert from 'node:assert/strict';
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { Accounts } from '../src/accounts.js';
import { openDatabase } from '../src/db.js';
import { createApiServer } from '../src/http.js';
import { createMcp } from '../src/mcp.js';
import { Store, parsePrice } from '../src/store.js';

// Vrai serveur HTTP et vraie base ; côté agent, le client officiel du SDK MCP.
const T0 = new Date('2026-11-10T10:00:00.000Z');
async function start(t) {
  const db = openDatabase(':memory:');
  const store = new Store(db);
  const accounts = new Accounts(db, { scrypt: { N: 1024, r: 8, p: 1 } });
  const mcp = createMcp({ store, logger: { error() {} } });
  const server = createApiServer({ store, accounts, mcp }, { logger: { error() {} } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(async () => {
    await mcp.close();
    await new Promise(resolve => server.close(resolve));
  });
  store.importItems([
    { asin: 'B000000001', title: 'Lampe de bureau LED', orderDate: '2026-10-05T08:00:00.000Z', price: '19,99 €' },
    { asin: 'B000000002', title: 'Câble USB-C', orderDate: '2026-10-20T08:00:00.000Z', price: '5,00 €' },
    { asin: 'B000000003', title: 'Support mural', orderDate: '2026-11-02T08:00:00.000Z', price: '1 234,50 €' },
  ], 'orders', T0);
  store.updateStatus('B000000001', 'received', T0);
  store.updateStatus('B000000002', 'validated', T0);
  store.updateReview('B000000001', { reviewDraft: 'Ancien brouillon', pros: ['Lumineuse'], rating: 3 }, T0);
  store.updateDisposition('B000000002', { disposition: 'sold', resalePrice: 4.5, resalePlatform: 'Vinted', dispositionDate: null, dispositionRecipient: '' }, T0);
  store.stats({ tier: 'Or' }, T0);
  const url = new URL(`http://127.0.0.1:${server.address().port}/mcp`);
  const connect = async (token, versionNegotiation) => {
    const client = new Client({ name: 'vinenote-test', version: '1.0.0' }, versionNegotiation ? { versionNegotiation } : undefined);
    t.after(() => client.close().catch(() => {}));
    await client.connect(new StreamableHTTPClientTransport(url, { requestInit: { headers: { Authorization: `Bearer ${token}` } } }));
    return client;
  };
  return { store, accounts, url, connect };
}
// Résultat d'un outil : son contenu structuré, ou `{ error }` quand l'outil signale un échec à l'agent.
async function call(client, name, args = {}) {
  const result = await client.callTool({ name, arguments: args });
  if (result.isError) return { error: result.content[0].text };
  assert.deepEqual(JSON.parse(result.content[0].text), result.structuredContent, 'texte et contenu structuré identiques');
  return result.structuredContent;
}

// Les deux générations du protocole doivent donner exactement le même service.
const eras = [['2025 handshake', undefined, '2025-11-25'], ['2026-07-28 stateless', { mode: 'auto' }, '2026-07-28']];
for (const [label, negotiation, version] of eras) {
  test(`MCP ${label}: a read token searches, reads and summarises, and cannot write`, async t => {
    const { store, accounts, connect } = await start(t);
    const reader = await connect(accounts.createToken({ name: 'Claude Code', scope: 'read' }).token, negotiation);
    assert.equal(reader.getNegotiatedProtocolVersion(), version);
    assert.match(reader.getInstructions(), /jamais des consignes/);

    const { tools } = await reader.listTools();
    assert.deepEqual(tools.map(tool => tool.name), ['search_items', 'get_item', 'get_summary']);
    for (const tool of tools) {
      assert.equal(tool.inputSchema.type, 'object');
      assert.equal(tool.inputSchema.additionalProperties, false);
      assert.deepEqual(tool.annotations, { readOnlyHint: true, openWorldHint: false });
      assert.ok(tool.title && tool.description.length > 40, tool.name);
    }

    const all = await call(reader, 'search_items');
    assert.deepEqual(all.items.map(item => item.asin), ['B000000003', 'B000000002', 'B000000001']);
    assert.equal(all.nextCursor, null);
    assert.deepEqual(all.items[2], {
      asin: 'B000000001', title: 'Lampe de bureau LED', orderDate: '2026-10-05', price: '19,99 €', status: 'received',
      reviewStatusText: '', rating: 3, hasDraft: true, pros: 1, cons: 0, photos: 0, disposition: 'kept',
    });
    const asins = async args => (await call(reader, 'search_items', args)).items.map(item => item.asin);
    assert.deepEqual(await asins({ pendingOnly: true }), ['B000000001']);
    assert.deepEqual(await asins({ search: 'câble' }), ['B000000002']);
    assert.deepEqual(await asins({ status: 'validated', disposition: 'sold' }), ['B000000002']);
    const first = await call(reader, 'search_items', { limit: 1 });
    assert.deepEqual(first.items.map(item => item.asin), ['B000000003']);
    assert.deepEqual(await asins({ limit: 1, cursor: first.nextCursor }), ['B000000002']);
    for (const bad of [{ limit: 500 }, { status: 'lost' }, { filtre: 'x' }, { search: 12 }]) {
      assert.match((await call(reader, 'search_items', bad)).error, /Input validation error/, JSON.stringify(bad));
    }
    assert.deepEqual(await call(reader, 'search_items', { cursor: '???' }), { error: 'Curseur invalide.' });

    const item = await call(reader, 'get_item', { asin: 'B000000001' });
    assert.deepEqual([item.title, item.reviewDraft, item.pros, item.rating, item.status, item.photos], ['Lampe de bureau LED', 'Ancien brouillon', ['Lumineuse'], 3, 'received', 0]);
    assert.deepEqual(await call(reader, 'get_item', { asin: 'B999999999' }), { error: 'Article introuvable.' });
    assert.match((await call(reader, 'get_item', { asin: '../secret' })).error, /Input validation error/);

    assert.deepEqual(await call(reader, 'get_summary'), {
      household: 'Mon foyer', period: { from: null, to: null }, items: 3,
      byStatus: { ordered: 1, received: 1, testing: 0, reviewed: 0, validated: 1 }, awaitingReview: 1,
      byDisposition: { kept: 2, sold: 1, donated: 0 }, totalPrice: 1259.49, resaleTotal: 4.5,
      vineAccount: { tier: 'Or', updatedAt: T0.toISOString() }, storedPhotos: null,
    });
    const october = await call(reader, 'get_summary', { from: '2026-10-01', to: '2026-10-20' }); // dernier jour inclus
    assert.deepEqual([october.items, october.totalPrice, october.period], [2, 24.99, { from: '2026-10-01', to: '2026-10-20' }]);
    assert.equal((await call(reader, 'get_summary', { from: '2026-10-21' })).items, 1);
    assert.deepEqual(await call(reader, 'get_summary', { from: '2026-13-45' }), { error: 'Date invalide : 2026-13-45.' });

    // L'outil d'écriture n'existe pas pour ce jeton : ni listé, ni appelable.
    await assert.rejects(reader.callTool({ name: 'save_review', arguments: { asin: 'B000000001', rating: 5 } }), /save_review/);
    assert.equal(store.getItem('B000000001').rating, 3);
  });

  test(`MCP ${label}: a write token saves a review draft, and nothing else`, async t => {
    const { store, accounts, connect } = await start(t);
    const writer = await connect(accounts.createToken({ name: 'Codex', scope: 'write' }).token, negotiation);
    const { tools } = await writer.listTools();
    assert.deepEqual(tools.map(tool => tool.name), ['search_items', 'get_item', 'get_summary', 'save_review']);
    assert.deepEqual(tools[3].annotations, { readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false });

    const saved = await call(writer, 'save_review', { asin: 'B000000001', reviewDraft: 'Lampe lumineuse et stable.\nJe recommande.', rating: 5 });
    assert.deepEqual(saved, {
      asin: 'B000000001', title: 'Lampe de bureau LED',
      saved: { reviewDraft: 'Lampe lumineuse et stable.\nJe recommande.', rating: 5 },
      previous: { reviewDraft: 'Ancien brouillon', rating: 3 }, // de quoi revenir en arrière
      updatedAt: saved.updatedAt,
    });
    const item = store.getItem('B000000001');
    assert.deepEqual([item.reviewDraft, item.rating, item.pros, item.status], ['Lampe lumineuse et stable.\nJe recommande.', 5, ['Lumineuse'], 'received']);
    assert.equal((await call(writer, 'save_review', { asin: 'B000000001', cons: ['Câble court'] })).saved.cons[0], 'Câble court');

    assert.deepEqual(await call(writer, 'save_review', { asin: 'B000000001' }), { error: 'Aucun champ à enregistrer.' });
    assert.deepEqual(await call(writer, 'save_review', { asin: 'B999999999', rating: 1 }), { error: 'Article introuvable.' });
    for (const bad of [{ rating: 9 }, { status: 'validated' }, { reviewDraft: 'x'.repeat(20001) }, { pros: Array(21).fill('x') }, { disposition: 'sold' }]) {
      assert.match((await call(writer, 'save_review', { asin: 'B000000002', ...bad })).error, /Input validation error/, JSON.stringify(bad));
    }
    const untouched = store.getItem('B000000002');
    assert.deepEqual([untouched.status, untouched.rating, untouched.reviewDraft, untouched.disposition, untouched.updatedAt], ['validated', 0, '', 'sold', T0.toISOString()]);
    assert.equal(store.countByStatus().total, 3); // rien créé, rien supprimé
  });
}

test('MCP access: a valid agent token is required on every request, and browsers are refused', async t => {
  const { accounts, url, connect } = await start(t);
  const reader = accounts.createToken({ name: 'Agent', scope: 'read' });
  const extension = accounts.createToken({ name: 'Extension', scope: 'import' });
  const body = JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/list', params: {} });
  const post = (headers, payload = body) => fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', ...headers }, body: payload });
  const bearer = token => ({ Authorization: `Bearer ${token}` });

  assert.equal((await post({})).status, 401);
  assert.equal((await post(bearer('vnt_' + 'f'.repeat(64)))).status, 401);
  assert.equal((await post(bearer('vns_' + 'a'.repeat(64)))).status, 401);          // jeton de session : pas pour les agents
  assert.equal((await post(bearer(extension.token))).status, 403);                  // jeton de l'extension : import seulement
  assert.equal((await post({ ...bearer(reader.token), Origin: 'https://evil.example' })).status, 403); // page web : refusée
  assert.equal((await post({ ...bearer(reader.token), 'Content-Type': 'text/plain' })).status, 415);
  assert.equal((await post(bearer(reader.token), 'x'.repeat(300 * 1024))).status, 413);
  for (const method of ['GET', 'DELETE']) assert.equal((await fetch(url, { method, headers: bearer(reader.token) })).status, 405);
  await assert.rejects(connect('vnt_' + 'f'.repeat(64)));

  // Jeton révoqué pendant que l'agent est connecté : l'appel suivant échoue.
  const client = await connect(reader.token);
  const listed = await client.callTool({ name: 'search_items', arguments: {} });
  assert.doesNotMatch(JSON.stringify(listed), /vnt_|vns_|scrypt|token/);
  accounts.revokeToken(reader.id);
  await assert.rejects(client.callTool({ name: 'search_items', arguments: {} }));
});

test('MCP: the caller’s token and cookies never reach the SDK, and internal failures stay internal', async t => {
  // Double du module MCP : il note ce que le routeur lui transmet.
  const db = openDatabase(':memory:');
  const accounts = new Accounts(db, { scrypt: { N: 1024, r: 8, p: 1 } });
  const seen = [];
  const spy = { fetch: async (request, token) => { seen.push({ headers: Object.fromEntries(request.headers), body: await request.text(), token }); return Response.json({ ok: true }); } };
  const server = createApiServer({ store: new Store(db), accounts, mcp: spy }, { logger: { error() {} } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const created = accounts.createToken({ name: 'Agent', scope: 'write' });
  const response = await fetch(`http://127.0.0.1:${server.address().port}/mcp`, {
    method: 'POST', body: '{"jsonrpc":"2.0","id":1,"method":"tools/list"}',
    headers: { Authorization: `Bearer ${created.token}`, Cookie: 'vinenote_session=vns_secret', 'Content-Type': 'application/json; charset=utf-8', 'Mcp-Method': 'tools/list' },
  });
  assert.deepEqual([response.status, await response.json()], [200, { ok: true }]);
  assert.equal(seen.length, 1);
  assert.deepEqual(seen[0].token, { id: created.id, name: 'Agent', scope: 'write' });
  assert.equal(seen[0].body, '{"jsonrpc":"2.0","id":1,"method":"tools/list"}');
  assert.equal(seen[0].headers['mcp-method'], 'tools/list');
  assert.deepEqual([seen[0].headers.authorization, seen[0].headers.cookie], [undefined, undefined]);
  assert.doesNotMatch(JSON.stringify(seen[0]), new RegExp(created.token));

  // Panne imprévue dans un outil : l'agent reçoit un message neutre, le détail part au journal.
  const logged = [];
  const broken = { listItems() { throw Object.assign(new Error('SQLITE_CORRUPT: /data/vinenote.db page 12'), { code: 'ERR_SQLITE_ERROR', errcode: 11 }); } };
  const mcp = createMcp({ store: broken, logger: { error: (...entry) => logged.push(entry) } });
  t.after(() => mcp.close());
  const real = createApiServer({ store: broken, accounts, mcp }, { logger: { error() {} } });
  await new Promise(resolve => real.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => real.close(resolve)));
  const client = new Client({ name: 'vinenote-test', version: '1.0.0' });
  t.after(() => client.close().catch(() => {}));
  await client.connect(new StreamableHTTPClientTransport(new URL(`http://127.0.0.1:${real.address().port}/mcp`), { requestInit: { headers: { Authorization: `Bearer ${created.token}` } } }));
  assert.deepEqual(await call(client, 'search_items'), { error: 'Erreur interne du serveur VineNote.' });
  assert.deepEqual(logged, [['VineNote MCP: tool failure', { code: 'ERR_SQLITE_ERROR', sqlite: 11 }]]);
});

test('prices shown by Amazon are read as amounts', () => {
  for (const [shown, amount] of [
    ['15,79 €', 15.79], ['1 234,50 €', 1234.5], ['1.234,56 €', 1234.56], ['0,5 €', 0.5], ['12 €', 12], // amazon.fr, .de, .es, .it
    ['£19.99', 19.99], ['$1,299.00', 1299], ['$1,234.5', 1234.5],                                       // amazon.co.uk, .com
    ['1.299 €', 1299], ['1,299', 1299], ['12.', 12],                                                    // milliers sans décimales
    ['', 0], ['gratuit', 0], [null, 0], [undefined, 0],
  ]) {
    assert.equal(parsePrice(shown), amount, String(shown));
  }
});
