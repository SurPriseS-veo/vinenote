import { ApiError } from './validation.js';

// Seuls champs qu'un import Amazon peut écrire. Le brouillon, les notes, les photos
// et le devenir appartiennent à l'utilisateur : un rescan ne les touche jamais.
const IMPORTED_FIELDS = ['title', 'imageUrl', 'orderDate', 'price', 'qualityRating', 'reviewStatusText', 'reviewUrl'];

/**
 * Modifications à écrire pour un article importé ; objet vide si rien ne change.
 * `current` est l'article en base (ou null) ; `now` et les dates sont des chaînes ISO 8601.
 */
export function planItem(current, incoming, kind, now) {
  if (!current && kind === 'reviews' && !incoming.orderDate) throw new ApiError(409, 'Importez d’abord les commandes pour ces avis.');
  const next = current ? {} : {
    asin: incoming.asin, title: incoming.title || 'Article Vine',
    orderDate: incoming.orderDate || now, status: 'ordered', createdAt: now,
  };
  for (const field of IMPORTED_FIELDS) {
    if (incoming[field] !== undefined && incoming[field] !== '' && current?.[field] !== incoming[field]) next[field] = incoming[field];
  }
  if (kind === 'reviews') {
    const status = incoming.isApproved ? 'validated' : 'reviewed';
    if (status !== current?.status) next.status = status;
    // La première validation est conservée lors des rescans et des corrections.
    if (incoming.isApproved && !current?.validatedAt) next.validatedAt = now;
  }
  if (Object.keys(next).length) next.updatedAt = now;
  return next;
}

// « Avis à faire » : articles livrés sans avis, même périmètre que la liste Amazon pending_review.
export const AWAITING_REVIEW = ['received', 'testing'];

// Rapprochement de la liste Amazon « avis à rédiger ». Seule la présence
// dans la liste est une preuve : l'article est livré et attend son avis.
// Un article absent peut ne pas être livré ; il ne passe en « Avis rédigé »
// que s'il avait déjà été vu dans la liste (statut « Pas encore examiné »).
export const PENDING_STATUSES = ['ordered', ...AWAITING_REVIEW];
export const PENDING_TEXT = 'Pas encore examiné';
export const SENT_TEXT = 'Avis envoyé';
export function planPendingReconcile(items, pendingAsins) {
  const pending = new Set(pendingAsins);
  const plans = [];
  for (const { asin, status, reviewStatusText } of items) {
    if (!PENDING_STATUSES.includes(status)) continue;
    const patch = {};
    if (pending.has(asin)) {
      if (status === 'ordered') patch.status = 'received';
      if (reviewStatusText !== PENDING_TEXT) patch.reviewStatusText = PENDING_TEXT;
    } else if (reviewStatusText === PENDING_TEXT) {
      patch.status = 'reviewed';
      patch.reviewStatusText = SENT_TEXT;
    }
    if (Object.keys(patch).length) plans.push({ asin, patch });
  }
  return plans;
}
