import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/navigation_route.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';
import 'package:navi_eyes/services/weather/weather_service.dart';

void main() {
  test('lee el clima de Open-Meteo con poca precisión de ubicación', () async {
    Uri? asked;
    final service = OpenMeteoWeatherService(
      get: (uri) async {
        asked = uri;
        return '{"current":{"temperature_2m":25.0,"apparent_temperature":29.8,'
            '"precipitation":0.0,"weather_code":3,"wind_speed_10m":1.5},'
            '"hourly":{"precipitation_probability":[59,51,44]}}';
      },
    );
    final weather = await service.current(const GeoPoint(4.14234, -73.62611));
    expect(asked?.queryParameters['latitude'], '4.14');
    expect(asked?.queryParameters['longitude'], '-73.63');
    expect(weather.raining, isFalse);
    expect(weather.rainChanceNextHours, 59);
    expect(
      weatherSpeech(weather),
      'Ahora está nublado, con 25 grados. Se siente como 30 grados. Hay 59 '
      'por ciento de probabilidad de lluvia en las próximas horas; lleva '
      'sombrilla.',
    );
  });

  test('si llueve avisa del piso resbaloso; si hay tormenta, resguardarse', () {
    const rain = WeatherNow(
      temperature: 18.4,
      feelsLike: 18,
      code: 63,
      precipitationMm: 1.2,
      windKmh: 5,
      rainChanceNextHours: 90,
    );
    expect(
      weatherSpeech(rain),
      'Ahora mismo está lloviendo en tu zona, con 18 grados. Ten cuidado, el '
      'piso puede estar mojado y resbaloso.',
    );
    const storm = WeatherNow(
      temperature: 22,
      feelsLike: 22,
      code: 95,
      precipitationMm: 4,
      windKmh: 35,
      rainChanceNextHours: 100,
    );
    expect(weatherSpeech(storm), contains('busca dónde resguardarte'));
    expect(weatherSpeech(storm), endsWith('Además hay viento fuerte.'));
  });

  test('entiende las preguntas por el clima', () {
    for (final phrase in [
      '¿Está lloviendo?',
      'qué clima hace',
      '¿va a llover hoy?',
      '¿llevo sombrilla?',
      'qué tiempo hace afuera',
      'hace frío',
    ]) {
      expect(
        parseVoiceCommand(phrase).intent,
        VoiceIntent.weather,
        reason: phrase,
      );
    }
    // «Cuánto tiempo» sigue siendo lo que falta de la ruta.
    expect(
      parseVoiceCommand('cuánto tiempo falta').intent,
      VoiceIntent.remaining,
    );
  });
}
