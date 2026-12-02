import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

// Les dates sont des chaînes ISO 8601 UTC à longueur fixe (`2026-11-30T14:05:09.123Z`) :
// lisibles dans n'importe quel outil SQLite, et leur ordre alphabétique est l'ordre du temps.
const ISO = column => `${column} LIKE '____-__-__T__:__:__.___Z'`;

// Une entrée par version du schéma, appliquée une seule fois et dans l'ordre.
// Ne jamais modifier une migration publiée : en ajouter une à la suite.
export const MIGRATIONS = [
  `
  CREATE TABLE items (
    asin TEXT PRIMARY KEY CHECK (length(asin) = 10 AND asin NOT GLOB '*[^A-Z0-9]*'),
    title TEXT NOT NULL,
    image_url TEXT NOT NULL DEFAULT '',
    order_date TEXT NOT NULL CHECK (${ISO('order_date')}),
    price TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'ordered'
      CHECK (status IN ('ordered', 'received', 'testing', 'reviewed', 'validated')),
    quality_rating TEXT NOT NULL DEFAULT '',
    review_status_text TEXT NOT NULL DEFAULT '',
    review_url TEXT NOT NULL DEFAULT '',
    rating INTEGER NOT NULL DEFAULT 0 CHECK (rating BETWEEN 0 AND 5),
    pros TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(pros)),
    cons TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(cons)),
    review_draft TEXT NOT NULL DEFAULT '',
    disposition TEXT NOT NULL DEFAULT 'kept' CHECK (disposition IN ('kept', 'sold', 'donated')),
    resale_price REAL CHECK (resale_price IS NULL OR resale_price BETWEEN 0 AND 1000000),
    resale_platform TEXT NOT NULL DEFAULT '',
    disposition_date TEXT CHECK (disposition_date IS NULL OR ${ISO('disposition_date')}),
    disposition_recipient TEXT NOT NULL DEFAULT '',
    validated_at TEXT CHECK (validated_at IS NULL OR ${ISO('validated_at')}),
    created_at TEXT NOT NULL CHECK (${ISO('created_at')}),
    updated_at TEXT NOT NULL CHECK (${ISO('updated_at')})
  ) STRICT;
  CREATE INDEX items_by_order ON items (order_date DESC, asin DESC);
  CREATE INDEX items_by_status ON items (status, order_date DESC, asin DESC);
  CREATE INDEX items_by_disposition ON items (disposition, order_date DESC, asin DESC);
  CREATE INDEX items_by_update ON items (updated_at);

  -- Jetons de l'extension (import) et des agents MCP (read, write).
  -- Seule l'empreinte SHA-256 est conservée : un jeton perdu se remplace, il ne se relit pas.
  CREATE TABLE api_tokens (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
    scope TEXT NOT NULL CHECK (scope IN ('import', 'read', 'write')),
    token_hash BLOB NOT NULL UNIQUE CHECK (length(token_hash) = 32),
    prefix TEXT NOT NULL,
    created_at TEXT NOT NULL CHECK (${ISO('created_at')}),
    last_used_at TEXT CHECK (last_used_at IS NULL OR ${ISO('last_used_at')})
  ) STRICT;

  -- Nombre d'articles acceptés par jour : borne les imports d'un jeton volé.
  CREATE TABLE import_usage (
    day TEXT PRIMARY KEY CHECK (day LIKE '____-__-__'),
    accepted_items INTEGER NOT NULL CHECK (accepted_items >= 0)
  ) STRICT;

  -- Réglages et données uniques de l'instance (statistiques du compte Vine…), en JSON.
  CREATE TABLE settings (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL CHECK (json_valid(value))
  ) STRICT;
  `,
  // 2 — Comptes locaux : une instance = un foyer, dont les membres ont chacun leur compte.
  `
  CREATE TABLE users (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL UNIQUE CHECK (length(username) BETWEEN 3 AND 32 AND username NOT GLOB '*[^a-z0-9._-]*'),
    display_name TEXT NOT NULL CHECK (length(display_name) BETWEEN 1 AND 80),
    -- scrypt$N$r$p$sel$empreinte : jamais le mot de passe.
    password_hash TEXT NOT NULL CHECK (password_hash LIKE 'scrypt$%'),
    role TEXT NOT NULL CHECK (role IN ('admin', 'member')),
    created_at TEXT NOT NULL CHECK (${ISO('created_at')}),
    updated_at TEXT NOT NULL CHECK (${ISO('updated_at')})
  ) STRICT;

  -- Sessions de l'application (cookie de la PWA, jeton de l'APK) : seule l'empreinte est conservée.
  CREATE TABLE sessions (
    token_hash BLOB PRIMARY KEY CHECK (length(token_hash) = 32),
    user_id INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    label TEXT NOT NULL DEFAULT '' CHECK (length(label) <= 80),
    created_at TEXT NOT NULL CHECK (${ISO('created_at')}),
    last_seen_at TEXT NOT NULL CHECK (${ISO('last_seen_at')}),
    expires_at TEXT NOT NULL CHECK (${ISO('expires_at')})
  ) STRICT, WITHOUT ROWID;
  CREATE INDEX sessions_by_user ON sessions (user_id);

  -- Propriétaire du jeton : supprimer un membre révoque ses jetons.
  -- NULL : jeton créé en ligne de commande, rattaché à l'instance.
  ALTER TABLE api_tokens ADD COLUMN user_id INTEGER REFERENCES users (id) ON DELETE CASCADE;
  `,
  // 3 — Photos : la ligne est ici, le fichier JPEG dans DATA_DIR/photos/<2 premiers caractères>/<id>.jpg.
  `
  CREATE TABLE photos (
    id TEXT PRIMARY KEY CHECK (length(id) = 32 AND id NOT GLOB '*[^a-f0-9]*'),
    -- Un article qui a encore des photos ne peut pas être supprimé.
    asin TEXT NOT NULL REFERENCES items (asin) ON DELETE RESTRICT,
    uploaded_by INTEGER REFERENCES users (id) ON DELETE SET NULL,
    size_bytes INTEGER NOT NULL CHECK (size_bytes BETWEEN 1 AND 5242880),
    created_at TEXT NOT NULL CHECK (${ISO('created_at')})
  ) STRICT, WITHOUT ROWID;
  CREATE INDEX photos_by_item ON photos (asin, created_at);

  -- Date du dernier nettoyage qui a retiré les photos de l'article ; NULL s'il en a ou n'en a jamais eu.
  ALTER TABLE items ADD COLUMN photos_purged_at TEXT CHECK (photos_purged_at IS NULL OR ${ISO('photos_purged_at')});
  `,
  // 4 — File d'avis IA : demande depuis l'application, consigne ponctuelle et avis rédigé par l'agent.
  `
  ALTER TABLE items ADD COLUMN ai_review TEXT NOT NULL DEFAULT '';
  ALTER TABLE items ADD COLUMN ai_review_requested_at TEXT CHECK (ai_review_requested_at IS NULL OR ${ISO('ai_review_requested_at')});
  ALTER TABLE items ADD COLUMN ai_review_prompt TEXT NOT NULL DEFAULT '';
  ALTER TABLE items ADD COLUMN ai_review_updated_at TEXT CHECK (ai_review_updated_at IS NULL OR ${ISO('ai_review_updated_at')});
  CREATE INDEX items_by_ai_request ON items (ai_review_requested_at) WHERE ai_review_requested_at IS NOT NULL;
  `,
];

/** Exécute `work` dans une transaction d'écriture ; toute erreur annule l'ensemble. */
export function transaction(db, work) {
  db.exec('BEGIN IMMEDIATE');
  try {
    const result = work();
    db.exec('COMMIT');
    return result;
  } catch (error) {
    db.exec('ROLLBACK');
    throw error;
  }
}

export function migrate(db, migrations = MIGRATIONS) {
  const current = db.prepare('PRAGMA user_version').get().user_version;
  if (current > migrations.length) {
    throw new Error(`Base au schéma ${current}, plus récent que cette version (${migrations.length}). Mettez VineNote à jour.`);
  }
  for (let version = current; version < migrations.length; version++) {
    // Le numéro de schéma avance dans la même transaction : une migration interrompue ne laisse rien.
    transaction(db, () => {
      db.exec(migrations[version]);
      db.exec(`PRAGMA user_version = ${version + 1}`);
    });
  }
  return migrations.length;
}

/** Ouvre (ou crée) la base et l'amène au schéma courant. `:memory:` sert aux tests. */
export function openDatabase(file) {
  if (file !== ':memory:') mkdirSync(dirname(file), { recursive: true });
  const db = new DatabaseSync(file);
  try {
    // WAL : les lectures ne bloquent pas pendant une écriture. Exige un disque local,
    // pas un partage réseau (NFS, SMB).
    db.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;');
    migrate(db);
  } catch (error) {
    db.close();
    throw error;
  }
  return db;
}
