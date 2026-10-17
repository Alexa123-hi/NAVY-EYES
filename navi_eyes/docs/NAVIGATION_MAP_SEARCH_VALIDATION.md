# Reporte final: mapa y búsqueda NAVI-EYES

14 de octubre de 2026. Validación local; no se afirma validación física de esta ampliación.

1. **Auditoría inicial.** Se inspeccionaron pubspec, NavigationScreen,
   LocationService, NavigationCoordinator, NavigationDestination, NavigationRoute,
   RoutingService, ProxyRoutingService y tests. La app activa está en `navi_eyes/`.
   El Worker ya entrega polyline ORS de precisión 5, convertida a geometry inmutable.
   El coordinador ya tiene seguimiento y recálculo mínimo 60 s. Existían cambios
   previos extensos de visión/Android; se conservaron. Resumen detallado en
   [NAVIGATION_MAP_SEARCH.md](NAVIGATION_MAP_SEARCH.md).
2. **Proveedor.** Pelias de HeiGIT, `https://api.heigit.org/pelias/v1/search`,
   por compatibilidad con ORS, datos abiertos y secret existente server-side.
   Sin Google Places, scraping ni nueva facturación. Cinco resultados, texto
   3–200 caracteres, timeout 8 s Worker/15 s cliente, límite compartido 30/min.
   Cuota adicional actual del proveedor pendiente de confirmar en dashboard.
3. **Dependencias.** `flutter_map: ^8.3.2` (resuelta 8.3.2),
   `latlong2: ^0.9.1` (0.9.1), `url_launcher: ^6.3.2` (6.3.3) para licencia OSM.
   Se conservaron las dependencias anteriores y assets TFLite.
4. **Archivos creados.** Relativos a `navi_eyes/`:
   - `lib/models/place_search_result.dart`
   - `lib/services/navigation/place_search_service.dart`
   - `lib/screens/navigation_map.dart`
   - `test/place_search_service_test.dart`
   - `test/navigation_map_search_test.dart`
   - `server/routes_proxy/test/place_search.test.js`
   - `docs/NAVIGATION_MAP_SEARCH.md`
   - `docs/NAVIGATION_MAP_SEARCH_VALIDATION.md`
   - `tool/navigation_validation/verify.py`
   - Evidencias en `tool/navigation_validation/`: baseline_status.txt,
     protected_hashes.json, verification.json, flutter_analyze.txt,
     flutter_test.txt, flutter_build_apk.txt, final_build.txt, worker_test.txt.
   - APK generado: `build/app/outputs/flutter-apk/app-debug.apk`.
5. **Archivos modificados.** Respecto al estado recibido, aunque varios ya eran
   untracked en Git: pubspec.yaml, pubspec.lock,
   lib/screens/navigation_screen.dart, lib/models/navigation_route.dart,
   lib/services/navigation/routing_service.dart,
   lib/services/navigation/navigation_coordinator.dart,
   test/gps_navigation_test.dart, test/navigation_screen_test.dart,
   server/routes_proxy/src/index.js, server/routes_proxy/README.md,
   docs/GPS_NAVIGATION.md, docs/OPENROUTESERVICE_PROXY.md.
   LocationService, NavigationDestination y matemáticas existentes no se modificaron.
6. **Arquitectura.** Texto → proxy Cloudflare → Pelias → PlaceSearchResult →
   NavigationDestination. GPS → LocationService → NavigationCoordinator →
   ProxyRoutingService → Cloudflare → ORS → NavigationRoute. geometry →
   flutter_map sobre OSM. El mapa no calcula rutas y es complementario.
7. **Búsqueda.** Campo accesible «¿A dónde quieres ir?», botón explícito,
   resultados seleccionables con contexto. Una petición por acción, sin
   autocomplete, timers, historial ni envío GPS a Pelias.
8. **Conversión.** `PlaceSearchResult.toDestination()` reutiliza validación
   de nombre/coordenadas de NavigationDestination. Selección detiene seguimiento
   anterior, configura destino y solicita ruta; iniciar seguimiento sigue explícito.
9. **Dibujo ORS.** Cada GeoPoint pasa a LatLng conservando orden y valores;
   PolylineLayer usa esa lista exacta. Lista/capa de ruta se reutilizan hasta
   cambiar NavigationRoute. No se inventa una recta si falta geometría.
10. **Posición.** NavigationMap observa al coordinador; no abre otro stream GPS.
    MarkerLayer se actualiza con su location. Se conserva ruta, umbrales y mínimo
    60 s para recálculos, incluso fallidos; no hay recálculo por cada posición.
11. **Sin Internet.** Búsqueda/rutas nuevas dan error accesible. GPS y una ruta
    cargada pueden seguir disponibles; recálculo fallido no elimina ruta. Tiles
    cacheados pueden aparecer, sin garantía de navegación offline. Sin fallback Fake.
12. **Sin resultados.** Aviso para probar otra dirección/ciudad, sin configurar
    destino nuevo ni solicitar ruta. Una ruta existente permanece.
13. **Mapa fallido con ruta existente.** Aviso independiente, texto/instrucciones
    y ruta conservados. Si geometry es inválida pero métricas/pasos son válidos,
    lista vacía, totales/instrucción preservados; progreso/desviación no disponibles.
14. **flutter analyze.** Exit 0, `No issues found!`, 20.9 s en ejecución final.
    [Salida completa](../tool/navigation_validation/flutter_analyze.txt).
15. **flutter test.** Exit 0, **184 aprobados, 0 fallidos**, `All tests passed!`,
    aproximadamente 10 s en ejecución final. Suite completa, incluyendo visión
    y navegación previas; no se omitieron suites deliberadamente.
    [Salida completa](../tool/navigation_validation/flutter_test.txt).
16. **flutter build apk --debug.** Exit 0. Se compiló con el dart-define público
    NAVI_EYES_ROUTES_PROXY proporcionado por el usuario; no se pasa ninguna clave.
    Compilación definitiva después de cambios finales: **33.2 s**.
    APK: 242180944 bytes; SHA256:
    `F275D61C869320569E9ABF9FAC9DAB9DC89F928849546A851BEFD7B64C02534E`.
    [Resumen final](../tool/navigation_validation/final_build.txt),
    [log de compilación inicial](../tool/navigation_validation/flutter_build_apk.txt).
17. **Worker npm test.** Exit 0, **59 tests, 59 aprobados, 0 fallidos,
    0 cancelados, 0 omitidos, 0 todo**. Incluye 35 pruebas ORS existentes y
    24 nuevas de búsqueda/privacidad/timeout/casos inválidos.
    [Salida completa](../tool/navigation_validation/worker_test.txt).
18. **Credencial.** No se introdujo una API key real. ORS_API_KEY sigue siendo
    el nombre de un secret leído solo por Worker; ese identificador debe existir
    en Worker, tests y documentación. No se encontró en Flutter/Android/assets
    ni en ninguna entrada descomprimida del APK (UTF-8/UTF-16LE). Tests verifican
    que la respuesta no filtra el secret, incluidos cuerpos upstream y metadata.
    La revisión no accede al valor real guardado en Cloudflare ni pretende ser
    una auditoría remota de la cuenta. [Evidencia](../tool/navigation_validation/verification.json).
19. **Visión intacta.** Hashes SHA256 de **19 archivos protegidos, 0 cambios**:
    servicios de detección/ColorAnalyzer/Depth/SegFormer/CameraService y modelos
    locales, incluidos YOLO26n y TFLite. No se modificaron LiteRT, filtros COCO,
    Kotlin de visión ni estrategia futura de fusión. No se entrenó ni afinó
    ningún modelo. No hubo commit, push ni eliminación de cambios previos.
20. **Pendiente físico.** Desplegar Worker modificado en la cuenta existente;
    verificar cuota/acceso Pelias, cobertura de destinos reales, mapa, marcadores,
    selección, seguimiento caminando, precisión/desviación/throttle, TalkBack,
    texto ampliado, errores/red/GPS, volver/detener y coexistencia con visión en
    Samsung Galaxy S24 FE SM-S721B Android 16/API 36. No se desplegó el Worker
    ni se instaló el APK en esta tarea. No está 100% validado físicamente.

## Formato y obtención de dependencias

`flutter pub get`: completado correctamente; sin upgrade. `dart format .` se
ejecutó y falló al enumerar un directorio generado de build, con
PathNotFoundException / errno 3 en Windows. No se eliminó ni limpió build para
sortearlo. `dart format lib test tool` completó 66 archivos; comprobación final
`dart format --output=none --set-exit-if-changed lib test tool`: exit 0,
66 archivos y 0 cambios. Ningún archivo Dart ajeno a navegación cambió por formato.

La advertencia de flutter_map sobre revisar política de tiles aparece en tests;
no es un fallo. Se usa HTTPS, caché HTTP de tiles, identificación de app y
atribución/licencia accesible, sin prefetch ni descarga masiva.
