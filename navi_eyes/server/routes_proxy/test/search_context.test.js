import assert from 'node:assert/strict';
import test from 'node:test';
import { handleRequest, SEARCH_PATH, PELIAS_SEARCH_URL } from '../src/index.js';

const secret = 'fixture-only-key';
const location = { latitude: 4.15, longitude: -73.63 };
function request(body) {
  return new Request(`https://proxy.example.test${SEARCH_PATH}`, {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
  });
}
for (const text of ['centro comercial', 'centro comercial Bogotá', 'Universidad Cooperativa Medellín', 'Aeropuerto Bogotá', 'Parque del Café Quindío']) {
  test(`consulta completa ${text} con bias sin límites geográficos`, async () => {
    let calls = 0;
    const response = await handleRequest(request({ text, location }), { ORS_API_KEY: secret }, {
      fetchImpl: async (input, options) => {
        calls++;
        const url = new URL(input);
        assert.equal(`${url.origin}${url.pathname}`, PELIAS_SEARCH_URL);
        assert.deepEqual(Object.fromEntries(url.searchParams), {
          text, size: '5', 'focus.point.lat': '4.15', 'focus.point.lon': '-73.63',
        });
        assert.equal(options.headers.authorization, secret);
        assert.ok(!input.includes(secret));
        // A remote result is accepted, not filtered against the focus.
        return new Response(JSON.stringify({ features: [{
          geometry: { type: 'Point', coordinates: [-74.1, 4.65] }, properties: { name: 'Resultado lejano' },
        }] }));
      },
    });
    assert.equal(response.status, 200);
    const body = await response.text();
    assert.ok(!body.includes(secret));
    assert.equal(JSON.parse(body).results[0].latitude, 4.65);
    assert.equal(calls, 1);
  });
}
for (const bad of [null, {}, [], 'GPS', { latitude: '4', longitude: 0 }, { latitude: true, longitude: 0 },
  { latitude: 91, longitude: 0 }, { latitude: -91, longitude: 0 }, { latitude: 0, longitude: 181 },
  { latitude: 0, longitude: -181 }, { latitude: NaN, longitude: 0 }, { latitude: Infinity, longitude: 0 },
  { latitude: 0, longitude: Infinity }, { latitude: 0, longitude: NaN },
  { latitude: 4, longitude: 0, radius: 100 }]) {
  test('rechaza location inválida sin upstream ni exposición de coordenadas', async () => {
    let called = false;
    const response = await handleRequest(request({ text: 'centro comercial', location: bad }), { ORS_API_KEY: secret }, {
      fetchImpl: async () => { called = true; throw new Error('must not call'); },
    });
    assert.equal(response.status, 400);
    assert.equal(called, false);
    assert.deepEqual(await response.json(), { error: { code: 'invalid_request', message: 'Texto de búsqueda inválido.' } });
  });
}
test('sin location mantiene contrato anterior sin focus', async () => {
  const response = await handleRequest(request({ text: 'centro comercial' }), { ORS_API_KEY: secret }, {
    fetchImpl: async (input) => {
      assert.deepEqual(Object.fromEntries(new URL(input).searchParams), { text: 'centro comercial', size: '5' });
      return new Response('{"features":[]}');
    },
  });
  assert.equal(response.status, 200);
});
test('límites inclusivos de coordenadas', async () => {
  for (const point of [{ latitude: -90, longitude: -180 }, { latitude: 90, longitude: 180 }, { latitude: 0, longitude: 0 }]) {
    const response = await handleRequest(request({ text: 'Parque', location: point }), { ORS_API_KEY: secret }, {
      fetchImpl: async () => new Response('{"features":[]}'),
    });
    assert.equal(response.status, 200);
  }
});
