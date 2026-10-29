import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../../models/navigation_route.dart';

/// El tiempo que hace ahora donde está la persona.
class WeatherNow {
  const WeatherNow({
    required this.temperature,
    required this.feelsLike,
    required this.code,
    required this.precipitationMm,
    required this.windKmh,
    required this.rainChanceNextHours,
  });

  final double temperature;
  final double feelsLike;

  /// Código WMO (0 despejado, 61 lluvia, 95 tormenta…).
  final int code;
  final double precipitationMm;
  final double windKmh;

  /// Probabilidad máxima de lluvia (0–100) en las próximas horas.
  final int rainChanceNextHours;

  bool get thunderstorm => code >= 95;
  bool get raining =>
      precipitationMm > 0 ||
      (code >= 51 && code <= 67) ||
      (code >= 80 && code <= 82) ||
      thunderstorm;
}

/// GET mínimo; inyectable en tests.
typedef WeatherGet = Future<String> Function(Uri uri);

Future<String> _httpGet(Uri uri) async {
  const timeout = Duration(seconds: 10);
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final request = await client.getUrl(uri).timeout(timeout);
    final response = await request.close().timeout(timeout);
    final body = await response.transform(utf8.decoder).join().timeout(timeout);
    if (response.statusCode != 200) {
      throw HttpException('Open-Meteo respondió ${response.statusCode}');
    }
    return body;
  } finally {
    client.close(force: true);
  }
}

/// Clima de Open-Meteo: gratuito y sin clave (uso no comercial). Solo se
/// envía la ubicación aproximada, nunca datos de la persona.
class OpenMeteoWeatherService {
  OpenMeteoWeatherService({WeatherGet? get}) : _get = get ?? _httpGet;

  final WeatherGet _get;

  Future<WeatherNow> current(GeoPoint point) async {
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
      // Dos decimales (~1 km): suficiente para el clima.
      'latitude': point.latitude.toStringAsFixed(2),
      'longitude': point.longitude.toStringAsFixed(2),
      'current':
          'temperature_2m,apparent_temperature,precipitation,weather_code,'
          'wind_speed_10m',
      'hourly': 'precipitation_probability',
      'forecast_hours': '3',
      'timezone': 'auto',
    });
    final root = jsonDecode(await _get(uri)) as Map<String, dynamic>;
    final now = root['current'] as Map<String, dynamic>;
    final chances =
        ((root['hourly'] as Map<String, dynamic>?)?['precipitation_probability']
                as List<dynamic>?)
            ?.whereType<num>()
            .map((n) => n.toInt())
            .toList() ??
        const <int>[];
    double number(String key) => (now[key] as num?)?.toDouble() ?? 0;
    return WeatherNow(
      temperature: number('temperature_2m'),
      feelsLike: number('apparent_temperature'),
      code: (now['weather_code'] as num?)?.toInt() ?? 0,
      precipitationMm: number('precipitation'),
      windKmh: number('wind_speed_10m'),
      rainChanceNextHours: chances.isEmpty ? 0 : chances.reduce(math.max),
    );
  }
}

/// Descripción del código WMO como se diría («está lloviendo fuerte»).
String weatherDescription(int code) => switch (code) {
  0 => 'despejado',
  1 => 'mayormente despejado',
  2 => 'parcialmente nublado',
  3 => 'nublado',
  45 || 48 => 'con niebla',
  51 || 53 || 55 => 'lloviznando',
  56 || 57 => 'cayendo llovizna helada',
  61 => 'lloviendo suave',
  63 => 'lloviendo',
  65 => 'lloviendo fuerte',
  66 || 67 => 'cayendo lluvia helada',
  >= 71 && <= 77 => 'nevando',
  80 => 'cayendo chubascos ligeros',
  81 => 'cayendo chubascos',
  82 => 'cayendo aguaceros fuertes',
  85 || 86 => 'nevando',
  95 => 'con tormenta eléctrica',
  96 || 99 => 'con tormenta y granizo',
  _ => 'variable',
};

/// Lo que dice Ethan sobre el clima: cómo está, si va a llover y, si llueve,
/// el aviso que importa al caminar (piso resbaloso).
String weatherSpeech(WeatherNow weather) {
  final temperature = weather.temperature.round();
  final parts = <String>[
    weather.raining
        ? 'Ahora mismo está ${weatherDescription(weather.code)} en tu zona, '
              'con $temperature grados.'
        : 'Ahora está ${weatherDescription(weather.code)}, con $temperature '
              'grados.',
  ];
  final feels = weather.feelsLike.round();
  if ((feels - temperature).abs() >= 3) {
    parts.add('Se siente como $feels grados.');
  }
  if (weather.thunderstorm) {
    parts.add('Hay tormenta eléctrica: mejor busca dónde resguardarte.');
  } else if (weather.raining) {
    parts.add('Ten cuidado, el piso puede estar mojado y resbaloso.');
  } else if (weather.rainChanceNextHours >= 50) {
    parts.add(
      'Hay ${weather.rainChanceNextHours} por ciento de probabilidad de '
      'lluvia en las próximas horas; lleva sombrilla.',
    );
  } else if (weather.rainChanceNextHours >= 25) {
    parts.add(
      'Podría llover más tarde: ${weather.rainChanceNextHours} por ciento de '
      'probabilidad.',
    );
  } else {
    parts.add('No se espera lluvia en las próximas horas.');
  }
  if (weather.windKmh >= 30) parts.add('Además hay viento fuerte.');
  return parts.join(' ');
}
