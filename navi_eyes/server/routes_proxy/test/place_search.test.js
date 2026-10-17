import assert from 'node:assert/strict';
import test from 'node:test';
import { handleRequest, SEARCH_PATH, PELIAS_SEARCH_URL } from '../src/index.js';

const secret = 'test-only-secret-not-a-real-key';
const feature = { geometry: { type: 'Point', coordinates: [-73.63, 4.15] },
  properties: { name: 'Universidad', label: 'Universidad, Villavicencio',
    locality: 'Villavicencio', region: 'Meta', country: 'Colombia', extra: secret } };
const payload = { features: [feature], metadata: { secret } };
const json = (value, status = 200) => new Response(JSON.stringify(value), { status });
const request = (body = { text: 'Universidad' }, options = {}) => new Request(
  `https://proxy.example.test${SEARCH_PATH}`, { method: 'POST',
    headers: { 'content-type': 'application/json' }, body: JSON.stringify(body), ...options });
const run = (req = request(), options = {}, env = { ORS_API_KEY: secret }) => handleRequest(
  req, env, { fetchImpl: async () => json(payload), ...options });

test('búsqueda usa Pelias vigente, solo texto/size y autorización server-side', async () => {
  let calls = 0;
  const response = await run(request({ text: ' Universidad ' }), { fetchImpl: async (input, init) => {
    calls++;
    const url = new URL(input);
    assert.equal(`${url.origin}${url.pathname}`, PELIAS_SEARCH_URL);
    assert.deepEqual([...url.searchParams], [['text', 'Universidad'], ['size', '5']]);
    assert.equal(init.headers.authorization, secret);
    assert.equal(init.method, 'GET');
    assert.ok(!input.includes(secret));
    return json(payload);
  }});
  assert.equal(calls, 1);
  assert.equal(response.status, 200);
  const body = await response.text();
  assert.ok(!body.includes(secret));
  assert.deepEqual(JSON.parse(body), { results: [{ displayName: 'Universidad', latitude: 4.15,
    longitude: -73.63, context: 'Villavicencio, Meta, Colombia', provider: 'heigit-pelias' }] });
  assert.equal(response.headers.get('cache-control'), 'no-store');
});
test('sin resultados y máximo cinco resultados', async () => {
  const empty = await run(request(), { fetchImpl: async () => json({ features: [] }) });
  assert.deepEqual(await empty.json(), { results: [] });
  const many = await run(request(), { fetchImpl: async () => json({ features: Array(10).fill(feature) }) });
  assert.equal((await many.json()).results.length, 5);
});
for (const body of [{}, { text: '' }, { text: 'ab' }, { text: 'x'.repeat(201) }, { text: 123 },
  { text: 'Universidad', origin: { latitude: 4, longitude: -73 } },
  { text: 'Universidad', api_key: secret }, { text: 'Universidad', url: 'https://evil.test' }]) {
  test(`rechaza entrada inválida ${JSON.stringify(body)}`, async () => {
    let called = false;
    const response = await run(request(body), { fetchImpl: async () => { called = true; return json(payload); } });
    assert.equal(response.status, 400);
    assert.equal(called, false);
    assert.ok(!(await response.text()).includes(secret));
  });
}
test('rechaza método, tipo, JSON inválido y tamaño excesivo', async () => {
  assert.equal((await run(new Request(`https://proxy.example.test${SEARCH_PATH}`))).status, 405);
  assert.equal((await run(request({}, { headers: {} }))).status, 400);
  assert.equal((await run(request({}, { body: '{bad' }))).status, 400);
  assert.equal((await run(request({ text: 'x'.repeat(3000) }))).status, 413);
});
for (const invalid of [{}, { features: [{}] }, { features: [{ ...feature, geometry: { type: 'Point', coordinates: [0, 91] } }] },
  { features: [{ ...feature, geometry: { type: 'LineString', coordinates: [0, 1] } }] },
  { features: [{ ...feature, properties: { name: '' } }] },
  { features: [{ ...feature, properties: { name: secret } }] }]) {
  test('rechaza resultados malformados sin filtrar clave', async () => {
    const response = await run(request(), { fetchImpl: async () => json(invalid) });
    assert.equal(response.status, 502);
    assert.ok(!(await response.text()).includes(secret));
  });
}
for (const status of [401, 403, 429, 500]) {
  test(`error proveedor ${status} sin filtrar cuerpo`, async () => {
    const response = await run(request(), { fetchImpl: async () => new Response(secret, { status }) });
    assert.equal(response.status, status === 429 ? 429 : 502);
    assert.ok(!(await response.text()).includes(secret));
  });
}
test('error de red y timeout controlados', async () => {
  const network = await run(request(), { fetchImpl: async () => { throw new Error(secret); } });
  assert.equal(network.status, 502);
  assert.ok(!(await network.text()).includes(secret));
  const timeout = await run(request(), { timeoutMs: 5, fetchImpl: () => new Promise(() => {}) });
  assert.equal(timeout.status, 504);
  assert.ok(!(await timeout.text()).includes(secret));
});
test('timeout cubre cuerpo detenido', async () => {
  const response = await run(request(), { timeoutMs: 5,
    fetchImpl: async () => ({ ok: true, status: 200, json: () => new Promise(() => {}) }) });
  assert.equal(response.status, 504);
});
test('sin secret y límite no llaman proveedor', async () => {
  let count = 0;
  const options = { fetchImpl: async () => { count++; return json(payload); } };
  assert.equal((await run(request(), options, {})).status, 503);
  assert.equal((await run(request(), options, { ORS_API_KEY: secret,
    RATE_LIMITER: { limit: async ({ key }) => { assert.equal(key, 'navi-eyes-routes-prototype'); return { success: false }; } } })).status, 429);
  assert.equal(count, 0);
});
