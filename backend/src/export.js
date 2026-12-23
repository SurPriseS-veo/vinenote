import { createReadStream } from 'node:fs';
import { access } from 'node:fs/promises';

const json = value => [Buffer.from(`${JSON.stringify(value, null, 2)}\n`)];

/**
 * Contenu de l'export du foyer, lisible sans VineNote : `articles.json` reprend tous les
 * articles et les photos sont rangées par ASIN. Aucun compte, mot de passe ni jeton n'y figure.
 */
export async function* exportEntries({ store, photos, exportedBy, now = new Date() }) {
  const items = store.allItems();
  yield { name: 'export.json', body: json({
    application: 'VineNote', format: 1, exportedAt: now.toISOString(), exportedBy,
    items: items.length, photos: items.reduce((total, item) => total + item.photos.length, 0),
  }) };
  const { name, aiReviewPrompt, accountStats } = store.household();
  yield { name: 'foyer.json', body: json({ name, aiReviewPrompt, accountStats }) };
  yield { name: 'articles.json', body: json(items) };
  const missing = [];
  for (const item of items) {
    for (const [index, photo] of item.photos.entries()) {
      const name = `photos/${item.asin}/${String(index + 1).padStart(2, '0')}-${photo.id}.jpg`;
      const file = photos.file(photo.id);
      // Fichier perdu sur le disque : signalé dans l'archive, sans interrompre tout l'export.
      try { await access(file); }
      catch { missing.push(name); continue; }
      yield { name, body: createReadStream(file) };
    }
  }
  if (missing.length) yield { name: 'photos-manquantes.json', body: json(missing) };
}
