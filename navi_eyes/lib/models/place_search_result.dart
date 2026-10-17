import 'navigation_destination.dart';

/// Minimal, ephemeral place information. No search/location history.
class PlaceSearchResult {
  PlaceSearchResult({
    required this.displayName,
    required this.latitude,
    required this.longitude,
    this.context,
    required this.provider,
  }) {
    toDestination(); // Reuse the destination coordinate/name contract.
    if (provider.trim().isEmpty) {
      throw const FormatException('Proveedor vacío.');
    }
  }

  final String displayName;
  final double latitude;
  final double longitude;
  final String? context;
  final String provider;

  factory PlaceSearchResult.fromJson(Map<String, dynamic> json) =>
      PlaceSearchResult(
        displayName: json['displayName'] as String,
        latitude: (json['latitude'] as num).toDouble(),
        longitude: (json['longitude'] as num).toDouble(),
        context: json['context'] as String?,
        provider: json['provider'] as String,
      );

  NavigationDestination toDestination() => NavigationDestination(
    name: displayName,
    latitude: latitude,
    longitude: longitude,
  );
}
