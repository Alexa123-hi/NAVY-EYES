# Reporte final: GPS contextual y rediseño

14 de octubre de 2026. Se preserva la validación física anterior comunicada por
el usuario. Esta ampliación se entrega validada localmente, pendiente en S24 FE.

1. **Auditoría inicial.** Se inspeccionaron pantalla/mapa, GPS/coordinador,
   destino/ruta, búsqueda/resultados, routing/proxy, Worker, pubspec y tests.
   Arquitectura existente, polyline ORS y selección automática se reutilizaron.
   [Auditoría y decisiones completas](NAVIGATION_CONTEXT_UI.md).
2. **Comprobar GPS anterior.** refreshLocation → LocationService: comprobaba
   servicio Android, permisos, posición, precisión/frescura; no ofrecía Ajustes.
3. **GPS apagado.** Mensaje «Activa la ubicación para utilizar tu posición
   actual.» y botón que usa Geolocator.openLocationSettings. Al volver se puede
   comprobar inmediatamente; no se activa GPS silenciosamente ni hay loops.
4. **Permisos.** Se conserva requestAccess/requestPermission existentes.
   Denegación permanente da explicación y openAppSettings. Android puede devolver
   deniedForever solo tras requestPermission; se conserva ese resultado en
   LocationService.lastAccessStatus, leído por un getter del coordinador.
   El adaptador de Ajustes no lee posiciones ni hace otro requestPermission.
5. **Contexto.** La muestra se conserva en memoria del coordinador; al pulsar
   Buscar se valida PlaceSearchLocation: disponible, no stale, edad <=15 s,
   precisión <=40 m (maximumAccuracyMeters actual). No se persiste historial.
   GPS fallido o muestra inválida: location omitida, búsqueda textual disponible.
6. **Bias.** Flutter añade location opcional al contrato existente `{text}`;
   Worker valida y convierte a foco. Sin filtro geográfico ni reordenación local.
7. **Parámetros oficiales.** GET https://api.heigit.org/pelias/v1/search,
   text, size=5, focus.point.lat y focus.point.lon. Sin boundary/radio/país.
   Fuentes Pelias/SDK ORS y Geolocator enlazadas en el documento de arquitectura.
8. **«centro comercial» cerca de Villavicencio.** Texto completo más foco del
   GPS real; se solicita ranking próximo a ese punto. No hay ciudad hardcodeada.
9. **«centro comercial Bogotá» desde Villavicencio.** Se envía todo el texto
   más el mismo foco como preferencia. Coincidencias lejanas no se bloquean.
   El ranking real/cobertura de Bogotá debe comprobarse tras deploy manual;
   las pruebas locales no equivalen a búsqueda real del proveedor.
10. **Mapa visual.** Superficie 420–620 px (~60% de pantalla), esquinas redondeadas,
    controles flotantes, marcadores propios y tarjeta de indicación/métricas.
    Con ruta, búsqueda/GPS se despliegan bajo «Buscar otro destino y comprobar GPS».
    Debug/proveedor/coordenadas/timestamps quedan en Modo técnico / desarrollo.
11. **Tiles.** Se mantienen servidores públicos OSM, HTTPS y User-Agent de app,
    caché HTTP de flutter_map, sin prefetch/bulk/offline. Atribución/licencia ODbL
    visible y enlazada. Best effort/sin SLA y volumen razonable conforme a la
    política OSM. Se consultó CARTO Legal, pero no se confirmó permiso para
    sustituir automáticamente el proveedor por su servicio gratuito.
12. **Polyline.** geometry ORS exacta, azul #1769E0 grosor 6, borde blanco 2.5,
    extremos/uniones round, simplificationTolerance=0. No interpolación, curvas
    ni rutas locales. Se conserva la misma capa/lista al actualizar GPS.
13. **Marcador actual.** Punto circular azul, borde blanco y sombra ligera,
    creado con widgets Flutter. Descripción accesible «Tu ubicación»; sin heading.
14. **Destino.** Bandera oscura en contenedor blanco compacto, claramente
    distinta del círculo actual. Descripción «Destino: [nombre]» en Semantics.
15. **Fit.** Al cargar inicialmente mapa/nueva ruta, incluye geometry completa,
    posición/origen y destino; padding reserva espacio a controles flotantes.
16. **Recentrar.** Botón flotante 64x64, Tooltip y Semantics «Centrar en mi
    ubicación». Centra el GPS existente a zoom 16, sin pedir rutas/posición nueva.
17. **Interacción manual.** Pan/zoom habilitados. Actualización GPS no cambia
    cámara tras pan. Solo carga inicial, nueva ruta o botones explícitos ajustan
    cámara. Movimiento/zoom no inicia búsquedas/rutas; tiles necesarios siguen
    cargándose/caché para visualizar la cartografía.
18. **TalkBack.** Campo/resultado/estados/destino/indicaciones/métricas/acciones
    en texto/Semantics, liveRegion y botones grandes. Cartografía interna
    excluida del árbol semántico; mapa tiene descripción general. Se conserva
    aviso complementario. Sin TTS, vibración ni autorización de cruces.
19. **Archivos creados**, relativos a navi_eyes:
    - lib/models/place_search_location.dart
    - lib/services/location/location_settings_service.dart
    - test/navigation_gps_context_test.dart
    - server/routes_proxy/test/search_context.test.js
    - docs/NAVIGATION_CONTEXT_UI.md
    - docs/NAVIGATION_CONTEXT_UI_VALIDATION.md
    - tool/navigation_context_validation/verify.py
    - Evidencias en tool/navigation_context_validation: protected_hashes.json,
      navigation_hashes.json, verification.json, flutter_analyze.txt,
      flutter_test.txt, worker_test.txt, flutter_build_apk.txt.
20. **Archivos modificados** respecto al estado recibido:
    - lib/screens/navigation_screen.dart
    - lib/screens/navigation_map.dart
    - lib/services/navigation/place_search_service.dart
    - lib/services/location/location_service.dart (resultado de acceso como metadata)
    - lib/services/navigation/navigation_coordinator.dart (solo getter de lectura)
    - server/routes_proxy/src/index.js (solo contrato/parámetros de búsqueda)
    - test/navigation_screen_test.dart
    - test/navigation_map_search_test.dart
    - test/place_search_service_test.dart
    - server/routes_proxy/README.md
    - docs/NAVIGATION_MAP_SEARCH.md
    - APK generado en build/app/outputs/flutter-apk/app-debug.apk.
    Sin nuevas dependencias; pubspec y las versiones previas se conservaron.
21. **Tests.** 22 pruebas Flutter nuevas: 15 de contrato completo/validación
    del bias y 7 de contexto/permisos/GPS/Ajustes sin otro stream. Se ampliaron
    pruebas del mapa para fit completo, capa estable, pan/manual y recentrar.
    22 pruebas Worker nuevas: location opcional, rangos/tipos/null/NaN/infinito,
    parámetros oficiales, consultas con otra ciudad, resultados lejanos y clave.
    Tests previos de red/timeout/parsing/vacío/ORS/recálculo/visión conservados.
22. **flutter analyze.** Exit 0, No issues found!, 9.7 s.
    [Salida completa](../tool/navigation_context_validation/flutter_analyze.txt).
23. **flutter test.** Exit 0, **206 aprobados, 0 fallidos**, All tests passed!,
    aproximadamente 13 s; suite completa incluyendo visión y recálculo existentes.
    [Salida completa](../tool/navigation_context_validation/flutter_test.txt).
24. **npm test.** Exit 0, **81 tests, 81 aprobados, 0 fallidos, 0 cancelados,
    0 omitidos, 0 todo**; incluidos los 35 ORS originales.
    [Salida completa](../tool/navigation_context_validation/worker_test.txt).
25. **APK.** Exit 0, compilado con el comando solicitado y endpoint público
    existente. assembleDebug: **37.2 s**. Tamaño 242190552 bytes. SHA256:
    `6DD1E20C5DED9F835E9404D05D072FD75BA8F7E339EFF835FDE764A8B86542FE`.
    [Log completo](../tool/navigation_context_validation/flutter_build_apk.txt).
26. **ORS_API_KEY.** No se encontró el identificador en Flutter/Android/assets
    ni en entradas descomprimidas del APK (UTF-8/UTF-16LE). No se introdujo una
    credencial real. Secret solo leído server-side; tests verifican que no se
    devuelve. El identificador sí existe legítimamente en Worker/tests/docs.
    No se accedió al secret real ni se auditó la cuenta remota de Cloudflare.
27. **Visión intacta.** Hash SHA256 de **24 archivos protegidos, 0 cambios**:
    detección/Color/Depth/SegFormer/CameraService, TFLite, configuración/filtros y
    Kotlin de visión. Además, cuatro archivos base de navegación no cambiaron
    al descontar únicamente el getter adicional de permisos del coordinador:
    RoutingService, NavigationRoute, NavigationDestination y lógica completa
    NavigationCoordinator. No se alteraron umbrales, exclusión de recálculo,
    intervalo de 60 s, intentos fallidos ni validaciones de navegación.
    [Evidencia de hashes/APK](../tool/navigation_context_validation/verification.json).
28. **Sin deploy/commit/push.** No se ejecutaron wrangler deploy, npm run deploy,
    git commit/push/reset/clean, flutter clean/create/upgrade/pub upgrade. No se
    eliminaron cambios existentes. Worker preparado localmente; usuario despliega
    tras revisar. APK nuevo con location requiere esa versión Worker; mientras
    siga el anterior puede rechazar búsquedas con contexto.
29. **Pendiente físico S24 FE.** Después del deploy manual: GPS apagado/Ajustes,
    permiso temporal/denegado/permanente y retorno; búsqueda genérica local y
    explícita de Bogotá/Medellín/Quindío desde otra ciudad, cobertura/ranking real,
    TalkBack/texto grande, mapa/markers/contorno/fit/recentrar/pan, frescura y
    precisión, seguimiento/desviación/throttling, red lenta/offline y coexistencia
    con visión. No se instaló ni validó físicamente este APK. No se declara 100%.

`flutter pub get` correcto, sin agregar dependencias. `dart format lib test tool`
correcto; verificación final con --output=none --set-exit-if-changed: **69 archivos,
0 cambios pendientes**, exit 0. No se ejecutó dart format . ni se limpió build.

Esta entrega se detiene aquí para revisión del usuario.
