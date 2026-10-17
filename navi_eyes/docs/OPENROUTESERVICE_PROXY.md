# Proxy HTTPS para OpenRouteService

## Motivo y estado

NAVI-EYES reemplazó Google Routes, que exigía habilitar facturación, por
OpenRouteService (ORS). El usuario confirma GPS/ruta real ya desplegados y
validados físicamente en el Samsung Galaxy S24 FE. La ampliación mapa/búsqueda
se documenta en [NAVIGATION_MAP_SEARCH.md](NAVIGATION_MAP_SEARCH.md) y requiere
desplegar el endpoint nuevo y validarlo físicamente.

ORS calcula rutas sobre datos de OpenStreetMap. Una ruta peatonal no certifica
accesibilidad, estado de aceras, ausencia de obstáculos ni seguridad al cruzar.

## Arquitectura

    LocationService -> NavigationCoordinator -> RoutingService
      -> ProxyRoutingService -> HTTPS Cloudflare Worker
      -> HeiGIT OpenRouteService Directions (foot-walking)
      -> contrato NAVI-EYES -> NavigationRoute

Flutter solo conoce NAVI_EYES_ROUTES_PROXY. Sin la variable se selecciona
un ProxyRoutingService no configurado con error explícito. FakeRoutingService
solo se activa por inyección en tests/desarrollo. Un fallo del proxy real
no activa silenciosamente una línea recta Fake.

## Contrato Flutter -> Worker

Endpoint: POST /v1/routes:compute, Content-Type application/json.

    {
      "origin": { "latitude": 4.6097, "longitude": -74.0817 },
      "destination": { "latitude": 4.6100, "longitude": -74.0800 },
      "travelMode": "WALK"
    }

Solo se aceptan esos campos. Latitudes: [-90, 90]; longitudes: [-180, 180];
valores finitos; travelMode exactamente WALK; body máximo 2048 bytes.

## Contrato Worker -> ORS

La URL fija vigente es:

    POST https://api.heigit.org/openrouteservice/v2/directions/foot-walking

api.heigit.org es el host vigente; api.openrouteservice.org fue deprecado el
28 de abril de 2026. Los puntos se traducen a orden [longitude, latitude]. El
Worker fija geometry=true, instructions=true, instructions_format=text y
language=es. El cliente no controla perfil, idioma, formato ni endpoint. No se
solicita elevación.

Fuentes oficiales:

- Migración HeiGIT: https://ask.openrouteservice.org/t/deprecating-api-openrouteservice-org-in-favour-of-api-heigit-org/7912
- Requests/formatos: https://giscience.github.io/openrouteservice/api-reference/endpoints/directions/requests-and-return-types
- Geometría: https://giscience.github.io/openrouteservice/api-reference/endpoints/directions/geometry-decoding
- Maniobras: https://giscience.github.io/openrouteservice/api-reference/endpoints/directions/instruction-types

## Contrato Worker -> Flutter

La respuesta reducida conserva distanceMeters, durationSeconds, polyline y una
lista steps con distanceMeters, durationSeconds, instruction, maneuver,
startLocation y endLocation. No se reenvía la respuesta ORS completa.

ORS JSON sin elevación usa encoded polyline estándar de precisión 5. El Worker
la decodifica para convertir los índices way_points de cada step en extremos
geográficos y conserva la cadena original para NavigationRoute. Los tipos ORS
0–13 se traducen a nombres internos. Un código desconocido pasa a
MANEUVER_UNSPECIFIED; NavigationCoordinator no depende de códigos ORS.

## Secret, seguridad y privacidad

La credencial existe únicamente como secret ORS_API_KEY del Worker. Nunca debe
estar en Flutter, APK, Dart, AndroidManifest, Gradle, pubspec, dart-define, Git
ni logs. .dev.vars.example solo contiene un placeholder; .dev.vars, .wrangler
y node_modules están ignorados.

El cliente no puede suministrar URL, host, key, headers, perfil, formato,
idioma ni opciones ORS. El Worker no es un proxy genérico. No hay retries. El
timeout upstream es 8 segundos. Se envían Cache-Control: no-store,
X-Content-Type-Options: nosniff y Referrer-Policy: no-referrer.

Las coordenadas se usan solo para la solicitud actual. El código no las
almacena, no crea historial ni las escribe en logs. La observabilidad desplegada
debe conservar esta política.

## Rate limit, cuotas y errores

Cloudflare limita inicialmente 30 solicitudes por 60 segundos con una clave
global del prototipo. Es mitigación de abuso/costos eventualmente consistente,
no autenticación. Antes de publicar se requiere autenticación/autorización.

En octubre de 2026 el plan Standard publica 2.000 Directions/día y 40/minuto.
Los valores pueden cambiar y deben verificarse antes del despliegue:
https://openrouteservice.org/plans/ y
https://openrouteservice.org/restrictions/.

Errores controlados: 400 invalid_request, 405 method_not_allowed,
413 invalid_request, 429 rate_limited, 502 routing_provider_error,
503 service_unavailable y 504 routing_timeout. Los cuerpos, headers y detalles
internos de ORS no se reflejan al teléfono.

## Validación local y despliegue manual

    cd server/routes_proxy
    npm install
    npm test
    npx wrangler deploy --dry-run
    npm audit

Para activar ORS manualmente:

1. Crear una cuenta oficial HeiGIT/ORS.
2. Crear una API key habilitada para Directions V2 y revisar su cuota.
3. No copiar la key al chat ni a archivos versionados.
4. Ejecutar npx wrangler login desde server/routes_proxy.
5. Ejecutar npx wrangler secret put ORS_API_KEY e introducirla en el prompt.
6. Ejecutar npm run deploy y conservar la URL HTTPS entregada.
7. Revisar logs, cuotas y alertas antes de la prueba real.

Ejecución posterior:

    flutter run -d R5CY3216FAL --dart-define=NAVI_EYES_ROUTES_PROXY=https://<worker>.workers.dev/v1/routes:compute

Para volver a Fake se omite NAVI_EYES_ROUTES_PROXY. El repositorio no contiene
cuenta, key, URL ni despliegue real.
