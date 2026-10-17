class NavigationDestination {
  NavigationDestination({
    required String name,
    required this.latitude,
    required this.longitude,
  }) : name = name.trim() {
    if (this.name.isEmpty) {
      throw ArgumentError.value(name, 'name', 'El destino requiere nombre.');
    }
    if (!latitude.isFinite || latitude < -90 || latitude > 90) {
      throw ArgumentError.value(latitude, 'latitude');
    }
    if (!longitude.isFinite || longitude < -180 || longitude > 180) {
      throw ArgumentError.value(longitude, 'longitude');
    }
  }

  final String name;
  final double latitude;
  final double longitude;
}
