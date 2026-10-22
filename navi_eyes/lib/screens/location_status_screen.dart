import 'package:flutter/material.dart';

import '../services/location/location_service.dart';
import '../services/location/location_service_activator.dart';
import '../services/location/location_settings_service.dart';
import '../widgets/location_status_panel.dart';

import '../widgets/voice_screen.dart';

/// «Estado de ubicación»: comprueba y activa el acceso a ubicación sin leer
/// ni transmitir posiciones. Ajustes solo aparece como fallback.
class LocationStatusScreen extends StatefulWidget {
  const LocationStatusScreen({
    super.key,
    this.locationService,
    this.activator,
    this.locationSettings,
    this.initialState = LocationPanelState.unknown,
  });

  final LocationPanelState initialState;

  final LocationService? locationService;
  final LocationServiceActivator? activator;
  final LocationSettingsService? locationSettings;

  @override
  State<LocationStatusScreen> createState() => _LocationStatusScreenState();
}

class _LocationStatusScreenState extends State<LocationStatusScreen>
    with WidgetsBindingObserver {
  late final LocationService _service =
      widget.locationService ?? LocationService();
  late final LocationServiceActivator _activator =
      widget.activator ?? const GeolocatorLocationServiceActivator();
  late final LocationSettingsService _settings =
      widget.locationSettings ?? const GeolocatorLocationSettingsService();
  late LocationPanelState _state = widget.initialState;
  bool _returningFromSettings = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Al volver de Ajustes (fallback) se comprueba de nuevo automáticamente.
    if (state == AppLifecycleState.resumed && _returningFromSettings) {
      _returningFromSettings = false;
      _activate();
    }
  }

  Future<LocationPanelState> _attempt() async {
    try {
      return locationPanelStateFor(await _service.requestAccess());
    } on Object {
      return LocationPanelState.unavailable;
    }
  }

  Future<void> _activate() async {
    if (_state == LocationPanelState.checking) return;
    setState(() => _state = LocationPanelState.checking);
    final result = await activateLocation(
      attempt: _attempt,
      activator: _activator,
    );
    if (mounted) setState(() => _state = result);
  }

  Future<void> _onAction(LocationPanelAction action) async {
    switch (action) {
      case LocationPanelAction.activate:
        await _activate();
      case LocationPanelAction.openLocationSettings:
      case LocationPanelAction.openAppSettings:
        var opened = false;
        try {
          opened = action == LocationPanelAction.openAppSettings
              ? await _settings.openAppSettings()
              : await _settings.openLocationSettings();
        } on Object {
          /* No se muestran detalles de la plataforma. */
        }
        if (!mounted) return;
        _returningFromSettings = opened;
        if (!opened) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'No se pudieron abrir los ajustes. Ábrelos desde el teléfono '
                'y vuelve a NAVI-EYES.',
              ),
            ),
          );
        }
    }
  }

  @override
  Widget build(BuildContext context) => VoiceScreenArea(
    name: 'Estado de ubicación',
    help:
        'Aquí ves si la ubicación está activa. Para saber dónde estás, di: dónde estoy. Para salir, di volver.',
    child: _content(context),
  );

  Widget _content(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Estado de ubicación')),
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight - 36),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: LocationStatusHero(
                  state: _state,
                  onAction: _onAction,
                  onDismiss: () => Navigator.of(context).maybePop(),
                  onContinue: () => Navigator.of(context).maybePop(true),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
