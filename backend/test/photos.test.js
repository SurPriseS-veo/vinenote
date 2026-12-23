import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { PassThrough } from 'node:stream';
import { openDatabase } from '../src/db.js';
import { exportEntries } from '../src/export.js';
import { Photos } from '../src/photos.js';
import { Store } from '../src/store.js';
import { writeZip } from '../src/zip.js';
import { jpeg, readZip } from './support.js';

// Vraie base en mémoire et vrais fichiers dans un dossier temporaire, retiré après chaque test.
function open(t) {
  const root = mkdtempSync(join(tmpdir(), 'vinenote-photos-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const db = openDatabase(':memory:');
  const dir = join(root, 'photos');
  return { db, dir, store: new Store(db), photos: new Photos(db, dir) };
}
const onDisk = dir => (existsSync(dir) ? readdirSync(dir, { recursive: true }).filter(name => /\.(jpg|tmp)$/.test(name)).length : 0);
const DAY = 24 * 60 * 60 * 1000;
const NOW = new Date('2026-11-30T12:00:00.000Z');
const ago = days => new Date(NOW.getTime() - days * DAY);
const iso = date => date.toISOString();
const order = asin => ({ asin, title: `Article ${asin}`, orderDate: '2026-01-10T08:00:00.000Z' });

test('photos: stored once on disk, listed on their item, capped at ten, refused cleanly', async t => {
  const { store, photos, dir } = open(t);
  store.importItems([order('B000000001')], 'orders', ago(10));
  const picture = jpeg(4096);
  const id = await photos.add('B000000001', picture, null, ago(5));
  assert.match(id, /^[a-f0-9]{32}$/);
  assert.deepEqual(readFileSync(photos.file(id)), picture);
  assert.equal(photos.file(id), join(dir, id.slice(0, 2), `${id}.jpg`));
  const item = store.getItem('B000000001');
  assert.deepEqual([item.photos, item.updatedAt], [[{ id, sizeBytes: 4096, createdAt: iso(ago(5)) }], iso(ago(5))]);
  assert.deepEqual(store.listItems().items[0].photos, item.photos);
  assert.deepEqual(photos.find(id), { id, asin: 'B000000001', sizeBytes: 4096, createdAt: iso(ago(5)), file: photos.file(id) });

  for (const bad of [Buffer.from('<html>'), Buffer.from([0xff, 0xd8]), jpeg(5 * 1024 * 1024 + 1), 'texte', null]) {
    await assert.rejects(photos.add('B000000001', bad), { status: 400 });
  }
  await assert.rejects(photos.add('B999999999', picture), { status: 404 });
  for (let count = 1; count < 9; count++) await photos.add('B000000001', jpeg(100 + count));
  // Deux envois en même temps pour la dernière place : un seul passe, l'autre ne laisse pas son fichier.
  const race = await Promise.allSettled([photos.add('B000000001', jpeg(109)), photos.add('B000000001', jpeg(109))]);
  assert.deepEqual(race.map(result => result.status).sort(), ['fulfilled', 'rejected']);
  assert.equal(race.find(result => result.status === 'rejected').reason.status, 409);
  await assert.rejects(photos.add('B000000001', picture), { status: 409 });
  // Aucun refus ne laisse de fichier derrière lui.
  assert.equal(onDisk(dir), 10);
  assert.deepEqual(photos.usage(), { photos: 10, bytes: 4096 + [1, 2, 3, 4, 5, 6, 7, 8, 9].reduce((total, n) => total + 100 + n, 0) });
  for (const bad of ['0'.repeat(32), 'A'.repeat(32), '../x', '', null]) assert.throws(() => photos.find(bad), { status: 404 });
});

test('photos added at the same instant keep the order they were added in', async t => {
  const { store, photos } = open(t);
  store.importItems([order('B000000001'), order('B000000002')], 'orders', ago(10));
  // Six photos au même instant : sans départage, leur ordre serait celui de leurs identifiants,
  // tirés au hasard, soit le bon une fois sur 720.
  const ids = [];
  for (let index = 0; index < 6; index++) ids.push(await photos.add('B000000001', jpeg(100 + index), null, NOW));
  const listed = store.getItem('B000000001').photos;
  assert.deepEqual(listed.map(photo => photo.id), ids);
  assert.deepEqual(listed.map(photo => photo.createdAt), [0, 1, 2, 3, 4, 5].map(ms => iso(new Date(NOW.getTime() + ms))));
  assert.deepEqual(store.listItems().items.find(item => item.asin === 'B000000001').photos, listed);
  // La date de l'article, elle, reste celle de l'écriture : elle sert de repère aux relectures.
  assert.equal(store.getItem('B000000001').updatedAt, iso(NOW));

  // Une photo datée d'avant les autres se range quand même après elles : l'ordre d'ajout prime.
  const late = await photos.add('B000000001', jpeg(200), null, ago(1));
  assert.equal(store.getItem('B000000001').photos.at(-1).id, late);
  // Les photos d'un autre article ne décalent rien.
  await photos.add('B000000002', jpeg(300), null, NOW);
  assert.equal(store.getItem('B000000002').photos[0].createdAt, iso(NOW));
});

test('removing a photo deletes its file; an item that still has photos cannot be deleted', async t => {
  const { store, photos, dir } = open(t);
  store.importItems([order('B000000001')], 'orders', ago(10));
  const first = await photos.add('B000000001', jpeg(1000), null, ago(5));
  const second = await photos.add('B000000001', jpeg(2000), null, ago(4));
  assert.throws(() => store.deleteItem('B000000001'), { status: 409 });

  assert.equal(await photos.remove(first, ago(3)), 'B000000001');
  assert.equal(existsSync(photos.file(first)), false);
  const item = store.getItem('B000000001');
  assert.deepEqual([item.photos.map(photo => photo.id), item.updatedAt], [[second], iso(ago(3))]);
  await assert.rejects(photos.remove(first), { status: 404 });
  await photos.remove(second);
  assert.equal(onDisk(dir), 0);
  assert.equal(store.deleteItem('B000000001'), true);
});

test('cleanup: only photos of items validated for more than X days; previewed first, texts kept', async t => {
  const { store, photos } = open(t);
  store.importItems(['B000000001', 'B000000002', 'B000000003', 'B000000004'].map(order), 'orders', ago(300));
  store.updateReview('B000000001', { reviewDraft: 'Mon avis', pros: ['Solide'] }, ago(250));
  store.updateStatus('B000000001', 'validated', ago(200)); // validé il y a longtemps, avec photos
  store.updateStatus('B000000002', 'validated', ago(100)); // validé trop récemment
  store.updateStatus('B000000003', 'received', ago(250));  // vieille photo, avis pas encore validé
  store.updateStatus('B000000004', 'validated', ago(200)); // validé il y a longtemps, sans photo
  const old = [await photos.add('B000000001', jpeg(1000), null, ago(260)), await photos.add('B000000001', jpeg(2000), null, ago(259))];
  const recent = await photos.add('B000000002', jpeg(3000), null, ago(110));
  const pending = await photos.add('B000000003', jpeg(4000), null, ago(260));

  assert.deepEqual(photos.cleanupPreview(180, NOW), { days: 180, photos: 2, bytes: 3000, items: 1 });
  assert.deepEqual(photos.cleanupPreview(365, NOW), { days: 365, photos: 0, bytes: 0, items: 0 });
  assert.deepEqual(photos.cleanupPreview(90, NOW), { days: 90, photos: 3, bytes: 6000, items: 2 });
  assert.deepEqual(photos.usage(), { photos: 4, bytes: 10000 }); // l'aperçu ne supprime rien

  assert.deepEqual(await photos.cleanup(180, NOW), { days: 180, photos: 2, bytes: 3000, items: 1, leftover: 0 });
  for (const id of old) assert.equal(existsSync(photos.file(id)), false);
  for (const id of [recent, pending]) assert.equal(existsSync(photos.file(id)), true);
  const cleaned = store.getItem('B000000001');
  assert.deepEqual([cleaned.photos, cleaned.photosPurgedAt, cleaned.updatedAt, cleaned.reviewDraft, cleaned.pros, cleaned.status],
    [[], iso(NOW), iso(NOW), 'Mon avis', ['Solide'], 'validated']);
  assert.deepEqual([store.getItem('B000000004').photosPurgedAt, store.getItem('B000000004').updatedAt], [null, iso(ago(200))]);
  assert.equal(store.getItem('B000000002').photos.length, 1);
  assert.equal(store.getItem('B000000003').photos.length, 1);
  assert.deepEqual(await photos.cleanup(180, NOW), { days: 180, photos: 0, bytes: 0, items: 0, leftover: 0 });

  // Une nouvelle photo sur un article nettoyé efface la mention du nettoyage.
  await photos.add('B000000001', jpeg(500), null, NOW);
  assert.equal(store.getItem('B000000001').photosPurgedAt, null);
});

test('sweep: files without a row go after an hour; known and recent files stay', async t => {
  const { store, photos, dir } = open(t);
  assert.equal(await photos.sweep(), 0); // dossier pas encore créé
  store.importItems([order('B000000001')], 'orders', ago(10));
  const known = await photos.add('B000000001', jpeg(1000));
  const plant = (name, hoursOld) => {
    const file = join(dir, name.slice(0, 2), name);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, jpeg(64));
    const then = new Date(Date.now() - hoursOld * 60 * 60 * 1000);
    utimesSync(file, then, then);
    return file;
  };
  const orphan = plant(`${'ab'.repeat(16)}.jpg`, 3);
  const interrupted = plant(`${'cd'.repeat(16)}.jpg.tmp`, 3);
  const uploading = plant(`${'ef'.repeat(16)}.jpg`, 0);
  utimesSync(photos.file(known), new Date(Date.now() - 5 * 60 * 60 * 1000), new Date(Date.now() - 5 * 60 * 60 * 1000));

  assert.equal(await photos.sweep(), 2);
  assert.deepEqual([orphan, interrupted, uploading, photos.file(known)].map(file => existsSync(file)), [false, false, true, true]);
  assert.equal(await photos.sweep(), 0);
});

test('export: the whole household in one archive, readable without VineNote', async t => {
  const { store, photos } = open(t);
  store.renameHousehold('Famille Martin');
  store.updateGeminiConfig({ apiKey: 'export-should-never-contain-9876', model: 'gemini-2.5-pro' });
  store.importItems([order('B000000001'), order('B000000002')], 'orders', ago(10));
  store.updateReview('B000000001', { reviewDraft: 'Très bien.', rating: 5 }, ago(5));
  const pictures = [jpeg(1000, 1), jpeg(2000, 2), jpeg(3000, 3)];
  const ids = [];
  for (const [index, picture] of pictures.entries()) ids.push(await photos.add(index < 2 ? 'B000000001' : 'B000000002', picture, null, ago(4 - index)));
  rmSync(photos.file(ids[2])); // fichier perdu sur le disque

  const output = new PassThrough();
  const chunks = [];
  output.on('data', bytes => chunks.push(bytes));
  await writeZip(output, exportEntries({ store, photos, exportedBy: 'alice', now: NOW }));
  const files = readZip(Buffer.concat(chunks));
  const json = name => JSON.parse(files.get(name).toString('utf8'));

  assert.deepEqual([...files.keys()], ['export.json', 'foyer.json', 'articles.json',
    `photos/B000000001/01-${ids[0]}.jpg`, `photos/B000000001/02-${ids[1]}.jpg`, 'photos-manquantes.json']);
  assert.deepEqual(json('export.json'), { application: 'VineNote', format: 1, exportedAt: iso(NOW), exportedBy: 'alice', items: 2, photos: 3 });
  assert.deepEqual(json('foyer.json'), { name: 'Famille Martin', aiReviewPrompt: '', accountStats: null });
  assert.deepEqual(json('articles.json'), store.allItems());
  assert.equal(json('articles.json').find(item => item.asin === 'B000000001').reviewDraft, 'Très bien.');
  assert.deepEqual(files.get(`photos/B000000001/01-${ids[0]}.jpg`), pictures[0]);
  assert.deepEqual(files.get(`photos/B000000001/02-${ids[1]}.jpg`), pictures[1]);
  assert.deepEqual(json('photos-manquantes.json'), [`photos/B000000002/01-${ids[2]}.jpg`]);
});
