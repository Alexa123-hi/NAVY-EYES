import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/navigation_route.dart';
import '../services/navigation/navigation_coordinator.dart';
import '../theme/app_theme.dart';

/// Observes the existing coordinator; never opens GPS streams or requests routes.
class NavigationMap extends StatefulWidget {
  const NavigationMap({
    super.key,
    required this.coordinator,
    this.tileProvider,
  });
  final NavigationCoordinator coordinator;
  final TileProvider? tileProvider;

  @override
  State<NavigationMap> createState() => _NavigationMapState();
}

class _NavigationMapState extends State<NavigationMap> {
  final _mapController = MapController();
  NavigationRoute? _lastRoute;
  Color? _lastRouteColor;
  List<LatLng> _routePoints = const [];
  Widget _routeLayer = const SizedBox.shrink();
  bool _ready = false;
  bool _tilesFailed = false;
  bool _tileFailurePending = false;
  bool _attributionFailed = false;
  late final TileLayer _tiles;

  @override
  void initState() {
    super.initState();
    _tiles = TileLayer(
      urlTemplate: const String.fromEnvironment(
        'NAVI_EYES_TILE_URL',
        defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      ),
      userAgentPackageName: 'com.navieyes.navi_eyes',
      tileProvider: widget.tileProvider,
      maxZoom: 19,
      panBuffer: 0,
      errorTileCallback: (_, _, _) {
        if (_tilesFailed || _tileFailurePending || !mounted) return;
        _tileFailurePending = true;
        // One accessible error, independent of routing state, no retry loop.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_tilesFailed) setState(() => _tilesFailed = true);
        });
        WidgetsBinding.instance.scheduleFrame();
      },
    );
  }

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  void _fit() {
    if (!_ready) return;
    final points = <LatLng>[
      ..._routePoints,
      if (widget.coordinator.destination case final d?)
        LatLng(d.latitude, d.longitude),
      if (widget.coordinator.location case final l? when l.available)
        LatLng(l.latitude!, l.longitude!),
    ];
    if (points.isEmpty) return;
    if (points.every((p) => p == points.first)) {
      _mapController.move(points.first, 16);
    } else {
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(points),
          padding: const EdgeInsets.fromLTRB(40, 40, 88, 110),
          maxZoom: 17,
        ),
      );
    }
  }

  void _recenter() {
    final location = widget.coordinator.location;
    if (!_ready || location == null || !location.available) return;
    _mapController.move(LatLng(location.latitude!, location.longitude!), 16);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.coordinator,
    builder: (context, _) {
      final coordinator = widget.coordinator;
      final route = coordinator.route;
      final navi = NaviColors.of(context);
      final scheme = Theme.of(context).colorScheme;
      final dark = Theme.of(context).brightness == Brightness.dark;
      final routeChanged = !identical(route, _lastRoute);
      if (routeChanged || _lastRouteColor != navi.route) {
        _lastRoute = route;
        _lastRouteColor = navi.route;
        _routePoints =
            route?.geometry
                .map((p) => LatLng(p.latitude, p.longitude))
                .toList(growable: false) ??
            const [];
        _routeLayer = _routePoints.length < 2
            ? const SizedBox.shrink()
            : PolylineLayer(
                simplificationTolerance: 0,
                polylines: [
                  Polyline(
                    points: _routePoints,
                    strokeWidth: 6,
                    strokeCap: StrokeCap.round,
                    strokeJoin: StrokeJoin.round,
                    color: navi.route,
                    borderStrokeWidth: 2.5,
                    borderColor: dark ? const Color(0xFF0A1A2E) : Colors.white,
                  ),
                ],
              );
        if (routeChanged) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _fit();
          });
        }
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
                child: Icon(
                  Icons.map_outlined,
                  size: 32,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Mapa complementario: activa la ubicación o selecciona un destino.',
                textAlign: TextAlign.center,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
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
                      child: FlutterMap(
                        mapController: _mapController,
                        options: MapOptions(
                          initialCenter: current ?? target!,
                          initialZoom: 15,
                          minZoom: 3,
                          maxZoom: 19,
                          onMapReady: () {
                            _ready = true;
                            _fit();
                          },
                        ),
                        children: [
                          // Modo oscuro: solo se filtra la imagen de los tiles.
                          if (dark)
                            ColorFiltered(
                              colorFilter: _darkTiles,
                              child: _tiles,
                            )
                          else
                            _tiles,
                          _routeLayer,
                          MarkerLayer(
                            markers: [
                              if (current != null)
                                Marker(
                                  point: current,
                                  width: 48,
                                  height: 48,
                                  child: Semantics(
                                    label:
                                        'Tu ubicación${location!.isStale ? ', antigua' : ''}',
                                    child: Center(
                                      child: Container(
                                        width: 28,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          color: navi.route,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: Colors.white,
                                            width: 4,
                                          ),
                                          boxShadow: const [
                                            BoxShadow(
                                              color: Color(0x40000000),
                                              blurRadius: 8,
                                              offset: Offset(0, 2),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              if (target != null)
                                Marker(
                                  point: target,
                                  width: 48,
                                  height: 48,
                                  child: Semantics(
                                    label: 'Destino: ${destination!.name}',
                                    child: Center(
                                      child: Container(
                                        width: 36,
                                        height: 36,
                                        decoration: BoxDecoration(
                                          color: navi.mapControlBackground,
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                          boxShadow: const [
                                            BoxShadow(
                                              color: Color(0x40000000),
                                              blurRadius: 6,
                                            ),
                                          ],
                                        ),
                                        child: Icon(
                                          Icons.flag_rounded,
                                          size: 26,
                                          color: navi.mapControlForeground,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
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
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: TextButton(
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurfaceVariant,
                alignment: Alignment.centerLeft,
                textStyle: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500),
              ),
              onPressed: () async {
                var opened = false;
                try {
                  opened = await launchUrl(
                    Uri.parse('https://www.openstreetmap.org/copyright'),
                  );
                } on Object {
                  /* Retain the visible copyright URL if browser launch fails. */
                }
                if (mounted) setState(() => _attributionFailed = !opened);
              },
              child: const Text(
                '© OpenStreetMap contributors · ODbL\nopenstreetmap.org/copyright',
              ),
            ),
          ),
          if (_attributionFailed)
            const Text(
              'No se pudo abrir la licencia: openstreetmap.org/copyright',
            ),
          if (_tilesFailed)
            Semantics(
              liveRegion: true,
              child: const Text(
                'No se pudo cargar parte del mapa. La ruta y las indicaciones de texto siguen disponibles si ya se obtuvieron.',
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
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'Tu ubicación: punto circular. Destino: bandera. Línea azul: ruta peatonal.',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      );
    },
  );
  static const _darkTiles = ColorFilter.matrix(<double>[
    // Inversión + rotación de tono 180°, como darkModeTileBuilder de flutter_map.
    0.574, -1.43, -0.144, 0, 255, //
    -0.426, -0.43, -0.144, 0, 255, //
    -0.426, -1.43, 0.856, 0, 255, //
    0, 0, 0, 1, 0, //
  ]);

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
