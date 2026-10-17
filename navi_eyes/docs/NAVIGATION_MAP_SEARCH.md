# Navegación: mapa y búsqueda de destinos

Fecha: 14 de octubre de 2026. Aplicación activa: `navi_eyes/`.
Destino de validación física pendiente: Samsung Galaxy S24 FE SM-S721B,
Android 16 / API 36. La ruta ORS/GPS anterior ya fue validada físicamente,
según el usuario. El usuario posteriormente confirmó también búsqueda,
selección y mapa ORS validados físicamente. La nueva ampliación de contexto GPS
y rediseño se documenta en [NAVIGATION_CONTEXT_UI.md](NAVIGATION_CONTEXT_UI.md)
y todavía requiere su propia validación física.

## Auditoría previa a cambios

- `pubspec.yaml`: Flutter/Dart ^3.11.4, camera y geolocator ^14.1.1;
  sin dependencias de mapa ni búsqueda. Se conservaron assets y modelos.
- `NavigationScreen`: pantalla técnica con nombre/latitud/longitud, consulta
  GPS, solicitar/iniciar/detener navegación, métricas y aviso complementario.
- `LocationService`: Geolocator detrás de `LocationPlatform`, permiso foreground,
  lectura puntual y stream con filtro de 5 m; ubicación antigua tras 15 s.
- `NavigationCoordinator`: propietario del único seguimiento GPS, ubicación,
  destino, ruta y observación; precisión máxima 40 m, desviación 30 m e intervalo
  de recálculo 60 s, incluidos intentos fallidos. Estos valores se mantienen.
- `NavigationDestination`: nombre no vacío y coordenadas finitas en rango.
- `NavigationRoute`: geometría/pasos inmutables. Antes exigía >=2 puntos válidos.
- `RoutingService`: fábrica por `NAVI_EYES_ROUTES_PROXY`; antes elegía Fake
  automáticamente si faltaba endpoint. Ahora devuelve un proxy no configurado,
  con error explícito. Fake sigue disponible por inyección en tests/desarrollo.
- `ProxyRoutingService`: transporte HTTPS, contrato reducido; decodifica la
  polyline ORS de precisión 5 como `List<GeoPoint>` en `NavigationRoute.geometry`.
- Worker existente: Directions `foot-walking`, español, secret en Authorization,
  respuesta reducida y límite compartido 30 solicitudes/60 s.
- Tests existentes: permisos, GPS apagado/antiguo/precisión, parsing del proxy,
  matemáticas, navegación/inicio/detención, desviación y recálculo fallido;
  widget de coordenadas y tests del Worker ORS. Se preservaron y ampliaron.
- Workspace con muchos cambios previos de Android/visión: no se eliminaron,
  no hubo clean, upgrade, reset, commit ni push.

## Proveedor elegido antes de implementar búsqueda

**Pelias alojado por HeiGIT**, compatible con ORS y datos abiertos, incluidos
OpenStreetMap. Se eligió para reutilizar el proveedor y la credencial
server-side existentes, sin Google Places, scraping ni tarjeta/facturación.
No se utiliza Nominatim público como autocomplete ni como fallback.

- Endpoint vigente: `GET https://api.heigit.org/pelias/v1/search`.
- Parámetros fijados por el Worker: `text` y `size=5`.
- API key requerida: secret `ORS_API_KEY` existente, exclusivamente en el Worker,
  enviado en Authorization. Flutter no recibe la clave ni controla la URL upstream.
- Límites propios: texto de 3–200 caracteres; body <=2048 bytes; <=5 resultados;
  timeout upstream 8 s, incluido JSON; cliente 15 s; sin reintentos automáticos.
- La búsqueda usa el mismo rate limiter global del prototipo que las rutas:
  30 solicitudes/60 s. No hay consultas por pulsación de tecla ni timers.
- Las cuotas de Pelias dependen del plan vigente de la cuenta HeiGIT y pueden
  cambiar. Consultar el dashboard antes del despliegue; el portal actual es
  dinámico y no se confirmó una cifra actual de cuota diaria. No se interpreta
  el límite propio del Worker como garantía de cuota del proveedor.
- La ampliación contextual añade `location` opcional al contrato `{text}`.
  Con GPS válido se envía como focus.point.lat/lon, únicamente al pulsar Buscar.
  No se convierte en filtro; sin GPS, la búsqueda anterior sigue funcionando.
  Para nombres ambiguos, incluir ciudad
  o dirección y escoger el resultado adecuado. La cobertura de lugares debe
  comprobarse físicamente; no se garantiza que exista una sede determinada.

Fuentes oficiales consultadas:

- [Migración y endpoint Pelias vigente](https://ask.openrouteservice.org/t/deprecating-api-openrouteservice-org-in-favour-of-api-heigit-org/7912)
- [HeiGIT API y clave Standard gratuita](https://api.heigit.org/)
- [Planes/cuotas de la cuenta](https://account.heigit.org/info/plans)
- [Pelias Search API](https://github.com/pelias/documentation/blob/master/search.md)
- [Política de tiles OSM](https://operations.osmfoundation.org/policies/tiles/)
- [Caché flutter_map](https://docs.fleaflet.dev/layers/tile-layer/caching)

## Arquitectura final

```text
Búsqueda:
usuario → texto → PlaceSearchService / ProxyPlaceSearchService
  → Cloudflare POST /v1/places:search → HeiGIT Pelias
  → PlaceSearchResult → selección → NavigationDestination

Ruta:
GPS → LocationService → NavigationCoordinator → ProxyRoutingService
  → Cloudflare POST /v1/routes:compute → OpenRouteService foot-walking
  → NavigationRoute

Visualización:
NavigationRoute.geometry → LatLng (mismo orden y valores)
  → flutter_map PolylineLayer sobre cartografía OpenStreetMap
NavigationCoordinator.location → MarkerLayer (sin otro stream GPS)
NavigationCoordinator.destination → marcador bandera
```

OpenStreetMap proporciona datos/cartografía. ORS calcula la ruta. El mapa NO
calcula rutas ni sustituye instrucciones accesibles. No se ejecutan modelos de
IA en NavigationScreen. No se cambia CameraService ni el modelo de fusión.

## Experiencia y accesibilidad

Campo principal: «¿A dónde quieres ir?». Pulsar «Buscar destino» envía una sola
solicitud. Los resultados son botones de al menos 64 px, con nombre y contexto,
Semantics y estados de búsqueda anunciados mediante liveRegion.

Al seleccionar se detiene el seguimiento anterior, se convierte el resultado
mediante `toDestination()` (reutiliza las validaciones de NavigationDestination)
y se pide ruta al coordinador existente. El inicio del seguimiento sigue siendo
explícito. No se activa GPS para buscar texto; la solicitud de ruta consulta GPS
si hace falta. Las coordenadas manuales y detalles técnicos quedan en una
sección colapsada «Modo técnico / desarrollo».

Destino, precisión/estado GPS, estado de navegación, próxima indicación,
distancia/duración restante, distancia al siguiente punto y errores permanecen
en texto accesible. Marcadores diferenciados por forma: ubicación y bandera.
Controles principales 64–68 px. Se conserva el aviso complementario; no hay
voz, vibración ni mensajes que autoricen cruzar. Una ruta no certifica andenes,
accesibilidad, cruces seguros ni ausencia de obstáculos.

## Ruta y actualización del mapa

Se dibuja únicamente geometry recibida: no se interpolan, simplifican ni
inventan puntos ni líneas directas. flutter_map convierte estos puntos al
espacio visual, sin calcular una ruta. Lista de puntos se prepara al cambiar
la identidad de NavigationRoute; TileLayer permanece como widget estable.
El mapa tiene un listener del coordinador para presentación, no un nuevo
listener del proveedor GPS. Se encuadra al cargar mapa/ruta o pulsar «Mostrar
ruta y ubicación»; no se fuerza movimiento de cámara en cada actualización GPS.

GPS actualiza el marcador y la información del coordinador. La lógica existente
de desviación/precisión y mínimo 60 s controla exclusivamente los recálculos.
Se añadieron guardas de solicitud simultánea y versión de destino para evitar
duplicados y descartar una respuesta que pertenece al destino anterior.

## Errores independientes

- Sin Internet: búsqueda y rutas nuevas muestran error; una ruta ya cargada y
  GPS local pueden seguir dando información. Recálculo fallido conserva ruta.
  No hay navegación offline garantizada ni fallback Fake.
- Sin resultados: aviso para probar otra dirección/ciudad; no se cambia destino
  ni se solicita ruta. Buscar de nuevo no elimina una ruta previa.
- Timeout/cuota/red/JSON malformado: estados accesibles sin mostrar cuerpos
  internos, coordenadas, URL upstream ni credenciales del proveedor.
- Geometría vacía, ausente o inválida en una respuesta con métricas/pasos válidos:
  se normaliza a lista vacía. Se muestran totales e instrucción del proveedor;
  progreso, desviación y distancia al siguiente punto no se estiman. No se
  recalcula por geometría ausente ni se dibuja una recta. Ruta directa construida
  con puntos fuera de rango sigue siendo rechazada por el modelo.
- El Worker ORS conserva su contrato/validación: si ORS no proporciona geometría
  utilizable para derivar extremos de pasos, devuelve un error controlado.
- Fallo de tiles: aviso accesible independiente, marcadores/polyline y textos de
  ruta conservados. No se crean retries ni rutas por errores cartográficos.

## Cartografía y privacidad

Tiles: `https://tile.openstreetmap.org/{z}/{x}/{y}.png`, User-Agent identifica
`com.navieyes.navi_eyes`, atribución visible y enlace accesible a licencia ODbL.
flutter_map >=8.2 habilita caché HTTP de tiles en Android, diseñada para cumplir
la política OSM; no se deshabilita. No hay bulk download, prefetch ni función
offline. `panBuffer=0`. OSM es best effort, sin SLA; el prototipo debe migrar
de proveedor si su volumen deja de ser adecuado para servidores públicos.
`NAVI_EYES_TILE_URL` permite sustituir la plantilla al compilar.

No se persisten consultas, resultados, rutas ni historial GPS. Los tiles se
guardan en caché cartográfica, no como muestras de localización; pueden revelar
las áreas visualizadas. El servidor cartográfico recibe índices de tile e IP,
necesarios para visualizar el mapa, no una petición GPS adicional. Pelias
recibe texto y ORS recibe origen/destino solo para la solicitud correspondiente.
Worker responde no-store; no añade logs de texto, coordenadas o credenciales.
Mantener también esta política en la observabilidad de Cloudflare desplegado.

## Configuración y despliegue pendiente

Endpoint público existente proporcionado por el usuario:
`https://navi-eyes-routes-proxy.navi-eyes.workers.dev/v1/routes:compute`.

Flutter conoce exclusivamente endpoints públicos. Si solo se configura
`NAVI_EYES_ROUTES_PROXY`, búsqueda usa el mismo host y `/v1/places:search`.
Opcional: `NAVI_EYES_SEARCH_PROXY` para un endpoint HTTPS separado. Sin endpoint,
la aplicación explica que falta configuración, nunca activa Fake sola.

```powershell
flutter pub get
dart format .
flutter analyze
flutter test
flutter build apk --debug --dart-define=NAVI_EYES_ROUTES_PROXY=https://navi-eyes-routes-proxy.navi-eyes.workers.dev/v1/routes:compute
```

El nuevo endpoint necesita desplegar la versión modificada del Worker en la
cuenta existente. Esta tarea no despliega ni altera secrets. Después de revisar
el cambio, desde `server/routes_proxy` ejecutar `npm test` y `npm run deploy`
con la sesión Cloudflare autorizada. La clave permanece en Cloudflare; no se
debe copiar a Flutter, dart-define, repositorio, documentación ni APK.

## Validación física pendiente en S24 FE

- Desplegar endpoint nuevo y comprobar permisos/cuota de Pelias en cuenta actual.
- Buscar Universidad Cooperativa de Colombia y otras direcciones con ciudad;
  revisar que resultado/entrada de campus corresponden al lugar correcto.
- Selección, ruta peatonal real, polyline completa, origen/destino y encuadre.
- TalkBack, foco/lectura de resultados y errores, texto ampliado, controles táctiles.
- Seguimiento caminando, precisión/antigüedad, desviación y throttle de 60 s.
- Internet desactivado/lento, tiles bloqueados y GPS desactivado/permisos denegados.
- Volver/cambiar destino/detener navegación y comprobar que no queden streams.
- Fluidez, consumo y coexistencia con la pantalla/pipeline de visión existente.

Los resultados de validación local y listado de archivos de esta tarea se
registran en `NAVIGATION_MAP_SEARCH_VALIDATION.md`; no equivalen a validación física.
