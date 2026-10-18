# Google Maps Platform en NAVI-EYES

El mapa, la búsqueda de destinos y las rutas peatonales usan Google Maps
Platform. Sin clave, la app sigue funcionando: el mapa muestra un aviso y la
búsqueda y las rutas vuelven al proxy propio (`OPENROUTESERVICE_PROXY.md`).

| Función | API de Google | Código |
|---|---|---|
| Mapa | Maps SDK for Android | `lib/screens/navigation_map.dart` |
| Búsqueda | Places API (New) · Text Search | `GooglePlaceSearchService` |
| Búsqueda (respaldo) | Geocoding API | `GooglePlaceSearchService` |
| Rutas a pie | Routes API · computeRoutes (WALK) | `GoogleRoutesService` |

Los servicios están en `lib/services/navigation/google_maps_services.dart`.

## 1. Habilitar las APIs

En Google Cloud Console → APIs y servicios → Biblioteca, en el proyecto de la
clave, habilitar:

- **Maps SDK for Android** (la Maps JavaScript API sirve solo para web).
- **Places API (New)**.
- **Geocoding API**.
- **Routes API**.

Google exige que el proyecto tenga la facturación habilitada.

## 2. Configurar las claves

Las claves viven en `navi_eyes/secrets.json`, que **no se sube a Git**. Cada
API puede tener su propia clave:

```json
{
  "GOOGLE_MAPS_API_KEY": "clave del mapa",
  "GOOGLE_PLACES_API_KEY": "clave de Places",
  "GOOGLE_GEOCODING_API_KEY": "clave de Geocoding",
  "GOOGLE_ROUTES_API_KEY": "clave de Routes"
}
```

- `GOOGLE_MAPS_API_KEY`: mapa. Esa clave debe permitir **Maps SDK for
  Android** (la Maps JavaScript API sola no sirve en Android).
- `GOOGLE_PLACES_API_KEY` y `GOOGLE_GEOCODING_API_KEY`: búsqueda.
- `GOOGLE_ROUTES_API_KEY`: rutas a pie (**Routes API**).
- Si alguna clave falta, se usa la del mapa.

Para crear `secrets.json` desde la plantilla:

```powershell
cd navi_eyes
Copy-Item secrets.example.json secrets.json
```

Android lee la clave del mapa al compilar (`android/app/build.gradle.kts`);
Dart recibe todas con `--dart-define-from-file=secrets.json`.

## 3. Ejecutar y compilar

Siempre con el archivo de secretos:

```powershell
flutter run --dart-define-from-file=secrets.json
flutter build apk --release --dart-define-from-file=secrets.json
```

En VS Code, la configuración «NAVI-EYES» de `.vscode/launch.json` ya lo pasa
(F5). Si se olvida el parámetro, el mapa aparece pero la búsqueda y las rutas
dicen que falta la clave.

## 4. Restringir la clave (recomendado)

En Credenciales → la clave → Restricciones de API: permitir solo las cuatro
APIs anteriores.

Restricción por aplicación Android (opcional): paquete
`com.navieyes.navi_eyes` y la huella SHA-1 del certificado de firma. La app
envía `X-Android-Package` y `X-Android-Cert` con el valor
`GOOGLE_ANDROID_CERT_SHA1`, que hay que agregar a `secrets.json` (sin «:»). El APK release se firma
actualmente con la clave de depuración; su SHA-1 se obtiene con:

```powershell
keytool -list -v -keystore "$env:USERPROFILE\.android\debug.keystore" `
  -alias androiddebugkey -storepass android -keypass android
```

Si cada integrante compila con su propio equipo, cada uno tiene una SHA-1
distinta y debe agregarse a la restricción. Geocoding API no admite
restricciones de app Android; si se restringe la clave por app, la búsqueda
usa Places (New) y Geocoding deja de servir como respaldo.
