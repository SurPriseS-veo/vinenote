import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';

// Ce que le navigateur charge : le manifeste, et les fichiers des dossiers qu'il désigne.
const FOLDERS = ['icons', 'popup', 'scripts'];
const FILE = /^[A-Za-z0-9][A-Za-z0-9._-]*\.(?:js|html|css|png|json)$/;
const VERSION = /^\d{1,5}(?:\.\d{1,5}){1,3}$/;

/**
 * Extension du navigateur que l'instance embarque et propose en téléchargement, dans sa
 * propre version. `dir` : dossier de l'extension (EXTENSION_DIR). Sans dossier, ou sans
 * manifeste lisible, l'instance ne propose rien.
 */
export class ExtensionPackage {
  #dir;
  constructor(dir) {
    this.#dir = dir || null;
  }

  /** Version annoncée par le manifeste, ou `null` si l'extension n'est pas fournie. */
  async version() {
    if (!this.#dir) return null;
    try {
      const { version } = JSON.parse(await readFile(join(this.#dir, 'manifest.json'), 'utf8'));
      return typeof version === 'string' && VERSION.test(version) ? version : null;
    } catch { return null; }
  }

  /**
   * Fichiers de l'archive, à la racine : le dossier décompressé est celui que le navigateur
   * charge. Rien d'autre que ce qu'il exécute ne sort (ni tests, ni dépendances, ni fichier caché).
   */
  async *entries() {
    yield { name: 'manifest.json', body: [await readFile(join(this.#dir, 'manifest.json'))] };
    for (const folder of FOLDERS) {
      const listed = await readdir(join(this.#dir, folder), { withFileTypes: true });
      const names = listed.filter(entry => entry.isFile() && FILE.test(entry.name)).map(entry => entry.name).sort();
      for (const name of names) yield { name: `${folder}/${name}`, body: [await readFile(join(this.#dir, folder, name))] };
    }
  }
}
