const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const token = 'vnt_' + 'a'.repeat(64);
const address = 'http://192.168.1.20:8012';
const filled = { serverUrl: address, token, minDelay: '2', maxDelay: '3' };
const stored = { serverUrl: address, token, minDelay: 2, maxDelay: 3 };
const refusal = { success: false, error: 'Le navigateur n’a pas encore autorisé l’accès à votre serveur.' };

// Le popup tourne ici sans navigateur : des éléments réduits à ce que le script utilise, et un
// faux « chrome » dont la demande d'autorisation se comporte comme on le lui dit.
//   permission : 'granted', 'denied', ou 'closed' quand la demande referme le popup — sa
//   promesse ne revient alors jamais dans ce contexte, comme dans un vrai navigateur.
function popup({ configuration = {}, connectionChecked = false, permission = 'granted', check = { success: true, household: 'Famille Martin' } } = {}) {
  const elements = new Map();
  const element = id => {
    if (!elements.has(id)) elements.set(id, { value: '', textContent: '', className: '', style: {}, attributes: {}, setAttribute(name, value) { this.attributes[name] = value; } });
    return elements.get(id);
  };
  const calls = [];
  let loaded;
  const chrome = {
    runtime: { sendMessage: async request => {
      calls.push(request.action);
      if (request.action === 'get_configuration') return { success: true, configuration, connectionChecked };
      if (request.action === 'get_context') return { success: true, scanState: null };
      if (request.action === 'save_configuration') { configuration = { ...request.configuration }; connectionChecked = false; return { success: true }; }
      if (request.action === 'check_connection') { if (check.success) connectionChecked = true; return check; }
      return { success: false, error: 'Action inattendue.' };
    } },
    permissions: { request: request => {
      calls.push(`permission ${request.origins.join(',')}`);
      return permission === 'closed' ? new Promise(() => {}) : Promise.resolve(permission === 'granted');
    } },
  };
  const context = vm.createContext({ URL, console, chrome, setInterval: () => 0,
    window: { close() { calls.push('close'); } },
    document: { getElementById: element, addEventListener: (name, listener) => { loaded = listener; } } });
  for (const file of ['../scripts/shared.js', '../popup/popup.js']) vm.runInContext(fs.readFileSync(path.join(__dirname, file), 'utf8'), context);
  return { calls, element, open: () => loaded(), saved: () => configuration,
    text: id => element(id).textContent,
    fill(values) { for (const [id, value] of Object.entries(values)) element(id).value = value; } };
}
const settle = () => new Promise(resolve => setImmediate(resolve));

test('the configuration is saved even when the permission prompt closes the popup', async () => {
  const p = popup({ permission: 'closed' });
  await p.open();
  assert.equal(p.text('foyerBadge'), 'Non configuré');
  assert.equal(p.element('configSection').style.display, 'block');
  p.fill(filled);
  p.calls.length = 0;
  p.element('saveBtn').onclick(); // le clic, sans rien attendre : le popup va se refermer
  // Dans le même geste, avant tout retour : l'enregistrement part, puis la demande d'autorisation.
  assert.deepEqual(p.calls, ['save_configuration', `permission ${address}/*`]);
  await settle();
  assert.deepEqual(p.saved(), stored);
  assert.ok(!p.calls.includes('check_connection'), 'un popup refermé ne vérifie rien');
});

test('reopened after the prompt, the popup checks the connection once and names the household', async () => {
  const p = popup({ configuration: stored });
  await p.open();
  assert.ok(p.calls.includes('check_connection'));
  assert.equal(p.text('foyerBadge'), 'Serveur configuré ✓');
  assert.match(p.text('statusMsg'), /Connecté au foyer « Famille Martin »/);
  assert.equal(p.element('statusMsg').className, 'status-msg success');
  assert.deepEqual([p.element('serverUrl').value, p.element('token').value], [address, token]);
  assert.equal(p.element('serverHint').style.display, 'block'); // adresse en HTTP hors du poste
  // Déjà vérifiée : les ouvertures suivantes n'interrogent plus le serveur.
  const again = popup({ configuration: stored, connectionChecked: true });
  await again.open();
  assert.ok(!again.calls.includes('check_connection'));
  assert.equal(again.text('foyerBadge'), 'Serveur configuré ✓');
});

test('granted while the popup stays open: saved, then verified, and the section closes', async () => {
  const p = popup();
  await p.open();
  p.fill(filled);
  p.calls.length = 0;
  await p.element('saveBtn').onclick();
  assert.deepEqual(p.calls, ['save_configuration', `permission ${address}/*`, 'check_connection']);
  assert.equal(p.text('foyerBadge'), 'Serveur configuré ✓');
  assert.equal(p.element('configSection').style.display, 'none');
  assert.deepEqual(p.saved(), stored);
});

test('a refusal never looks like a success', async () => {
  // À la réouverture, quand l'accord du navigateur manque.
  const reopened = popup({ configuration: stored, check: refusal });
  await reopened.open();
  assert.equal(reopened.text('foyerBadge'), 'Connexion à vérifier');
  assert.match(reopened.text('statusMsg'), /la vérification échoue.*n’a pas encore autorisé/);
  assert.equal(reopened.element('statusMsg').className, 'status-msg error');
  assert.equal(reopened.element('configSection').style.display, 'block');
  // Au clic, quand l'utilisateur refuse la demande du navigateur.
  const denied = popup({ permission: 'denied', check: refusal });
  await denied.open();
  denied.fill(filled);
  await denied.element('saveBtn').onclick();
  assert.equal(denied.text('foyerBadge'), 'Connexion à vérifier');
  assert.match(denied.text('statusMsg'), /n’a pas encore autorisé/);
  // Une saisie invalide ne part nulle part.
  const invalid = popup();
  await invalid.open();
  invalid.fill({ ...filled, token: 'mauvais' });
  invalid.calls.length = 0;
  await invalid.element('saveBtn').onclick();
  assert.deepEqual(invalid.calls, []);
  assert.match(invalid.text('statusMsg'), /jeton/);
  assert.deepEqual(invalid.saved(), {});
});

test('popup manages automatic double schedule, auth suspension recovery and account stats scan', async () => {
  let savedSchedule = null;
  let resumedAuth = false;
  let started = null;
  const elements = new Map();
  const element = id => {
    if (!elements.has(id)) elements.set(id, { value: '', checked: false, textContent: '', className: '', style: {}, attributes: {}, setAttribute(name, value) { this.attributes[name] = value; } });
    return elements.get(id);
  };
  let loaded;
  const chrome = {
    runtime: { sendMessage: async request => {
      if (request.action === 'get_configuration') return { success: true, configuration: stored, connectionChecked: true };
      if (request.action === 'get_context') {
        return {
          success: true,
          configured: true,
          scanState: null,
          schedule: savedSchedule || { quickEnabled: false, quickHours: 4, quickSteps: ['account_stats', 'orders_quick'], fullEnabled: false, fullHours: 24, fullSteps: ['account_stats', 'completed_reviews'], openMode: 'tab', closeOnFinish: true, nightPause: false },
          scheduleState: { suspendedForAuth: !resumedAuth, quickNextAt: Date.now() + 3600000, fullNextAt: null },
        };
      }
      if (request.action === 'save_schedule') {
        savedSchedule = request.schedule;
        return { success: true, schedule: savedSchedule, scheduleState: { suspendedForAuth: false, quickNextAt: Date.now() + 4 * 3600000, fullNextAt: null } };
      }
      if (request.action === 'resume_auto_after_auth') {
        resumedAuth = true;
        return { success: true, schedule: savedSchedule || { quickEnabled: true, quickHours: 4, quickSteps: ['account_stats'], fullEnabled: false, fullHours: 24, fullSteps: ['account_stats'], openMode: 'tab', closeOnFinish: true, nightPause: false }, scheduleState: { suspendedForAuth: false, quickNextAt: Date.now() + 3600000 } };
      }
      if (request.action === 'start_scan' || request.action === 'start_routine') {
        started = request;
        return { success: true };
      }
      return { success: false, error: 'Action inattendue.' };
    } },
    permissions: { request: async () => true },
  };
  const context = vm.createContext({ URL, console, chrome, setInterval: () => 0,
    window: { close() {} },
    document: { getElementById: element, addEventListener: (name, listener) => { loaded = listener; } } });
  for (const file of ['../scripts/shared.js', '../popup/popup.js']) vm.runInContext(fs.readFileSync(path.join(__dirname, file), 'utf8'), context);

  await loaded();
  assert.equal(element('authAlertBox').style.display, 'block');
  await element('btnResumeAutoAuth').onclick();
  assert.equal(element('authAlertBox').style.display, 'none');

  element('quickEnabled').checked = true;
  element('quickHours').value = '6';
  await element('quickEnabled').onchange();
  assert.equal(savedSchedule.quickEnabled, true);
  assert.equal(savedSchedule.quickHours, 6);
  assert.match(element('quickStatusText').textContent, /Toutes les 6 h/);

  await element('btnAccountStatsScan').onclick();
  assert.equal(started.scanType, 'account_stats');

  await element('btnRunRoutineQuick').onclick();
  assert.equal(started.action, 'start_routine');
  assert.equal(started.routine, 'quick');
});
