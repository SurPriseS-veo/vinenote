const test = require('node:test');
const assert = require('node:assert/strict');
const { extractPage, parseDateToIso, reviewEvidence } = require('../scripts/parsers.js');
const { validateConfig, amazonUrl } = require('../scripts/shared.js');
const { extractAccountStatsFromDOM } = require('../scripts/account-parser.js');
const { documentFixture, row } = require('./fixtures/dom.js');
const fixtures = require('./fixtures/pages.json');
const base = 'https://www.amazon.fr/vine/orders?page=1';
const parse = fixture => extractPage(documentFixture(fixture), fixture.kind, base);

test('French dates are stable; absent, invalid and ambiguous dates never become today', () => {
  assert.equal(parseDateToIso('24 sept. 2026'), '2026-09-24T12:00:00.000Z');
  assert.equal(parseDateToIso('29/02/2024'), '2024-02-29T12:00:00.000Z');
  assert.equal(parseDateToIso('09/24/2026', 'www.amazon.com'), '2026-09-24T12:00:00.000Z');
  assert.equal(parseDateToIso('09/10/2026', 'www.amazon.ca'), null);
  for (const date of ['', '31/02/2026', '29/02/2026', '12/14/2026', '09/24/26', 'unknown']) assert.equal(parseDateToIso(date), null);
});
test('orders fixture produces a dated order and explicit terminal page', () => {
  const result = parse(fixtures.orders);
  assert.equal(result.items.length, 1); assert.equal(result.items[0].price, '29,99 €');
  assert.equal(result.nextUrl, null); assert.equal(result.complete, true);
});
test('the title is read once, in full, with the HTML entities Amazon leaves in it', () => {
  const titles = rows => parse({ ...fixtures.orders, rows: rows.map((entry, index) => ({ asin: `B00000001${index}`, date: '24/09/2026', ...entry })) }).items.map(item => item.title);
  assert.deepEqual(titles([
    { title: 'Lampe de test' },                                                                  // présentation simple : le texte du lien
    { fullTitle: 'Matelas 135 x 190 cm : 7 zones' },                                             // titre entier, puis sa copie affichée
    { fullTitle: 'Coffret Visage &amp; Mains | Routine complète', cutTitle: 'Coffret Visage & Mains…' }, // copie coupée, entité laissée
    { fullTitle: 'Balais d&#39;Essuie-Glace &quot;VSK30&quot; &#x2B; 600&nbsp;mm &lt;AV&gt;' },
    { title: 'Housse 2 placesHousse 2 places' },                                                 // autre présentation qui répète le titre
    { title: 'Café &amp;amp; thé &#0; &#xD800; &inconnu;' },                                     // une seule conversion, rien d'inventé
  ]), ['Lampe de test', 'Matelas 135 x 190 cm : 7 zones', 'Coffret Visage & Mains | Routine complète',
    'Balais d\'Essuie-Glace "VSK30" + 600 mm <AV>', 'Housse 2 places', 'Café &amp; thé &#0; &#xD800; &inconnu;']);
  // Un titre que rien ne répète, ou trop court pour en juger, n'est pas raccourci.
  assert.deepEqual(titles([{ title: 'Lot de 2 Lot de 3' }, { title: 'bonbon' }, { title: 'AA' }]), ['Lot de 2 Lot de 3', 'bonbon', 'AA']);
});
test('only positive approval evidence becomes approved', () => {
  assert.equal(parse(fixtures.approved).items[0].isApproved, true);
  assert.equal(parse(fixtures.pending).items[0].isApproved, false);
  assert.throws(() => parse(fixtures.unknown), /incomplète/);
  const rejected = parse(fixtures.rejected).items[0];
  assert.equal(rejected.isApproved, false); assert.equal(rejected.reviewStatusText, 'Non approuvé'); assert.equal(rejected.reviewUrl, undefined);
  const mixed = parse({ ...fixtures.approved, rows: [...fixtures.approved.rows, { asin: 'B000000006', title: 'Huile', date: '01/10/2026', status: 'Non approuvé', quality: 'En attente' }] });
  assert.deepEqual(mixed.items.map(item => [item.asin, item.isApproved]), [['B000000002', true], ['B000000006', false]]);
  assert.equal(reviewEvidence(row({ asin: 'B000000001', title: 'Approved', reviewUrl: '/gp/customer-reviews/R1234' }), base).isApproved, true);
  assert.equal(reviewEvidence(row({ asin: 'B000000001', reviewUrl: 'https://evil.example/gp/customer-reviews/R1234' }), base), null);
  assert.equal(reviewEvidence(row({ asin: 'B000000001', status: 'En attente d’approbation. En savoir plus', reviewUrl: '/gp/customer-reviews/R1234' }), base).isApproved, false);
});
test('missing rows, date, pagination and changed markup fail closed', () => {
  assert.throws(() => parse(fixtures.broken), /incomplète/);
  assert.throws(() => parse({ ...fixtures.orders, last: false }), /pagination/);
  assert.throws(() => parse({ ...fixtures.orders, missingTable: true }), /non reconnu/);
  assert.throws(() => parse({ ...fixtures.orders, rows: [{ asin: 'B000000001', date: '' }] }), /incomplète/);
  assert.throws(() => parse({ ...fixtures.orders, rows: [] }), /incomplète/);
  assert.throws(() => parse({ ...fixtures.orders, selectedPage: 2 }), /correspond pas/);
  assert.equal(parse(fixtures.empty).items.length, 0);
});
test('unavailable orders without product link are skipped, not imported', () => {
  const result = parse({ ...fixtures.orders, rows: [...fixtures.orders.rows, { title: "SONOFF Cet article n'est plus disponible", date: '22/09/2026', price: '0,00 €' }] });
  assert.deepEqual(result.items.map(item => item.asin), ['B000000001']); assert.equal(result.skipped, 1);
  assert.equal(parse({ ...fixtures.orders, rows: [{ title: "Cet article n'est plus disponible", date: '22/09/2026' }] }).items.length, 0);
  assert.throws(() => parse({ ...fixtures.orders, rows: [...fixtures.orders.rows, { title: 'Ligne inconnue', date: '22/09/2026' }] }), /incomplète/);
});
test('pending review pages accept only « Pas encore examiné » rows and report the last page', () => {
  const pending = { kind: 'pending', last: true, pages: [1, 2, 3, 17], rows: [
    { header: true }, { asin: 'B0GSVLZWKG', title: 'Pompe', date: '31/10/2026', status: 'Pas encore examiné' }] };
  const result = parse(pending);
  assert.deepEqual(result.items.map(item => item.asin), ['B0GSVLZWKG']); assert.equal(result.lastPage, 17);
  assert.throws(() => parse({ ...pending, rows: [{ asin: 'B0GSVLZWKG', title: 'Pompe', date: '31/10/2026', status: 'Approuvé' }] }), /incomplète/);
  assert.throws(() => parse({ ...pending, rows: [{ asin: 'B0GSVLZWKG', status: 'Pas encore examiné' }, { asin: 'B0GSVLZWKG', status: 'Pas encore examiné' }] }), /incomplète/);
});
test('pagination requires the next page on the same Amazon view', () => {
  assert.equal(parse({ ...fixtures.orders, next: '?page=2' }).nextUrl, 'https://www.amazon.fr/vine/orders?page=2');
  for (const next of ['?page=1', '?page=4', 'https://evil.example/?page=2', '/vine/vine-reviews?page=2']) {
    assert.throws(() => parse({ ...fixtures.orders, next }), /Pagination/);
  }
});
test('account parsing never fabricates targets, tax year or timestamps', () => {
  const stats = extractAccountStatsFromDOM({ body: { innerText: 'Mon statut Vine Argent\nOr disponible après évaluation\nNombre total de commentaires 0' } });
  assert.deepEqual(stats, { tier: 'Argent', totalReviews: 0 });
});
test('account parsing extracts full French Vine account metrics including targets and ETV', () => {
  const innerText = [
    'Mon statut Vine : Or',
    'Testeur Vine depuis : 24\u00a0juil.\u00a02025',
    "Période d’évaluation : 19 févr. 2026 - 18 août 2026 (1 jour restant)",
    'Nombre total de commentaires 114',
    'Évaluez au moins 80 articles Vine',
    'Ratio commentaire/commande 91,5 %',
    'Conservez un taux d’évaluation d’au moins 90 % de vos commandes',
    'Évaluer le score de perspicacité\nExcellent',
    'Commentaires avec des médias 65,9\u00a0%',
    '2026 3\u00a0420,50\u00a0€ (estimation)',
  ].join('\n');
  assert.deepEqual(extractAccountStatsFromDOM({ body: { innerText } }), {
    tier: 'Or',
    sinceDate: '24 juil. 2025',
    evaluationPeriod: '19 févr. 2026 - 18 août 2026 (1 jour restant)',
    daysRemaining: 1,
    periodStartDate: '19 févr. 2026',
    periodEndDate: '18 août 2026',
    totalReviews: 114,
    reviewsTarget: 80,
    reviewRatio: '91,5 %',
    reviewRatioTarget: '90 %',
    insightScore: 'Excellent',
    mediaPercentage: '65,9 %',
    taxYear: '2026',
    taxAmount: '3 420,50 €',
  });
});
test('schedule validation enforces bounds, deduplicates steps and applies jitter and night pause', () => {
  const { validateSchedule, computeNextRunAt } = require('../scripts/shared.js');
  const s = validateSchedule({
    quickEnabled: true,
    quickHours: 4,
    quickSteps: ['pending_reviews', 'orders_quick', 'orders_full', 'account_stats'],
    fullEnabled: true,
    fullHours: 24,
    fullSteps: ['completed_reviews_quick', 'completed_reviews', 'account_stats'],
    openMode: 'window',
    closeOnFinish: true,
    nightPause: true,
  });
  assert.deepEqual(s.quickSteps, ['account_stats', 'orders_full', 'pending_reviews']);
  assert.deepEqual(s.fullSteps, ['account_stats', 'completed_reviews']);
  assert.equal(s.openMode, 'window');
  assert.throws(() => validateSchedule({ quickEnabled: true, quickSteps: [] }), /au moins une étape/);
  assert.throws(() => validateSchedule({ quickHours: 0 }), /intervalle/);

  const base = new Date(2026, 11, 9, 12, 0, 0, 0).getTime();
  const low = computeNextRunAt(4, base, { random: () => 0 });
  const high = computeNextRunAt(4, base, { random: () => 1 });
  assert.equal(low, base + Math.round(4 * 3600 * 1000 * 0.8));
  assert.equal(high, base + Math.round(4 * 3600 * 1000 * 1.2));

  // Échéance tombant à 01h00 avec pause nocturne : reportée après 08h05 le matin même.
  const lateEvening = new Date(2026, 11, 9, 21, 0, 0, 0).getTime();
  const deferred = new Date(computeNextRunAt(4, lateEvening, { nightPause: true, random: () => 0.5 }));
  assert.equal(deferred.getHours(), 8);
  assert.ok(deferred.getMinutes() >= 5 && deferred.getMinutes() <= 40);
});
test('the server is the one the user entered, reduced to its origin; page origins are validated', () => {
  const cfg = { serverUrl: 'https://vinenote.exemple.fr/', token: 'vnt_' + 'a'.repeat(64), minDelay: 2, maxDelay: 3 };
  assert.equal(validateConfig(cfg).serverUrl, 'https://vinenote.exemple.fr');
  // Un chemin glissé dans l'adresse ne détourne pas les requêtes : il est refusé.
  assert.throws(() => validateConfig({ ...cfg, serverUrl: 'https://vinenote.exemple.fr/import/' }));
  assert.throws(() => validateConfig({ ...cfg, maxDelay: 1 }));
  assert.equal(amazonUrl('https://www.amazon.fr/vine/orders'), true);
  assert.equal(amazonUrl('https://www.amazon.fr.evil.example/vine/orders'), false);
});
