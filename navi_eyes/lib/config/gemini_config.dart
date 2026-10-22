/// Gemini (Google AI Studio) para entender órdenes en lenguaje natural.
///
/// La clave llega en compilación desde `secrets.json` (`GEMINI_API_KEY`). Va
/// en un proyecto sin facturación (nivel gratuito): si alguien la extrae de la
/// APK no puede generar cobros. Sin clave, sin Internet o al agotar la cuota,
/// la app entiende las órdenes con sus reglas propias.
abstract final class GeminiConfig {
  static const _key = String.fromEnvironment('GEMINI_API_KEY');

  /// El más rápido de los disponibles en el nivel gratuito (~1,5 s).
  static const model = String.fromEnvironment(
    'GEMINI_MODEL',
    defaultValue: 'gemini-3.5-flash-lite',
  );

  static String get apiKey => _key.startsWith('PEGA_AQUI') ? '' : _key.trim();

  static bool get configured => apiKey.isNotEmpty;
}
