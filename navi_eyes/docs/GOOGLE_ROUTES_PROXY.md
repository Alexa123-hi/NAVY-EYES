# Google Routes proxy — decisión histórica

## Estado: descartado y no desplegado

Google Routes dejó de ser el proveedor previsto para NAVI-EYES porque exigía
habilitar Google Maps Platform con facturación y método de pago. La alternativa
no se desplegó, nunca recibió una API key real y nunca hizo una solicitud real.

La fase anterior dejó como evidencia un Cloudflare Worker HTTPS aislado, un
contrato mínimo probado localmente, validación estricta, timeout, rate limiting
y 16/16 pruebas aprobadas. Flutter nunca incluyó una credencial ni hacía
fallback silencioso a Fake.

La infraestructura reutilizable se migró a OpenRouteService: permanece
POST /v1/routes:compute, NAVI_EYES_ROUTES_PROXY, RoutingService,
FakeRoutingService y el contrato normalizado. El código funcional Google y el
secret GOOGLE_ROUTES_API_KEY fueron retirados.

La arquitectura vigente está en OPENROUTESERVICE_PROXY.md. Este archivo es solo
un registro de decisión; los antiguos pasos de Google Cloud no deben usarse.
