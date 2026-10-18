import 'package:flutter/material.dart' hide NavigationDestination;
import 'package:geolocator/geolocator.dart';

import '../models/navigation_destination.dart';
import '../models/navigation_observation.dart';
import '../models/navigation_route.dart';
import '../models/place_search_result.dart';
import '../services/location/location_service.dart';
import '../services/location/location_service_activator.dart';
import '../services/location/location_settings_service.dart';
import '../services/navigation/navigation_coordinator.dart';
import '../services/navigation/navigation_math.dart';
import '../services/navigation/place_search_service.dart';
import '../services/navigation/voice_guidance.dart';
import '../services/fusion/fusion_trace_collector.dart';
import '../theme/app_theme.dart';
import '../widgets/location_status_panel.dart';
import '../widgets/navi_components.dart';
import 'navigation_map.dart';

class NavigationScreen extends StatefulWidget {
  const NavigationScreen({
    super.key,
    this.coordinator,
    this.searchService,
    this.mapBuilder,
    this.locationSettings,
    this.locationActivator,
    this.now,
    this.fusionTrace,
    this.autoLocate = true,
    this.speaker,
  });

  final NavigationCoordinator? coordinator;
  final PlaceSearchService? searchService;
  final LocationSettingsService? locationSettings;
  final LocationServiceActivator? locationActivator;
  final DateTime Function()? now;
  final FusionTraceCollector? fusionTrace;
  final Widget Function(NavigationCoordinator)? mapBuilder;

  /// Al abrir, intenta obtener la ubicación si ya hay permiso, para que la
  /// búsqueda priorice lugares cercanos sin tocar «Activar ubicación».
  final bool autoLocate;

  /// Voz de las indicaciones; por defecto el TTS de Android.
  final Speaker? speaker;

  @override
  State<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends State<NavigationScreen>
    with WidgetsBindingObserver {
  late final NavigationCoordinator _coordinator;
  late final bool _ownsCoordinator;
  late final VoiceGuidance _voice;
  final _nameController = TextEditingController();
  final _latitudeController = TextEditingController();
  final _longitudeController = TextEditingController();
  String? _destinationError;
  final _searchController = TextEditingController();
  late final PlaceSearchService _searchService;
  List<PlaceSearchResult> _results = const [];
  String? _searchStatus;
  bool _searchFailed = false;
  bool _searching = false;
  bool _selecting = false;
  late final Widget _map;
  late final LocationSettingsService _settings;
  late final LocationServiceActivator _activator;
  bool _checkingGps = false;
  bool _gpsContextEnabled = true;
  LocationPanelState _locationState = LocationPanelState.unknown;
  bool _returningFromSettings = false;
  bool? _lastSearchUsedContext;
  void Function()? _detachFusionTrace;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings =
        widget.locationSettings ?? const GeolocatorLocationSettingsService();
    _activator =
        widget.locationActivator ?? const GeolocatorLocationServiceActivator();
    _ownsCoordinator = widget.coordinator == null;
    _coordinator = widget.coordinator ?? NavigationCoordinator();
    _detachFusionTrace = widget.fusionTrace?.attachNavigation(_coordinator);
    _voice = VoiceGuidance(coordinator: _coordinator, speaker: widget.speaker);
    _searchService = widget.searchService ?? createDefaultPlaceSearchService();
    _map =
        widget.mapBuilder?.call(_coordinator) ??
        NavigationMap(coordinator: _coordinator);
    if (widget.autoLocate) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _autoLocate());
    }
  }

  /// Solo si el permiso ya está concedido y el GPS encendido: no muestra
  /// diálogos al entrar; si falta algo, sigue disponible «Activar ubicación».
  Future<void> _autoLocate() async {
    try {
      final permission = await Geolocator.checkPermission();
      final granted =
          permission == LocationPermission.whileInUse ||
          permission == LocationPermission.always;
      if (!granted || !await Geolocator.isLocationServiceEnabled()) return;
    } on Object {
      return;
    }
    if (mounted) await _activateLocation(allowServiceDialog: false);
  }

  @override
  void dispose() {
    _detachFusionTrace?.call();
    _voice.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _nameController.dispose();
    _latitudeController.dispose();
    _longitudeController.dispose();
    _searchController.dispose();
    if (_ownsCoordinator) _coordinator.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Al volver de Ajustes (solo fallback) se comprueba automáticamente, sin
    // volver a mostrar el diálogo de activación.
    if (state == AppLifecycleState.resumed && _returningFromSettings) {
      _returningFromSettings = false;
      _activateLocation(allowServiceDialog: false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _coordinator,
    builder: (context, _) => Scaffold(
      appBar: AppBar(
        title: const Text('Navegación'),
        actions: [
          if (!_coordinator.isNavigating)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: IconButton(
                tooltip: 'Actualizar ubicación',
                onPressed: _checkingGps ? null : _activateLocation,
                icon: const Icon(Icons.my_location_rounded),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Builder(
          builder: (context) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_coordinator.isNavigating)
                      ..._activeNavigation(context)
                    else if (_coordinator.route == null)
                      ..._planning(context)
                    else
                      ..._routeReady(context),
                    const SizedBox(height: 16),
                    _disclaimer(context),
                    const SizedBox(height: 12),
                    _technicalSection(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  // ---------------------------------------------------------------------------
  // Modos de la pantalla
  // ---------------------------------------------------------------------------

  /// Sin ruta: ubicación, búsqueda y resultados.
  List<Widget> _planning(BuildContext context) => [
    _locationCard(),
    const SizedBox(height: 16),
    _searchPanel(context),
    if (_coordinator.destination != null) ...[
      const SizedBox(height: 16),
      _destinationCard(context),
    ],
    if (_coordinator.location?.available == true ||
        _coordinator.destination != null) ...[
      const SizedBox(height: 16),
      _map,
    ],
    if (_coordinator.destination != null) ...[
      const SizedBox(height: 12),
      _startButton(),
    ],
  ];

  /// Ruta calculada: destino, resumen, mapa e inicio.
  List<Widget> _routeReady(BuildContext context) => [
    _locationCard(),
    const SizedBox(height: 12),
    _destinationCard(context),
    const SizedBox(height: 12),
    _map,
    const SizedBox(height: 12),
    _startButton(),
    const SizedBox(height: 8),
    ExpansionTile(
      minTileHeight: 52,
      maintainState: true,
      leading: const ExcludeSemantics(child: Icon(Icons.search_rounded)),
      title: const Text('Cambiar destino'),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [_searchPanel(context)],
    ),
  ];

  /// Navegación activa: indicación, distancias, mapa y detener.
  List<Widget> _activeNavigation(BuildContext context) {
    final observation = _coordinator.observation;
    final route = _coordinator.route;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final instruction =
        observation.nextManeuver ??
        route?.steps.first.instruction ??
        'Sin indicación disponible.';
    final maneuverDistance = observation.nextManeuverDistanceMeters;
    final distance =
        observation.distanceRemainingMeters ?? route?.distanceMeters;
    final duration = observation.durationRemaining ?? route?.duration;
    final direction = observation.relativeDirection;
    return [
      Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: scheme.primary,
          borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionOverline('Siguiente indicación', color: scheme.onPrimary),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Icon(
                    Icons.directions_walk_rounded,
                    size: 32,
                    color: scheme.onPrimary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    label: 'Próxima indicación: $instruction',
                    excludeSemantics: true,
                    child: Text(
                      instruction,
                      style: textTheme.headlineSmall?.copyWith(
                        color: scheme.onPrimary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              maneuverDistance == null
                  ? 'Distancia al siguiente punto: no disponible'
                  : 'En ${_formatDistance(maneuverDistance)}',
              style: textTheme.titleLarge?.copyWith(color: scheme.onPrimary),
            ),
            if (direction != RelativeDirection.unknown) ...[
              const SizedBox(height: 4),
              Text(
                'Hacia el siguiente punto: ${_directionLabel(direction)}',
                style: textTheme.bodyLarge?.copyWith(color: scheme.onPrimary),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _MetricTile(
              label: 'Distancia restante',
              value: distance == null
                  ? 'No disponible'
                  : _formatDistance(distance),
              icon: Icons.straighten_rounded,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _MetricTile(
              label: 'Tiempo estimado',
              value: _durationLabel(duration),
              icon: Icons.schedule_rounded,
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      _navigationStatus(),
      const SizedBox(height: 12),
      _map,
      const SizedBox(height: 12),
      _voiceControls(),
      const SizedBox(height: 12),
      PrimaryActionButton(
        label: 'Detener navegación',
        icon: Icons.stop_circle_outlined,
        backgroundColor: scheme.error,
        foregroundColor: scheme.onError,
        onPressed: _coordinator.stopNavigation,
      ),
    ];
  }

  /// Repetir la indicación y activar/silenciar la voz.
  Widget _voiceControls() => Row(
    children: [
      Expanded(
        child: SecondaryActionButton(
          label: 'Repetir indicación',
          icon: Icons.replay_rounded,
          onPressed: _voice.repeat,
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: SecondaryActionButton(
          label: _voice.enabled ? 'Silenciar voz' : 'Activar voz',
          icon: _voice.enabled
              ? Icons.volume_up_rounded
              : Icons.volume_off_rounded,
          onPressed: () => setState(() => _voice.setEnabled(!_voice.enabled)),
        ),
      ),
    ],
  );

  // ---------------------------------------------------------------------------
  // Ubicación
  // ---------------------------------------------------------------------------

  Widget _locationCard() => LocationStatusCard(
    state: _locationPanelState,
    detail: _locationDetail,
    onAction: _onLocationAction,
  );

  LocationPanelState get _locationPanelState {
    if (_checkingGps) return LocationPanelState.checking;
    final ready = _searchLocation != null;
    const sticky = {
      LocationPanelState.serviceActivationDeclined,
      LocationPanelState.permissionDenied,
      LocationPanelState.permissionDeniedForever,
      LocationPanelState.unavailable,
    };
    if (sticky.contains(_locationState) && !ready) return _locationState;
    switch (_coordinator.observation.state) {
      case NavigationServiceState.locationServicesDisabled:
        return LocationPanelState.serviceDisabled;
      case NavigationServiceState.permissionDenied:
        return _coordinator.locationAccessStatus ==
                LocationAccessStatus.permissionDeniedForever
            ? LocationPanelState.permissionDeniedForever
            : LocationPanelState.permissionDenied;
      default:
    }
    if (ready) return LocationPanelState.ready;
    if (_locationState == LocationPanelState.ready) {
      return LocationPanelState.expired;
    }
    if (_coordinator.observation.state ==
        NavigationServiceState.locationUnavailable) {
      return LocationPanelState.unavailable;
    }
    return LocationPanelState.unknown;
  }

  /// Solo se muestran al usuario los mensajes de precisión/antigüedad; los
  /// errores del proveedor quedan en el modo técnico.
  String? get _locationDetail {
    final message = _coordinator.observation.message;
    if (_coordinator.observation.state !=
            NavigationServiceState.locationUnavailable ||
        _coordinator.location?.available != true ||
        message == null ||
        message.contains(':')) {
      return null;
    }
    return '$message Intenta de nuevo, preferiblemente en un lugar abierto.';
  }

  PlaceSearchLocation? get _searchLocation => !_gpsContextEnabled
      ? null
      : PlaceSearchLocation.fromObservation(
          _coordinator.location,
          now: widget.now?.call() ?? DateTime.now(),
          maximumAge: searchContextMaximumAge,
          rejectOperationalStaleness: false,
          maximumAccuracyMeters: _coordinator.maximumAccuracyMeters,
        );

  Future<LocationPanelState> _attemptLocation() async {
    await _coordinator.refreshLocation();
    return switch (_coordinator.observation.state) {
      NavigationServiceState.ready => LocationPanelState.ready,
      NavigationServiceState.locationServicesDisabled =>
        LocationPanelState.serviceDisabled,
      NavigationServiceState.permissionDenied =>
        _coordinator.locationAccessStatus ==
                LocationAccessStatus.permissionDeniedForever
            ? LocationPanelState.permissionDeniedForever
            : LocationPanelState.permissionDenied,
      _ => LocationPanelState.unavailable,
    };
  }

  /// «Activar ubicación»: permiso con el diálogo oficial de Android y, si el
  /// servicio está apagado, diálogo oficial de activación. Ajustes nunca se
  /// abre desde aquí.
  Future<void> _activateLocation({bool allowServiceDialog = true}) async {
    if (_checkingGps) return;
    setState(() => _checkingGps = true);
    final result = allowServiceDialog
        ? await activateLocation(
            attempt: _attemptLocation,
            activator: _activator,
          )
        : await _attemptLocation();
    if (!mounted) return;
    setState(() {
      _checkingGps = false;
      _locationState = result;
      _gpsContextEnabled =
          _coordinator.observation.state == NavigationServiceState.ready;
    });
  }

  Future<void> _onLocationAction(LocationPanelAction action) async {
    switch (action) {
      case LocationPanelAction.activate:
        await _activateLocation();
      case LocationPanelAction.openLocationSettings:
        await _openSettings(app: false);
      case LocationPanelAction.openAppSettings:
        await _openSettings(app: true);
    }
  }

  /// Fallback cuando Android no permite resolverlo dentro de la aplicación.
  Future<void> _openSettings({required bool app}) async {
    var opened = false;
    try {
      opened = app
          ? await _settings.openAppSettings()
          : await _settings.openLocationSettings();
    } on Object {
      /* Do not reflect platform details. */
    }
    if (!mounted) return;
    _returningFromSettings = opened;
    if (!opened) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No se pudieron abrir los ajustes. Ábrelos desde el teléfono y '
            'vuelve a NAVI-EYES.',
          ),
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Búsqueda
  // ---------------------------------------------------------------------------

  Widget _searchPanel(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _searchController,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(),
          enabled: !_searching && !_selecting,
          style: textTheme.bodyLarge,
          decoration: const InputDecoration(
            labelText: '¿A dónde quieres ir?',
            hintText: 'Nombre o dirección; puedes indicar otra ciudad',
            prefixIcon: Padding(
              padding: EdgeInsets.only(left: 8, right: 2),
              child: Icon(Icons.search_rounded, size: 22),
            ),
          ),
        ),
        const SizedBox(height: 8),
        PrimaryActionButton(
          label: _searching ? 'Buscando…' : 'Buscar destino',
          icon: Icons.search_rounded,
          busy: _searching,
          onPressed: _searching || _selecting ? null : _search,
        ),
        if (_searchStatus != null && _results.isEmpty) ...[
          const SizedBox(height: 12),
          _searchFailed
              ? StateMessageCard(
                  tone: StatusTone.error,
                  title: 'No se pudo buscar',
                  message: _searchStatus!,
                )
              : _searching || _selecting
              ? StatusLine(tone: StatusTone.loading, text: _searchStatus!)
              : _searchStatus!.startsWith('No se encontraron')
              ? StateMessageCard(
                  tone: StatusTone.neutral,
                  icon: Icons.search_off_rounded,
                  title: 'Sin resultados',
                  message: _searchStatus!,
                )
              : Semantics(liveRegion: true, child: Text(_searchStatus!)),
        ],
        if (_results.isNotEmpty) ...[
          const SizedBox(height: 16),
          SectionOverline(
            _lastSearchUsedContext == true ? 'Cerca de ti' : 'Resultados',
          ),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    'Destinos encontrados',
                    style: textTheme.titleMedium,
                  ),
                ),
              ),
              Semantics(
                liveRegion: true,
                label: _searchStatus,
                excludeSemantics: true,
                child: Text(
                  '${_results.length} ${_results.length == 1 ? 'lugar' : 'lugares'}',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final result in _results) _resultTile(context, result),
        ],
      ],
    );
  }

  Widget _resultTile(BuildContext context, PlaceSearchResult result) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final location = _coordinator.location;
    final distance = location?.available == true
        ? geographicDistanceMeters(
            GeoPoint(location!.latitude!, location.longitude!),
            GeoPoint(result.latitude, result.longitude),
          )
        : null;
    final subtitle = [
      ?result.context,
      if (distance != null) _formatDistance(distance),
    ].join(' · ');
    final enabled = !_selecting && !_coordinator.isRouteRequestInProgress;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        button: true,
        excludeSemantics: true,
        label:
            'Seleccionar ${result.displayName}. '
            '${result.context ?? ''}'
            '${distance == null ? '' : '. A ${_formatDistance(distance)}'}',
        onTap: enabled ? () => _selectPlace(result) : null,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(64),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            alignment: Alignment.centerLeft,
            backgroundColor: scheme.surfaceContainerLowest,
          ),
          onPressed: enabled ? () => _selectPlace(result) : null,
          child: Row(
            children: [
              IconTile(
                icon: Icons.place_outlined,
                size: 40,
                background: scheme.primaryContainer,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      result.displayName,
                      style: textTheme.titleSmall?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: scheme.onSurface),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _search() async {
    if (_searching || _selecting) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _searchFailed = false;
      _results = const [];
      _searchStatus = 'Buscando destinos…';
    });
    try {
      final context = _searchLocation;
      setState(() => _lastSearchUsedContext = context != null);
      final results = await _searchService.search(
        _searchController.text,
        location: context,
      );
      if (!mounted) return;
      setState(() {
        _results = results;
        _searchStatus = results.isEmpty
            ? 'No se encontraron destinos. Prueba otra dirección o agrega la ciudad.'
            : '${results.length} resultados. Selecciona un destino.';
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _searchFailed = true;
        _searchStatus = error is PlaceSearchException
            ? error.message
            : 'No se pudo buscar. Comprueba Internet e intenta nuevamente.';
      });
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _selectPlace(PlaceSearchResult result) async {
    if (_selecting) return;
    setState(() {
      _selecting = true;
      _results = const [];
      _searchStatus = 'Destino seleccionado: ${result.displayName}.';
    });
    await _coordinator.stopNavigation();
    if (!mounted) return;
    _coordinator.setDestination(result.toDestination());
    await _coordinator.requestRoute();
    if (mounted) setState(() => _selecting = false);
  }

  // ---------------------------------------------------------------------------
  // Destino y ruta
  // ---------------------------------------------------------------------------

  Widget _destinationCard(BuildContext context) {
    final destination = _coordinator.destination!;
    final observation = _coordinator.observation;
    final route = _coordinator.route;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final distance =
        observation.distanceRemainingMeters ?? route?.distanceMeters;
    final duration = observation.durationRemaining ?? route?.duration;
    final firstInstruction =
        observation.nextManeuver ?? route?.steps.first.instruction;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionOverline('Destino'),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconTile(
                icon: Icons.flag_rounded,
                size: 40,
                background: scheme.primaryContainer,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  label: 'Destino seleccionado: ${destination.name}',
                  excludeSemantics: true,
                  child: Text(destination.name, style: textTheme.titleMedium),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _routeStatus(),
          if (route != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _Chip(
                  icon: Icons.straighten_rounded,
                  text: distance == null
                      ? 'Distancia no disponible'
                      : _formatDistance(distance),
                ),
                _Chip(
                  icon: Icons.schedule_rounded,
                  text: _durationLabel(duration),
                ),
              ],
            ),
          ],
          if (firstInstruction != null) ...[
            const SizedBox(height: 10),
            Semantics(
              label: 'Primera indicación: $firstInstruction',
              excludeSemantics: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.directions_walk_rounded,
                    color: scheme.onSurfaceVariant,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(firstInstruction, style: textTheme.bodyMedium),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Estado de la ruta con icono + texto; sin errores técnicos crudos.
  Widget _routeStatus() {
    final state = _coordinator.observation.state;
    if (_selecting || _coordinator.isRouteRequestInProgress) {
      return const StatusLine(
        tone: StatusTone.loading,
        text: 'Calculando ruta peatonal…',
      );
    }
    final tone = switch (state) {
      NavigationServiceState.routeReady ||
      NavigationServiceState.navigating => StatusTone.success,
      NavigationServiceState.routeUnavailable ||
      NavigationServiceState.error => StatusTone.error,
      NavigationServiceState.permissionDenied ||
      NavigationServiceState.locationServicesDisabled ||
      NavigationServiceState.locationUnavailable => StatusTone.warning,
      _ => StatusTone.neutral,
    };
    final text = switch (state) {
      NavigationServiceState.routeUnavailable =>
        _coordinator.routingProviderConfigured
            ? 'No fue posible obtener la ruta. Comprueba Internet e intenta de nuevo.'
            : 'El cálculo de rutas no está configurado en esta versión.',
      NavigationServiceState.permissionDenied ||
      NavigationServiceState.locationServicesDisabled =>
        'Activa la ubicación para calcular la ruta.',
      NavigationServiceState.locationUnavailable =>
        'Esperando una ubicación precisa para calcular la ruta.',
      _ => _stateLabel(state),
    };
    return StatusLine(tone: tone, text: text);
  }

  /// Estado durante la navegación activa (desviación, GPS impreciso…).
  Widget _navigationStatus() {
    final observation = _coordinator.observation;
    final deviation =
        observation.routeDeviationMeters != null &&
        observation.routeDeviationMeters! >
            _coordinator.deviationThresholdMeters;
    if (_coordinator.isRouteRequestInProgress) {
      return const StatusLine(
        tone: StatusTone.loading,
        text: 'Recalculando la ruta…',
      );
    }
    return switch (observation.state) {
      NavigationServiceState.navigating when deviation => const StatusLine(
        tone: StatusTone.warning,
        text: 'Posible desviación de la ruta.',
      ),
      NavigationServiceState.navigating => StatusLine(
        tone: StatusTone.success,
        text: _stateLabel(observation.state),
      ),
      NavigationServiceState.locationServicesDisabled => const StatusLine(
        tone: StatusTone.warning,
        text: 'La ubicación se desactivó. Actívala para continuar.',
      ),
      NavigationServiceState.permissionDenied => const StatusLine(
        tone: StatusTone.warning,
        text: 'Falta el permiso de ubicación para continuar.',
      ),
      NavigationServiceState.locationUnavailable => const StatusLine(
        tone: StatusTone.warning,
        text:
            'GPS impreciso o sin actualizar: las indicaciones están en pausa.',
      ),
      final state => StatusLine(
        tone: StatusTone.neutral,
        text: _stateLabel(state),
      ),
    };
  }

  Widget _startButton() => PrimaryActionButton(
    label: 'Iniciar navegación',
    icon: Icons.navigation_outlined,
    busy: _coordinator.isRouteRequestInProgress,
    onPressed:
        _selecting ||
            _coordinator.isRouteRequestInProgress ||
            _coordinator.destination == null
        ? null
        : _coordinator.startNavigation,
  );

  Widget _disclaimer(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: 'Aviso sobre el uso de navegación',
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.shield_outlined,
                color: scheme.onSurfaceVariant,
                size: 20,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Esta función es complementaria. '
                '${_coordinator.usesSimulatedRoutes ? 'La ruta simulada' : 'La ruta obtenida'} no describe '
                'condiciones peatonales ni evalúa el entorno o autoriza cruces. '
                'No sustituye el bastón blanco, el perro guía ni la orientación profesional.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Modo técnico
  // ---------------------------------------------------------------------------

  Widget _technicalSection(BuildContext context) => TechnicalSection(
    children: [
      TextField(
        controller: _nameController,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(labelText: 'Nombre del destino'),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _latitudeController,
        keyboardType: const TextInputType.numberWithOptions(
          decimal: true,
          signed: true,
        ),
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(labelText: 'Latitud'),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _longitudeController,
        keyboardType: const TextInputType.numberWithOptions(
          decimal: true,
          signed: true,
        ),
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(labelText: 'Longitud'),
      ),
      if (_destinationError != null) ...[
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Text(
            _destinationError!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ],
      const SizedBox(height: 12),
      PrimaryActionButton(
        label: 'Definir destino',
        icon: Icons.place,
        backgroundColor: Theme.of(context).colorScheme.secondary,
        foregroundColor: Theme.of(context).colorScheme.onSecondary,
        onPressed: () {
          if (!_selecting && !_coordinator.isRouteRequestInProgress) {
            _setDestination();
          }
        },
      ),
      const SizedBox(height: 12),
      PrimaryActionButton(
        label: 'Solicitar ruta',
        icon: Icons.route,
        backgroundColor: Theme.of(context).colorScheme.secondary,
        foregroundColor: Theme.of(context).colorScheme.onSecondary,
        onPressed: _coordinator.requestRoute,
      ),
      const SizedBox(height: 12),
      Text(_coordinator.routingProviderDescription),
      Text(
        'Contexto GPS para búsqueda: ${_searchLocation != null ? 'activo' : 'no disponible'}.',
      ),
      if (_lastSearchUsedContext != null)
        Text(
          'Contexto preparado en la última búsqueda: ${_lastSearchUsedContext! ? 'sí' : 'no'}.',
        ),
      Text('Estado del coordinador: ${_coordinator.observation.state.name}'),
      if (_coordinator.observation.message case final message?)
        Text('Mensaje del coordinador: $message'),
      Text(
        'Acceso a ubicación: ${_coordinator.locationAccessStatus?.name ?? 'sin comprobar'}',
      ),
      _locationDetails(),
      _technicalNavigationDetails(),
    ],
  );

  Widget _locationDetails() {
    final location = _coordinator.location;
    if (location == null || !location.available) {
      return const Text('Latitud/longitud: no disponibles');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Latitud: ${location.latitude}'),
        Text('Longitud: ${location.longitude}'),
        Text('Precisión: ${location.accuracyMeters!.toStringAsFixed(1)} m'),
        Text(
          'Velocidad: ${location.speedMetersPerSecond?.toStringAsFixed(1) ?? 'no disponible'} m/s',
        ),
        Text(
          'Rumbo reportado: ${location.headingDegrees?.toStringAsFixed(0) ?? 'no disponible'}°',
        ),
        Text('Hora de medición: ${location.timestamp.toLocal()}'),
        Text('Ubicación antigua: ${location.isStale ? 'sí' : 'no'}'),
      ],
    );
  }

  Widget _technicalNavigationDetails() {
    final observation = _coordinator.observation;
    final distance = observation.distanceRemainingMeters;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Distancia restante: '
          '${distance == null ? 'no disponible' : '${distance.toStringAsFixed(0)} m'}',
        ),
        Text(
          'Duración estimada restante: '
          '${_durationLabel(observation.durationRemaining)}',
        ),
        Text(
          'Distancia al siguiente punto: '
          '${observation.nextManeuverDistanceMeters?.toStringAsFixed(0) ?? 'no disponible'} m',
        ),
        Text(
          'Dirección relativa al rumbo reportado: '
          '${_directionLabel(observation.relativeDirection)}',
        ),
        Text(
          'Desviación estimada: '
          '${observation.routeDeviationMeters?.toStringAsFixed(1) ?? 'no disponible'} m',
        ),
        Text('Actualización: ${observation.timestamp.toLocal()}'),
      ],
    );
  }

  void _setDestination() {
    final latitude = double.tryParse(_latitudeController.text.trim());
    final longitude = double.tryParse(_longitudeController.text.trim());
    try {
      if (latitude == null || longitude == null) {
        throw const FormatException('Escribe coordenadas numéricas válidas.');
      }
      _coordinator.setDestination(
        NavigationDestination(
          name: _nameController.text,
          latitude: latitude,
          longitude: longitude,
        ),
      );
      setState(() => _destinationError = null);
      FocusScope.of(context).unfocus();
    } on Object catch (error) {
      setState(() => _destinationError = 'Destino inválido: $error');
    }
  }

  // ---------------------------------------------------------------------------
  // Formato
  // ---------------------------------------------------------------------------

  String _stateLabel(NavigationServiceState state) => switch (state) {
    NavigationServiceState.idle => 'Inactivo',
    NavigationServiceState.locating => 'Consultando GPS',
    NavigationServiceState.ready => 'GPS disponible',
    NavigationServiceState.routing => 'Solicitando ruta',
    NavigationServiceState.routeReady => 'Ruta disponible',
    NavigationServiceState.navigating => 'Navegación iniciada',
    NavigationServiceState.stopped => 'Navegación detenida',
    NavigationServiceState.permissionDenied => 'Permiso denegado',
    NavigationServiceState.locationServicesDisabled => 'GPS desactivado',
    NavigationServiceState.locationUnavailable => 'Ubicación no disponible',
    NavigationServiceState.routeUnavailable => 'Ruta no disponible',
    NavigationServiceState.error => 'Error',
  };

  String _formatDistance(double meters) => meters >= 1000
      ? '${(meters / 1000).toStringAsFixed(1)} km'
      : '${meters.round()} m';

  String _durationLabel(Duration? duration) {
    if (duration == null) return 'no disponible';
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds.remainder(60);
    return minutes > 0 ? '$minutes min $seconds s' : '$seconds s';
  }

  String _directionLabel(RelativeDirection direction) => switch (direction) {
    RelativeDirection.unknown => 'no disponible',
    RelativeDirection.straight => 'continúa recto',
    RelativeDirection.slightLeft => 'ligeramente a la izquierda',
    RelativeDirection.left => 'a la izquierda',
    RelativeDirection.slightRight => 'ligeramente a la derecha',
    RelativeDirection.right => 'a la derecha',
    RelativeDirection.behind => 'hacia atrás',
  };
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Semantics(
      label: '$label: $value',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              value,
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: Icon(icon, size: 18, color: scheme.onSecondaryContainer),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
