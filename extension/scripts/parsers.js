/* Pure extraction helpers. Unknown markup is an error, never an approval. */
(function (root) {
  const { validateNextUrl, pageNumber } = root.VineShared || require('./shared.js');
  const productSelector = 'a[href*="/dp/"], a[href*="/gp/product/"], a[href*="asin="]';
  const cellSelector = 'td, div[role="gridcell"], div[role="cell"]';
  const normalize = value => String(value || '').replace(/\s+/g, ' ').trim();
  function parseDateToIso(raw, hostname = 'www.amazon.fr') {
    const value = normalize(raw);
    const months = { janv: 0, janvier: 0, fevr: 1, fevrier: 1, mars: 2, avr: 3, avril: 3, mai: 4, juin: 5, juil: 6, juillet: 6,
      aout: 7, sept: 8, septembre: 8, oct: 9, octobre: 9, nov: 10, novembre: 10, dec: 11, decembre: 11 };
    const text = value.normalize('NFD').replace(/[\u0300-\u036f]/g, '');
    const numeric = text.match(/^(\d{1,2})[\/.-](\d{1,2})[\/.-](\d{4})$/);
    const words = text.match(/^(\d{1,2})\s+([a-z]+)\.?\s+(\d{4})$/i);
    if (!numeric && !words) return null;
    const day = Number((numeric || words)[1]), year = Number((numeric || words)[3]);
    if (numeric && /amazon\.ca$/.test(hostname)) return null; // Numeric Canadian dates are ambiguous.
    const isUsNumeric = numeric && /amazon\.com$/.test(hostname);
    const month = numeric ? Number(numeric[isUsNumeric ? 1 : 2]) - 1 : months[words[2].toLowerCase()];
    const actualDay = isUsNumeric ? Number(numeric[2]) : day;
    const date = new Date(Date.UTC(year, month, actualDay, 12));
    return year >= 2000 && year <= 2100 && date.getUTCFullYear() === year && date.getUTCMonth() === month && date.getUTCDate() === actualDay ? date.toISOString() : null;
  }
  // Entités HTML restées telles quelles dans un texte (« &amp; », « &#39; ») → leur caractère.
  const entities = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
  function decodeEntities(text) {
    return text.replace(/&(?:#(\d{1,7})|#x([0-9a-f]{1,6})|(amp|lt|gt|quot|apos|nbsp));/gi, (whole, decimal, hex, name) => {
      if (name) return entities[name.toLowerCase()];
      const code = decimal ? Number(decimal) : parseInt(hex, 16);
      return code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff) ? String.fromCodePoint(code) : whole;
    });
  }
  // Amazon écrit le titre deux fois dans son lien : en entier, hors écran (« a-truncate-full »),
  // puis coupé pour l'affichage. Seul le titre entier est lu ; Amazon y laisse des entités HTML
  // non interprétées, converties ici une seule fois.
  function productTitle(link) {
    const full = link.querySelector('.a-truncate-full');
    let title = normalize((full || link).textContent);
    // Autre présentation qui répéterait quand même le titre à l'identique : une fois suffit.
    const half = title.length / 2;
    // Jamais sur un titre court, où une répétition peut être voulue (« bonbon »).
    if (!full && half >= 8 && Number.isInteger(half) && title.slice(0, half) === title.slice(half)) title = title.slice(0, half);
    return normalize(decodeEntities(title));
  }
  function safeUrl(value, base) {
    try { const url = new URL(value, base); return value && url.protocol === 'https:' ? url.href : ''; } catch { return ''; }
  }
  function reviewEvidence(row, baseUrl) {
    const texts = [...row.querySelectorAll(cellSelector)]
      .filter(cell => !cell.querySelector(productSelector)).map(cell => normalize(cell.textContent));
    const explicit = row.querySelector('.vvp-reviews-table--review-status, .vvp-reviews-table--status, [data-testid="review-status"], .review-status');
    if (explicit) texts.push(normalize(explicit.textContent));
    const pending = texts.some(text => /en attente d[’']approbation|pending approval|awaiting approval|en cours de vérification|pending review/i.test(text));
    const rejected = texts.some(text => /(?:non approuv|not (?:yet )?approved|unapproved|rejet|refus|rejected|désapprouv|disapproved|supprim|removed)/i.test(text));
    const approval = texts.some(text => /^(approuv[ée]s?|approved|publi[ée]s?|published)$/i.test(text));
    const reviewLink = row.querySelector('a[href*="/gp/customer-reviews/"], a[href*="/customer-reviews/"]');
    const reviewUrl = reviewLink ? safeUrl(reviewLink.getAttribute('href'), baseUrl) : '';
    const publicReview = reviewUrl && new URL(reviewUrl).origin === new URL(baseUrl).origin && /\/customer-reviews\/[A-Z0-9]+/i.test(new URL(reviewUrl).pathname);
    // Statut connu : l'avis refusé est importé comme non approuvé, sans bloquer le scan.
    if (rejected) return { isApproved: false, reviewStatusText: 'Non approuvé' };
    if (pending) return { isApproved: false, reviewStatusText: "En attente d'approbation" };
    if (approval || publicReview) return { isApproved: true, reviewStatusText: 'Approuvé', ...(publicReview ? { reviewUrl } : {}) };
    return null;
  }
  function extractPage(doc, kind, baseUrl, requirePagination = true) {
    // kind : 'orders', 'reviews' (avis envoyés) ou 'pending' (avis à rédiger).
    const prefix = kind === 'orders' ? 'orders' : 'reviews';
    const table = doc.querySelector(`#vvp-${prefix}-table, .vvp-${prefix}-table`);
    if (!table) throw new Error('Tableau Amazon non reconnu. Rechargez la page ou signalez ce changement de présentation.');
    const selectedPage = doc.querySelector('ul.a-pagination li.a-selected');
    if (selectedPage && Number(normalize(selectedPage.textContent)) !== pageNumber(baseUrl)) throw new Error('La page affichée ne correspond pas à son adresse. Rechargez la page.');
    const rows = table.querySelectorAll(`tr, .vvp-${prefix}-table--row, .vvp-${prefix}-table-row, div[role="row"]`);
    const items = [], seen = new Set();
    let invalid = 0, skipped = 0;
    for (const row of rows) {
      if (row.querySelector('th, [role="columnheader"]')) continue;
      const cells = [...row.querySelectorAll(cellSelector)];
      const link = row.querySelector(productSelector);
      if (!link) {
        const text = normalize(row.textContent);
        // Commande annulée ou remplacée : Amazon n'affiche plus ni lien ni ASIN.
        if (row.querySelector('.vvp-order-product-title--non-link') || /n[’']est plus disponible|no longer available/i.test(text)) { skipped++; continue; }
        if (cells.length && text && !/^(?:aucun(?:e)? (?:commande|article|avis|évaluation)|no (?:orders|reviews|items)(?: found| available)?)/i.test(text)) invalid++;
        continue;
      }
      const match = (link.getAttribute('href') || '').match(/\/(?:dp|gp\/product)\/([A-Z0-9]{10})(?:[/?#]|$)/i) ||
        (link.getAttribute('href') || '').match(/[?&]asin=([A-Z0-9]{10})(?:[&#]|$)/i);
      if (!match) { invalid++; continue; }
      const asin = match[1].toUpperCase();
      const orderDate = cells.map(cell => parseDateToIso(cell.textContent, new URL(baseUrl).hostname)).find(Boolean);
      const image = row.querySelector('img');
      const item = { asin, title: productTitle(link) || 'Article Vine' };
      const imageUrl = safeUrl(image?.getAttribute('src'), baseUrl);
      if (imageUrl) item.imageUrl = imageUrl;
      if (orderDate) item.orderDate = orderDate;
      if (kind === 'pending') {
        // Seul le statut « à rédiger » est accepté : toute autre ligne arrête le scan.
        if (!cells.some(cell => /^(?:pas encore examiné|not yet reviewed)$/i.test(normalize(cell.textContent)))) { invalid++; continue; }
      } else if (kind === 'orders') {
        if (!orderDate) { invalid++; continue; }
        const price = cells.map(cell => normalize(cell.textContent)).find(text => /^(?:[\d\s.,]+\s*(?:€|EUR)|[$£]\s*[\d\s.,]+)$/.test(text));
        if (price) item.price = price;
      } else {
        const evidence = reviewEvidence(row, baseUrl);
        if (!evidence) { invalid++; continue; }
        Object.assign(item, evidence);
        const quality = cells.map(cell => normalize(cell.textContent)).find(text => /^(Excellent|Très bon|Bon|Bien|Moyen|Insuffisant)$/i.test(text));
        if (quality) item.qualityRating = quality;
      }
      if (seen.has(asin)) { invalid++; continue; }
      seen.add(asin); items.push(item);
    }
    const empty = /(?:aucun(?:e)? (?:commande|article|avis|évaluation)|no (?:orders|reviews|items)(?: found| available)?)/i.test(normalize(table.textContent));
    if (invalid || (!items.length && !skipped && !empty)) throw new Error('Extraction incomplète ou statut inconnu : aucune page supplémentaire ne sera parcourue.');
    const next = doc.querySelector('ul.a-pagination li.a-last:not(.a-disabled) a, a.s-pagination-next:not(.s-pagination-disabled)');
    let nextUrl = null;
    if (next) nextUrl = validateNextUrl(baseUrl, next.getAttribute('href'));
    else if (requirePagination && !empty && !doc.querySelector('ul.a-pagination li.a-last.a-disabled, .s-pagination-next.s-pagination-disabled')) {
      throw new Error('Fin de pagination non confirmée : scan mis en pause.');
    }
    // Dernier numéro affiché par la pagination Amazon, pour annoncer « page 4/17 ».
    const pages = [...doc.querySelectorAll('ul.a-pagination li')].map(li => Number(normalize(li.textContent))).filter(n => Number.isSafeInteger(n) && n > 0);
    const lastPage = pages.length ? Math.max(...pages) : null;
    return { items, nextUrl, complete: true, skipped, lastPage };
  }
  root.VineParsers = { parseDateToIso, extractPage, reviewEvidence };
  if (typeof module === 'object') module.exports = root.VineParsers;
})(globalThis);
