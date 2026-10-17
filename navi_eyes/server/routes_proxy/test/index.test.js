import assert from "node:assert/strict";
import test from "node:test";

import {
  decodeEncodedPolyline,
  handleRequest,
  MANEUVERS,
  MAX_REQUEST_BYTES,
  ORS_DIRECTIONS_URL,
  ORS_LANGUAGE,
  ORS_PROFILE,
} from "../src/index.js";

const endpoint = "https://proxy.example.test/v1/routes:compute";
const encodedPolyline = "_p~iF~ps|U_ulLnnqC_mqNvxq`@";
const validBody = {
  origin: { latitude: 4.6097, longitude: -74.0817 },
  destination: { latitude: 4.61, longitude: -74.08 },
  travelMode: "WALK",
};
const orsBody = {
  routes: [{
    summary: { distance: 250, duration: 180.5 },
    geometry: encodedPolyline,
    segments: [{
      steps: [
        {
          distance: 100,
          duration: 60,
          type: 11,
          instruction: "Avanza hacia el noreste",
          way_points: [0, 1],
        },
        {
          distance: 150,
          duration: 120.5,
          type: 1,
          instruction: "Gira a la derecha",
          way_points: [1, 2],
        },
      ],
    }],
  }],
};

test("request válido conserva el contrato NAVI-EYES", async () => {
  const response = await request(validBody);
  assert.equal(response.status, 200);
  assert.deepEqual(Object.keys(await response.json()).sort(), [
    "distanceMeters",
    "durationSeconds",
    "polyline",
    "steps",
  ]);
});

test("usa el endpoint vigente fijo de HeiGIT y el perfil foot-walking", async () => {
  let captured;
  await request(validBody, {
    fetchImpl: async (url, init) => {
      captured = { url, init };
      return Response.json(orsBody);
    },
  });
  assert.equal(ORS_PROFILE, "foot-walking");
  assert.equal(
    ORS_DIRECTIONS_URL,
    "https://api.heigit.org/openrouteservice/v2/directions/foot-walking",
  );
  assert.equal(captured.url, ORS_DIRECTIONS_URL);
});

test("traduce WALK a request ORS fijo en español", async () => {
  let sent;
  await request(validBody, {
    fetchImpl: async (_, init) => {
      sent = JSON.parse(init.body);
      return Response.json(orsBody);
    },
  });
  assert.deepEqual(sent.coordinates, [
    [-74.0817, 4.6097],
    [-74.08, 4.61],
  ]);
  assert.deepEqual(sent, {
    coordinates: sent.coordinates,
    geometry: true,
    instructions: true,
    instructions_format: "text",
    language: ORS_LANGUAGE,
  });
  assert.equal(ORS_LANGUAGE, "es");
});

test("envía el secret solo en Authorization", async () => {
  let headers;
  await request(validBody, {
    fetchImpl: async (_, init) => {
      headers = init.headers;
      return Response.json(orsBody);
    },
  });
  assert.equal(headers.authorization, "server-secret");
  assert.equal(JSON.stringify(headers).includes("x-goog"), false);
});

test("transforma distancia y duración", async () => {
  const result = await (await request(validBody)).json();
  assert.equal(result.distanceMeters, 250);
  assert.equal(result.durationSeconds, 180.5);
  assert.equal(result.steps[1].distanceMeters, 150);
  assert.equal(result.steps[1].durationSeconds, 120.5);
});

test("transforma instrucciones", async () => {
  const result = await (await request(validBody)).json();
  assert.equal(result.steps[0].instruction, "Avanza hacia el noreste");
  assert.equal(result.steps[1].instruction, "Gira a la derecha");
});

test("normaliza códigos de maniobra ORS", async () => {
  const result = await (await request(validBody)).json();
  assert.equal(result.steps[0].maneuver, "DEPART");
  assert.equal(result.steps[1].maneuver, "TURN_RIGHT");
  assert.equal(MANEUVERS[10], "DESTINATION");
});

test("maniobra ORS desconocida queda controlada", async () => {
  const body = structuredClone(orsBody);
  body.routes[0].segments[0].steps[0].type = 999;
  const result = await (await request(validBody, {
    fetchImpl: async () => Response.json(body),
  })).json();
  assert.equal(result.steps[0].maneuver, "MANEUVER_UNSPECIFIED");
});

test("conserva y decodifica polyline estándar conocida", async () => {
  const result = await (await request(validBody)).json();
  assert.equal(result.polyline, encodedPolyline);
  assert.deepEqual(decodeEncodedPolyline(encodedPolyline), [
    { latitude: 38.5, longitude: -120.2 },
    { latitude: 40.7, longitude: -120.95 },
    { latitude: 43.252, longitude: -126.453 },
  ]);
});

test("deriva extremos de steps desde way_points ORS", async () => {
  const result = await (await request(validBody)).json();
  assert.deepEqual(result.steps[0].startLocation, {
    latitude: 38.5,
    longitude: -120.2,
  });
  assert.deepEqual(result.steps[0].endLocation, {
    latitude: 40.7,
    longitude: -120.95,
  });
  assert.deepEqual(result.steps[1].endLocation, {
    latitude: 43.252,
    longitude: -126.453,
  });
});

test("rechaza coordenadas inválidas", async () => {
  await assertError(await request({
    ...validBody,
    origin: { latitude: 91, longitude: -74 },
  }), 400, "invalid_request");
});

test("rechaza longitud inválida", async () => {
  await assertError(await request({
    ...validBody,
    destination: { latitude: 4.61, longitude: -181 },
  }), 400, "invalid_request");
});

test("rechaza números no finitos", async () => {
  const response = await rawRequest(
    '{"origin":{"latitude":1e999,"longitude":-74},' +
      '"destination":{"latitude":4.61,"longitude":-74.08},' +
      '"travelMode":"WALK"}',
  );
  await assertError(response, 400, "invalid_request");
});

test("rechaza método distinto de POST", async () => {
  const response = await handleRequest(
    new Request(endpoint, { method: "GET" }),
    environment(),
  );
  await assertError(response.clone(), 405, "method_not_allowed");
  assert.equal(response.headers.get("allow"), "POST");
});

test("rechaza content-type distinto de JSON", async () => {
  const response = await handleRequest(
    new Request(endpoint, {
      method: "POST",
      headers: { "content-type": "text/plain" },
      body: JSON.stringify(validBody),
    }),
    environment(),
  );
  await assertError(response, 400, "invalid_request");
});

test("rechaza JSON inválido", async () => {
  await assertError(await rawRequest("{"), 400, "invalid_request");
});

test("rechaza campos ausentes", async () => {
  await assertError(
    await request({ origin: validBody.origin }),
    400,
    "invalid_request",
  );
});

test("rechaza propiedades adicionales", async () => {
  await assertError(
    await request({ ...validBody, profile: "driving-car" }),
    400,
    "invalid_request",
  );
});

test("rechaza travelMode diferente de WALK", async () => {
  await assertError(
    await request({ ...validBody, travelMode: "DRIVE" }),
    400,
    "invalid_request",
  );
});

test("rechaza payload excesivo", async () => {
  const response = await rawRequest(
    JSON.stringify({ ...validBody, padding: "x".repeat(MAX_REQUEST_BYTES) }),
  );
  await assertError(response, 413, "invalid_request");
});

test("no reenvía URL, headers, key, perfil, idioma ni formato del cliente", async () => {
  const response = await request({
    ...validBody,
    url: "https://attacker.example",
    apiKey: "attacker-key",
    headers: { authorization: "attacker" },
    profile: "driving-car",
    language: "en",
    format: "geojson",
  });
  await assertError(response, 400, "invalid_request");
});

for (const status of [400, 401, 403, 500, 503]) {
  test(`convierte ORS ${status} en routing_provider_error sin filtrar body`, async () => {
    const response = await request(validBody, {
      fetchImpl: async () => new Response("secret upstream detail", { status }),
    });
    const text = await response.text();
    assert.equal(response.status, 502);
    assert.equal(text.includes("secret upstream detail"), false);
    assert.equal(JSON.parse(text).error.code, "routing_provider_error");
  });
}

test("convierte ORS 429 en rate_limited", async () => {
  const response = await request(validBody, {
    fetchImpl: async () => new Response("quota detail", { status: 429 }),
  });
  await assertError(response, 429, "rate_limited");
});

test("timeout devuelve routing_timeout", async () => {
  const response = await request(validBody, {
    timeoutMs: 5,
    fetchImpl: (_, init) => new Promise((_, reject) => {
      init.signal.addEventListener("abort", () => {
        const error = new Error("aborted");
        error.name = "AbortError";
        reject(error);
      });
    }),
  });
  await assertError(response, 504, "routing_timeout");
});

test("rechaza respuesta ORS sin rutas", async () => {
  const response = await request(validBody, {
    fetchImpl: async () => Response.json({ routes: [] }),
  });
  await assertError(response, 502, "routing_provider_error");
});

test("rechaza polyline ORS inválida", async () => {
  const body = structuredClone(orsBody);
  body.routes[0].geometry = "a";
  const response = await request(validBody, {
    fetchImpl: async () => Response.json(body),
  });
  await assertError(response, 502, "routing_provider_error");
});

test("rechaza way_points fuera de geometría", async () => {
  const body = structuredClone(orsBody);
  body.routes[0].segments[0].steps[0].way_points = [0, 99];
  const response = await request(validBody, {
    fetchImpl: async () => Response.json(body),
  });
  await assertError(response, 502, "routing_provider_error");
});

test("rechaza ejecución sin ORS_API_KEY", async () => {
  const response = await request(validBody, {}, { ORS_API_KEY: "" });
  await assertError(response, 503, "service_unavailable");
});

test("rate limiter bloquea sin llamar ORS", async () => {
  let fetchCalls = 0;
  const response = await request(
    validBody,
    {
      fetchImpl: async () => {
        fetchCalls++;
        return Response.json(orsBody);
      },
    },
    {
      ...environment(),
      RATE_LIMITER: { limit: async () => ({ success: false }) },
    },
  );
  await assertError(response, 429, "rate_limited");
  assert.equal(fetchCalls, 0);
});

test("respuesta añade headers de privacidad y seguridad", async () => {
  const response = await request(validBody);
  assert.equal(response.headers.get("cache-control"), "no-store");
  assert.equal(response.headers.get("x-content-type-options"), "nosniff");
  assert.equal(response.headers.get("referrer-policy"), "no-referrer");
});

test("ruta desconocida no invoca ORS", async () => {
  let fetchCalls = 0;
  const response = await handleRequest(
    new Request("https://proxy.example.test/other", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(validBody),
    }),
    environment(),
    { fetchImpl: async () => { fetchCalls++; } },
  );
  await assertError(response, 404, "not_found");
  assert.equal(fetchCalls, 0);
});

function environment() {
  return { ORS_API_KEY: "server-secret" };
}

async function request(body, dependencies = {}, env = environment()) {
  return handleRequest(
    new Request(endpoint, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
    }),
    env,
    {
      fetchImpl: async () => Response.json(orsBody),
      ...dependencies,
    },
  );
}

async function rawRequest(body) {
  return handleRequest(
    new Request(endpoint, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body,
    }),
    environment(),
    { fetchImpl: async () => Response.json(orsBody) },
  );
}

async function assertError(response, status, code) {
  assert.equal(response.status, status);
  assert.equal(response.headers.get("cache-control"), "no-store");
  const body = await response.json();
  assert.equal(body.error.code, code);
}
