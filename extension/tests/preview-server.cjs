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
      const scenario = new URL(location.href).searchParams.get('state') || 'configured';
      const query = new URL(location.href).searchParams;
      let config = scenario === 'setup' ? {} : { serverUrl: 'https://vinenote.exemple.fr', token: 'vnt_' + '0'.repeat(64) };
      let schedule = {
        quickEnabled: scenario !== 'setup',
        quickHours: 4,
        quickSteps: ['account_stats', 'orders_quick', 'pending_reviews'],
        fullEnabled: scenario !== 'setup',
        fullHours: 24,
        fullSteps: ['account_stats', 'pending_reviews', 'completed_reviews'],
        openMode: 'tab',
        closeOnFinish: true,
        nightPause: false,
      };
      let scheduleState = {
        quickNextAt: Date.now() + 3.8 * 3600 * 1000,
        fullNextAt: Date.now() + 21.5 * 3600 * 1000,
        suspendedForAuth: scenario === 'auth',
        lastRun: scenario === 'setup' ? null : { at: Date.now() - 45 * 60 * 1000, kind: 'quick', auto: true, ok: true, summary: 'Tournée terminée' },
      };
      let scan = scenario === 'paused'
        ? { status: 'paused', type: 'orders_quick', steps: ['account_stats', 'orders_quick', 'pending_reviews'], stepIndex: 1, routine: 'quick', currentPage: 2, totalSynced: 10, totalChanged: 1, error: 'Serveur indisponible. Reprenez le scan plus tard.' }
        : scenario === 'running'
        ? { status: 'running', type: 'orders_quick', steps: ['account_stats', 'orders_quick', 'pending_reviews'], stepIndex: 1, routine: 'quick', currentPage: 1, totalSynced: 1, totalChanged: 1, summary: 'Compte Or OK → Nouvelles commandes.' }
        : null;
      // ?permission=refusee, ?connexion=echec et ?state=auth montrent les états d'alerte.
      globalThis.chrome = { permissions: { request: async () => query.get('permission') !== 'refusee' }, runtime: { sendMessage: async request => {
        if (request.action === 'get_configuration') return { success: true, configuration: config, connectionChecked: scenario !== 'setup' && query.get('connexion') !== 'echec' };
        if (request.action === 'get_context') return { success: true, configured: Boolean(config.serverUrl && config.token), scanState: scan, schedule, scheduleState };
        if (request.action === 'save_configuration') { config = request.configuration; return { success: true }; }
        if (request.action === 'save_schedule') {
          schedule = request.schedule;
          scheduleState.quickNextAt = schedule.quickEnabled ? Date.now() + schedule.quickHours * 3600 * 1000 : null;
          scheduleState.fullNextAt = schedule.fullEnabled ? Date.now() + schedule.fullHours * 3600 * 1000 : null;
          return { success: true, schedule, scheduleState };
        }
        if (request.action === 'resume_auto_after_auth') {
          scheduleState.suspendedForAuth = false;
          scheduleState.quickNextAt = schedule.quickEnabled ? Date.now() + schedule.quickHours * 3600 * 1000 : null;
          scheduleState.fullNextAt = schedule.fullEnabled ? Date.now() + schedule.fullHours * 3600 * 1000 : null;
          return { success: true, schedule, scheduleState };
        }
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
