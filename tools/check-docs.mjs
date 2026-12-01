// Le guide reproduit docker-compose.yml, pour qu'on puisse le coller dans Portainer sans
// quitter la page. Les deux doivent rester identiques : sinon le guide ferait installer un
// fichier que la CI n'a jamais essayé.
//
//   node tools/check-docs.mjs
import { readFileSync } from 'node:fs';

const read = name => readFileSync(new URL(`../${name}`, import.meta.url), 'utf8').replace(/\r\n/g, '\n');
const compose = read('docker-compose.yml').trimEnd();
const block = `\`\`\`yaml\n${compose}\n\`\`\``;

if (!read('README.md').includes(block)) {
  console.error('README.md ne reproduit plus docker-compose.yml à l’identique (partie « Avec Portainer »).');
  console.error('Recopier le fichier dans le guide, entre les lignes ```yaml et ```.');
  process.exit(1);
}
console.log('README.md reproduit docker-compose.yml à l’identique.');
