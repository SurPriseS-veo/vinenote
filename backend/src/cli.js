// Administration en ligne de commande, sur la même base que le serveur (DATA_DIR).
// En Docker : docker compose exec vinenote node src/cli.js user reset-password <nom>
import { randomBytes } from 'node:crypto';
import { parseArgs } from 'node:util';
import { Accounts, TOKEN_SCOPES } from './accounts.js';
import { databaseFile } from './config.js';
import { openDatabase } from './db.js';
import { ApiError } from './validation.js';

const USAGE = `Usage :
  node src/cli.js user list
  node src/cli.js user reset-password <nom d'utilisateur>
  node src/cli.js token create --name <nom> --scope <${TOKEN_SCOPES.join('|')}>
  node src/cli.js token list
  node src/cli.js token revoke <id>

Portées : import (extension navigateur), read (agent MCP en lecture), write (agent MCP en lecture et rédaction).
Le premier compte se crée dans l'application ; reset-password sert quand un mot de passe est perdu.`;
const usage = () => { throw new ApiError(400, USAGE); };

async function run(accounts, argv, print) {
  const { values, positionals } = parseArgs({
    args: argv, allowPositionals: true,
    options: { name: { type: 'string' }, scope: { type: 'string' } },
  });
  const [group, action, target] = positionals;
  if (group === 'user' && action === 'list') {
    const users = accounts.listUsers();
    if (!users.length) print('Aucun compte : ouvrez l’application pour créer l’administrateur.');
    for (const user of users) print(`${user.id}\t${user.role}\t${user.username}\t${user.displayName}\tcréé ${user.createdAt}`);
  } else if (group === 'user' && action === 'reset-password') {
    const user = accounts.listUsers().find(candidate => candidate.username === String(target).toLowerCase());
    if (!user) throw new ApiError(404, `Aucun compte « ${target} ».`);
    const password = randomBytes(12).toString('base64url');
    await accounts.updateUser(user.id, { password });
    print(`Mot de passe de « ${user.username} » remplacé, ses appareils sont déconnectés. À changer après connexion :`);
    print(password);
  } else if (group === 'token' && action === 'create') {
    const created = accounts.createToken({ name: values.name, scope: values.scope });
    print(`Jeton n° ${created.id} « ${created.name} » (${created.scope}) créé. Copiez-le maintenant, il ne sera plus affiché :`);
    print(created.token);
  } else if (group === 'token' && action === 'list') {
    const tokens = accounts.listTokens();
    if (!tokens.length) print('Aucun jeton.');
    for (const token of tokens) {
      print(`${token.id}\t${token.scope}\t${token.prefix}…\t${token.name}\t${token.owner ?? 'instance'}\tcréé ${token.createdAt}\tutilisé ${token.lastUsedAt ?? 'jamais'}`);
    }
  } else if (group === 'token' && action === 'revoke') {
    const id = Number(target);
    if (!Number.isSafeInteger(id) || id < 1) usage();
    print(accounts.revokeToken(id) ? `Jeton n° ${id} révoqué.` : `Aucun jeton n° ${id}.`);
  } else usage();
}

const db = openDatabase(databaseFile());
try {
  await run(new Accounts(db), process.argv.slice(2), console.log);
} catch (error) {
  // Erreurs d'usage : message seul. Le reste garde sa trace pour le diagnostic.
  if (error instanceof ApiError || error.code?.startsWith('ERR_PARSE_ARGS')) console.error(error.message);
  else console.error(error);
  process.exitCode = 1;
} finally {
  db.close();
}
