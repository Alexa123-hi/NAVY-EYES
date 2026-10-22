import 'google_maps_config.dart';

/// Voz del asistente con Google Cloud Text-to-Speech.
///
/// La clave llega en compilación desde `secrets.json`, como las de Maps:
/// `flutter run --dart-define-from-file=secrets.json`. Si falta, se usa la del
/// mapa (la API «Cloud Text-to-Speech» debe estar habilitada para esa clave).
/// Sin clave o sin Internet, la app habla con la voz del teléfono.
abstract final class VoiceConfig {
  static const _key = String.fromEnvironment('GOOGLE_TTS_API_KEY');

  /// Voz de Mark: masculina latinoamericana, Chirp HD (natural y con buena
  /// pronunciación). Se puede cambiar sin tocar código con `GOOGLE_TTS_VOICE`
  /// en `secrets.json`, p. ej. `es-US-Chirp3-HD-Charon` o `es-US-Chirp-HD-F`
  /// (femenina).
  static const voiceName = String.fromEnvironment(
    'GOOGLE_TTS_VOICE',
    defaultValue: 'es-US-Chirp-HD-D',
  );

  /// Las voces Chirp ya tienen un ritmo natural; más lento suena forzado.
  static const speakingRate = 1.0;

  static String get apiKey {
    final key = _key.startsWith('PEGA_AQUI') ? '' : _key.trim();
    return key.isEmpty ? GoogleMapsConfig.mapsApiKey : key;
  }

  static bool get cloudConfigured => apiKey.isNotEmpty;

  /// Código de idioma que Google espera para [voiceName] («es-US»).
  static String get languageCode {
    final parts = voiceName.split('-');
    return parts.length >= 2 ? '${parts[0]}-${parts[1]}' : 'es-US';
  }
}
