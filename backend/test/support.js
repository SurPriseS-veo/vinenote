// Outils partagés par les tests (ce fichier n'est pas une suite : son nom ne finit pas par .test.js).
import assert from 'node:assert/strict';
import { crc32 } from 'node:zlib';

/** Faux JPEG : seuls l'en-tête et la taille comptent pour le serveur. */
export const jpeg = (size = 2048, fill = 7) => Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(size - 4, fill)]);

/** Lit une archive ZIP sans compression et vérifie chaque somme de contrôle. Renvoie nom → contenu. */
export function readZip(archive) {
  const end = archive.length - 22;
  assert.equal(archive.readUInt32LE(end), 0x06054b50, 'fin d’archive ZIP absente');
  const files = new Map();
  let position = archive.readUInt32LE(end + 16);
  for (let index = 0; index < archive.readUInt16LE(end + 10); index++) {
    assert.equal(archive.readUInt32LE(position), 0x02014b50, 'entrée du répertoire ZIP invalide');
    const size = archive.readUInt32LE(position + 24);
    const nameLength = archive.readUInt16LE(position + 28);
    const name = archive.subarray(position + 46, position + 46 + nameLength).toString('utf8');
    const local = archive.readUInt32LE(position + 42);
    const start = local + 30 + archive.readUInt16LE(local + 26) + archive.readUInt16LE(local + 28);
    const content = archive.subarray(start, start + size);
    assert.equal(crc32(content), archive.readUInt32LE(position + 16), `somme de contrôle de ${name}`);
    files.set(name, content);
    position += 46 + nameLength + archive.readUInt16LE(position + 30) + archive.readUInt16LE(position + 32);
  }
  return files;
}
