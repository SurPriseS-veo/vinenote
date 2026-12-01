import { randomBytes } from 'node:crypto';
import { mkdir, readdir, rename, rm, stat, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { transaction } from './db.js';
import { ApiError } from './validation.js';

export const MAX_PHOTO_BYTES = 5 * 1024 * 1024;
export const MAX_PHOTOS_PER_ITEM = 10;
const ID = /^[a-f0-9]{32}$/;
const DAY_MS = 24 * 60 * 60 * 1000;
const HOUR_MS = 60 * 60 * 1000;
const cutoff = (days, now) => new Date(now.getTime() - days * DAY_MS).toISOString();
// Photos des articles dont l'avis est validé depuis plus de `days` jours : seul critère du nettoyage.
const EXPIRED = "FROM photos p JOIN items i ON i.asin = p.asin WHERE i.status = 'validated' AND i.validated_at <= ?";

/**
 * Photos des articles. La base fait foi : une photo existe si sa ligne existe. Le nom du
 * fichier vient d'un identifiant tiré par le serveur, jamais d'une valeur envoyée par un client.
 */
export class Photos {
  #db;
  #dir;
  constructor(db, dir) {
    this.#db = db;
    this.#dir = dir;
  }

  file(id) {
    return join(this.#dir, id.slice(0, 2), `${id}.jpg`);
  }

  /** Enregistre un JPEG pour l'article et renvoie l'identifiant de la photo. */
  async add(asin, bytes, userId = null, now = new Date()) {
    if (!Buffer.isBuffer(bytes) || bytes.length < 4 || bytes.length > MAX_PHOTO_BYTES || bytes[0] !== 0xff || bytes[1] !== 0xd8 || bytes[2] !== 0xff) {
      throw new ApiError(400, 'Photo JPEG requise, limitée à 5 Mio.');
    }
    this.#room(asin); // refus avant toute écriture sur le disque
    const id = randomBytes(16).toString('hex');
    const file = this.file(id);
    await mkdir(dirname(file), { recursive: true });
    // Écriture puis renommage : un fichier à son nom définitif est toujours complet.
    await writeFile(`${file}.tmp`, bytes);
    await rename(`${file}.tmp`, file);
    try {
      transaction(this.#db, () => {
        this.#room(asin);
        const stamp = now.toISOString();
        // Les photos d'un article se suivent dans l'ordre de leur ajout. Deux photos arrivées
        // dans la même milliseconde ne portent donc jamais la même date : sans cela, c'est leur
        // identifiant, tiré au hasard, qui les départagerait.
        const { last } = this.#db.prepare('SELECT MAX(created_at) AS last FROM photos WHERE asin = ?').get(asin);
        const createdAt = last && last >= stamp ? new Date(Date.parse(last) + 1).toISOString() : stamp;
        this.#db.prepare('INSERT INTO photos (id, asin, uploaded_by, size_bytes, created_at) VALUES (?, ?, ?, ?, ?)').run(id, asin, userId, bytes.length, createdAt);
        this.#db.prepare('UPDATE items SET photos_purged_at = NULL, updated_at = ? WHERE asin = ?').run(stamp, asin);
      });
    } catch (error) {
      await rm(file, { force: true });
      throw error;
    }
    return id;
  }

  /** Photo connue → ses informations et le chemin de son fichier ; sinon 404. */
  find(id) {
    const row = typeof id === 'string' && ID.test(id)
      ? this.#db.prepare('SELECT id, asin, size_bytes AS sizeBytes, created_at AS createdAt FROM photos WHERE id = ?').get(id)
      : undefined;
    if (!row) throw new ApiError(404, 'Photo introuvable.');
    return { ...row, file: this.file(row.id) };
  }

  /** Supprime la photo et renvoie l'ASIN de son article. */
  async remove(id, now = new Date()) {
    const photo = this.find(id);
    transaction(this.#db, () => {
      this.#db.prepare('DELETE FROM photos WHERE id = ?').run(id);
      this.#db.prepare('UPDATE items SET updated_at = ? WHERE asin = ?').run(now.toISOString(), photo.asin);
    });
    await rm(photo.file, { force: true });
    return photo.asin;
  }

  usage() {
    return { ...this.#db.prepare('SELECT COUNT(*) AS photos, COALESCE(SUM(size_bytes), 0) AS bytes FROM photos').get() };
  }

  /** Ce que `cleanup` supprimerait, sans rien toucher. */
  cleanupPreview(days, now = new Date()) {
    const row = this.#db.prepare(`SELECT COUNT(*) AS photos, COALESCE(SUM(p.size_bytes), 0) AS bytes, COUNT(DISTINCT p.asin) AS items ${EXPIRED}`).get(cutoff(days, now));
    return { days, ...row };
  }

  /**
   * Supprime les photos des articles validés depuis plus de `days` jours. Les fiches et leurs
   * textes restent. `leftover` : fichiers que le disque a refusé de supprimer, repris par `sweep`.
   */
  async cleanup(days, now = new Date()) {
    const stamp = now.toISOString();
    const removed = transaction(this.#db, () => {
      const rows = this.#db.prepare(`SELECT p.id, p.asin, p.size_bytes AS sizeBytes ${EXPIRED}`).all(cutoff(days, now));
      for (const asin of new Set(rows.map(row => row.asin))) {
        this.#db.prepare('DELETE FROM photos WHERE asin = ?').run(asin);
        this.#db.prepare('UPDATE items SET photos_purged_at = ?, updated_at = ? WHERE asin = ?').run(stamp, stamp, asin);
      }
      return rows;
    });
    const results = await Promise.allSettled(removed.map(photo => rm(this.file(photo.id), { force: true })));
    return {
      days, photos: removed.length, bytes: removed.reduce((total, photo) => total + photo.sizeBytes, 0),
      items: new Set(removed.map(photo => photo.asin)).size,
      leftover: results.filter(result => result.status === 'rejected').length,
    };
  }

  /**
   * Supprime les fichiers sans ligne en base (envoi interrompu, suppression inachevée) et
   * renvoie leur nombre. Un fichier de moins d'une heure est laissé : son envoi peut être en cours.
   */
  async sweep(now = Date.now()) {
    let removed = 0;
    let shards;
    try { shards = await readdir(this.#dir, { withFileTypes: true }); }
    catch (error) {
      if (error.code === 'ENOENT') return 0; // aucune photo n'a encore été envoyée
      throw error;
    }
    for (const shard of shards.filter(entry => entry.isDirectory())) {
      for (const name of await readdir(join(this.#dir, shard.name))) {
        const id = /^([a-f0-9]{32})\.jpg$/.exec(name)?.[1];
        if (id && this.#db.prepare('SELECT 1 FROM photos WHERE id = ?').get(id)) continue;
        const file = join(this.#dir, shard.name, name);
        if (now - (await stat(file)).mtimeMs < HOUR_MS) continue;
        await rm(file, { force: true });
        removed++;
      }
    }
    return removed;
  }

  #room(asin) {
    if (!this.#db.prepare('SELECT 1 FROM items WHERE asin = ?').get(asin)) throw new ApiError(404, 'Article introuvable.');
    if (this.#db.prepare('SELECT COUNT(*) AS count FROM photos WHERE asin = ?').get(asin).count >= MAX_PHOTOS_PER_ITEM) {
      throw new ApiError(409, `Maximum de ${MAX_PHOTOS_PER_ITEM} photos par article.`);
    }
  }
}
