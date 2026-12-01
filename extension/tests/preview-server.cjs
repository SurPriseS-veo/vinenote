// Local-only UI fixture. No Amazon or API requests, no real token.
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const server = http.createServer((request, response) => {
  const url = new URL(request.url, 'http://127.0.0.1');
  if (url.pathname === '/mock-chrome.js') {
    response.setHeader('Content-Type', 'text/javascript; charset=utf-8');
    response.end(`
      const scenario = new URL(location.href).searchParams.get('state') || 'setup';
      const query = new URL(location.href).searchParams;
      let config = scenario === 'setup' ? {} : { serverUrl: 'https://vinenote.exemple.fr', token: 'vnt_' + '0'.repeat(64) };
      let scan = scenario === 'paused' ? { status: 'paused', currentPage: 3, totalSynced: 20, totalChanged: 2, error: 'Serveur indisponible. Reprenez le scan plus tard.' } :
        scenario === 'running' ? { status: 'running', currentPage: 2, totalSynced: 10, totalChanged: 1 } : null;
      // ?permission=refusee et ?connexion=echec montrent les deux refus possibles à l'enregistrement.
      globalThis.chrome = { permissions: { request: async () => query.get('permission') !== 'refusee' }, runtime: { sendMessage: async request => {
        if (request.action === 'get_configuration') return { success: true, configuration: config, connectionChecked: scenario !== 'setup' && query.get('connexion') !== 'echec' };
        if (request.action === 'get_context') return { success: true, configured: Boolean(config.serverUrl && config.token), scanState: scan };
        if (request.action === 'save_configuration') { config = request.configuration; return { success: true }; }
        if (request.action === 'check_connection') return query.get('connexion') === 'echec'
          ? { success: false, error: 'Jeton refusé par le serveur. Créez-en un nouveau dans VineNote, puis collez-le dans les paramètres.' }
          : { success: true, household: 'Famille Martin' };
        if (request.action === 'stop_scan') { scan = null; return { success: true }; }
        return { success: false, error: 'Prévisualisation locale : utilisez la vraie extension pour synchroniser.' };
      }}};
    `);
    return;
  }
  const relative = decodeURIComponent(url.pathname).replace(/^\/+/, '');
  if (!/^(?:popup\/popup\.(?:html|js)|scripts\/shared\.js)$/.test(relative)) { response.writeHead(404); response.end(); return; }
  let body = fs.readFileSync(path.join(root, relative), 'utf8');
  if (relative.endsWith('.html')) body = body.replace('<script src="../scripts/shared.js">', '<script src="/mock-chrome.js"></script><script src="../scripts/shared.js">');
  response.setHeader('Content-Type', relative.endsWith('.html') ? 'text/html; charset=utf-8' : 'text/javascript; charset=utf-8');
  response.end(body);
});
server.listen(4178, '127.0.0.1', () => console.log('Extension UI fixture: http://127.0.0.1:4178/popup/popup.html'));
