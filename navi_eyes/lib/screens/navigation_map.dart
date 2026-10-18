import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../config/google_maps_config.dart';
import '../models/navigation_route.dart';
import '../services/navigation/navigation_coordinator.dart';
import '../theme/app_theme.dart';

/// Mapa complementario con Google Maps. Observa el coordinador existente;
/// nunca abre streams de GPS ni solicita rutas.
class NavigationMap extends StatefulWidget {
  const NavigationMap({super.key, required this.coordinator, this.mapsEnabled});

  final NavigationCoordinator coordinator;

  /// `null` = según haya clave de Google Maps. Los tests lo fuerzan.
  final bool? mapsEnabled;

  @override
  State<NavigationMap> createState() => _NavigationMapState();
}

class _NavigationMapState extends State<NavigationMap> {
  GoogleMapController? _controller;
  NavigationRoute? _lastRoute;
  List<LatLng> _routePoints = const [];

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  List<LatLng> _visiblePoints() => [
    ..._routePoints,
    if (widget.coordinator.destination case final d?)
      LatLng(d.latitude, d.longitude),
    if (widget.coordinator.location case final l? when l.available)
      LatLng(l.latitude!, l.longitude!),
  ];

  Future<void> _fit() async {
    final controller = _controller;
    final points = _visiblePoints();
    if (controller == null || points.isEmpty) return;
    try {
      if (points.every((p) => p == points.first)) {
        await controller.animateCamera(
          CameraUpdate.newLatLngZoom(points.first, 16),
        );
        return;
      }
      await controller.animateCamera(
        CameraUpdate.newLatLngBounds(boundsFor(points), 64),
      );
    } on Object {
      /* El mapa aún no tiene tamaño o ya se cerró; se reintenta al cambiar. */
    }
  }

  Future<void> _recenter() async {
    final location = widget.coordinator.location;
    if (_controller == null || location == null || !location.available) {
      return;
    }
    await _controller!.animateCamera(
      CameraUpdate.newLatLngZoom(
        LatLng(location.latitude!, location.longitude!),
        17,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.coordinator,
    builder: (context, _) {
      final coordinator = widget.coordinator;
      final route = coordinator.route;
      final scheme = Theme.of(context).colorScheme;
      final mapsEnabled = widget.mapsEnabled ?? GoogleMapsConfig.isConfigured;
      if (!identical(route, _lastRoute)) {
        _lastRoute = route;
        _routePoints =
            route?.geometry
                .map((p) => LatLng(p.latitude, p.longitude))
                .toList(growable: false) ??
            const [];
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _fit();
        });
      }
      final location = coordinator.location;
      final destination = coordinator.destination;
      final current = location?.available == true
          ? LatLng(location!.latitude!, location.longitude!)
          : null;
      final target = destination == null
          ? null
          : LatLng(destination.latitude, destination.longitude);
      if (current == null && target == null) {
        return _placeholder(
          context,
          Icons.map_outlined,
          'Mapa complementario: activa la ubicación o selecciona un destino.',
        );
      }
      if (!mapsEnabled) {
        return _placeholder(
          context,
          Icons.map_outlined,
          'Mapa no disponible: falta configurar la clave de Google Maps. La '
          'ruta y las indicaciones siguen disponibles en texto.',
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: true,
            label:
                'Mapa complementario. ${current != null ? 'Tu ubicación está disponible.' : 'Tu ubicación no está disponible.'} ${destination != null ? 'Destino: ${destination.name}.' : ''} La ruta y los estados también se describen en texto.',
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
                border: Border.all(color: scheme.outlineVariant),
              ),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                // Durante la navegación el mapa cede espacio a la indicación.
                height: coordinator.isNavigating
                    ? (MediaQuery.sizeOf(context).height * 0.36).clamp(
                        260.0,
                        400.0,
                      )
                    : (MediaQuery.sizeOf(context).height * 0.5).clamp(
                        340.0,
                        520.0,
                      ),
                child: Stack(
                  children: [
                    ExcludeSemantics(
                      child: GoogleMap(
                        initialCameraPosition: CameraPosition(
                          target: current ?? target!,
                          zoom: 15,
                        ),
                        onMapCreated: (controller) {
                          _controller = controller;
                          _fit();
                        },
                        style: Theme.of(context).brightness == Brightness.dark
                            ? darkMapStyle
                            : null,
                        // Punto azul estándar de Google para la ubicación.
                        myLocationEnabled: current != null,
                        myLocationButtonEnabled: false,
                        zoomControlsEnabled: false,
                        mapToolbarEnabled: false,
                        compassEnabled: true,
                        polylines: routePolylines(
                          _routePoints,
                          color: NaviColors.of(context).route,
                          outline:
                              Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFF0A1A2E)
                              : Colors.white,
                        ),
                        markers: {
                          if (target != null)
                            Marker(
                              markerId: const MarkerId('destination'),
                              position: target,
                              infoWindow: InfoWindow(title: destination!.name),
                            ),
                        },
                        // El mapa vive dentro de una lista desplazable: sin
                        // esto, el scroll vertical se queda con los gestos.
                        gestureRecognizers: {
                          Factory<OneSequenceGestureRecognizer>(
                            EagerGestureRecognizer.new,
                          ),
                        },
                      ),
                    ),
                    Positioned(
                      right: 12,
                      bottom: 16,
                      child: Column(
                        children: [
                          _cameraButton(
                            label: 'Centrar en mi ubicación',
                            icon: Icons.my_location,
                            onPressed: current == null ? null : _recenter,
                          ),
                          const SizedBox(height: 8),
                          _cameraButton(
                            label: 'Mostrar ruta y ubicación',
                            icon: Icons.center_focus_strong,
                            onPressed: _fit,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (route != null && !route.hasValidGeometry)
            Semantics(
              liveRegion: true,
              child: const Text(
                'La ruta no tiene geometría válida para dibujar.',
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              'Tu ubicación: punto azul. Destino: marcador rojo. Línea azul: '
              'ruta peatonal.',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      );
    },
  );

  Widget _placeholder(BuildContext context, IconData icon, String text) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minHeight: 140),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          ExcludeSemantics(
            child: Icon(icon, size: 32, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          Text(
            text,
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _cameraButton({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
  }) => Tooltip(
    message: label,
    child: SizedBox(
      width: 52,
      height: 52,
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        label: label,
        onTap: onPressed,
        excludeSemantics: true,
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: NaviColors.of(context).mapControlBackground,
            foregroundColor: NaviColors.of(context).mapControlForeground,
            padding: EdgeInsets.zero,
            elevation: 3,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
          ),
          child: Icon(icon, size: 24),
        ),
      ),
    ),
  );
}

/// Límites que contienen todos los puntos.
@visibleForTesting
LatLngBounds boundsFor(List<LatLng> points) {
  var south = points.first.latitude, north = south;
  var west = points.first.longitude, east = west;
  for (final p in points.skip(1)) {
    if (p.latitude < south) south = p.latitude;
    if (p.latitude > north) north = p.latitude;
    if (p.longitude < west) west = p.longitude;
    if (p.longitude > east) east = p.longitude;
  }
  return LatLngBounds(
    southwest: LatLng(south, west),
    northeast: LatLng(north, east),
  );
}

/// Ruta con borde: una línea ancha de contraste debajo de la línea azul.
@visibleForTesting
Set<Polyline> routePolylines(
  List<LatLng> points, {
  required Color color,
  required Color outline,
}) {
  if (points.length < 2) return const {};
  return {
    Polyline(
      polylineId: const PolylineId('route-outline'),
      points: points,
      color: outline,
      width: 11,
      zIndex: 1,
      jointType: JointType.round,
      startCap: Cap.roundCap,
      endCap: Cap.roundCap,
    ),
    Polyline(
      polylineId: const PolylineId('route'),
      points: points,
      color: color,
      width: 6,
      zIndex: 2,
      jointType: JointType.round,
      startCap: Cap.roundCap,
      endCap: Cap.roundCap,
    ),
  };
}

/// Estilo nocturno de Google Maps para el modo oscuro de la app.
const darkMapStyle = '''
[
  {"elementType":"geometry","stylers":[{"color":"#1d2c4d"}]},
  {"elementType":"labels.text.fill","stylers":[{"color":"#8ec3b9"}]},
  {"elementType":"labels.text.stroke","stylers":[{"color":"#1a3646"}]},
  {"featureType":"administrative.country","elementType":"geometry.stroke","stylers":[{"color":"#4b6878"}]},
  {"featureType":"landscape.man_made","elementType":"geometry.stroke","stylers":[{"color":"#334e87"}]},
  {"featureType":"landscape.natural","elementType":"geometry","stylers":[{"color":"#023e58"}]},
  {"featureType":"poi","elementType":"geometry","stylers":[{"color":"#283d6a"}]},
  {"featureType":"poi","elementType":"labels.text.fill","stylers":[{"color":"#6f9ba5"}]},
  {"featureType":"poi.park","elementType":"geometry.fill","stylers":[{"color":"#023e58"}]},
  {"featureType":"road","elementType":"geometry","stylers":[{"color":"#304a7d"}]},
  {"featureType":"road","elementType":"labels.text.fill","stylers":[{"color":"#98a5be"}]},
  {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#2c6675"}]},
  {"featureType":"road.highway","elementType":"geometry.stroke","stylers":[{"color":"#255763"}]},
  {"featureType":"transit","elementType":"labels.text.fill","stylers":[{"color":"#98a5be"}]},
  {"featureType":"water","elementType":"geometry","stylers":[{"color":"#0e1626"}]},
  {"featureType":"water","elementType":"labels.text.fill","stylers":[{"color":"#4e6d70"}]}
]
''';
