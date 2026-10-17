const ROUTE_PATH = "/v1/routes:compute";
const SEARCH_PATH = "/v1/places:search";
const PELIAS_SEARCH_URL = "https://api.heigit.org/pelias/v1/search";
const ORS_DIRECTIONS_URL =
  "https://api.heigit.org/openrouteservice/v2/directions/foot-walking";
const ORS_PROFILE = "foot-walking";
const ORS_LANGUAGE = "es";
const MAX_REQUEST_BYTES = 2048;
const ORS_TIMEOUT_MS = 8000;
const JSON_HEADERS = {
  "content-type": "application/json; charset=utf-8",
  "cache-control": "no-store",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
};

const MANEUVERS = Object.freeze({
  0: "TURN_LEFT",
  1: "TURN_RIGHT",
  2: "TURN_SHARP_LEFT",
  3: "TURN_SHARP_RIGHT",
  4: "TURN_SLIGHT_LEFT",
  5: "TURN_SLIGHT_RIGHT",
  6: "STRAIGHT",
  7: "ROUNDABOUT_ENTER",
  8: "ROUNDABOUT_EXIT",
  9: "U_TURN",
  10: "DESTINATION",
  11: "DEPART",
  12: "KEEP_LEFT",
  13: "KEEP_RIGHT",
});

export default {
  fetch(request, env) {
    return handleRequest(request, env);
  },
};

export async function handleRequest(
  request,
  env,
  { fetchImpl = fetch, timeoutMs = ORS_TIMEOUT_MS } = {},
) {
  const url = new URL(request.url);
  if (url.pathname === SEARCH_PATH) {
    return handlePlaceSearch(request, env, { fetchImpl, timeoutMs });
  }
  if (url.pathname !== ROUTE_PATH) {
    return errorResponse(404, "not_found", "Recurso no disponible.");
  }
  if (request.method !== "POST") {
    return errorResponse(405, "method_not_allowed", "Método no permitido.", {
      allow: "POST",
    });
  }
  if (!isJsonContentType(request.headers.get("content-type"))) {
    return errorResponse(400, "invalid_request", "Se requiere JSON.");
  }

  if (env.RATE_LIMITER) {
    const { success } = await env.RATE_LIMITER.limit({
      key: "navi-eyes-routes-prototype",
    });
    if (!success) {
      return errorResponse(
        429,
        "rate_limited",
        "Límite temporal de solicitudes alcanzado.",
      );
    }
  }

  if (typeof env.ORS_API_KEY !== "string" || env.ORS_API_KEY.length === 0) {
    return errorResponse(
      503,
      "service_unavailable",
      "Servicio de rutas no configurado.",
    );
  }

  let body;
  try {
    body = JSON.parse(await readLimitedText(request, MAX_REQUEST_BYTES));
    validateClientRequest(body);
  } catch (error) {
    if (error instanceof PayloadTooLargeError) {
      return errorResponse(413, "invalid_request", "Solicitud demasiado grande.");
    }
    return errorResponse(400, "invalid_request", "Solicitud inválida.");
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), timeoutMs);
  let orsResponse;
  try {
    orsResponse = await fetchImpl(ORS_DIRECTIONS_URL, {
      method: "POST",
      headers: {
        "accept": "application/json",
        "authorization": env.ORS_API_KEY,
        "content-type": "application/json; charset=utf-8",
      },
      body: JSON.stringify(toOrsRequest(body)),
      signal: controller.signal,
    });
  } catch (error) {
    if (controller.signal.aborted || error?.name === "AbortError") {
      return errorResponse(
        504,
        "routing_timeout",
        "El proveedor de rutas excedió el tiempo límite.",
      );
    }
    return errorResponse(
      502,
      "routing_provider_error",
      "El proveedor de rutas no está disponible.",
    );
  } finally {
    clearTimeout(timeout);
  }

  if (!orsResponse.ok) {
    if (orsResponse.status === 429) {
      return errorResponse(
        429,
        "rate_limited",
        "El proveedor alcanzó temporalmente su cuota.",
      );
    }
    return errorResponse(
      502,
      "routing_provider_error",
      "El proveedor de rutas rechazó la solicitud.",
    );
  }

  try {
    const orsPayload = await orsResponse.json();
    return jsonResponse(200, sanitizeOrsResponse(orsPayload));
  } catch (_) {
    return errorResponse(
      502,
      "routing_provider_error",
      "El proveedor devolvió una respuesta inválida.",
    );
  }
}

function validateClientRequest(body) {
  requireObjectWithKeys(body, ["origin", "destination", "travelMode"]);
  validatePoint(body.origin);
  validatePoint(body.destination);
  if (body.travelMode !== "WALK") {
    throw new TypeError("travelMode inválido");
  }
}

function validatePoint(point) {
  requireObjectWithKeys(point, ["latitude", "longitude"]);
  if (!Number.isFinite(point.latitude) ||
      point.latitude < -90 || point.latitude > 90 ||
      !Number.isFinite(point.longitude) ||
      point.longitude < -180 || point.longitude > 180) {
    throw new TypeError("Coordenadas inválidas");
  }
}

function requireObjectWithKeys(value, expectedKeys) {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new TypeError("Objeto inválido");
  }
  const keys = Object.keys(value).sort();
  const expected = [...expectedKeys].sort();
  if (keys.length !== expected.length ||
      keys.some((key, index) => key !== expected[index])) {
    throw new TypeError("Campos inválidos");
  }
}

function toOrsRequest(body) {
  return {
    coordinates: [
      [body.origin.longitude, body.origin.latitude],
      [body.destination.longitude, body.destination.latitude],
    ],
    geometry: true,
    instructions: true,
    instructions_format: "text",
    language: ORS_LANGUAGE,
  };
}

function sanitizeOrsResponse(payload) {
  const route = payload?.routes?.[0];
  const encoded = route?.geometry;
  if (!isNonNegativeFinite(route?.summary?.distance) ||
      !isNonNegativeFinite(route?.summary?.duration) ||
      typeof encoded !== "string" || encoded.length === 0 ||
      !Array.isArray(route?.segments) || route.segments.length === 0) {
    throw new TypeError("Respuesta ORS inválida");
  }
  const geometry = decodeEncodedPolyline(encoded);
  if (geometry.length === 0) throw new TypeError("Geometría ORS vacía");
  const steps = route.segments.flatMap((segment) => {
    if (!Array.isArray(segment?.steps)) {
      throw new TypeError("Pasos ORS inválidos");
    }
    return segment.steps.map((step) => sanitizeOrsStep(step, geometry));
  });
  if (steps.length === 0) throw new TypeError("Ruta ORS sin pasos");
  return {
    distanceMeters: route.summary.distance,
    durationSeconds: route.summary.duration,
    polyline: encoded,
    steps,
  };
}

function sanitizeOrsStep(step, geometry) {
  const indices = step?.way_points;
  if (!Array.isArray(indices) || indices.length !== 2 ||
      !indices.every(Number.isInteger) ||
      indices.some((index) => index < 0 || index >= geometry.length)) {
    throw new TypeError("Waypoints ORS inválidos");
  }
  return {
    distanceMeters: requireNonNegativeFinite(step?.distance),
    durationSeconds: requireNonNegativeFinite(step?.duration),
    instruction: optionalString(step?.instruction, "Continúa."),
    maneuver: normalizeManeuver(step?.type),
    startLocation: geometry[indices[0]],
    endLocation: geometry[indices[1]],
  };
}

function normalizeManeuver(type) {
  return Number.isInteger(type) && MANEUVERS[type]
    ? MANEUVERS[type]
    : "MANEUVER_UNSPECIFIED";
}

function decodeEncodedPolyline(encoded) {
  const points = [];
  let index = 0;
  let latitude = 0;
  let longitude = 0;
  const decodeValue = () => {
    let shift = 0;
    let value = 0;
    while (true) {
      if (index >= encoded.length) throw new TypeError("Polyline truncado");
      const byte = encoded.charCodeAt(index++) - 63;
      if (byte < 0 || byte > 63 || shift > 30) {
        throw new TypeError("Polyline inválido");
      }
      value |= (byte & 0x1f) << shift;
      shift += 5;
      if (byte < 0x20) break;
    }
    return (value & 1) !== 0 ? ~(value >> 1) : value >> 1;
  };
  while (index < encoded.length) {
    latitude += decodeValue();
    longitude += decodeValue();
    points.push({
      latitude: latitude / 1e5,
      longitude: longitude / 1e5,
    });
  }
  return points;
}

function optionalString(value, fallback) {
  return typeof value === "string" && value.trim().length > 0
    ? value
    : fallback;
}

function requireNonNegativeFinite(value) {
  if (!isNonNegativeFinite(value)) throw new TypeError("Número inválido");
  return value;
}

function isNonNegativeFinite(value) {
  return typeof value === "number" && Number.isFinite(value) && value >= 0;
}

function isJsonContentType(value) {
  return typeof value === "string" &&
    value.toLowerCase().split(";", 1)[0].trim() === "application/json";
}

async function readLimitedText(request, maximumBytes) {
  const declaredLength = Number(request.headers.get("content-length"));
  if (Number.isFinite(declaredLength) && declaredLength > maximumBytes) {
    throw new PayloadTooLargeError();
  }
  if (!request.body) return "";
  const reader = request.body.getReader();
  const decoder = new TextDecoder();
  let bytes = 0;
  let text = "";
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    bytes += value.byteLength;
    if (bytes > maximumBytes) {
      await reader.cancel();
      throw new PayloadTooLargeError();
    }
    text += decoder.decode(value, { stream: true });
  }
  return text + decoder.decode();
}

function jsonResponse(status, body, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...JSON_HEADERS, ...extraHeaders },
  });
}

function errorResponse(status, code, message, headers = {}) {
  return jsonResponse(status, { error: { code, message } }, headers);
}

class PayloadTooLargeError extends Error {}

async function handlePlaceSearch(request, env, { fetchImpl, timeoutMs }) {
  if (request.method !== "POST") {
    return errorResponse(405, "method_not_allowed", "Método no permitido.", { allow: "POST" });
  }
  if (!isJsonContentType(request.headers.get("content-type"))) {
    return errorResponse(400, "invalid_request", "Se requiere JSON.");
  }
  let text;
  let location;
  try {
    const body = JSON.parse(await readLimitedText(request, MAX_REQUEST_BYTES));
    requireObjectWithKeys(body, Object.hasOwn(body ?? {}, "location") ? ["text", "location"] : ["text"]);
    if (Object.hasOwn(body, "location")) {
      validatePoint(body.location);
      location = body.location;
    }
    if (typeof body.text !== "string") throw new TypeError();
    text = body.text.trim();
    if (text.length < 3 || text.length > 200) throw new TypeError();
  } catch (error) {
    return errorResponse(error instanceof PayloadTooLargeError ? 413 : 400,
      "invalid_request", "Texto de búsqueda inválido.");
  }
  if (env.RATE_LIMITER) {
    const { success } = await env.RATE_LIMITER.limit({ key: "navi-eyes-routes-prototype" });
    if (!success) return errorResponse(429, "rate_limited", "Límite temporal alcanzado.");
  }
  if (typeof env.ORS_API_KEY !== "string" || !env.ORS_API_KEY) {
    return errorResponse(503, "service_unavailable", "Búsqueda no configurada.");
  }
  const url = new URL(PELIAS_SEARCH_URL);
  url.searchParams.set("text", text);
  url.searchParams.set("size", "5");
  if (location) {
    url.searchParams.set("focus.point.lat", String(location.latitude));
    url.searchParams.set("focus.point.lon", String(location.longitude));
  }
  const controller = new AbortController();
  let timer;
  // Deadline includes response JSON parsing, even if upstream stalls the body.
  const deadline = new Promise((_, reject) => {
    timer = setTimeout(() => { controller.abort(); reject(new Error("timeout")); }, timeoutMs);
  });
  try {
    const operation = (async () => {
      const response = await fetchImpl(url.toString(), {
        method: "GET",
        headers: { accept: "application/json", authorization: env.ORS_API_KEY },
        signal: controller.signal,
      });
      if (response.status === 429) return errorResponse(429, "rate_limited", "Cuota temporal alcanzada.");
      if (!response.ok) return errorResponse(502, "search_provider_error", "Proveedor no disponible.");
      const results = sanitizePlaceResults(await response.json());
      if (JSON.stringify(results).includes(env.ORS_API_KEY)) throw new TypeError("Respuesta inválida");
      return jsonResponse(200, { results });
    })();
    return await Promise.race([operation, deadline]);
  } catch (_) {
    return controller.signal.aborted
      ? errorResponse(504, "search_timeout", "La búsqueda excedió el tiempo límite.")
      : errorResponse(502, "search_provider_error", "Respuesta de búsqueda no disponible o inválida.");
  } finally {
    clearTimeout(timer);
  }
}

function sanitizePlaceResults(payload) {
  if (!Array.isArray(payload?.features)) throw new TypeError("Resultados inválidos");
  return payload.features.slice(0, 5).map((feature) => {
    const coordinates = feature?.geometry?.coordinates;
    const properties = feature?.properties;
    if (feature?.geometry?.type !== "Point" || !Array.isArray(coordinates) || coordinates.length < 2) {
      throw new TypeError("Punto inválido");
    }
    const point = { latitude: coordinates[1], longitude: coordinates[0] };
    validatePoint(point);
    const label = properties?.name || properties?.label;
    if (typeof label !== "string" || !label.trim() || label.length > 500) throw new TypeError("Nombre inválido");
    const context = [properties?.locality, properties?.region, properties?.country]
      .filter((item) => typeof item === "string" && item.trim() && item.length <= 200)
      .filter((item, index, items) => items.indexOf(item) === index).join(", ");
    return { displayName: label.trim(), ...point, ...(context ? { context } : {}), provider: "heigit-pelias" };
  });
}

export {
  decodeEncodedPolyline,
  MANEUVERS,
  MAX_REQUEST_BYTES,
  ORS_DIRECTIONS_URL,
  ORS_LANGUAGE,
  ORS_PROFILE,
  ROUTE_PATH,
  SEARCH_PATH,
  PELIAS_SEARCH_URL,
};
