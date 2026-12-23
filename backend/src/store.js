import { isDeepStrictEqual } from 'node:util';
import { transaction } from './db.js';
import { DEFAULT_GEMINI_MODEL } from './gemini.js';
import { ApiError } from './validation.js';
import { AWAITING_REVIEW, PENDING_STATUSES, planItem, planPendingReconcile } from './import-plan.js';

// Champ de l'API → colonne. Aucun autre nom n'entre dans le SQL construit ici.
const COLUMNS = {
  asin: 'asin', title: 'title', imageUrl: 'image_url', orderDate: 'order_date', price: 'price',
  status: 'status', qualityRating: 'quality_rating', reviewStatusText: 'review_status_text',
  reviewUrl: 'review_url', rating: 'rating', pros: 'pros', cons: 'cons', reviewDraft: 'review_draft',
  aiReview: 'ai_review', aiReviewRequestedAt: 'ai_review_requested_at',
  aiReviewPrompt: 'ai_review_prompt', aiReviewUpdatedAt: 'ai_review_updated_at',
  disposition: 'disposition', resalePrice: 'resale_price', resalePlatform: 'resale_platform',
  dispositionDate: 'disposition_date', dispositionRecipient: 'disposition_recipient',
  validatedAt: 'validated_at', photosPurgedAt: 'photos_purged_at', createdAt: 'created_at', updatedAt: 'updated_at',
};
const LISTS = new Set(['pros', 'cons']);
const SELECT_ITEM = `SELECT ${Object.entries(COLUMNS).map(([field, column]) => `${column} AS "${field}"`).join(', ')} FROM items`;
const toItem = row => ({ ...row, pros: JSON.parse(row.pros), cons: JSON.parse(row.cons) });
const toColumn = (field, value) => (LISTS.has(field) ? JSON.stringify(value) : value);

/**
 * Prix affiché par Amazon → nombre ; texte sans montant → 0. Le dernier séparateur est celui
 * des décimales s'il est suivi d'un ou deux chiffres ; les autres groupent les milliers :
 * « 1 234,56 € » et « $1,234.56 » valent 1234.56, « 1.299 € » et « 1,299 » valent 1299.
 */
export function parsePrice(raw) {
  const digits = String(raw ?? '').replace(/[^\d,.]/g, '');
  const last = Math.max(digits.lastIndexOf(','), digits.lastIndexOf('.'));
  const decimals = digits.length - last - 1;
  if (last < 0 || decimals < 1 || decimals > 2) return Number.parseInt(digits.replace(/[,.]/g, ''), 10) || 0;
  return Number.parseFloat(`${digits.slice(0, last).replace(/[,.]/g, '') || '0'}.${digits.slice(last + 1)}`) || 0;
}

const encodeCursor = item => Buffer.from(JSON.stringify([item.orderDate, item.asin])).toString('base64url');
function decodeCursor(cursor) {
  try {
    const [orderDate, asin] = JSON.parse(Buffer.from(cursor, 'base64url').toString('utf8'));
    if (typeof orderDate === 'string' && typeof asin === 'string') return [orderDate, asin];
  } catch { /* Refusé ci-dessous. */ }
  throw new ApiError(400, 'Curseur invalide.');
}

/** Ce sur quoi on agit : les articles du foyer, leurs imports et les réglages de l'instance. */
export class Store {
  #db;
  constructor(db, { dailyItemLimit = 10000 } = {}) {
    this.#db = db;
    this.dailyItemLimit = dailyItemLimit;
  }

  // --- Foyer ---

  household() {
    const ai = this.geminiPublicConfig();
    return {
      name: this.#setting('householdName') ?? 'Mon foyer',
      aiReviewPrompt: this.#setting('aiReviewPrompt') ?? '',
      geminiConfigured: ai.configured,
      geminiModel: ai.model,
      geminiKeyHint: ai.keyHint,
      accountStats: this.accountStats(),
    };
  }

  /** État public de la configuration Gemini : ne renvoie jamais la clé en clair. */
  geminiPublicConfig() {
    const key = this.#setting('geminiApiKey') ?? '';
    const model = this.#setting('geminiModel') ?? DEFAULT_GEMINI_MODEL;
    return {
      configured: key.length > 0,
      model,
      keyHint: key.length >= 4 ? `…${key.slice(-4)}` : '',
    };
  }

  /** Clé et modèle pour les appels serveur uniquement (jamais exposés aux clients ni à l'export ZIP). */
  geminiSecretConfig() {
    return {
      apiKey: this.#setting('geminiApiKey') ?? '',
      model: this.#setting('geminiModel') ?? DEFAULT_GEMINI_MODEL,
    };
  }

  updateGeminiConfig({ apiKey, model }) {
    if (apiKey !== undefined) this.#saveSetting('geminiApiKey', apiKey);
    if (model !== undefined) this.#saveSetting('geminiModel', model);
    return this.geminiPublicConfig();
  }

  updateHousehold({ name, aiReviewPrompt }) {
    if (name !== undefined) this.#saveSetting('householdName', name);
    if (aiReviewPrompt !== undefined) this.#saveSetting('aiReviewPrompt', aiReviewPrompt);
    return this.household();
  }

  renameHousehold(name) {
    return this.updateHousehold({ name });
  }

  // --- Import de l'extension ---

  asins(after = null) {
    const rows = this.#db.prepare('SELECT asin FROM items WHERE asin > ? ORDER BY asin LIMIT 501').all(after ?? '');
    const asins = rows.slice(0, 500).map(row => row.asin);
    return { asins, nextCursor: rows.length > 500 ? asins.at(-1) : null };
  }

  /** Un lot est atomique : une erreur sur un article n'en écrit aucun. */
  importItems(items, kind, now = new Date()) {
    const stamp = now.toISOString();
    const day = stamp.slice(0, 10);
    return transaction(this.#db, () => {
      const used = this.#db.prepare('SELECT accepted_items AS used FROM import_usage WHERE day = ?').get(day)?.used ?? 0;
      if (used + items.length > this.dailyItemLimit) throw new ApiError(429, 'Limite quotidienne d’import atteinte.');
      const counts = { insertedCount: 0, updatedCount: 0, unchangedCount: 0, acceptedCount: items.length };
      for (const incoming of items) {
        const current = this.#bare(incoming.asin);
        const patch = planItem(current, incoming, kind, stamp);
        if (!Object.keys(patch).length) counts.unchangedCount++;
        else if (current) { this.#update(incoming.asin, patch); counts.updatedCount++; }
        else { this.#insert(patch); counts.insertedCount++; }
      }
      this.#db.prepare(`INSERT INTO import_usage (day, accepted_items) VALUES (?, ?)
        ON CONFLICT (day) DO UPDATE SET accepted_items = accepted_items + excluded.accepted_items`).run(day, items.length);
      return counts;
    });
  }

  /** Applique la liste Amazon complète des avis à rédiger (voir planPendingReconcile). */
  reconcilePending(pendingAsins, now = new Date()) {
    const stamp = now.toISOString();
    return transaction(this.#db, () => {
      const rows = this.#db
        .prepare(`SELECT asin, status, review_status_text AS reviewStatusText FROM items WHERE status IN (${PENDING_STATUSES.map(() => '?').join(', ')})`)
        .all(...PENDING_STATUSES);
      const plans = planPendingReconcile(rows, pendingAsins);
      for (const { asin, patch } of plans) this.#update(asin, { ...patch, updatedAt: stamp });
      return {
        pendingCount: pendingAsins.length,
        receivedCount: plans.filter(plan => plan.patch.status === 'received').length,
        reviewedCount: plans.filter(plan => plan.patch.status === 'reviewed').length,
      };
    });
  }

  /** Statistiques du compte Vine relevées par l'extension ; inchangées, elles ne sont pas réécrites. */
  stats(stats, now = new Date()) {
    return transaction(this.#db, () => {
      const { updatedAt, ...previous } = this.accountStats() ?? {};
      const next = { ...previous, ...stats };
      if (isDeepStrictEqual(previous, next)) return { updated: false };
      this.#saveSetting('accountStats', { ...next, updatedAt: now.toISOString() });
      return { updated: true };
    });
  }

  accountStats() {
    return this.#setting('accountStats');
  }

  // --- Articles (application et agents MCP) ---

  /** Article complet, avec ses photos (`photos` : identifiant, taille, date d'envoi). */
  getItem(asin) {
    const item = this.#bare(asin);
    return item ? this.#withPhotos([item])[0] : null;
  }

  /** Page d'articles du plus récent au plus ancien ; `nextCursor` est nul à la dernière page. */
  listItems({ status, pendingOnly = false, aiReviewRequestedOnly = false, aiReviewReadyOnly = false, disposition, search, limit = 50, cursor, updatedSince } = {}) {
    const where = [];
    const params = [];
    // Borne incluse : le repère est la date de la dernière écriture, et une autre écriture
    // peut encore tomber dans la même milliseconde après que l'application l'a lu.
    if (updatedSince) { where.push('updated_at >= ?'); params.push(updatedSince); }
    if (status) { where.push('status = ?'); params.push(status); }
    if (pendingOnly) { where.push(`status IN (${AWAITING_REVIEW.map(() => '?').join(', ')})`); params.push(...AWAITING_REVIEW); }
    if (aiReviewRequestedOnly) where.push('ai_review_requested_at IS NOT NULL');
    if (aiReviewReadyOnly) where.push("trim(ai_review) != '' AND status NOT IN ('reviewed', 'validated')");
    if (disposition) { where.push('disposition = ?'); params.push(disposition); }
    if (search) {
      // Titre contenant le texte (sans tenir compte de la casse ASCII) ou ASIN exact.
      where.push("(title LIKE ? ESCAPE '\\' OR asin = ?)");
      params.push(`%${search.replace(/[\\%_]/g, '\\$&')}%`, search.toUpperCase());
    }
    if (cursor) { where.push('(order_date, asin) < (?, ?)'); params.push(...decodeCursor(cursor)); }
    const size = Math.min(Math.max(Math.trunc(limit) || 50, 1), 200);
    const rows = this.#db
      .prepare(`${SELECT_ITEM}${where.length ? ` WHERE ${where.join(' AND ')}` : ''} ORDER BY order_date DESC, asin DESC LIMIT ?`)
      .all(...params, size + 1);
    const items = this.#withPhotos(rows.slice(0, size).map(toItem));
    return { items, nextCursor: rows.length > size ? encodeCursor(items.at(-1)) : null };
  }

  /** Tous les articles du foyer, pour l'export. */
  allItems() {
    const items = [];
    let cursor;
    do {
      const page = this.listItems({ limit: 200, cursor });
      items.push(...page.items);
      cursor = page.nextCursor;
    } while (cursor);
    return items;
  }

  /** Date de la dernière écriture d'un article (import, membre, agent, photo), ou null si le foyer est vide. */
  lastChange() {
    return this.#db.prepare('SELECT MAX(updated_at) AS updatedAt FROM items').get().updatedAt;
  }

  countByStatus() {
    const counts = { total: 0, ordered: 0, received: 0, testing: 0, reviewed: 0, validated: 0 };
    for (const { status, count } of this.#db.prepare('SELECT status, COUNT(*) AS count FROM items GROUP BY status').all()) {
      counts[status] = count;
      counts.total += count;
    }
    return counts;
  }

  /** Compteurs de la file d'avis IA : en attente de rédaction, et prêts à poster sur Amazon. */
  countAiReviews() {
    return {
      ...this.#db.prepare(`
        SELECT
          COALESCE(SUM(CASE WHEN ai_review_requested_at IS NOT NULL THEN 1 ELSE 0 END), 0) AS aiReviewRequested,
          COALESCE(SUM(CASE WHEN trim(ai_review) != '' AND status NOT IN ('reviewed', 'validated') THEN 1 ELSE 0 END), 0) AS aiReviewReady
        FROM items
      `).get(),
    };
  }

  /**
   * Chiffres du foyer, sur toute la période ou entre deux dates de commande (`from` inclus,
   * `to` exclu, chaînes ISO). `totalPrice` additionne les prix tels qu'Amazon les affiche,
   * sans conversion de devise.
   */
  summary({ from, to } = {}) {
    const where = [];
    const params = [];
    if (from) { where.push('order_date >= ?'); params.push(from); }
    if (to) { where.push('order_date < ?'); params.push(to); }
    const rows = this.#db
      .prepare(`SELECT status, disposition, price, resale_price AS resalePrice FROM items${where.length ? ` WHERE ${where.join(' AND ')}` : ''}`)
      .all(...params);
    const summary = {
      items: rows.length, byStatus: { ordered: 0, received: 0, testing: 0, reviewed: 0, validated: 0 },
      awaitingReview: 0, byDisposition: { kept: 0, sold: 0, donated: 0 }, totalPrice: 0, resaleTotal: 0,
    };
    for (const row of rows) {
      summary.byStatus[row.status]++;
      summary.byDisposition[row.disposition]++;
      if (AWAITING_REVIEW.includes(row.status)) summary.awaitingReview++;
      summary.totalPrice += parsePrice(row.price);
      if (row.disposition === 'sold') summary.resaleTotal += row.resalePrice ?? 0;
    }
    // Centimes entiers : pas de 59,99999 € après une somme de nombres à virgule.
    summary.totalPrice = Math.round(summary.totalPrice * 100) / 100;
    summary.resaleTotal = Math.round(summary.resaleTotal * 100) / 100;
    return summary;
  }

  /** Brouillon, avis IA, note et points forts/faibles ; seuls les champs fournis changent. */
  updateReview(asin, review, now = new Date()) {
    return this.#mutate(asin, now, () => {
      if (!('aiReview' in review)) return review;
      const text = review.aiReview;
      // Enregistrer un avis IA clôt la demande en attente et horodate le texte généré.
      return { ...review, aiReviewRequestedAt: null, aiReviewUpdatedAt: text.trim() ? now.toISOString() : null };
    });
  }

  /** File d'avis IA : demande, annulation, consigne ponctuelle ou retouche manuelle du texte généré. */
  updateAiReview(asin, { requested, prompt, aiReview }, now = new Date()) {
    return this.#mutate(asin, now, () => ({
      ...(requested !== undefined && { aiReviewRequestedAt: requested ? now.toISOString() : null }),
      ...(prompt !== undefined && { aiReviewPrompt: prompt }),
      ...(aiReview !== undefined && { aiReview, aiReviewUpdatedAt: aiReview.trim() ? now.toISOString() : null }),
    }));
  }

  updateStatus(asin, status, now = new Date()) {
    return this.#mutate(asin, now, current => (current.status === status ? {} : {
      status,
      ...(status === 'validated' && !current.validatedAt && { validatedAt: now.toISOString() }),
    }));
  }

  /** `disposition` vient de validateDisposition, qui efface les champs de l'ancien choix. */
  updateDisposition(asin, disposition, now = new Date()) {
    return this.#mutate(asin, now, () => ({
      ...disposition,
      // Vendu ou donné sans date précisée : aujourd'hui.
      ...(disposition.disposition !== 'kept' && !disposition.dispositionDate && { dispositionDate: now.toISOString() }),
    }));
  }

  deleteItem(asin) {
    if (this.#db.prepare('SELECT 1 FROM photos WHERE asin = ?').get(asin)) throw new ApiError(409, 'Supprimez d’abord les photos de cet article.');
    return this.#db.prepare('DELETE FROM items WHERE asin = ?').run(asin).changes === 1;
  }

  // Toute écriture d'un article met `updatedAt` à jour : les clients s'en servent pour se resynchroniser.
  #mutate(asin, now, plan) {
    return transaction(this.#db, () => {
      const current = this.getItem(asin);
      if (!current) throw new ApiError(404, 'Article introuvable.');
      // Une valeur identique n'est pas réécrite : un enregistrement automatique sans changement ne coûte rien.
      const patch = Object.fromEntries(Object.entries(plan(current)).filter(([field, value]) => !isDeepStrictEqual(current[field], value)));
      if (!Object.keys(patch).length) return current;
      this.#update(asin, { ...patch, updatedAt: now.toISOString() });
      return this.getItem(asin);
    });
  }

  #bare(asin) {
    const row = this.#db.prepare(`${SELECT_ITEM} WHERE asin = ?`).get(asin);
    return row ? toItem(row) : null;
  }

  #withPhotos(items) {
    if (!items.length) return items;
    const rows = this.#db
      .prepare(`SELECT id, asin, size_bytes AS sizeBytes, created_at AS createdAt FROM photos WHERE asin IN (${items.map(() => '?').join(', ')}) ORDER BY created_at, id`)
      .all(...items.map(item => item.asin));
    const byItem = Map.groupBy(rows, row => row.asin);
    return items.map(item => ({ ...item, photos: (byItem.get(item.asin) ?? []).map(({ asin, ...photo }) => photo) }));
  }

  #insert(item) {
    const fields = Object.keys(item);
    this.#db
      .prepare(`INSERT INTO items (${fields.map(field => this.#column(field)).join(', ')}) VALUES (${fields.map(() => '?').join(', ')})`)
      .run(...fields.map(field => toColumn(field, item[field])));
  }

  #update(asin, patch) {
    const fields = Object.keys(patch);
    this.#db
      .prepare(`UPDATE items SET ${fields.map(field => `${this.#column(field)} = ?`).join(', ')} WHERE asin = ?`)
      .run(...fields.map(field => toColumn(field, patch[field])), asin);
  }

  #column(field) {
    if (!Object.hasOwn(COLUMNS, field)) throw new Error(`Champ d'article inconnu : ${field}`);
    return COLUMNS[field];
  }

  #setting(key) {
    const row = this.#db.prepare('SELECT value FROM settings WHERE key = ?').get(key);
    return row ? JSON.parse(row.value) : null;
  }

  #saveSetting(key, value) {
    this.#db.prepare('INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value')
      .run(key, JSON.stringify(value));
  }
}
