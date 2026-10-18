/// Configuración de Google Maps Platform.
///
/// Las claves llegan en compilación desde `secrets.json` (ignorado por Git):
/// `flutter run --dart-define-from-file=secrets.json`. Android lee la clave
/// del mapa para el SDK nativo (ver `android/app/build.gradle.kts`).
///
/// Cada API puede tener su propia clave. Si una falta, se usa la del mapa.
abstract final class GoogleMapsConfig {
  static const _maps = String.fromEnvironment('GOOGLE_MAPS_API_KEY');
  static const _places = String.fromEnvironment('GOOGLE_PLACES_API_KEY');
  static const _geocoding = String.fromEnvironment('GOOGLE_GEOCODING_API_KEY');
  static const _routes = String.fromEnvironment('GOOGLE_ROUTES_API_KEY');

  /// Opcional: solo si alguna clave está restringida a apps Android. Google
  /// exige entonces el paquete y la huella SHA-1 del certificado de firma.
  static const androidCertSha1 = String.fromEnvironment(
    'GOOGLE_ANDROID_CERT_SHA1',
  );

  static const androidPackage = 'com.navieyes.navi_eyes';

  /// Los valores de la plantilla («PEGA_AQUI…») cuentan como vacíos.
  static String _clean(String value) =>
      value.startsWith('PEGA_AQUI') ? '' : value.trim();

  static String get mapsApiKey => _clean(_maps);
  static String get placesApiKey => _orMaps(_places);
  static String get geocodingApiKey => _orMaps(_geocoding);
  static String get routesApiKey => _orMaps(_routes);

  static String _orMaps(String value) {
    final key = _clean(value);
    return key.isEmpty ? mapsApiKey : key;
  }

  /// Hay clave para mostrar el mapa.
  static bool get isConfigured => mapsApiKey.isNotEmpty;

  /// Hay clave para Places o Geocoding.
  static bool get searchConfigured =>
      placesApiKey.isNotEmpty || geocodingApiKey.isNotEmpty;

  /// Hay clave para Routes API.
  static bool get routesConfigured => routesApiKey.isNotEmpty;

  /// Cabeceras comunes de las APIs web de Google (Places, Routes).
  static Map<String, String> headers(String apiKey) => {
    'X-Goog-Api-Key': apiKey,
    if (androidCertSha1.isNotEmpty) ...{
      'X-Android-Package': androidPackage,
      'X-Android-Cert': androidCertSha1.replaceAll(':', '').toUpperCase(),
    },
  };
}
