import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Accounts } from '../src/accounts.js';
import { openDatabase } from '../src/db.js';
import { createGemini, DEFAULT_GEMINI_MODEL } from '../src/gemini.js';
import { createApiServer } from '../src/http.js';
import { Photos } from '../src/photos.js';
import { Store } from '../src/store.js';

const JPEG = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xff, 0xd9]);
const FAKE_KEY = 'test-gemini-secret-key-9876';

function okJson(text) {
  return new Response(JSON.stringify({
    candidates: [{ content: { parts: [{ text }] } }],
  }), { status: 200, headers: { 'Content-Type': 'application/json' } });
}

test('Gemini client: sends key only in header, includes notes, prompts and JPEG photos, and maps errors cleanly', async t => {
  const db = openDatabase(':memory:');
  const dir = await mkdtemp(join(tmpdir(), 'vinenote-gemini-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const store = new Store(db);
  const photos = new Photos(db, dir);
  const T0 = new Date('2026-12-20T10:00:00.000Z');
  store.importItems([{ asin: 'B000000001', title: 'Veste légère', orderDate: T0.toISOString(), price: '29,99 €' }], 'orders', T0);
  store.updateReview('B000000001', { reviewDraft: 'Agréable à porter', rating: 4, pros: ['Légère'], cons: ['Poches petites'] }, T0);
  store.updateAiReview('B000000001', { prompt: 'Fais 2 paragraphes.' }, T0);
  await photos.add('B000000001', JPEG, null, T0);

  const calls = [];
  const gemini = createGemini({
    logger: { error() {} },
    fetchImpl: async (url, init) => {
      calls.push({ url, headers: init.headers, body: JSON.parse(init.body) });
      return new Response(JSON.stringify({
        candidates: [{
          content: {
            parts: [
              { text: 'Réflexion interne à ignorer.', thought: true },
              { text: 'Très bonne veste légère pour la mi-saison.' },
            ],
          },
        }],
      }), { status: 200, headers: { 'Content-Type': 'application/json' } });
    },
  });

  const result = await gemini.generateReview({
    item: store.getItem('B000000001'),
    photos,
    householdPrompt: 'Ton naturel sans liste à puces.',
    apiKey: FAKE_KEY,
    model: 'gemini-2.5-flash',
  });
  assert.equal(result, 'Très bonne veste légère pour la mi-saison.');
  assert.equal(calls.length, 1);
  // La clé ne passe jamais dans l'URL, uniquement dans l'en-tête x-goog-api-key.
  assert.equal(calls[0].url, 'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent');
  assert.equal(calls[0].headers['x-goog-api-key'], FAKE_KEY);
  assert.doesNotMatch(calls[0].url, /9876/);
  assert.match(calls[0].body.systemInstruction.parts[0].text, /Ton naturel sans liste à puces\./);
  const parts = calls[0].body.contents[0].parts;
  assert.equal(parts.length, 2);
  assert.match(parts[0].text, /Agréable à porter/);
  assert.match(parts[0].text, /Fais 2 paragraphes\./);
  assert.deepEqual(parts[1], { inlineData: { mimeType: 'image/jpeg', data: JPEG.toString('base64') } });
  assert.equal(calls[0].body.generationConfig, undefined);

  // Test de connexion (sans maxOutputTokens trop bas qui bloquerait les modèles à réflexion) + mappage des erreurs HTTP.
  assert.deepEqual(await gemini.testConnection({ apiKey: FAKE_KEY }), { ok: true, model: DEFAULT_GEMINI_MODEL });
  assert.equal(calls[1].body.generationConfig, undefined);
  for (const [status, expectedStatus, pattern] of [
    [401, 502, /Clé API Gemini invalide/],
    [404, 502, /Modèle Gemini introuvable/],
    [429, 429, /Quota API Gemini/],
  ]) {
    const failing = createGemini({
      logger: { error() {} },
      fetchImpl: async () => new Response('error', { status }),
    });
    await assert.rejects(failing.testConnection({ apiKey: FAKE_KEY }), error => {
      assert.equal(error.status, expectedStatus);
      assert.match(error.message, pattern);
      assert.doesNotMatch(error.message, /9876/);
      return true;
    });
  }
});

test('Gemini HTTP routes: admin configures and tests key (never leaked), member generates directly into aiReview', async t => {
  const db = openDatabase(':memory:');
  const dir = await mkdtemp(join(tmpdir(), 'vinenote-gemini-http-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const store = new Store(db);
  const accounts = new Accounts(db, { scrypt: { N: 1024, r: 8, p: 1 } });
  const photos = new Photos(db, dir);
  const gemini = createGemini({
    logger: { error() {} },
    fetchImpl: async (url, init) => {
      if (init.method === 'GET' && url.includes('/v1beta/models')) {
        return new Response(JSON.stringify({
          models: [
            { name: 'models/gemini-2.5-flash', displayName: 'Gemini 2.5 Flash', supportedGenerationMethods: ['generateContent'] },
            { name: 'models/gemini-3.5-flash', displayName: 'Gemini 3.5 Flash', supportedGenerationMethods: ['generateContent'] },
            { name: 'models/text-embedding-004', displayName: 'Embedding', supportedGenerationMethods: ['embedContent'] },
            { name: 'models/gemini-2.5-flash-tts', displayName: 'TTS', supportedGenerationMethods: ['generateContent'] },
            { name: 'models/gemini-3.5-transcribe', displayName: 'Transcribe', supportedGenerationMethods: ['generateContent'] },
          ],
        }), { status: 200, headers: { 'Content-Type': 'application/json' } });
      }
      const body = JSON.parse(init.body);
      const isPing = body.contents?.[0]?.parts?.[0]?.text === 'Réponds uniquement OK.';
      return okJson(isPing ? 'OK' : 'Avis généré directement par Gemini.');
    },
  });
  const server = createApiServer({ store, accounts, photos, gemini }, { logger: { error() {} } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const origin = `http://127.0.0.1:${server.address().port}`;

  const client = () => {
    let cookie = null;
    return async (method, path, body) => {
      const response = await fetch(origin + path, {
        method,
        headers: {
          Origin: origin,
          ...(cookie ? { Cookie: cookie } : {}),
          ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}),
        },
        ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
      });
      const [setCookie] = response.headers.getSetCookie();
      if (setCookie) cookie = setCookie.split(';')[0];
      return { status: response.status, body: await response.json() };
    };
  };

  const admin = client();
  assert.equal((await admin('POST', '/v1/setup', { username: 'alice', displayName: 'Alice', password: 'correct horse battery' })).status, 200);
  assert.equal((await admin('POST', '/v1/users', { username: 'bob', displayName: 'Bob', password: 'mot de passe de bob' })).status, 200);
  const member = client();
  assert.equal((await member('POST', '/v1/auth/login', { username: 'bob', password: 'mot de passe de bob' })).status, 200);

  const T0 = new Date('2026-12-20T10:00:00.000Z');
  store.importItems([{ asin: 'B000000001', title: 'Lampe LED', orderDate: T0.toISOString(), price: '19,99 €' }], 'orders', T0);
  store.updateReview('B000000001', { reviewDraft: 'Mes notes brutes', rating: 5 }, T0);

  // Sans clé configurée : 409 propre.
  assert.equal((await member('POST', '/v1/items/B000000001/ai-review/generate', {})).status, 409);
  // Seul l'admin peut configurer ou tester la clé.
  assert.equal((await member('PATCH', '/v1/ai-config', { apiKey: FAKE_KEY })).status, 403);
  assert.equal((await member('POST', '/v1/ai-config/test', {})).status, 403);
  assert.equal((await member('POST', '/v1/ai-config/models', {})).status, 403);
  assert.equal((await admin('POST', '/v1/ai-config/models', {})).status, 409);

  // L'admin peut déjà lister les modèles avec une clé saisie avant enregistrement.
  const listedBefore = await admin('POST', '/v1/ai-config/models', { apiKey: FAKE_KEY });
  assert.equal(listedBefore.status, 200);
  assert.deepEqual(listedBefore.body.models.map(m => m.id), ['gemini-3.5-flash', 'gemini-2.5-flash']);

  // L'admin configure et teste : la clé complète ne ressort jamais.
  const configured = await admin('PATCH', '/v1/ai-config', { apiKey: FAKE_KEY, model: 'gemini-2.5-pro' });
  assert.equal(configured.status, 200);
  assert.deepEqual([configured.body.geminiConfigured, configured.body.geminiModel, configured.body.geminiKeyHint], [true, 'gemini-2.5-pro', '…9876']);
  assert.doesNotMatch(JSON.stringify(configured.body), /test-gemini-secret-key/);

  const tested = await admin('POST', '/v1/ai-config/test', {});
  assert.deepEqual(tested, { status: 200, body: { ok: true, model: 'gemini-2.5-pro' } });

  const listedSaved = await admin('POST', '/v1/ai-config/models', {});
  assert.equal(listedSaved.status, 200);
  assert.deepEqual(listedSaved.body.models.map(m => m.id), ['gemini-3.5-flash', 'gemini-2.5-flash']);

  // Un membre génère directement l'avis : reviewDraft reste intact, aiReview est rempli, la file est close.
  store.updateAiReview('B000000001', { requested: true }, T0);
  const generated = await member('POST', '/v1/items/B000000001/ai-review/generate', { prompt: 'Court.' });
  assert.equal(generated.status, 200);
  assert.equal(generated.body.reviewDraft, 'Mes notes brutes');
  assert.equal(generated.body.aiReview, 'Avis généré directement par Gemini.');
  assert.equal(generated.body.aiReviewPrompt, 'Court.');
  assert.equal(generated.body.aiReviewRequestedAt, null);
  assert.ok(generated.body.aiReviewUpdatedAt);

  // Supprimer la clé repasse en mode non configuré.
  const cleared = await admin('PATCH', '/v1/ai-config', { apiKey: '' });
  assert.deepEqual([cleared.body.geminiConfigured, cleared.body.geminiKeyHint], [false, '']);
  assert.equal((await member('POST', '/v1/items/B000000001/ai-review/generate', {})).status, 409);
});
