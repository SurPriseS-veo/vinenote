// Joue l'essai d'installation de zéro (tools/smoke-test.mjs) sans Docker, contre un
// serveur lancé pour l'occasion : dossier de données jetable, application web compilée
// (App-mobile/build/web), arrêt puis redémarrage du serveur entre les deux étapes.
//
//   node tools/smoke-test-local.mjs
//
// Rien ne reste après l'essai : ni compte, ni données. Le port est choisi libre.
import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { existsSync } from 'node:fs';
import { mkdtemp, rm } from 'node:fs/promises';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const web = join(root, 'App-mobile', 'build', 'web');
if (!existsSync(join(web, 'index.html'))) {
  console.error('Application web absente : lancer d’abord « flutter build web --release --no-web-resources-cdn » dans App-mobile.');
  process.exit(1);
}

const freePort = () => new Promise((found, failed) => {
  const probe = createServer();
  probe.once('error', failed);
  probe.listen(0, '127.0.0.1', () => {
    const { port } = probe.address();
    probe.close(() => found(port));
  });
});

const data = await mkdtemp(join(tmpdir(), 'vinenote-essai-'));
const port = await freePort();
const address = `http://127.0.0.1:${port}`;
// Mot de passe du compte d'essai : tiré au hasard, connu des deux étapes seulement.
const scenarioEnv = { ...process.env, SMOKE_URL: address, SMOKE_PASSWORD: randomBytes(24).toString('hex') };
let server = null;

async function start() {
  server = spawn(process.execPath, [join(root, 'backend', 'src', 'server.js')], {
    env: { ...process.env, PORT: String(port), DATA_DIR: data, WEB_DIR: web, EXTENSION_DIR: join(root, 'extension') },
    stdio: ['ignore', 'inherit', 'inherit'],
  });
  for (let tries = 0; tries < 80; tries++) {
    if (server.exitCode !== null) throw new Error('Le serveur s’est arrêté au démarrage.');
    // Tant que le serveur n'écoute pas, la connexion est refusée : on réessaie.
    const ready = await fetch(`${address}/healthz`).then(response => response.ok, () => false);
    if (ready) return;
    await new Promise(wake => setTimeout(wake, 250));
  }
  throw new Error('Le serveur ne répond pas.');
}

const stop = () => new Promise(stopped => {
  if (!server || server.exitCode !== null) return stopped();
  server.once('exit', stopped);
  server.kill();
});

const play = phase => new Promise((passed, failed) => {
  spawn(process.execPath, [join(root, 'tools', 'smoke-test.mjs'), phase], { env: scenarioEnv, stdio: 'inherit' })
    .once('exit', code => (code === 0 ? passed() : failed(new Error(`Essai « ${phase} » en échec.`))));
});

let failure = null;
try {
  await start();
  await play('install');
  // Arrêt sans ménagement, comme une coupure : la base doit se rouvrir intacte.
  await stop();
  await start();
  await play('verify');
} catch (error) {
  failure = error;
} finally {
  await stop();
  await rm(data, { recursive: true, force: true });
}
if (failure) {
  console.error(failure.message);
  process.exit(1);
}
console.log('Installation de zéro et conservation des données après redémarrage : vérifiées.');
