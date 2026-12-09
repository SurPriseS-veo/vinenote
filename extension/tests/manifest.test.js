const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, '../manifest.json'), 'utf8'));
// Identifiant que le navigateur déduit de la clé publique du manifeste : les 16 premiers
// octets de son empreinte SHA-256, écrits avec les lettres a à p.
const extensionId = der => crypto.createHash('sha256').update(der).digest().subarray(0, 16).toString('hex')
  .replace(/[0-9a-f]/g, digit => String.fromCharCode(97 + parseInt(digit, 16)));

test('the extension keeps one identity wherever its folder is: the manifest key never changes', () => {
  const der = Buffer.from(manifest.key, 'base64');
  assert.equal(der.toString('base64'), manifest.key, 'clé en base64, sur une seule ligne');
  const publicKey = crypto.createPublicKey({ key: der, format: 'der', type: 'spki' });
  assert.deepEqual([publicKey.type, publicKey.asymmetricKeyType], ['public', 'rsa']);
  // Sans cette clé, le navigateur tire l'identifiant du chemin du dossier : chaque mise à jour
  // décompressée ailleurs devenait une autre extension, aux réglages vides. Changer la clé
  // aurait le même effet chez tous les utilisateurs : cet identifiant ne doit jamais bouger.
  assert.equal(extensionId(der), 'llingakjpdalhlgnedpeameecpkdnoce');
});

test('the manifest carries no private key material', () => {
  const text = fs.readFileSync(path.join(__dirname, '../manifest.json'), 'utf8');
  assert.doesNotMatch(text, /PRIVATE KEY/);
  assert.throws(() => crypto.createPrivateKey({ key: Buffer.from(manifest.key, 'base64'), format: 'der', type: 'pkcs8' }));
});

test('content scripts target only orders, reviews and account pages, leaving /vine/vine-items untouched', () => {
  assert.ok(manifest.permissions.includes('alarms'));
  assert.ok(!manifest.permissions.includes('tabs'));
  const matches = manifest.content_scripts.flatMap(entry => entry.matches);
  assert.ok(matches.some(pattern => pattern.includes('/vine/account*')));
  assert.ok(matches.some(pattern => pattern.includes('/vine/orders*')));
  assert.ok(matches.some(pattern => pattern.includes('/vine/vine-reviews*')));
  assert.ok(matches.every(pattern => !pattern.endsWith('/vine/*') && !pattern.includes('vine-items')));
});
