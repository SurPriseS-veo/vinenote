import { createHash, randomBytes, scrypt, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';
import { transaction } from './db.js';
import { ApiError } from './validation.js';

const derive = promisify(scrypt);
// Coût recommandé par l'OWASP pour scrypt avec 32 Mio de mémoire. Les paramètres sont
// enregistrés avec chaque empreinte : les relever ici suffit, la prochaine connexion
// réussie recalcule l'empreinte.
export const SCRYPT = { N: 32768, r: 8, p: 3 };
// La même phrase saisie sur deux claviers doit donner la même empreinte.
const prepare = password => password.normalize('NFKC');
const cost = ({ N, r, p }) => ({ N, r, p, maxmem: 256 * N * r });

export async function hashPassword(password, params = SCRYPT) {
  const salt = randomBytes(16);
  const key = await derive(prepare(password), salt, 32, cost(params));
  return `scrypt$${params.N}$${params.r}$${params.p}$${salt.toString('base64url')}$${key.toString('base64url')}`;
}

export async function verifyPassword(password, stored) {
  const [scheme, N, r, p, salt, key] = stored.split('$');
  if (scheme !== 'scrypt') return false;
  const expected = Buffer.from(key, 'base64url');
  const actual = await derive(prepare(password), Buffer.from(salt, 'base64url'), expected.length, cost({ N: Number(N), r: Number(r), p: Number(p) }));
  return timingSafeEqual(actual, expected);
}

const sameCost = (stored, { N, r, p }) => stored.startsWith(`scrypt$${N}$${r}$${p}$`);

// Jetons d'accès (extension, agents MCP). Un jeton a une seule portée ; « write » inclut la lecture.
export const TOKEN_SCOPES = ['import', 'read', 'write'];
export const TOKEN_PATTERN = /^vnt_[a-f0-9]{64}$/;
export const SESSION_PATTERN = /^vns_[a-f0-9]{64}$/;
const GRANTS = { import: ['import'], read: ['read'], write: ['read', 'write'] };
const MAX_TOKENS_PER_USER = 20;
// Secrets aléatoires de 256 bits : une empreinte SHA-256 suffit, sans dérivation lente.
const digest = secret => createHash('sha256').update(secret).digest();

// Une session inactive expire après 30 jours ; chaque usage la prolonge.
export const SESSION_TTL_MS = 30 * 24 * 60 * 60 * 1000;
const SEEN_EVERY_MS = 5 * 60 * 1000;

const USER = 'id, username, display_name AS displayName, role, created_at AS createdAt';
const BAD_LOGIN = 'Identifiant ou mot de passe incorrect.';

/** Qui appelle : comptes des membres, sessions de l'application, jetons d'accès. */
export class Accounts {
  #db;
  #scrypt;
  #decoy;
  constructor(db, { scrypt: params = SCRYPT } = {}) {
    this.#db = db;
    this.#scrypt = params;
  }

  // --- Comptes ---

  setupRequired() {
    return this.#db.prepare('SELECT COUNT(*) AS count FROM users').get().count === 0;
  }

  /** Premier compte de l'instance. Refusé dès qu'un compte existe : le premier arrivé gagne. */
  async createFirstAdmin({ username, displayName, password }, now = new Date()) {
    if (!this.setupRequired()) throw new ApiError(409, 'Cette instance a déjà un compte administrateur.');
    const hash = await hashPassword(password, this.#scrypt);
    return transaction(this.#db, () => {
      if (!this.setupRequired()) throw new ApiError(409, 'Cette instance a déjà un compte administrateur.');
      return this.#insertUser({ username, displayName, role: 'admin' }, hash, now);
    });
  }

  async createUser({ username, displayName, password, role }, now = new Date()) {
    const hash = await hashPassword(password, this.#scrypt);
    return transaction(this.#db, () => {
      if (this.#db.prepare('SELECT 1 FROM users WHERE username = ?').get(username)) throw new ApiError(409, 'Ce nom d’utilisateur est déjà pris.');
      return this.#insertUser({ username, displayName, role }, hash, now);
    });
  }

  listUsers() {
    return this.#db.prepare(`SELECT ${USER} FROM users ORDER BY id`).all().map(row => ({ ...row }));
  }

  getUser(id) {
    const row = this.#db.prepare(`SELECT ${USER} FROM users WHERE id = ?`).get(id);
    return row ? { ...row } : null;
  }

  /** Modification par un administrateur. Un nouveau mot de passe déconnecte le membre partout. */
  async updateUser(id, { displayName, role, password }, now = new Date()) {
    const hash = password === undefined ? undefined : await hashPassword(password, this.#scrypt);
    return transaction(this.#db, () => {
      const current = this.getUser(id);
      if (!current) throw new ApiError(404, 'Membre introuvable.');
      if (role === 'member' && current.role === 'admin') this.#keepOneAdmin();
      const changes = { display_name: displayName, role, password_hash: hash };
      for (const [column, value] of Object.entries(changes)) {
        if (value !== undefined) this.#db.prepare(`UPDATE users SET ${column} = ?, updated_at = ? WHERE id = ?`).run(value, now.toISOString(), id);
      }
      if (hash) this.#db.prepare('DELETE FROM sessions WHERE user_id = ?').run(id);
      return this.getUser(id);
    });
  }

  /** Supprime le compte, ses sessions et ses jetons d'accès. Les articles restent au foyer. */
  deleteUser(id) {
    return transaction(this.#db, () => {
      const current = this.getUser(id);
      if (!current) throw new ApiError(404, 'Membre introuvable.');
      if (current.role === 'admin') this.#keepOneAdmin();
      this.#db.prepare('DELETE FROM users WHERE id = ?').run(id);
    });
  }

  async changeOwnPassword(userId, currentPassword, newPassword, keepSession, now = new Date()) {
    const row = this.#db.prepare('SELECT password_hash AS hash FROM users WHERE id = ?').get(userId);
    if (!row || !await verifyPassword(currentPassword, row.hash)) throw new ApiError(403, 'Mot de passe actuel incorrect.');
    const hash = await hashPassword(newPassword, this.#scrypt);
    transaction(this.#db, () => {
      this.#db.prepare('UPDATE users SET password_hash = ?, updated_at = ? WHERE id = ?').run(hash, now.toISOString(), userId);
      // Les autres appareils sont déconnectés ; celui qui vient de changer le mot de passe reste connecté.
      this.#db.prepare('DELETE FROM sessions WHERE user_id = ? AND token_hash <> ?').run(userId, digest(keepSession ?? ''));
    });
  }

  renameSelf(userId, displayName, now = new Date()) {
    this.#db.prepare('UPDATE users SET display_name = ?, updated_at = ? WHERE id = ?').run(displayName, now.toISOString(), userId);
    return this.getUser(userId);
  }

  // --- Sessions ---

  /** Même réponse et même durée que le compte existe ou non. */
  async login({ username, password, label = '' }, now = new Date()) {
    const row = this.#db.prepare(`SELECT ${USER}, password_hash AS hash FROM users WHERE username = ?`).get(username);
    const valid = await verifyPassword(password, row?.hash ?? await this.#decoyHash());
    if (!row || !valid) throw new ApiError(401, BAD_LOGIN);
    if (!sameCost(row.hash, this.#scrypt)) {
      this.#db.prepare('UPDATE users SET password_hash = ? WHERE id = ?').run(await hashPassword(password, this.#scrypt), row.id);
    }
    const { hash, ...user } = row;
    return { user, ...this.#openSession(user.id, label, now) };
  }

  /** Session valide → membre ; sinon null. `renewed` : l'échéance vient d'être repoussée. */
  resolveSession(token, now = new Date()) {
    if (typeof token !== 'string' || !SESSION_PATTERN.test(token)) return null;
    const hash = digest(token);
    const row = this.#db.prepare(`SELECT u.id, u.username, u.display_name AS displayName, u.role, u.created_at AS createdAt,
      s.last_seen_at AS seen, s.expires_at AS expires FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token_hash = ?`).get(hash);
    if (!row) return null;
    const { seen, expires, ...user } = row;
    if (Date.parse(expires) <= now.getTime()) {
      this.#db.prepare('DELETE FROM sessions WHERE token_hash = ?').run(hash);
      return null;
    }
    // Une écriture toutes les cinq minutes au plus, pas à chaque requête.
    const renewed = now.getTime() - Date.parse(seen) > SEEN_EVERY_MS;
    if (renewed) {
      this.#db.prepare('UPDATE sessions SET last_seen_at = ?, expires_at = ? WHERE token_hash = ?')
        .run(now.toISOString(), new Date(now.getTime() + SESSION_TTL_MS).toISOString(), hash);
    }
    return { user, renewed };
  }

  logout(token) {
    this.#db.prepare('DELETE FROM sessions WHERE token_hash = ?').run(digest(token));
  }

  purgeExpiredSessions(now = new Date()) {
    return this.#db.prepare('DELETE FROM sessions WHERE expires_at <= ?').run(now.toISOString()).changes;
  }

  // --- Jetons d'accès ---

  /** Le jeton en clair n'existe que dans cette réponse : il n'est pas relisible ensuite. */
  createToken({ name, scope, userId = null }, now = new Date()) {
    const label = typeof name === 'string' ? name.trim() : '';
    if (!label || label.length > 80) throw new ApiError(400, 'Nom du jeton invalide (1 à 80 caractères).');
    if (!TOKEN_SCOPES.includes(scope)) throw new ApiError(400, 'Portée du jeton invalide.');
    if (userId !== null && this.#db.prepare('SELECT COUNT(*) AS count FROM api_tokens WHERE user_id = ?').get(userId).count >= MAX_TOKENS_PER_USER) {
      throw new ApiError(409, `Limite de ${MAX_TOKENS_PER_USER} jetons atteinte : révoquez-en un.`);
    }
    const token = `vnt_${randomBytes(32).toString('hex')}`;
    const prefix = token.slice(0, 12);
    const { lastInsertRowid } = this.#db
      .prepare('INSERT INTO api_tokens (name, scope, token_hash, prefix, user_id, created_at) VALUES (?, ?, ?, ?, ?, ?)')
      .run(label, scope, digest(token), prefix, userId, now.toISOString());
    return { id: Number(lastInsertRowid), name: label, scope, prefix, token };
  }

  /** Renvoie le jeton reconnu ; 401 s'il est inconnu ou révoqué, 403 si sa portée ne suffit pas. */
  verifyToken(token, required, now = new Date()) {
    const row = typeof token === 'string' && TOKEN_PATTERN.test(token)
      ? this.#db.prepare('SELECT id, name, scope, last_used_at AS lastUsedAt FROM api_tokens WHERE token_hash = ?').get(digest(token))
      : undefined;
    if (!row) throw new ApiError(401, 'Jeton d’accès invalide ou révoqué.');
    if (!GRANTS[row.scope].includes(required)) throw new ApiError(403, 'Ce jeton n’autorise pas cette action.');
    // Une écriture par minute au plus : la date sert à repérer les jetons oubliés.
    if (!row.lastUsedAt || now.getTime() - Date.parse(row.lastUsedAt) > 60000) {
      this.#db.prepare('UPDATE api_tokens SET last_used_at = ? WHERE id = ?').run(now.toISOString(), row.id);
    }
    return { id: row.id, name: row.name, scope: row.scope };
  }

  /** Tous les jetons, ou ceux d'un seul membre. `owner` est nul pour un jeton créé en ligne de commande. */
  listTokens({ userId } = {}) {
    return this.#db.prepare(`SELECT t.id, t.name, t.scope, t.prefix, t.created_at AS createdAt, t.last_used_at AS lastUsedAt, u.username AS owner
      FROM api_tokens t LEFT JOIN users u ON u.id = t.user_id ${userId === undefined ? '' : 'WHERE t.user_id = ?'} ORDER BY t.id`)
      .all(...(userId === undefined ? [] : [userId])).map(row => ({ ...row }));
  }

  /** `userId` fourni : seul un jeton de ce membre peut être révoqué. */
  revokeToken(id, { userId } = {}) {
    return this.#db.prepare(`DELETE FROM api_tokens WHERE id = ? ${userId === undefined ? '' : 'AND user_id = ?'}`)
      .run(id, ...(userId === undefined ? [] : [userId])).changes === 1;
  }

  #insertUser({ username, displayName, role }, hash, now) {
    const stamp = now.toISOString();
    const { lastInsertRowid } = this.#db
      .prepare('INSERT INTO users (username, display_name, password_hash, role, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)')
      .run(username, displayName, hash, role, stamp, stamp);
    return this.getUser(Number(lastInsertRowid));
  }

  #keepOneAdmin() {
    if (this.#db.prepare("SELECT COUNT(*) AS count FROM users WHERE role = 'admin'").get().count <= 1) {
      throw new ApiError(409, 'Il doit rester au moins un administrateur.');
    }
  }

  #openSession(userId, label, now) {
    const token = `vns_${randomBytes(32).toString('hex')}`;
    const stamp = now.toISOString();
    const expiresAt = new Date(now.getTime() + SESSION_TTL_MS).toISOString();
    this.#db.prepare('INSERT INTO sessions (token_hash, user_id, label, created_at, last_seen_at, expires_at) VALUES (?, ?, ?, ?, ?, ?)')
      .run(digest(token), userId, label, stamp, stamp, expiresAt);
    return { token, expiresAt };
  }

  // Empreinte sans mot de passe connu, vérifiée quand l'identifiant n'existe pas :
  // la durée de la réponse ne révèle pas quels comptes existent.
  #decoyHash() {
    return this.#decoy ??= hashPassword(randomBytes(32).toString('hex'), this.#scrypt);
  }
}
