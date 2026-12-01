import { once } from 'node:events';

const table = Array.from({ length: 256 }, (_, index) => {
  let value = index;
  for (let bit = 0; bit < 8; bit++) value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
  return value >>> 0;
});

function crc32(previous, bytes) {
  let crc = previous;
  for (const byte of bytes) crc = table[(crc ^ byte) & 255] ^ (crc >>> 8);
  return crc >>> 0;
}

/** ZIP store format: photos are already compressed; no temporary file. */
export async function writeZip(stream, entries) {
  // Destinataire parti en cours de route : sans ce signal, l'attente du « drain » ne finirait jamais.
  const gone = new AbortController();
  const onClose = () => gone.abort();
  stream.once('close', onClose);
  try { await writeEntries(stream, entries, gone.signal); }
  finally { stream.off('close', onClose); }
}

async function writeEntries(stream, entries, signal) {
  const central = [];
  let offset = 0;
  const add = async bytes => {
    if (stream.destroyed) throw new Error('Téléchargement interrompu.');
    if (!stream.write(bytes)) await once(stream, 'drain', { signal });
    offset += bytes.length;
  };
  for await (const entry of entries) {
    const name = Buffer.from(entry.name, 'utf8');
    if (!name.length || name.length > 65535 || entry.name.startsWith('/') || entry.name.includes('..')) {
      throw new Error('Nom de fichier ZIP invalide.');
    }
    if (central.length >= 65535) throw new Error('Archive ZIP trop volumineuse.');
    const start = offset;
    const header = Buffer.alloc(30);
    header.writeUInt32LE(0x04034b50, 0);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(0x808, 6); // data descriptor + UTF-8
    header.writeUInt16LE(0, 8); // already-compressed JPEG / JSON kept verbatim
    header.writeUInt16LE(name.length, 26);
    await add(header);
    await add(name);
    let crc = 0xffffffff, size = 0;
    for await (const chunk of entry.body) {
      const bytes = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      size += bytes.length;
      if (size > 0xffffffff || offset + bytes.length > 0xffffffff) throw new Error('Archive ZIP supérieure à 4 Gio.');
      crc = crc32(crc, bytes);
      await add(bytes);
    }
    crc = (crc ^ 0xffffffff) >>> 0;
    const descriptor = Buffer.alloc(16);
    descriptor.writeUInt32LE(0x08074b50, 0);
    descriptor.writeUInt32LE(crc, 4);
    descriptor.writeUInt32LE(size, 8);
    descriptor.writeUInt32LE(size, 12);
    await add(descriptor);
    central.push({ name, start, crc, size });
  }
  const centralStart = offset;
  for (const entry of central) {
    const header = Buffer.alloc(46);
    header.writeUInt32LE(0x02014b50, 0);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(20, 6);
    header.writeUInt16LE(0x808, 8);
    header.writeUInt32LE(entry.crc, 16);
    header.writeUInt32LE(entry.size, 20);
    header.writeUInt32LE(entry.size, 24);
    header.writeUInt16LE(entry.name.length, 28);
    header.writeUInt32LE(entry.start, 42);
    await add(header);
    await add(entry.name);
  }
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(central.length, 8);
  end.writeUInt16LE(central.length, 10);
  end.writeUInt32LE(offset - centralStart, 12);
  end.writeUInt32LE(centralStart, 16);
  await add(end);
}
