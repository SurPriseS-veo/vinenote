export class ApiError extends Error {
  constructor(status, message) { super(message); this.status = status; }
}
const fail = message => { throw new ApiError(400, message); };
export const validAsin = value => typeof value === 'string' && /^[A-Z0-9]{10}$/.test(value);
export function object(value, fields, label) {
  if (!value || typeof value !== 'object' || Array.isArray(value) || Object.keys(value).some(key => !fields.includes(key))) fail(`${label} invalide.`);
}
function string(value, max, field, empty = true) {
  if (typeof value !== 'string' || value.length > max || (!empty && !value.trim())) fail(`Champ ${field} invalide.`);
  return value.trim();
}
function url(value, field, image) {
  const text = string(value, 2048, field);
  if (!text) return text;
  let parsed;
  try { parsed = new URL(text); } catch { fail(`URL ${field} invalide.`); }
  const host = parsed.hostname.toLowerCase();
  const allowed = image ? /(^|\.)(media-amazon\.com|ssl-images-amazon\.com|images-amazon\.com)$/ : /(^|\.)amazon\.(fr|de|it|es|com|co\.uk)$/;
  if (parsed.protocol !== 'https:' || parsed.username || parsed.password || parsed.port || !allowed.test(host)) fail(`URL ${field} non autorisée.`);
  return text;
}
// Date ISO 8601 reçue → forme UTC unique enregistrée en base (`2026-11-30T14:05:09.123Z`).
function timestamp(value, label) {
  if (typeof value !== 'string' || value.length > 40 || !/^\d{4}-\d{2}-\d{2}T/.test(value) || !Number.isFinite(Date.parse(value))) fail(`${label} invalide.`);
  const parsed = new Date(value);
  if (parsed < new Date('2007-01-01') || parsed.getTime() > Date.now()+86400000) fail(`${label} hors limites.`);
  return parsed.toISOString();
}
export function validateItems(body, kind) {
  object(body, ['items'], 'Corps');
  if (!Array.isArray(body.items) || body.items.length < 1 || body.items.length > 100) fail('Un lot doit contenir entre 1 et 100 articles.');
  const seen = new Set();
  return body.items.map(raw => {
    const fields = ['asin','title','imageUrl','orderDate', ...(kind === 'orders' ? ['price'] : ['qualityRating','reviewStatusText','reviewUrl','isApproved'])];
    object(raw, fields, 'Article');
    if (!validAsin(raw.asin) || seen.has(raw.asin)) fail('ASIN invalide ou dupliqué.');
    seen.add(raw.asin);
    const item = { asin: raw.asin };
    for (const [field,max] of [['title',1000],['price',100],['qualityRating',120],['reviewStatusText',250]]) {
      if (field in raw) item[field] = string(raw[field], max, field, field !== 'title');
    }
    if ('imageUrl' in raw) item.imageUrl = url(raw.imageUrl, 'imageUrl', true);
    if ('reviewUrl' in raw) item.reviewUrl = url(raw.reviewUrl, 'reviewUrl', false);
    if ('orderDate' in raw && raw.orderDate !== null && raw.orderDate !== '') item.orderDate = timestamp(raw.orderDate, 'Date de commande');
    if (kind === 'orders' && (!item.title || !item.orderDate)) fail('Titre et date obligatoires pour une commande.');
    if (kind === 'reviews') {
      if (typeof raw.isApproved !== 'boolean') fail('Preuve explicite d’approbation manquante.');
      item.isApproved = raw.isApproved;
    }
    return item;
  });
}
// Liste complète des avis encore à rédiger, relevée sur toutes les pages Amazon.
export function validatePending(body) {
  object(body, ['asins'], 'Corps');
  if (!Array.isArray(body.asins) || body.asins.length > 5000) fail('Liste d’avis à rédiger invalide.');
  if (body.asins.some(asin => !validAsin(asin)) || new Set(body.asins).size !== body.asins.length) fail('ASIN invalide ou dupliqué.');
  return body.asins;
}
// --- Modifications faites par un membre (application) ou un agent (MCP) ---
// Mêmes bornes que l'ancien schéma : 20 points forts et 20 points faibles de 500
// caractères, brouillon de 20 000 caractères.
export const STATUSES = ['ordered','received','testing','reviewed','validated'];
export const DISPOSITIONS = ['kept','sold','donated'];
// Texte saisi : conservé tel quel (espaces et retours à la ligne compris), sans caractère nul.
function freeText(value, max, field) {
  if (typeof value !== 'string' || value.length > max || value.includes('\u0000')) fail(`Champ ${field} invalide.`);
  return value;
}
export function validateStatus(value) {
  if (!STATUSES.includes(value)) fail('Statut invalide.');
  return value;
}
export function validateReview(body) {
  object(body, ['reviewDraft','rating','pros','cons','aiReview'], 'Avis');
  const review = {};
  if ('reviewDraft' in body) review.reviewDraft = freeText(body.reviewDraft, 20000, 'reviewDraft');
  if ('aiReview' in body) review.aiReview = freeText(body.aiReview, 20000, 'aiReview');
  if ('rating' in body) {
    if (!Number.isInteger(body.rating) || body.rating < 0 || body.rating > 5) fail('Note invalide (0 à 5).');
    review.rating = body.rating;
  }
  for (const field of ['pros','cons']) if (field in body) {
    if (!Array.isArray(body[field]) || body[field].length > 20) fail(`Liste ${field} invalide (20 éléments au plus).`);
    review[field] = body[field].map(value => freeText(value, 500, field));
  }
  if (!Object.keys(review).length) fail('Aucun champ à enregistrer.');
  return review;
}
export function validateAiReview(body) {
  object(body, ['requested','prompt','aiReview'], 'Demande d’avis IA');
  const patch = {};
  if ('requested' in body) {
    if (typeof body.requested !== 'boolean') fail('Champ requested invalide.');
    patch.requested = body.requested;
  }
  if ('prompt' in body) patch.prompt = freeText(body.prompt, 2000, 'prompt');
  if ('aiReview' in body) patch.aiReview = freeText(body.aiReview, 20000, 'aiReview');
  if (!Object.keys(patch).length) fail('Aucun champ à enregistrer.');
  return patch;
}
// Le devenir remplace toujours l'ensemble : les champs de l'ancien choix sont effacés.
export function validateDisposition(body) {
  object(body, ['disposition','resalePrice','resalePlatform','dispositionDate','dispositionRecipient'], 'Devenir');
  if (!DISPOSITIONS.includes(body.disposition)) fail('Devenir invalide.');
  const result = { disposition: body.disposition, resalePrice: null, resalePlatform: '', dispositionDate: null, dispositionRecipient: '' };
  if (body.disposition === 'kept') return result;
  if (body.dispositionDate != null) result.dispositionDate = timestamp(body.dispositionDate, 'Date du devenir');
  if (body.disposition === 'donated') {
    result.dispositionRecipient = string(body.dispositionRecipient ?? '', 250, 'dispositionRecipient');
    return result;
  }
  if (body.resalePrice != null) {
    if (typeof body.resalePrice !== 'number' || !Number.isFinite(body.resalePrice) || body.resalePrice < 0 || body.resalePrice > 1000000) fail('Prix de revente invalide.');
    result.resalePrice = body.resalePrice;
  }
  result.resalePlatform = string(body.resalePlatform ?? '', 120, 'resalePlatform');
  return result;
}

const statStrings = ['tier','sinceDate','evaluationPeriod','periodStartDate','periodEndDate','reviewRatio','reviewRatioTarget','insightScore','mediaPercentage','taxYear','taxAmount'];
export function validateStats(body) {
  object(body,['stats'],'Corps');
  object(body.stats,[...statStrings,'daysRemaining','totalReviews','reviewsTarget'],'Statistiques');
  if (!Object.keys(body.stats).length) fail('Statistiques vides.');
  const stats = {};
  for (const field of statStrings) if (field in body.stats) stats[field] = string(body.stats[field],250,field);
  for (const field of ['daysRemaining','totalReviews','reviewsTarget']) if (body.stats[field] != null) {
    const value = body.stats[field];
    if (!Number.isSafeInteger(value) || value < (field === 'daysRemaining' ? -3650 : 0) || value > 1000000) fail(`Champ ${field} invalide.`);
    stats[field] = value;
  }
  return stats;
}

// --- Liste des articles (paramètres d'URL) ---
export function validateItemQuery(params) {
  if ([...params.keys()].some(name => !['status','pendingOnly','aiReviewRequestedOnly','aiReviewReadyOnly','disposition','search','limit','cursor','updatedSince'].includes(name))) fail('Paramètres non autorisés.');
  const query = {};
  // Articles écrits à cette date ou après : sert à l'application pour ne relire que ce qui a changé.
  if (params.has('updatedSince')) {
    if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/.test(params.get('updatedSince'))) fail('Paramètre updatedSince invalide.');
    query.updatedSince = params.get('updatedSince');
  }
  if (params.has('status')) query.status = validateStatus(params.get('status'));
  if (params.has('pendingOnly')) {
    if (!['true','false'].includes(params.get('pendingOnly'))) fail('Paramètre pendingOnly invalide.');
    query.pendingOnly = params.get('pendingOnly') === 'true';
  }
  if (params.has('aiReviewRequestedOnly')) {
    if (!['true','false'].includes(params.get('aiReviewRequestedOnly'))) fail('Paramètre aiReviewRequestedOnly invalide.');
    query.aiReviewRequestedOnly = params.get('aiReviewRequestedOnly') === 'true';
  }
  if (params.has('aiReviewReadyOnly')) {
    if (!['true','false'].includes(params.get('aiReviewReadyOnly'))) fail('Paramètre aiReviewReadyOnly invalide.');
    query.aiReviewReadyOnly = params.get('aiReviewReadyOnly') === 'true';
  }
  if (params.has('disposition')) {
    if (!DISPOSITIONS.includes(params.get('disposition'))) fail('Devenir invalide.');
    query.disposition = params.get('disposition');
  }
  if (params.has('search')) {
    const search = params.get('search').trim();
    if (search.length > 100) fail('Recherche trop longue.');
    if (search) query.search = search;
  }
  if (params.has('limit')) {
    const limit = Number(params.get('limit'));
    if (!Number.isInteger(limit) || limit < 1 || limit > 200) fail('Limite invalide (1 à 200).');
    query.limit = limit;
  }
  if (params.has('cursor')) {
    if (params.get('cursor').length > 200) fail('Curseur invalide.');
    query.cursor = params.get('cursor');
  }
  return query;
}

// Nettoyage des photos : au moins un mois, pour qu'une faute de frappe ne vide pas le foyer.
export function validateCleanupDays(value) {
  if (!Number.isInteger(value) || value < 30 || value > 3650) fail('Durée invalide : 30 à 3650 jours.');
  return value;
}

// --- Comptes, sessions et jetons ---
export const ROLES = ['admin','member'];
export function validateUsername(value) {
  const username = typeof value === 'string' ? value.trim().toLowerCase() : '';
  if (!/^[a-z0-9._-]{3,32}$/.test(username)) fail('Nom d’utilisateur invalide : 3 à 32 caractères parmi lettres, chiffres, point, tiret et tiret bas.');
  return username;
}
// Longueur seulement, sans règle de composition : une phrase longue vaut mieux qu'un mot tordu.
export function validatePassword(value, username = '') {
  if (typeof value !== 'string' || value.length < 10 || value.length > 200 || value.includes('\u0000')) fail('Mot de passe invalide : 10 à 200 caractères.');
  if (value.toLowerCase() === username) fail('Le mot de passe ne peut pas être le nom d’utilisateur.');
  return value;
}
const displayName = value => string(value, 80, 'displayName', false);
export function validateSetup(body) {
  object(body, ['username','displayName','password','householdName'], 'Corps');
  const username = validateUsername(body.username);
  return {
    username, displayName: displayName(body.displayName ?? username), password: validatePassword(body.password, username),
    householdName: body.householdName == null ? null : string(body.householdName, 120, 'householdName', false),
  };
}
export function validateLogin(body) {
  object(body, ['username','password','mode','label'], 'Corps');
  // Format de l'identifiant non vérifié ici : mal formé, il reçoit la même réponse qu'un mot de passe faux.
  if (typeof body.username !== 'string' || typeof body.password !== 'string' || body.username.length > 64 || body.password.length > 200) fail('Identifiant et mot de passe requis.');
  // « token » : application installée, qui garde elle-même sa session ; « cookie » : navigateur.
  if (!['cookie','token',undefined].includes(body.mode)) fail('Mode de session invalide.');
  return { username: body.username.trim().toLowerCase(), password: body.password, mode: body.mode ?? 'cookie', label: string(body.label ?? '', 80, 'label') };
}
export function validateNewUser(body) {
  object(body, ['username','displayName','password','role'], 'Corps');
  const username = validateUsername(body.username);
  if (!ROLES.includes(body.role ?? 'member')) fail('Rôle invalide.');
  return { username, displayName: displayName(body.displayName ?? username), password: validatePassword(body.password, username), role: body.role ?? 'member' };
}
export function validateUserUpdate(body) {
  object(body, ['displayName','role','password'], 'Corps');
  const update = {};
  if ('displayName' in body) update.displayName = displayName(body.displayName);
  if ('role' in body) {
    if (!ROLES.includes(body.role)) fail('Rôle invalide.');
    update.role = body.role;
  }
  if ('password' in body) update.password = validatePassword(body.password);
  if (!Object.keys(update).length) fail('Aucun champ à modifier.');
  return update;
}
export function validatePasswordChange(body, username) {
  object(body, ['currentPassword','newPassword'], 'Corps');
  if (typeof body.currentPassword !== 'string' || body.currentPassword.length > 200) fail('Mot de passe actuel requis.');
  return { currentPassword: body.currentPassword, newPassword: validatePassword(body.newPassword, username) };
}
export function validateProfile(body) {
  object(body, ['displayName'], 'Corps');
  return { displayName: displayName(body.displayName) };
}
export function validateHousehold(body) {
  object(body, ['name','aiReviewPrompt'], 'Corps');
  const update = {};
  if ('name' in body) update.name = string(body.name, 120, 'name', false);
  if ('aiReviewPrompt' in body) update.aiReviewPrompt = freeText(body.aiReviewPrompt, 4000, 'aiReviewPrompt');
  if (!Object.keys(update).length) fail('Aucun champ à modifier.');
  return update;
}
export function validateGeminiConfig(body, { allowEmpty = false } = {}) {
  object(body, ['apiKey','model'], 'Configuration Gemini');
  const config = {};
  if ('apiKey' in body) {
    if (typeof body.apiKey !== 'string' || body.apiKey.length > 200 || /[\s\u0000]/.test(body.apiKey)) {
      fail('Clé API Gemini invalide.');
    }
    config.apiKey = body.apiKey;
  }
  if ('model' in body) {
    const model = string(body.model, 64, 'model', false);
    if (!/^[a-z0-9][a-z0-9._-]{1,63}$/i.test(model)) fail('Nom de modèle Gemini invalide.');
    config.model = model;
  }
  if (!allowEmpty && !Object.keys(config).length) fail('Aucun champ à modifier.');
  return config;
}
export function validateGenerateAiReview(body) {
  if (body == null) return {};
  object(body, ['prompt'], 'Corps');
  return 'prompt' in body ? { prompt: freeText(body.prompt, 2000, 'prompt') } : {};
}
export function validateTokenRequest(body) {
  object(body, ['name','scope'], 'Corps');
  return { name: body.name, scope: body.scope }; // bornes vérifiées à la création du jeton
}
