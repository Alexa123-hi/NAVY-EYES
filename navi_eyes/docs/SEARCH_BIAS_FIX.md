# Corrección acotada: contexto GPS perdido al escribir el destino

14 de octubre de 2026. Diagnóstico local reproducido; no se declara reparación
física ni ranking HeiGIT real validado. No deploy, commit ni push.

1. **Causa encontrada.** Pérdida determinista del contexto al tardar más de
   15 s entre comprobar GPS y buscar. Es causa comprobada en código/tests y
   probable explicación del caso físico; no se afirma que sea la única causa
   posible de ranking remoto o de diferencias de versión desplegada.
2. **Archivo/línea lógica.** NavigationScreen._searchLocation, ahora alrededor
   de lib/screens/navigation_screen.dart:353, pasaba defaultLocationMaximumAge
   (15 s) a PlaceSearchLocation.fromObservation. En
   lib/models/place_search_location.dart, ageAt(now)>maximumAge devolvía null.
   _search enviaba ese null al servicio. El transporte omitía location.
3. **Límite 15 s.** Sí era responsable de este fallo reproducido. La muestra
   seguía en coordinator.location, pero quedaba excluida solo para el request.
   No se cambió el límite operativo de LocationService/NavigationCoordinator.
4. **Tras Comprobar GPS.** LocationService ya comprobaba servicio/permisos y
   devolvía una muestra al coordinador. No se iniciaba seguimiento persistente.
   Al escribir durante 20–30 s, su timestamp no se actualizaba; la búsqueda
   descartaba el contexto por edad aunque la precisión fuera aceptable.
5. **JSON anterior, a los 30 s.** `{"text":"centro comercial"}`. Durante los
   primeros 15 s sí podía llevar location. No se renombra text a query.
6. **JSON posterior, a los 30 s.** Por ejemplo, con un punto público sintético
   de prueba, no GPS privado:
   `{"text":"centro comercial","location":{"latitude":4.15,"longitude":-73.63}}`.
   Sin GPS válido o después de cinco minutos, se omite location.
7. **Obtención/vigencia ahora.** Se reutiliza la muestra en memoria, sin nueva
   adquisición. searchContextMaximumAge=5 min, precisión máxima existente 40 m.
   No se hereda la marca stale operativa de 15 s: la búsqueda usa su propia edad.
   Ese sesgo aproximado no autoriza instrucciones ni altera navegación. Más de
   cinco minutos: búsqueda textual + contexto técnico no disponible; se puede
   volver a pulsar Comprobar GPS. Un fallo explícito de GPS/permiso continúa
   deshabilitando el contexto. Se eligió reutilización acotada para evitar
   alterar el estado del coordinador o demorar cada búsqueda con otra lectura.
8. **Sin segundo stream.** Cero streams nuevos, listeners nuevos o timers.
   Tests comprueban una lectura al pulsar GPS y cero streams al buscar/repetir.
9. **Petición Pelias.** Worker intacto: text completo, size=5 y, solo si hay
   location válida, focus.point.lat y focus.point.lon. La clave sigue en
   Authorization server-side. No boundary, radio, ciudad añadida ni reverse geocoding.
10. **Soporte HeiGIT.** Evidencia documental específica: SDK oficial de HeiGIT/ORS
    geocode.py construye esos dos parámetros; el anuncio oficial de migración
    cambia /geocode a /pelias/v1 y mantiene el resto del contrato. Esto respalda
    conservarlos. **No se pudo confirmar empíricamente su aplicación/ranking
    actual**: el Worker público devolvió 403 en las tres pruebas. No se consultó
    directamente el endpoint autenticado con una clave extraída de Cloudflare.
    No se confunde documentación, tests ni una versión pública desconocida con
    validación del cambio local.
11. **«centro comercial».** Con muestra comprobada de hasta cinco minutos y
    precisión aceptable, el request conserva bias al GPS; Pelias decide ranking.
12. **«centro comercial Bogotá».** Texto completo intacto con foco opcional;
    destinos lejanos siguen permitidos. Sin tablas de ciudades ni filtro absoluto.
13. **Prueba controlada real.** Tres POST contra /v1/places:search: genérica sin
    foco, genérica con punto público aproximado de Villavicencio y Bogotá con
    el mismo foco. Todos HTTP 403, sin resultados; no hay nombres/orden para
    comparar y no se inventan. No permite localizar el rechazo entre red,
    Cloudflare y versión pública. Script reutilizable imprime solo estado,
    nombres/contextos/orden, nunca coordenadas, Authorization ni claves.
    [Evidencia](../tool/search_bias_fix/live_probe_results.json).
14. **Archivos modificados.** lib/models/place_search_location.dart (constante
    y separación de stale), lib/screens/navigation_screen.dart (TTL propio,
    reloj inyectable para pruebas e indicadores técnicos),
    test/navigation_gps_context_test.dart y docs/NAVIGATION_CONTEXT_UI.md.
    Creados: este informe y tool/search_bias_fix/live_search_probe.py,
    verify.py y evidencias de validación. Worker y servicio de búsqueda intactos.
15. **Tests nuevos.** Doce: diez casos de UI (0/20/30/300/301 s × consulta
    genérica/ciudad explícita), separación stale/precisión y servicio real con
    transporte simulado que verifica el JSON a los 30 s. Conservados GPS apagado,
    permisos, ausencia de GPS, errores/red/timeouts y Worker con/sin foco.
16. **flutter analyze.** Exit 0, No issues found!, 5.9 s.
    [Salida](../tool/search_bias_fix/flutter_analyze.txt).
17. **flutter test.** Exit 0, 218 aprobados, 0 fallidos, All tests passed!,
    aproximadamente 11 s. [Salida completa](../tool/search_bias_fix/flutter_test.txt).
18. **npm test.** Exit 0, 81 aprobados, 0 fallidos, 0 cancelados/omitidos/todo.
    Incluye pruebas ORS y parámetros oficiales con/sin foco.
    [Salida completa](../tool/search_bias_fix/worker_test.txt).
19. **APK.** Build debug con endpoint público solicitado, exit 0, 34.5 s.
    build/app/outputs/flutter-apk/app-debug.apk.
    [Resultado](../tool/search_bias_fix/build_result.txt).
20. **Componentes preservados.** Comprobación SHA256 de 31 archivos base:
    NavigationCoordinator completo, RoutingService, LocationService, NavigationMap,
    NavigationRoute/Destination, Worker, visión/modelos/configuración/Kotlin.
    Cero cambios. Sin alteraciones de iniciar/detener, progreso, geometría,
    desviación, recálculo o throttling. [Evidencia](../tool/search_bias_fix/verification.json).
21. **Secret.** No se accedió al valor real ORS_API_KEY ni se introdujo uno.
    Escaneo de identificador sin coincidencias en Flutter/Android/assets o APK
    descomprimido. No logs de coordenadas ni Authorization. Instrumentación solo
    técnica, con booleanos, sin asumir recepción/aplicación remota.
22. **Operaciones.** Sin deploy, commit, push, clean, reset, create o upgrade.
    No se borraron cambios previos. Este arreglo no modifica Worker, por lo que
    no requiere un deploy nuevo si el público ya admite location. Si todavía
    corre una versión anterior, el usuario debe desplegar manualmente la versión
    contextual previamente revisada; la prueba física debe identificar esa versión.
23. **Siguiente prueba física exacta:**
    - Instalar este APK en SM-S721B y verificar qué versión de Worker está pública.
    - Con ubicación Android activa y permiso, abrir navegación y pulsar Comprobar GPS.
      Esperar «Ubicación disponible.».
    - Esperar **30 segundos**, escribir «centro comercial» y pulsar Buscar destino.
    - En Modo técnico / desarrollo revisar «Contexto GPS para búsqueda: activo» y
      «Contexto preparado en la última búsqueda: sí». Son datos del cliente;
      no significan que Pelias haya aplicado el foco.
    - Anotar únicamente nombres, localidad y orden. Comparar con búsqueda sin GPS
      y verificar prioridad alrededor de la posición actual, sin publicar coordenadas.
    - Repetir «centro comercial Bogotá»: comprobar que aparecen coincidencias de
      Bogotá y no se impide buscar otra ciudad.
    - Pasados más de cinco minutos sin nueva muestra, comprobar contexto no
      disponible/búsqueda textual y volver a comprobar GPS para recuperarlo.
    - Mantener pruebas de GPS apagado/Ajustes y navegación ya funcional.
    Si el contexto cliente está activo pero el ranking sigue sin prioridad local,
    el siguiente diagnóstico debe comprobar versión/recepción Worker y proveedor,
    sin declarar resuelto el problema solo por estos tests.

Fuentes oficiales consultadas:

- [SDK HeiGIT/ORS, Pelias y focus](https://github.com/GIScience/openrouteservice-py/blob/master/openrouteservice/geocode.py)
- [Migración del endpoint HeiGIT](https://ask.openrouteservice.org/t/deprecating-api-openrouteservice-org-in-favour-of-api-heigit-org/7912)

flutter pub get y dart format lib test tool correctos. Verificación final:
69 archivos, 0 cambios pendientes de formato. Esta entrega no cierra el fallo
físico: falta confirmar en S24 FE la secuencia GPS → 30 s → búsqueda genérica →
resultados próximos.
