import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../config/google_maps_config.dart';
import '../config/detection_config.dart';
import '../config/voice_config.dart';
import '../models/place_search_location.dart';
import '../services/analysis/analysis_coordinator.dart';
import '../services/location/location_service.dart';
import '../services/navigation/navigation_coordinator.dart';
import '../services/traffic_light/traffic_light_field_recorder.dart';
import '../services/voice/voice_assistant.dart';
import '../theme/app_theme.dart';
import '../widgets/navi_components.dart';
import 'research_screen.dart';

import '../widgets/voice_screen.dart';

/// Resumen de configuración para desarrollo y evidencia académica.
/// Solo lee constantes existentes; no modifica modelos ni servicios.
/// Las métricas en vivo están en la sección «Modo técnico / desarrollo» de
/// Explorar entorno y de Navegación.
class TechnicalInfoScreen extends StatelessWidget {
  const TechnicalInfoScreen({super.key});

  static const _routesProxy = String.fromEnvironment('NAVI_EYES_ROUTES_PROXY');
  static const _searchProxy = String.fromEnvironment('NAVI_EYES_SEARCH_PROXY');

  @override
  Widget build(BuildContext context) => VoiceScreenArea(
    name: 'Modo técnico',
    help: 'Es información para desarrollo. Para salir, di volver.',
    child: _content(context),
  );

  Widget _content(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Modo técnico')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ResearchScreen()),
            ),
            icon: const Icon(Icons.science_outlined),
            label: const Text('Modo Investigación · captura y anotación'),
          ),
          const TrafficLightFieldSwitch(),
          Text(
            'Información para desarrollo y evidencia académica. Las métricas '
            'en vivo aparecen en «Modo técnico / desarrollo» dentro de '
            'Explorar entorno y de Navegación.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          _Group(
            title: 'Visión artificial',
            icon: Icons.visibility_outlined,
            rows: [
              ('Detector', 'YOLO26n (LiteRT)'),
              ('Modelo', DetectionConfig.modelAsset),
              (
                'Entrada',
                '${DetectionConfig.inputSize}×${DetectionConfig.inputSize}',
              ),
              ('Umbral de confianza', '${DetectionConfig.confidenceThreshold}'),
              ('Umbral IoU (NMS)', '${DetectionConfig.iouThreshold}'),
              ('Detecciones máximas', '${DetectionConfig.maximumDetections}'),
              (
                'Intervalo mínimo',
                '${DetectionConfig.minimumInferenceInterval.inMilliseconds} ms',
              ),
              (
                'Profundidad',
                'Depth Anything V2 Small · cada '
                    '${defaultDepthInterval.inMilliseconds} ms',
              ),
              (
                'Segmentación',
                'SegFormer B0 ADE20K · cada '
                    '${defaultSegmentationInterval.inMilliseconds} ms',
              ),
              ('Color', 'ColorAnalyzer sobre cada detección'),
            ],
          ),
          const SizedBox(height: 16),
          _Group(
            title: 'GPS y navegación',
            icon: Icons.route_outlined,
            rows: [
              (
                'Claves de Google (secrets.json)',
                [
                  if (GoogleMapsConfig.isConfigured) 'Mapa',
                  if (GoogleMapsConfig.searchConfigured) 'Búsqueda',
                  if (GoogleMapsConfig.routesConfigured) 'Rutas',
                ].join(' · ').ifEmpty('NOT CONFIGURED'),
              ),
              (
                'Mapa',
                GoogleMapsConfig.isConfigured
                    ? 'Google Maps (Maps SDK for Android)'
                    : 'No disponible',
              ),
              (
                'Rutas peatonales',
                GoogleMapsConfig.routesConfigured
                    ? 'Google Routes API'
                    : _routesProxy.isEmpty
                    ? 'NOT CONFIGURED'
                    : 'Proxy configurado',
              ),
              (
                'Búsqueda de lugares',
                GoogleMapsConfig.searchConfigured
                    ? 'Google Places (New) · Geocoding de respaldo'
                    : _searchProxy.isNotEmpty
                    ? 'Proxy propio configurado'
                    : _routesProxy.isNotEmpty
                    ? 'Derivada del proxy de rutas'
                    : 'NOT CONFIGURED',
              ),
              (
                'Vigencia contexto GPS de búsqueda',
                '${searchContextMaximumAge.inMinutes} min',
              ),
              (
                'Vigencia GPS para navegación',
                '${defaultLocationMaximumAge.inSeconds} s',
              ),
              (
                'Precisión máxima aceptada',
                '${defaultMaximumNavigationAccuracy.toStringAsFixed(0)} m',
              ),
              (
                'Umbral de desviación',
                '${defaultRouteDeviationThreshold.toStringAsFixed(0)} m',
              ),
              (
                'Intervalo mínimo de recálculo',
                '${defaultRouteRecalculationInterval.inSeconds} s',
              ),
            ],
          ),
          const SizedBox(height: 16),
          _Group(
            title: 'Voz del asistente',
            icon: Icons.graphic_eq_rounded,
            rows: [
              (
                'Última voz usada',
                VoiceScope.maybeOf(context)?.engineDescription ??
                    'Sin asistente',
              ),
              ('Voz de Google configurada', VoiceConfig.voiceName),
              (
                'Gemini (entender y conversar)',
                VoiceScope.maybeOf(context)?.brainStatus ?? 'Sin asistente',
              ),
              (
                'Clave Cloud TTS',
                VoiceConfig.cloudConfigured
                    ? 'Configurada'
                    : 'Falta (voz del teléfono)',
              ),
            ],
          ),
          const SizedBox(height: 16),
          _Group(
            title: 'Compilación',
            icon: Icons.build_outlined,
            rows: [
              (
                'Modo',
                kDebugMode
                    ? 'debug'
                    : kProfileMode
                    ? 'profile'
                    : 'release',
              ),
              (
                'Overlay de desarrollo',
                DetectionConfig.showDevelopmentOverlay ? 'activo' : 'inactivo',
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// «Guardar recortes de semáforo (prueba de campo)». Apagado al abrir la app;
/// solo sirve para medir el clasificador de semáforos, no para el modelo de
/// pesos.
class TrafficLightFieldSwitch extends StatefulWidget {
  const TrafficLightFieldSwitch({super.key, this.recorder});

  /// Por defecto, el de la app.
  final TrafficLightFieldRecorder? recorder;

  @override
  State<TrafficLightFieldSwitch> createState() =>
      _TrafficLightFieldSwitchState();
}

class _TrafficLightFieldSwitchState extends State<TrafficLightFieldSwitch> {
  TrafficLightFieldRecorder get _recorder =>
      widget.recorder ?? TrafficLightFieldRecorder.instance;
  bool _busy = false;
  String? _error;

  Future<void> _toggle(bool on) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      on ? await _recorder.start() : await _recorder.stop();
    } on ExclusiveModeError catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'No se pudo preparar la carpeta de recortes.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      _recorder.enabled,
      _recorder.saved,
      _recorder.researchCaptureActive,
    ]),
    builder: (context, _) {
      final on = _recorder.enabled.value;
      final blocked = !on && _recorder.researchCaptureActive.value;
      final folder = _recorder.directory?.path.split('/').last;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            value: on,
            onChanged: _busy || blocked ? null : _toggle,
            title: const Text('Guardar recortes de semáforo (prueba de campo)'),
            subtitle: Text(
              on
                  ? 'Guardando: ${_recorder.saved.value} recortes en $folder.'
                  : blocked
                  ? researchBlocksFieldMessage
                  : 'Guarda cada recorte que YOLO entrega a la red de '
                        'semáforos, con su predicción, para medir el modelo. '
                        'No entra al Modo Investigación ni al modelo de pesos.',
            ),
          ),
          if (_error case final e?) Semantics(liveRegion: true, child: Text(e)),
        ],
      );
    },
  );
}

class _Group extends StatelessWidget {
  const _Group({required this.title, required this.icon, required this.rows});

  final String title;
  final IconData icon;
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconTile(icon: icon, size: 36),
              const SizedBox(width: 10),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          DefaultTextStyle.merge(
            style: Theme.of(context).textTheme.bodySmall,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (label, value) in rows) TechnicalRow(label, value),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
