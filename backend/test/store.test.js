import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { MIGRATIONS, migrate, openDatabase } from '../src/db.js';
import { Store } from '../src/store.js';
import { validateDisposition, validateItems, validateReview, validateStatus } from '../src/validation.js';

// Vraie base SQLite en mémoire : aucun double du moteur.
function open(options) {
  const db = openDatabase(':memory:');
  return { db, store: new Store(db, options) };
}
const at = iso => new Date(iso);
const [T0, T1, T2, T3] = ['2026-11-01', '2026-11-02', '2026-11-03', '2026-11-04'].map(day => at(`${day}T10:00:00.000Z`));
const iso = date => date.toISOString();
const order = (asin, extra = {}) => ({ asin, title: `Article ${asin}`, orderDate: '2026-10-20T08:00:00Z', price: '19,00 €', ...extra });
const orders = (...list) => validateItems({ items: list }, 'orders');
const reviews = (...list) => validateItems({ items: list }, 'reviews');

test('schema: created once, kept on reopen, failed migration leaves nothing, newer schema refused', t => {
  const dir = mkdtempSync(join(tmpdir(), 'vinenote-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'data', 'vinenote.db');
  let db = openDatabase(file); // crée aussi le dossier
  assert.equal(db.prepare('PRAGMA user_version').get().user_version, MIGRATIONS.length);
  assert.equal(db.prepare('PRAGMA journal_mode').get().journal_mode, 'wal');
  new Store(db).importItems(orders(order('B000000001')), 'orders', T0);
  db.close();

  db = openDatabase(file);
  assert.equal(new Store(db).getItem('B000000001').title, 'Article B000000001');
  assert.throws(() => migrate(db, [...MIGRATIONS, 'CREATE TABLE extra (id INTEGER); THIS IS NOT SQL;']));
  assert.equal(db.prepare("SELECT COUNT(*) AS n FROM sqlite_master WHERE name = 'extra'").get().n, 0);
  assert.equal(db.prepare('PRAGMA user_version').get().user_version, MIGRATIONS.length);
  db.exec('PRAGMA user_version = 99');
  db.close();
  assert.throws(() => openDatabase(file), /plus récent/);
});

test('the table itself refuses malformed rows written by another tool', () => {
  const { db } = open();
  const insert = values => db.prepare(`INSERT INTO items (asin, title, order_date, created_at, updated_at${values.extra ? `, ${values.extra[0]}` : ''})
    VALUES (?, 'x', ?, ?, ?${values.extra ? ', ?' : ''})`).run(values.asin, values.date, iso(T0), iso(T0), ...(values.extra ? [values.extra[1]] : []));
  insert({ asin: 'B000000001', date: iso(T0) });
  for (const bad of [
    { asin: 'b000000002', date: iso(T0) }, { asin: 'B00', date: iso(T0) },
    { asin: 'B000000003', date: '2026-1-5' }, { asin: 'B000000004', date: '01/11/2026' },
    { asin: 'B000000005', date: iso(T0), extra: ['status', 'lost'] },
    { asin: 'B000000006', date: iso(T0), extra: ['rating', 6] },
    { asin: 'B000000007', date: iso(T0), extra: ['pros', 'pas du JSON'] },
    { asin: 'B000000008', date: iso(T0), extra: ['resale_price', -1] },
  ]) assert.throws(() => insert(bad), { code: 'ERR_SQLITE_ERROR' }, JSON.stringify(bad));
});

test('import: counts, idempotent rescans, user fields never overwritten', () => {
  const { store } = open();
  assert.deepEqual(store.importItems(orders(order('B000000001'), order('B000000002')), 'orders', T0),
    { insertedCount: 2, updatedCount: 0, unchangedCount: 0, acceptedCount: 2 });
  assert.deepEqual(store.getItem('B000000001'), {
    asin: 'B000000001', title: 'Article B000000001', imageUrl: '', orderDate: '2026-10-20T08:00:00.000Z', price: '19,00 €',
    status: 'ordered', qualityRating: '', reviewStatusText: '', reviewUrl: '', rating: 0, pros: [], cons: [], reviewDraft: '',
    aiReview: '', aiReviewRequestedAt: null, aiReviewPrompt: '', aiReviewUpdatedAt: null,
    disposition: 'kept', resalePrice: null, resalePlatform: '', dispositionDate: null, dispositionRecipient: '',
    validatedAt: null, photosPurgedAt: null, createdAt: iso(T0), updatedAt: iso(T0), photos: [],
  });
  assert.equal(store.getItem('B999999999'), null);

  // Rescan identique : aucune écriture, la date de mise à jour ne bouge pas.
  assert.deepEqual(store.importItems(orders(order('B000000001'), order('B000000002')), 'orders', T1),
    { insertedCount: 0, updatedCount: 0, unchangedCount: 2, acceptedCount: 2 });
  assert.equal(store.getItem('B000000001').updatedAt, iso(T0));

  store.updateReview('B000000001', validateReview({ reviewDraft: 'Mon avis', pros: ['Solide'], rating: 4 }), T1);
  assert.deepEqual(store.importItems(orders(order('B000000001', { title: 'Nouveau titre' }), order('B000000002')), 'orders', T2),
    { insertedCount: 0, updatedCount: 1, unchangedCount: 1, acceptedCount: 2 });
  const item = store.getItem('B000000001');
  assert.deepEqual([item.title, item.reviewDraft, item.pros, item.rating, item.updatedAt], ['Nouveau titre', 'Mon avis', ['Solide'], 4, iso(T2)]);
});

test('import reviews: atomic batch, first validation kept, corrections applied', () => {
  const { store } = open();
  store.importItems(orders(order('B000000001'), order('B000000002')), 'orders', T0);
  // Avis d'un article inconnu sans date : 409, et rien du lot n'est écrit.
  assert.throws(() => store.importItems(reviews({ asin: 'B000000001', isApproved: true }, { asin: 'B000000009', isApproved: false }), 'reviews', T1), { status: 409 });
  assert.equal(store.getItem('B000000001').status, 'ordered');
  assert.equal(store.getItem('B000000009'), null);

  assert.deepEqual(store.importItems(reviews(
    { asin: 'B000000001', isApproved: true, reviewStatusText: 'Approuvé' },
    { asin: 'B000000002', isApproved: false },
    { asin: 'B000000009', isApproved: true, orderDate: '2026-10-01T08:00:00Z' }, // inconnu mais daté : créé
  ), 'reviews', T1), { insertedCount: 1, updatedCount: 2, unchangedCount: 0, acceptedCount: 3 });
  assert.deepEqual([store.getItem('B000000001').status, store.getItem('B000000001').validatedAt], ['validated', iso(T1)]);
  assert.deepEqual([store.getItem('B000000002').status, store.getItem('B000000002').validatedAt], ['reviewed', null]);
  assert.deepEqual([store.getItem('B000000009').status, store.getItem('B000000009').title], ['validated', 'Article Vine']);

  // Amazon revient sur une approbation, puis la rétablit : la première date de validation reste.
  store.importItems(reviews({ asin: 'B000000001', isApproved: false }), 'reviews', T2);
  assert.deepEqual([store.getItem('B000000001').status, store.getItem('B000000001').validatedAt], ['reviewed', iso(T1)]);
  store.importItems(reviews({ asin: 'B000000001', isApproved: true }), 'reviews', T3);
  assert.deepEqual([store.getItem('B000000001').status, store.getItem('B000000001').validatedAt], ['validated', iso(T1)]);
});

test('import: daily limit counts accepted items per day and rejects the whole batch', () => {
  const { store } = open({ dailyItemLimit: 3 });
  store.importItems(orders(order('B000000001'), order('B000000002')), 'orders', T0);
  assert.throws(() => store.importItems(orders(order('B000000003'), order('B000000004')), 'orders', T0), { status: 429 });
  assert.deepEqual(store.asins().asins, ['B000000001', 'B000000002']);
  store.importItems(orders(order('B000000003')), 'orders', T0); // 3 sur 3
  assert.throws(() => store.importItems(orders(order('B000000004')), 'orders', T0), { status: 429 });
  store.importItems(orders(order('B000000004'), order('B000000005')), 'orders', T1); // nouveau jour
  assert.equal(store.countByStatus().total, 5);
});

test('pending list: delivered when listed, reviewed only when it leaves the list', () => {
  const { store } = open();
  const asins = [1, 2, 3, 4, 5, 6].map(n => `B00000000${n}`);
  store.importItems(orders(...asins.map(asin => order(asin))), 'orders', T0);
  // Premier relevé : 3, 4 et 6 attendent leur avis.
  assert.deepEqual(store.reconcilePending([asins[2], asins[3], asins[5]], T1), { pendingCount: 3, receivedCount: 3, reviewedCount: 0 });
  store.updateStatus(asins[2], 'testing', T1);
  store.updateStatus(asins[4], 'reviewed', T1);
  store.updateStatus(asins[5], 'validated', T1);
  // Second relevé : 2 apparaît, 4 a disparu.
  assert.deepEqual(store.reconcilePending([asins[1], asins[2], asins[4]], T2), { pendingCount: 3, receivedCount: 1, reviewedCount: 1 });
  const state = asin => { const item = store.getItem(asin); return [item.status, item.reviewStatusText, item.updatedAt]; };
  assert.deepEqual(state(asins[0]), ['ordered', '', iso(T0)]);                      // pas livré : jamais touché
  assert.deepEqual(state(asins[1]), ['received', 'Pas encore examiné', iso(T2)]);   // dans la liste : livré
  assert.deepEqual(state(asins[2]), ['testing', 'Pas encore examiné', iso(T1)]);    // toujours listé
  assert.deepEqual(state(asins[3]), ['reviewed', 'Avis envoyé', iso(T2)]);          // vu puis disparu
  assert.deepEqual(state(asins[4]), ['reviewed', '', iso(T1)]);                     // brouillon de l'app : intact
  assert.deepEqual(state(asins[5]), ['validated', 'Pas encore examiné', iso(T1)]);  // jamais rétrogradé
});

test('account stats: merged, rewritten only when they change', () => {
  const { store } = open();
  assert.equal(store.accountStats(), null);
  assert.deepEqual(store.stats({ tier: 'Or', totalReviews: 80 }, T0), { updated: true });
  assert.deepEqual(store.stats({ tier: 'Or' }, T1), { updated: false });
  assert.deepEqual(store.accountStats(), { tier: 'Or', totalReviews: 80, updatedAt: iso(T0) });
  assert.deepEqual(store.stats({ totalReviews: 81 }, T2), { updated: true });
  assert.deepEqual(store.accountStats(), { tier: 'Or', totalReviews: 81, updatedAt: iso(T2) });
});

test('ASIN listing for the extension is paginated by 500', () => {
  const { store } = open();
  const all = Array.from({ length: 501 }, (_, index) => `B${String(index).padStart(9, '0')}`);
  for (let start = 0; start < all.length; start += 100) {
    store.importItems(all.slice(start, start + 100).map(asin => ({ asin, title: 'x', orderDate: iso(T0) })), 'orders', T0);
  }
  const first = store.asins();
  assert.deepEqual([first.asins.length, first.nextCursor], [500, all[499]]);
  assert.deepEqual(store.asins(first.nextCursor), { asins: [all[500]], nextCursor: null });
});

test('item list: newest first, stable pages, filters, search and counts', () => {
  const { store } = open();
  const rows = [
    ['B000000001', '2026-10-01', 'Lampe de bureau LED'], ['B000000002', '2026-10-02', 'Câble USB-C 100%'],
    ['B000000003', '2026-10-02', 'Chargeur 100 W'], ['B000000004', '2026-10-03', 'Support_mural'],
    ['B000000005', '2026-10-04', 'Support mural'],
  ];
  store.importItems(orders(...rows.map(([asin, day, title]) => order(asin, { title, orderDate: `${day}T08:00:00Z` }))), 'orders', T0);
  const page = options => { const result = store.listItems(options); return [result.items.map(item => item.asin.slice(-1)).join(''), result.nextCursor]; };

  assert.deepEqual(page(), ['54321', null]); // à date égale, l'ASIN départage
  const [first, cursor1] = page({ limit: 2 });
  const [second, cursor2] = page({ limit: 2, cursor: cursor1 });
  const [third, cursor3] = page({ limit: 2, cursor: cursor2 });
  assert.deepEqual([first, second, third, cursor3], ['54', '32', '1', null]);
  // Une commande arrivée entre deux pages ne décale pas la suite.
  store.importItems(orders(order('B000000006', { orderDate: '2026-10-05T08:00:00Z' })), 'orders', T1);
  assert.equal(page({ limit: 2, cursor: cursor1 })[0], '32');
  for (const bad of ['???', Buffer.from('{"a":1}').toString('base64url'), Buffer.from('[1,2]').toString('base64url')]) {
    assert.throws(() => store.listItems({ cursor: bad }), { status: 400 });
  }

  store.updateStatus('B000000001', 'received', T1);
  store.updateStatus('B000000002', 'testing', T1);
  store.updateStatus('B000000003', 'validated', T1);
  store.updateDisposition('B000000004', validateDisposition({ disposition: 'sold', resalePrice: 12.5, resalePlatform: 'Vinted' }), T1);
  assert.equal(page({ status: 'validated' })[0], '3');
  assert.equal(page({ pendingOnly: true })[0], '21');
  assert.equal(page({ disposition: 'sold' })[0], '4');
  assert.equal(page({ status: 'ordered', disposition: 'kept' })[0], '65');
  assert.deepEqual(store.countByStatus(), { total: 6, ordered: 3, received: 1, testing: 1, reviewed: 0, validated: 1 });

  assert.equal(page({ search: 'lampe' })[0], '1');       // casse ignorée
  assert.equal(page({ search: '100%' })[0], '2');        // % et _ sont du texte, pas des jokers
  assert.equal(page({ search: 'support_' })[0], '4');
  assert.equal(page({ search: 'support' })[0], '54');
  assert.equal(page({ search: 'b000000003' })[0], '3');  // ASIN exact
  assert.equal(page({ search: 'introuvable' })[0], '');
});

test('member edits: partial review, first validation date, disposition replaces itself', () => {
  const { store } = open();
  store.importItems(orders(order('B000000001')), 'orders', T0);

  let item = store.updateReview('B000000001', validateReview({ reviewDraft: '  Très bien.\n', rating: 5 }), T1);
  assert.deepEqual([item.reviewDraft, item.rating, item.pros, item.updatedAt], ['  Très bien.\n', 5, [], iso(T1)]);
  item = store.updateReview('B000000001', validateReview({ pros: ['Solide', 'Léger'], cons: [] }), T2);
  assert.deepEqual([item.reviewDraft, item.pros, item.updatedAt], ['  Très bien.\n', ['Solide', 'Léger'], iso(T2)]);
  // Enregistrement automatique sans changement : rien n'est réécrit.
  assert.equal(store.updateReview('B000000001', validateReview({ pros: ['Solide', 'Léger'], rating: 5 }), T3).updatedAt, iso(T2));

  assert.equal(store.updateStatus('B000000001', validateStatus('validated'), T2).validatedAt, iso(T2));
  assert.equal(store.updateStatus('B000000001', 'validated', T3).updatedAt, iso(T2));
  item = store.updateStatus('B000000001', 'reviewed', T3);
  assert.deepEqual([item.status, item.validatedAt], ['reviewed', iso(T2)]);
  assert.equal(store.updateStatus('B000000001', 'validated', at('2026-11-05T10:00:00.000Z')).validatedAt, iso(T2));

  item = store.updateDisposition('B000000001', validateDisposition({ disposition: 'sold', resalePrice: 12.5, resalePlatform: ' Vinted ', dispositionDate: '2026-11-02T00:00:00+01:00' }), T3);
  assert.deepEqual([item.disposition, item.resalePrice, item.resalePlatform, item.dispositionDate], ['sold', 12.5, 'Vinted', '2026-11-01T23:00:00.000Z']);
  item = store.updateDisposition('B000000001', validateDisposition({ disposition: 'donated', dispositionRecipient: 'Emmaüs' }), T3);
  assert.deepEqual([item.disposition, item.resalePrice, item.resalePlatform, item.dispositionRecipient, item.dispositionDate], ['donated', null, '', 'Emmaüs', iso(T3)]);
  item = store.updateDisposition('B000000001', validateDisposition({ disposition: 'kept', dispositionRecipient: 'ignoré' }), T3);
  assert.deepEqual([item.disposition, item.dispositionRecipient, item.dispositionDate], ['kept', '', null]);

  assert.throws(() => store.updateReview('B999999999', validateReview({ rating: 1 })), { status: 404 });
  assert.throws(() => store.updateStatus('B999999999', 'received'), { status: 404 });
  assert.equal(store.deleteItem('B000000001'), true);
  assert.equal(store.deleteItem('B000000001'), false);
  assert.equal(store.getItem('B000000001'), null);
});

test('member edits are bounded before they reach the table', () => {
  for (const bad of [
    {}, { rating: 6 }, { rating: 2.5 }, { rating: '4' }, { reviewDraft: 'x'.repeat(20001) }, { reviewDraft: 'nul\u0000' },
    { pros: Array(21).fill('x') }, { cons: ['x'.repeat(501)] }, { pros: [1] }, { pros: 'texte' }, { status: 'validated' }, [],
  ]) assert.throws(() => validateReview(bad), { status: 400 }, JSON.stringify(bad));
  assert.deepEqual(validateReview({ pros: Array(20).fill('x'.repeat(500)), reviewDraft: 'x'.repeat(20000) }).pros.length, 20);
  for (const bad of [
    {}, { disposition: 'lost' }, { disposition: 'sold', resalePrice: -1 }, { disposition: 'sold', resalePrice: 1000001 },
    { disposition: 'sold', resalePrice: '12' }, { disposition: 'sold', resalePlatform: 'x'.repeat(121) },
    { disposition: 'donated', dispositionRecipient: 'x'.repeat(251) }, { disposition: 'sold', dispositionDate: '02/11/2026' },
    { disposition: 'sold', dispositionDate: '2099-01-01T00:00:00Z' }, { disposition: 'kept', owner: 'x' },
  ]) assert.throws(() => validateDisposition(bad), { status: 400 }, JSON.stringify(bad));
  for (const bad of ['lost', '', null, 'VALIDATED']) assert.throws(() => validateStatus(bad), { status: 400 });
});

test('household: default name, renamed by the administrator, stats attached', () => {
  const { store } = open();
  const base = { geminiConfigured: false, geminiModel: 'gemini-2.5-flash', geminiKeyHint: '' };
  assert.deepEqual(store.household(), { name: 'Mon foyer', aiReviewPrompt: '', ...base, accountStats: null });
  store.stats({ tier: 'Or' }, T0);
  assert.deepEqual(store.renameHousehold('Famille Martin'), { name: 'Famille Martin', aiReviewPrompt: '', ...base, accountStats: { tier: 'Or', updatedAt: iso(T0) } });
  assert.equal(store.updateHousehold({ aiReviewPrompt: 'Style sobre.' }).aiReviewPrompt, 'Style sobre.');
});
