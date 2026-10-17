# GPS contextual y presentación de navegación

14 de octubre de 2026. El usuario confirmó GPS, ORS, Worker, Pelias, selección,
instrucciones, métricas, mapa y polyline anteriores validados físicamente en
Samsung Galaxy S24 FE SM-S721B, Android 16/API 36. Esta ampliación no tiene
validación física todavía. Worker preparado **solo localmente**, sin deploy.

## Auditoría previa

Se inspeccionaron NavigationScreen, NavigationMap, LocationService,
NavigationCoordinator, NavigationDestination, NavigationRoute,
PlaceSearchService, PlaceSearchResult, RoutingService/ProxyRoutingService,
Worker, pubspec y tests existentes. Dependencias de mapa/geolocator existentes
suficientes; no se agregaron paquetes.

Antes: Comprobar GPS llamaba refreshLocation, que pasa por LocationService;
revisaba servicio Android, permisos, lectura puntual, frescura 15 s y precisión
máxima 40 m, pero no ofrecía acciones de Ajustes. Search enviaba `{text}` a
`POST /v1/places:search`, Worker Pelias con text/size=5, sin contexto GPS.
Seleccionar resultado ya detenía seguimiento anterior, creaba NavigationDestination
y pedía ORS automáticamente. Se conservó ese comportamiento.

NavigationRoute.geometry contiene GeoPoint decodificados de polyline ORS;
NavigationMap convertía a LatLng y cacheaba PolylineLayer/TileLayer. Marcadores
observaban al mismo coordinador. Cámara con fit al cargar mapa/ruta, sin fit por
cada GPS. Recálculo existente: desviación 30 m, máximo uno activo, intervalo
60 s desde cada intento, incluidos fallidos. No se cambiaron estas reglas.

## GPS y permisos

Comprobar GPS continúa usando el método existente del coordinador/LocationService.
No duplica streams ni crea un servicio alternativo de adquisición. En éxito:
«Ubicación disponible.», sin coordenadas normales. Botón ocupado se deshabilita.

GPS apagado: «Activa la ubicación para utilizar tu posición actual.» y acción
`Geolocator.openLocationSettings()`. Permiso denegado: el flujo Android existente
solicita permiso. Denegado permanentemente: explicación y
`Geolocator.openAppSettings()`. Al regresar se puede pulsar Comprobar GPS
inmediatamente; no se hacen lecturas/reintentos automáticos al reanudar.
Si Ajustes no puede abrirse, hay mensaje accesible para hacerlo manualmente.

Android checkPermission no siempre distingue denegación permanente. Por ello
LocationService conserva el **resultado de su requestAccess existente**, incluido
requestPermission, en lastAccessStatus. El coordinador solo añade un getter de
lectura locationAccessStatus; no se modificaron sus métodos de rutas, seguimiento,
validación, progreso o recálculo.

Fuente oficial: [Geolocator 14.1.1, permisos y Settings](https://pub.dev/packages/geolocator/versions/14.1.1).

## Contexto efímero y contrato compatible

La ubicación queda en memoria del coordinador. Al buscar se toma esa muestra y
se valida con PlaceSearchLocation.fromObservation: disponible, con edad de búsqueda válida,
edad <=5 minutos y precisión <=maximumAccuracyMeters del coordinador (40 m actual).
La corrección posterior [SEARCH_BIAS_FIX.md](SEARCH_BIAS_FIX.md) separa esa edad
del límite operativo de navegación de 15 s, que permanece intacto. La marca stale
operativa no invalida por sí sola este contexto aproximado; se aplica su propia edad.
Se revalida la edad al enviar, aunque no haya habido otra actualización GPS.
Si falla Comprobar GPS, no se reutiliza su muestra como contexto. Sin muestra
válida se omite location; búsqueda textual sigue disponible. No se guarda historial.

```json
{
  "text": "centro comercial",
  "location": { "latitude": 4.15, "longitude": -73.63 }
}
```

Se conserva la clave **text**, ya validada/desplegada; no se renombra a query.
Sin contexto se envía exactamente `{ "text": "centro comercial" }`.
La respuesta PlaceSearchResult permanece sin cambios. Se valida nombre y
coordenadas mediante NavigationDestination al seleccionar y se pide ORS.

Worker acepta solo text y location opcional. location exige únicamente latitude
y longitude numéricos finitos, [-90,90]/[-180,180]. Null, tipos incorrectos,
campos extra, NaN/infinito y fuera de rango se rechazan antes de llamar al proveedor.
Mismos límites de body/text, cuotas compartidas, timeouts y respuesta mínima.

## Pelias: bias, no límite geográfico

Endpoint existente: `GET https://api.heigit.org/pelias/v1/search`.
Parámetros oficiales: text, size=5 y, si hay contexto, **focus.point.lat** y
**focus.point.lon**. No se envían boundary.country/circle/rect, radio ni tabla
de ciudades. No se filtran o reordenan resultados localmente por distancia.

«centro comercial» cerca de Villavicencio solicita preferencia cerca del GPS.
«centro comercial Bogotá» con el mismo GPS manda **todo ese texto** y el foco
como preferencia. Pelias puede devolver resultados lejanos por coincidencia
textual. Igual para Medellín, Quindío o cualquier lugar: no hay nombres
hardcodeados en la lógica. El ranking/cobertura real dependen del proveedor;
las pruebas locales verifican request y ausencia de filtros, no garantizan
que un lugar real particular aparezca entre los cinco resultados.

Fuentes oficiales comprobadas:

- [Pelias Search, proximity y parámetros](https://github.com/pelias/documentation/blob/master/search.md#prioritize-results-by-proximity)
- [SDK oficial ORS: focus.point.lat/lon](https://github.com/GIScience/openrouteservice-py/blob/master/openrouteservice/geocode.py)
- [Migración vigente a HeiGIT Pelias](https://ask.openrouteservice.org/t/deprecating-api-openrouteservice-org-in-favour-of-api-heigit-org/7912)

## Mapa y experiencia normal

Se reutilizó NavigationMap: mapa redondeado de aproximadamente 60% de altura
de pantalla (420–620 px), frente a 300 px antes. Durante una ruta, búsqueda/GPS
se agrupan en «Buscar otro destino y comprobar GPS», colapsado inicialmente.
Destino, mapa, tarjeta de próxima indicación/métricas e iniciar/detener son
principales. Coordenadas, proveedor interno, timestamps, rumbo, velocidad,
desviación detallada y entrada manual siguen en Modo técnico / desarrollo.
La pantalla es desplazable y los botones se adaptan al texto grande.

Polyline azul #1769E0, grosor 6, contorno blanco 2.5, StrokeCap/StrokeJoin round.
Puntos exactamente NavigationRoute.geometry, mismo orden/valores. No hay curva,
interpolación ni cálculo local. simplificationTolerance=0 deshabilita la
simplificación visual de flutter_map. Capa/lista permanecen estables con GPS.

Tu ubicación: círculo azul propio con borde blanco y sombra; destino: bandera
oscura en fondo blanco compacto. No se usan assets propietarios ni heading.
Semantics del mapa describe ubicación/destino, excluyendo los elementos
cartográficos internos para que TalkBack no lea cada tile.

Fit automático al cargar inicialmente el mapa o una nueva identidad de ruta,
incluyendo geometría completa, origen/posición y destino. Padding adicional
derecho/inferior deja espacio a controles. No se hace fit por GPS.

Dos controles flotantes 64x64 con Tooltip/Semantics: «Centrar en mi ubicación»
centra el GPS a zoom 16; «Mostrar ruta y ubicación» encuadra el conjunto.
Zoom/desplazamiento manual permanecen habilitados; ningún movimiento activa
búsquedas o rutas. GPS solo actualiza marcadores, no revierte un pan manual.
Una nueva ruta, carga inicial o botón explícito son las únicas causas de ajuste.

## Cartografía y condiciones

Se investigó la documentación legal de CARTO como alternativa de estilo limpio,
pero no se confirmó permiso vigente para adoptar su servicio público sin cuenta
o facturación en este prototipo. No se cambió automáticamente de proveedor.

Se mantienen tiles OSM: `https://tile.openstreetmap.org/{z}/{x}/{y}.png`.
HTTPS, User-Agent identifica com.navieyes.navi_eyes, caché HTTP habilitado por
flutter_map, sin bulk/prefetch/offline. Atribución visible © OpenStreetMap
contributors / ODbL y enlace accesible a copyright. Uso público best effort,
sin SLA; debe respetarse volumen razonable. NAVI_EYES_TILE_URL sigue configurable
al compilar. Las peticiones necesarias de tiles al mover/zoom son cartografía,
no búsqueda/rutas. Cartografía OSM y cálculo ORS siguen separados.

Fuentes: [política OSM](https://operations.osmfoundation.org/policies/tiles/),
[caché flutter_map](https://docs.fleaflet.dev/layers/tile-layer/caching),
[CARTO Legal consultado](https://carto.com/legal/).

## Accesibilidad, privacidad y seguridad

Todos los datos esenciales tienen texto: GPS, destino, estado, indicación,
distancia, tiempo, siguiente punto y errores. Resultados >=72 px, controles
principales >=64 px, campo etiquetado, estados liveRegion, recentrar accesible.
Las formas y leyenda distinguen marcadores; color/mapa/iconos no son la única
información. No se añadieron TTS ni vibración. Se conserva íntegro el aviso
complementario; las rutas no certifican cruces, accesibilidad ni obstáculos.

No se persisten historial GPS/consultas, ni se añaden logs de coordenadas.
Focus solo se envía al pulsar Buscar con muestra válida; ruta usa origen/destino
en el contrato existente. Clave exclusivamente server-side, nunca Flutter/APK.
Worker devuelve no-store y no refleja cuerpo/metadata del proveedor ni secret.
El caché de tiles conserva cartografía/áreas vistas, no un historial de muestras GPS.

## Estado de entrega

Sin nuevas dependencias. Validación y reporte de 29 puntos:
[NAVIGATION_CONTEXT_UI_VALIDATION.md](NAVIGATION_CONTEXT_UI_VALIDATION.md).
No deploy, commit, push, clean, upgrade, reset ni eliminación de cambios previos.
El usuario desplegará el Worker después de revisar. El APK usa su endpoint
existente; hasta ese despliegue, el Worker anterior puede rechazar location.
Para verificar esta ampliación en conjunto se requiere desplegar primero la
versión contextual. La búsqueda sin location mantiene compatibilidad anterior.
