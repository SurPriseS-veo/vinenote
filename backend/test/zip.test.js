import test from 'node:test';
import assert from 'node:assert/strict';
import { PassThrough, Writable } from 'node:stream';
import { writeZip } from '../src/zip.js';
import { readZip } from './support.js';

async function archive(entries) {
  const output = new PassThrough();
  const chunks = [];
  output.on('data', bytes => chunks.push(bytes));
  await writeZip(output, entries);
  output.end();
  return Buffer.concat(chunks);
}

test('ZIP streams JSON and photos without a temporary file', async () => {
  const zip = await archive([
    { name: 'compte.json', body: [Buffer.from('hello')] },
    { name: 'photos/00001.jpg', body: [Buffer.from([1, 2]), Buffer.from([3])] },
  ]);
  assert.equal(zip.readUInt32LE(0), 0x04034b50);
  assert.equal(zip.subarray(30, 41).toString(), 'compte.json');
  assert.equal(zip.subarray(41, 46).toString(), 'hello');
  assert.equal(zip.readUInt32LE(46), 0x08074b50);
  assert.equal(zip.readUInt32LE(50), 0x3610a686); // CRC32 of "hello"
  assert.equal(zip.readUInt32LE(zip.length - 22), 0x06054b50);
  assert.equal(zip.readUInt16LE(zip.length - 14), 2);
  assert.deepEqual([...readZip(zip)], [['compte.json', Buffer.from('hello')], ['photos/00001.jpg', Buffer.from([1, 2, 3])]]);
});

test('ZIP refuses entry names that could escape the extraction folder', async () => {
  for (const name of ['', '/etc/passwd', '../secret.txt', 'photos/../../x']) {
    await assert.rejects(archive([{ name, body: [Buffer.from('x')] }]), /Nom de fichier ZIP invalide/, name);
  }
});

test('ZIP writing stops when the recipient leaves instead of waiting forever', async () => {
  // Destinataire qui n'accuse jamais réception : l'écriture attend, puis la connexion se ferme.
  const stuck = new Writable({ highWaterMark: 1, write() {} });
  const pending = writeZip(stuck, [{ name: 'a.bin', body: [Buffer.alloc(1024)] }]);
  setImmediate(() => stuck.destroy());
  await assert.rejects(pending);
  await assert.rejects(writeZip(stuck, [{ name: 'b.bin', body: [Buffer.alloc(8)] }]), /Téléchargement interrompu/);
});
