# NAVI-EYES Routes Proxy

Cloudflare Module Worker aislado del proyecto Flutter. Expone
`POST /v1/routes:compute` y `POST /v1/places:search`, valida el contrato NAVI-EYES y consulta Directions
de OpenRouteService (ORS) con una credencial almacenada como secret del Worker.

Búsqueda: body `{ "text": "Universidad Cooperativa de Colombia, Villavicencio" }`.
Opcionalmente admite `location: { latitude, longitude }` finitos en rango
[-90,90]/[-180,180]; se traduce a focus.point.lat y focus.point.lon (bias, sin
boundary ni filtros absolutos). El texto completo se conserva, incluida otra
ciudad. No se cambió el contrato de rutas.
Devuelve `{ "results": [...] }` con displayName, latitude, longitude, context
opcional y provider; máximo cinco. Usa `https://api.heigit.org/pelias/v1/search`
con el secret existente solo en Authorization. Sin historial ni logs.
Texto 3–200 caracteres, 2048 bytes, timeout 8 s y rate limiter compartido.
El cuerpo upstream no se devuelve, incluidas credenciales/metadata.
Detalles y validación física pendiente: [mapa y búsqueda](../../docs/NAVIGATION_MAP_SEARCH.md).
Contexto y rediseño: [NAVIGATION_CONTEXT_UI.md](../../docs/NAVIGATION_CONTEXT_UI.md).
Esta ampliación se entrega localmente; el usuario hará el deploy manual después
de revisarla. No ejecutar deploy como parte de la validación local.

```powershell
npm install
Copy-Item .dev.vars.example .dev.vars
npm test
npm run dev
```

No se debe escribir una clave real en `.dev.vars.example`, `wrangler.jsonc`,
el repositorio ni la aplicación. Para desplegar:

```powershell
npx wrangler login
npx wrangler secret put ORS_API_KEY
npm run deploy
```

El despliegue y la configuración de credenciales son pasos manuales; este
directorio no contiene ninguna cuenta, proyecto, URL o clave real.
