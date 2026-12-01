import test from 'node:test';
import assert from 'node:assert/strict';
import { Accounts, SCRYPT, SESSION_TTL_MS, hashPassword, verifyPassword } from '../src/accounts.js';
import { openDatabase } from '../src/db.js';

// Dérivation légère pour la vitesse des tests ; le coût réel est vérifié une fois ci-dessous.
const FAST = { N: 1024, r: 8, p: 1 };
function open(scrypt = FAST) {
  const db = openDatabase(':memory:');
  return { db, accounts: new Accounts(db, { scrypt }) };
}
const [T0, T1, T2] = ['2026-11-01', '2026-11-02', '2026-11-03'].map(day => new Date(`${day}T10:00:00.000Z`));
const iso = date => date.toISOString();
const after = (date, ms) => new Date(date.getTime() + ms);
const MINUTE = 60 * 1000;
const alice = { username: 'alice', displayName: 'Alice', password: 'correct horse battery' };
const bob = { username: 'bob', displayName: 'Bob', password: 'mot de passe de bob', role: 'member' };

test('passwords: production cost works, salted, typed the same on every keyboard', async () => {
  const hash = await hashPassword('Phrase de passe du foyer');
  assert.match(hash, new RegExp(`^scrypt\\$${SCRYPT.N}\\$${SCRYPT.r}\\$${SCRYPT.p}\\$[\\w-]{22}\\$[\\w-]{43}$`));
  assert.equal(await verifyPassword('Phrase de passe du foyer', hash), true);
  assert.equal(await verifyPassword('phrase de passe du foyer', hash), false);
  assert.notEqual(await hashPassword('identique', FAST), await hashPassword('identique', FAST));
  // « é » en un caractère ou en e + accent : même mot de passe.
  assert.equal(await verifyPassword('café du matin', await hashPassword('café du matin', FAST)), true);
  assert.equal(await verifyPassword('x', 'md5$abc'), false);
});

test('first account: administrator, created once even when two people arrive together', async () => {
  const { accounts } = open();
  assert.equal(accounts.setupRequired(), true);
  const results = await Promise.allSettled([
    accounts.createFirstAdmin(alice, T0), accounts.createFirstAdmin({ ...alice, username: 'mallory' }, T0),
  ]);
  assert.deepEqual(results.map(result => result.status).sort(), ['fulfilled', 'rejected']);
  assert.equal(results.find(result => result.status === 'rejected').reason.status, 409);
  assert.equal(accounts.setupRequired(), false);
  assert.deepEqual(accounts.listUsers().map(user => user.role), ['admin']);
  await assert.rejects(accounts.createFirstAdmin({ ...alice, username: 'eve' }), { status: 409 });
});

test('login and sessions: one answer for every failure, nothing readable in the database', async () => {
  const { db, accounts } = open();
  const created = await accounts.createFirstAdmin(alice, T0);
  assert.deepEqual(created, { id: 1, username: 'alice', displayName: 'Alice', role: 'admin', createdAt: iso(T0) });

  const session = await accounts.login({ username: 'alice', password: alice.password, label: 'Chrome' }, T0);
  assert.match(session.token, /^vns_[a-f0-9]{64}$/);
  assert.deepEqual([session.user, session.expiresAt], [created, iso(after(T0, SESSION_TTL_MS))]);
  const refused = { status: 401, message: 'Identifiant ou mot de passe incorrect.' };
  await assert.rejects(accounts.login({ username: 'alice', password: 'mauvais mot de passe' }), refused);
  await assert.rejects(accounts.login({ username: 'personne', password: alice.password }), refused);
  for (const row of [...db.prepare('SELECT * FROM users').all(), ...db.prepare('SELECT * FROM sessions').all()]) {
    for (const value of Object.values(row)) {
      assert.notEqual(value, alice.password);
      assert.notEqual(value, session.token);
    }
  }

  assert.deepEqual(accounts.resolveSession(session.token, T0), { user: created, renewed: false });
  for (const bad of ['vns_' + 'f'.repeat(64), 'vnt_' + 'a'.repeat(64), session.token.toUpperCase(), '', null, undefined]) {
    assert.equal(accounts.resolveSession(bad, T0), null);
  }
  // Chaque usage repousse l'échéance, avec une écriture toutes les cinq minutes au plus.
  assert.equal(accounts.resolveSession(session.token, after(T0, 4 * MINUTE)).renewed, false);
  const lastUse = after(T0, 6 * MINUTE);
  assert.equal(accounts.resolveSession(session.token, lastUse).renewed, true);
  assert.equal(accounts.resolveSession(session.token, after(T0, SESSION_TTL_MS + MINUTE)).renewed, true); // au-delà de l'échéance d'origine
  // Trente jours sans usage : la session expire et disparaît.
  const idle = await accounts.login({ username: 'alice', password: alice.password }, T0);
  assert.equal(accounts.resolveSession(idle.token, after(T0, SESSION_TTL_MS + 1000)), null);
  assert.equal(db.prepare('SELECT COUNT(*) AS n FROM sessions').get().n, 1);

  accounts.logout(session.token);
  assert.equal(accounts.resolveSession(session.token, lastUse), null);
  await accounts.login({ username: 'alice', password: alice.password }, T0);
  assert.equal(accounts.purgeExpiredSessions(after(T0, SESSION_TTL_MS + 1000)), 1);
});

test('a raised hashing cost is applied at the next successful login', async () => {
  const { db, accounts } = open();
  await accounts.createFirstAdmin(alice, T0);
  const stronger = new Accounts(db, { scrypt: { N: 2048, r: 8, p: 1 } });
  const stored = () => db.prepare('SELECT password_hash AS hash FROM users').get().hash;
  await assert.rejects(stronger.login({ username: 'alice', password: 'mauvais mot de passe' }), { status: 401 });
  assert.match(stored(), /^scrypt\$1024\$/);
  await stronger.login({ username: 'alice', password: alice.password });
  assert.match(stored(), /^scrypt\$2048\$/);
  await stronger.login({ username: 'alice', password: alice.password });
});

test('changing a password disconnects the other devices, not the one in use', async () => {
  const { accounts } = open();
  await accounts.createFirstAdmin(alice, T0);
  const here = await accounts.login({ username: 'alice', password: alice.password }, T0);
  const elsewhere = await accounts.login({ username: 'alice', password: alice.password }, T0);
  await assert.rejects(accounts.changeOwnPassword(1, 'mauvais mot de passe', 'nouvelle phrase de passe', here.token), { status: 403 });
  assert.notEqual(accounts.resolveSession(elsewhere.token, T0), null);

  await accounts.changeOwnPassword(1, alice.password, 'nouvelle phrase de passe', here.token, T1);
  assert.notEqual(accounts.resolveSession(here.token, T1), null);
  assert.equal(accounts.resolveSession(elsewhere.token, T1), null);
  await assert.rejects(accounts.login({ username: 'alice', password: alice.password }), { status: 401 });
  await accounts.login({ username: 'alice', password: 'nouvelle phrase de passe' });
});

test('members: created by an administrator, one administrator always remains', async () => {
  const { accounts } = open();
  await accounts.createFirstAdmin(alice, T0);
  assert.deepEqual(await accounts.createUser(bob, T1), { id: 2, username: 'bob', displayName: 'Bob', role: 'member', createdAt: iso(T1) });
  await assert.rejects(accounts.createUser({ ...bob, displayName: 'Autre Bob' }), { status: 409 });
  assert.deepEqual(accounts.listUsers().map(user => user.username), ['alice', 'bob']);

  await assert.rejects(accounts.updateUser(1, { role: 'member' }), { status: 409 });
  assert.throws(() => accounts.deleteUser(1), { status: 409 });
  assert.deepEqual(await accounts.updateUser(2, { role: 'admin', displayName: 'Robert' }, T2),
    { id: 2, username: 'bob', displayName: 'Robert', role: 'admin', createdAt: iso(T1) });
  assert.equal((await accounts.updateUser(1, { role: 'member' }, T2)).role, 'member');
  assert.equal(accounts.renameSelf(2, 'Bob').displayName, 'Bob');
  await assert.rejects(accounts.updateUser(99, { displayName: 'x' }), { status: 404 });
  assert.throws(() => accounts.deleteUser(99), { status: 404 });

  // Mot de passe remis par l'administrateur : le membre est déconnecté partout.
  const before = await accounts.login({ username: 'alice', password: alice.password });
  await accounts.updateUser(1, { password: 'remis par un administrateur' });
  assert.equal(accounts.resolveSession(before.token), null);
  const session = await accounts.login({ username: 'alice', password: 'remis par un administrateur' });

  // Compte supprimé : ses sessions et ses jetons d'accès cessent de fonctionner.
  const token = accounts.createToken({ name: 'Extension', scope: 'import', userId: 1 });
  accounts.verifyToken(token.token, 'import');
  accounts.deleteUser(1);
  assert.equal(accounts.resolveSession(session.token), null);
  assert.throws(() => accounts.verifyToken(token.token, 'import'), { status: 401 });
  assert.deepEqual(accounts.listUsers().map(user => user.username), ['bob']);
});

test('access tokens: shown once, stored hashed, scoped, owned, revocable', async () => {
  const { db, accounts } = open();
  await accounts.createFirstAdmin(alice, T0);
  await accounts.createUser(bob, T0);
  const extension = accounts.createToken({ name: '  Extension PC  ', scope: 'import', userId: 2 }, T0);
  const reader = accounts.createToken({ name: 'Claude Code', scope: 'read', userId: 1 }, T0);
  const writer = accounts.createToken({ name: 'Codex', scope: 'write' }, T0); // en ligne de commande : sans propriétaire
  assert.match(extension.token, /^vnt_[a-f0-9]{64}$/);
  assert.equal(extension.name, 'Extension PC');
  assert.notEqual(extension.token, reader.token);

  // La base ne contient que l'empreinte : une copie du fichier ne donne aucun jeton utilisable.
  const rows = db.prepare('SELECT * FROM api_tokens').all();
  assert.equal(rows.length, 3);
  for (const row of rows) {
    assert.equal(row.token_hash.length, 32);
    for (const value of Object.values(row)) assert.notEqual(value, extension.token);
  }
  const listed = { id: extension.id, name: 'Extension PC', scope: 'import', prefix: extension.token.slice(0, 12), createdAt: iso(T0), lastUsedAt: null, owner: 'bob' };
  assert.deepEqual(accounts.listTokens({ userId: 2 }), [listed]);
  assert.deepEqual(accounts.listTokens().map(token => token.owner), ['bob', 'alice', null]);

  assert.deepEqual(accounts.verifyToken(extension.token, 'import', T1), { id: extension.id, name: 'Extension PC', scope: 'import' });
  assert.equal(accounts.verifyToken(reader.token, 'read').scope, 'read');
  assert.equal(accounts.verifyToken(writer.token, 'read').scope, 'write'); // rédiger inclut lire
  assert.equal(accounts.verifyToken(writer.token, 'write').scope, 'write');
  assert.throws(() => accounts.verifyToken(reader.token, 'write'), { status: 403 });
  assert.throws(() => accounts.verifyToken(extension.token, 'read'), { status: 403 });
  assert.throws(() => accounts.verifyToken(writer.token, 'import'), { status: 403 });
  for (const bad of ['vnt_' + 'f'.repeat(64), 'a'.repeat(64), extension.token.toUpperCase(), '', null, undefined, 12]) {
    assert.throws(() => accounts.verifyToken(bad, 'import'), { status: 401 });
  }

  // Dernière utilisation : notée, sans écriture à chaque requête.
  const lastUsed = () => accounts.listTokens({ userId: 2 })[0].lastUsedAt;
  assert.equal(lastUsed(), iso(T1));
  accounts.verifyToken(extension.token, 'import', after(T1, 30000));
  assert.equal(lastUsed(), iso(T1));
  accounts.verifyToken(extension.token, 'import', T2);
  assert.equal(lastUsed(), iso(T2));

  // Un membre ne révoque que ses jetons ; sans restriction (administrateur), tous.
  assert.equal(accounts.revokeToken(extension.id, { userId: 1 }), false);
  assert.equal(accounts.revokeToken(extension.id, { userId: 2 }), true);
  assert.equal(accounts.revokeToken(extension.id), false);
  assert.throws(() => accounts.verifyToken(extension.token, 'import'), { status: 401 });
  assert.equal(accounts.revokeToken(writer.id), true);
  assert.equal(accounts.verifyToken(reader.token, 'read').id, reader.id);
  // Un numéro révoqué n'est jamais réattribué.
  assert.ok(accounts.createToken({ name: 'Nouveau', scope: 'import' }).id > writer.id);
  for (const bad of [{ name: '', scope: 'import' }, { name: 'x'.repeat(81), scope: 'import' }, { name: 'ok', scope: 'admin' }, { scope: 'import' }]) {
    assert.throws(() => accounts.createToken(bad), { status: 400 });
  }
  for (let count = accounts.listTokens({ userId: 2 }).length; count < 20; count++) accounts.createToken({ name: `Jeton ${count}`, scope: 'read', userId: 2 });
  assert.throws(() => accounts.createToken({ name: 'De trop', scope: 'read', userId: 2 }), { status: 409 });
});
