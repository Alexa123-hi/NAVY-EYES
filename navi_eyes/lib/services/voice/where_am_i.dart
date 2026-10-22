import '../../models/location_observation.dart';
import '../../models/navigation_route.dart';
import '../navigation/google_maps_services.dart';
import '../navigation/voice_guidance.dart';

/// Con peor precisión se avisa que la dirección puede no ser exacta.
const weakAccuracyMeters = 40.0;

/// Frase para «¿dónde estoy?»: dirección aproximada y qué tan precisa es.
Future<String> describePosition(
  LocationObservation observation,
  GoogleReverseGeocoder geocoder,
) async {
  if (!observation.available) {
    return 'La señal GPS no está disponible ahora. Intenta de nuevo en un '
        'lugar abierto.';
  }
  final accuracy = observation.accuracyMeters!;
  final precision = accuracy > weakAccuracyMeters
      ? ' La señal GPS es débil, la dirección puede no ser exacta.'
      : ' Precisión de unos ${spokenAccuracy(accuracy)}.';
  if (!geocoder.isConfigured) {
    return 'Tengo tu ubicación, pero no puedo decir la dirección porque falta '
        'la clave de Google.$precision';
  }
  try {
    final address = await geocoder.addressAt(
      GeoPoint(observation.latitude!, observation.longitude!),
    );
    return address == null
        ? 'No encontré una dirección para este punto.$precision'
        : 'Estás cerca de ${spokenAddress(address)}.$precision';
  } on Object {
    return 'Tengo tu ubicación, pero no pude obtener la dirección. Comprueba '
        'tu conexión a Internet.';
  }
}
