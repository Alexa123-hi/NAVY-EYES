/// Voz del asistente con Google Cloud Text-to-Speech.
///
/// La clave llega en compilación desde `secrets.json`, como las de Maps:
/// `flutter run --dart-define-from-file=secrets.json`. Solo se usa
/// `GOOGLE_TTS_API_KEY`: la clave del mapa no tiene permitida la API de
/// Text-to-Speech. Sin clave o sin Internet, la app habla con la voz del
/// teléfono.
abstract final class VoiceConfig {
  static const _key = String.fromEnvironment('GOOGLE_TTS_API_KEY');

  /// Voz de Ethan: masculina latinoamericana, Chirp HD (natural y con buena
  /// pronunciación). Se puede cambiar sin tocar código con `GOOGLE_TTS_VOICE`
  /// en `secrets.json`, p. ej. `es-US-Chirp3-HD-Charon` o `es-US-Chirp-HD-F`
  /// (femenina).
  static const voiceName = String.fromEnvironment(
    'GOOGLE_TTS_VOICE',
    defaultValue: 'es-US-Chirp-HD-D',
  );

  /// Las voces Chirp ya tienen un ritmo natural; más lento suena forzado.
  static const speakingRate = 1.0;

  static String get apiKey => _key.startsWith('PEGA_AQUI') ? '' : _key.trim();

  static bool get cloudConfigured => apiKey.isNotEmpty;

  /// Código de idioma que Google espera para [voiceName] («es-US»).
  static String get languageCode {
    final parts = voiceName.split('-');
    return parts.length >= 2 ? '${parts[0]}-${parts[1]}' : 'es-US';
  }
}
