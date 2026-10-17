# GPS y navegación

## Estado

El módulo GPS/navegación está separado de los analizadores de cámara. El usuario
confirmó GPS y ruta ORS real validados en S24 FE. La UI ahora incorpora mapa y
búsqueda por nombre/dirección; ver [mapa y búsqueda](NAVIGATION_MAP_SEARCH.md).
Las pruebas no necesitan Internet ni credenciales. Fake es una simulación
inyectada explícitamente en tests/desarrollo; no es el proveedor predeterminado.

## Arquitectura

GPS aporta localización exterior; ORS calcula una ruta peatonal sobre datos de
OpenStreetMap; la visión artificial analiza el entorno observado. Son señales
distintas: una ruta peatonal no garantiza accesibilidad, ausencia de obstáculos
ni que sea seguro avanzar o cruzar. GPS no ofrece navegación interior precisa.
NAVI-EYES es asistencia complementaria y no sustituye bastón blanco, perro guía
u orientación profesional. `FakeRoutingService` es exclusivamente simulación y
desarrollo, nunca una ruta peatonal real.

### Dependencia y permisos Android

La aplicación usa `geolocator: ^14.1.1`, resuelta en `pubspec.lock` como
14.1.1. Android declara `ACCESS_COARSE_LOCATION` y `ACCESS_FINE_LOCATION`,
además de `INTERNET` para el proxy de rutas/búsqueda y cartografía. No declara ni solicita
`ACCESS_BACKGROUND_LOCATION`, permisos de foreground service de ubicación ni
seguimiento persistente. La ubicación se consulta y actualiza mientras la
pantalla/app está en uso.

### `LocationService`

`lib/services/location/location_service.dart` encapsula Geolocator a través de
`LocationPlatform`, de modo que permisos, GPS apagado, ubicaciones y errores
del proveedor se pueden probar sin el dispositivo. `requestAccess()` revisa
primero que el servicio de ubicación esté activo y pide permiso solo si el
permiso foreground está denegado; no solicita acceso `always`.

`currentLocation()` consulta una ubicación y `watchLocations()` proporciona el
stream. Las observaciones guardan latitud/longitud, accuracy en metros,
velocidad en m/s, rumbo en grados, timestamp, disponibilidad y antigüedad.
Un rumbo con accuracy superior a 45 grados se omite. El rumbo reportado no
debe interpretarse como prueba de desplazamiento real. La edad máxima por
defecto es 15 segundos.

### Modelos geográficos

- `LocationObservation` valida coordenadas, precisión, velocidad y rumbo, y
  permite determinar `isStale`.
- `NavigationDestination` exige nombre y coordenadas válidas.
- `NavigationRoute` guarda distancia y duración, geometría inmutable y pasos
  con instrucción, maniobra, distancia, duración y extremos geográficos.
- `NavigationObservation` presenta estado, disponibilidad GPS, accuracy,
  destino/ruta, distancia/duración restante, maniobra, dirección relativa,
  desviación y timestamp.

`navigation_math.dart` incluye distancia haversine, bearing, dirección
relativa respecto al rumbo suministrado, proyección sobre segmentos y
distancia/desviación respecto a una geometría. La dirección relativa es
desconocida cuando no existe un rumbo válido; no equivale a una comprobación
de que la persona se esté desplazando en esa dirección.

### `RoutingService`

La interfaz `RoutingService` desacopla al coordinador del proveedor. El
`FakeRoutingService` genera, sin Internet ni credenciales, una ruta recta
entre origen y destino y una maniobra ilustrativa.

`ProxyRoutingService` usa un contrato NAVI-EYES mínimo detrás de un
`RoutingTransport` inyectable. Solo envía origen, destino y `WALK` a un endpoint
proxy HTTPS; no tiene campo para API key ni incorpora credenciales al APK. El
proxy fija endpoint, headers, perfil `foot-walking` y opciones de ORS, y devuelve
una respuesta reducida que el servicio convierte a `NavigationRoute`.
El endpoint de ejecución puede suministrarse con
`--dart-define=NAVI_EYES_ROUTES_PROXY=https://proxy.example/routing`. Sin ese
valor, `createDefaultRoutingService()` selecciona un proxy no configurado y
muestra **NOT CONFIGURED**, sin fallback Fake. La ampliación de mapa/búsqueda
requiere despliegue del endpoint nuevo y validación física.

La implementación desplegable del Cloudflare Worker, sus pruebas y los pasos
manuales están en `docs/OPENROUTESERVICE_PROXY.md`. Un error del proxy
no activa silenciosamente `FakeRoutingService` durante una navegación real.

### `NavigationCoordinator`

El coordinador mantiene destino, ruta, ubicación y estado; solicita ruta,
actualiza el progreso y el siguiente paso durante el seguimiento, y permite
iniciar/detener el stream. Rechaza posiciones stale o con accuracy superior a
40 m. Una desviación superior a 30 m se presenta como posible desviación; no
causa un request por cada actualización GPS. El recálculo se limita a uno
simultáneo y respeta un intervalo mínimo de 60 segundos después de la última
solicitud intentada, incluso si el proveedor falla. Los umbrales son valores
iniciales de prototipo, no límites de seguridad ni están calibrados
físicamente.
También expone la distancia al extremo del siguiente paso para contextualizar
la maniobra. La dirección relativa se compara con el rumbo reportado; no
representa desplazamiento verificado.

### `NavigationFeatures`

`NavigationFeatures` ofrece ocho valores normalizados para una futura fusión y
una máscara booleana paralela de disponibilidad. Un valor numérico 0 se
conserva como dato presente cuando corresponde; no se usa para significar
ausencia. El vector local de navegación y su máscara son de ocho elementos.
Esta tarea **no modifica el vector global de fusión** ni integra GPS con YOLO,
Depth Anything V2 o SegFormer.

## Interfaz y accesibilidad

La pantalla `NavigationScreen` es accesible desde “Navegar a un
destino” en inicio. Permite comprobar GPS, ver las medidas disponibles,
buscar/seleccionar nombre o dirección, introducir coordenadas en modo técnico,
ver la ruta ORS sobre OpenStreetMap, solicitar una ruta, iniciar y detener
seguimiento, y consultar estado, maniobra, distancia y duración. Usa scroll,
campos etiquetados, encabezados semánticos, regiones de estado, contraste del
tema y botones de al menos 68 dp. No añade voz automática ni vibración.

La ruta simulada y la precisión GPS no determinan si es seguro caminar o
cruzar. No se anuncia llegada usando únicamente GPS. NAVI-EYES sigue siendo
complementaria al bastón blanco, perro guía y orientación profesional.

## Limitaciones y validación física pendiente

- La búsqueda Pelias está implementada mediante Worker; falta desplegar el
  endpoint nuevo y probar cobertura de lugares y TalkBack en el dispositivo.
- Fake no conoce aceras, cruces, obstáculos, obras ni accesibilidad.
- El endpoint ORS se configura al compilar; la ruta anterior fue validada según
  el usuario. Esta ampliación requiere nuevas pruebas de mapa/búsqueda/seguimiento.
- La dirección relativa necesita un rumbo disponible; no se deriva ni valida
  aquí el movimiento real de la persona.
- Los umbrales de freshness, accuracy, desviación y recálculo requieren
  evaluación en campo.
- La validación física de esta ampliación sigue pendiente en Samsung Galaxy S24 FE.

Para la prueba física pendiente: instalar la build debug en el S24 FE, conceder
solo ubicación mientras se usa, activar ubicación precisa y servicios GPS,
probar en exterior y luego en interior, observar precisión/staleness y
comparar coordenadas con una referencia conocida; probar apagar/encender GPS,
denegar permiso y retirar permiso desde Ajustes; iniciar/detener seguimiento
y verificar que deja de actualizar al detener o salir de la pantalla. No
probar cerca de tráfico ni usar las indicaciones para decidir cruces. Registrar
dispositivo/versión Android, condiciones, accuracy, latencia y errores; no
declarar validación física hasta completar y revisar esas mediciones.
