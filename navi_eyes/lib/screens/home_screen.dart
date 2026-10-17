import 'package:flutter/material.dart';

import '../app/theme_controller.dart';
import '../services/location/location_service_activator.dart';
import '../services/system/system_status_service.dart';
import '../theme/app_theme.dart';
import '../widgets/feature_action.dart';
import '../widgets/navi_components.dart';
import 'camera_preview_screen.dart';
import 'location_status_screen.dart';
import 'navigation_screen.dart';
import 'technical_info_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.statusService});

  final SystemStatusService? statusService;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  late final SystemStatusService _statusService =
      widget.statusService ?? const PlatformSystemStatusService();
  SystemStatus? _status;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshStatus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    if (_checking) return;
    _checking = true;
    try {
      final status = await _statusService.check();
      if (mounted) setState(() => _status = status);
    } on Object {
      /* Si falla la consulta se mantiene el último estado conocido. */
    } finally {
      _checking = false;
    }
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));
    if (mounted) _refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.center,
            colors: [
              scheme.primaryContainer.withValues(alpha: 0.45),
              scheme.surface,
            ],
          ),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _header(context),
                    const SizedBox(height: 24),
                    const SectionOverline(
                      '¿Qué quieres hacer?',
                      uppercase: false,
                    ),
                    const SizedBox(height: 4),
                    Semantics(
                      header: true,
                      child: Text(
                        'Muévete con mayor confianza',
                        style: textTheme.headlineMedium,
                      ),
                    ),
                    const SizedBox(height: 16),
                    FeatureAction(
                      label: 'Explorar entorno',
                      description: 'Identifica lo que está frente a ti',
                      icon: Icons.photo_camera_outlined,
                      onPressed: () => _open(const CameraPreviewScreen()),
                    ),
                    const SizedBox(height: 12),
                    FeatureAction(
                      label: 'Navegar a un destino',
                      description:
                          'Encuentra una ruta peatonal hacia tu destino',
                      icon: Icons.near_me_outlined,
                      style: FeatureActionStyle.emphasized,
                      onPressed: () => _open(const NavigationScreen()),
                    ),
                    const SizedBox(height: 12),
                    _systemStatus(context),
                    const SizedBox(height: 4),
                    const Divider(),
                    _technicalModeEntry(context),
                    const SizedBox(height: 12),
                    _safetyNotice(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final themeController = ThemeControllerScope.maybeOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      children: [
        ExcludeSemantics(
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: 0.10),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.asset(
              'assets/icon/navi_eyes_icon.png',
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) =>
                  Icon(Icons.visibility, color: scheme.primary, size: 24),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'NAVI-EYES',
                  style: textTheme.headlineSmall?.copyWith(letterSpacing: 0.8),
                ),
              ),
              Text(
                'Tu asistente de movilidad',
                style: textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 4),
        if (themeController != null) ...[
          _HeaderButton(
            icon: dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            label: dark ? 'Activar modo claro' : 'Activar modo oscuro',
            onPressed: () =>
                themeController.toggle(Theme.of(context).brightness),
          ),
          const SizedBox(width: 4),
        ],
        _HeaderButton(
          icon: Icons.location_on_outlined,
          label: 'Estado de ubicación',
          onPressed: _openLocationStatus,
        ),
      ],
    );
  }

  void _openLocationStatus() => _open(
    LocationStatusScreen(
      initialState: _status?.location ?? LocationPanelState.unknown,
    ),
  );

  Widget _systemStatus(BuildContext context) {
    final status = _status;
    final StatusTone tone;
    final String title;
    final String detail;
    VoidCallback? onTap;
    if (status == null) {
      tone = StatusTone.loading;
      title = 'Comprobando sistema…';
      detail = '';
    } else {
      final locationIssue = switch (status.location) {
        LocationPanelState.serviceDisabled ||
        LocationPanelState.serviceActivationDeclined => 'Ubicación desactivada',
        LocationPanelState.permissionDenied => 'Ubicación sin permiso',
        LocationPanelState.permissionDeniedForever =>
          'Permiso de ubicación bloqueado',
        LocationPanelState.ready => null,
        _ => 'Ubicación sin comprobar',
      };
      final cameraIssue = status.cameraAvailable == false
          ? 'Cámara no disponible'
          : null;
      if (locationIssue == null && cameraIssue == null) {
        tone = StatusTone.success;
        title = 'Sistema listo';
        detail = status.cameraAvailable == true
            ? 'Cámara y GPS disponibles'
            : 'GPS disponible';
      } else {
        tone = StatusTone.warning;
        title = locationIssue ?? cameraIssue!;
        detail = locationIssue != null
            ? 'Toca para activarla'
            : 'Explorar entorno no podrá usarse';
        if (locationIssue != null) onTap = _openLocationStatus;
      }
    }
    final scheme = Theme.of(context).colorScheme;
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      child: Row(
        children: [
          ExcludeSemantics(
            child: tone == StatusTone.loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : Icon(tone.icon, color: tone.foreground(context), size: 22),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Wrap(
              spacing: 12,
              runSpacing: 2,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleSmall),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          if (onTap != null)
            ExcludeSemantics(
              child: Icon(
                Icons.chevron_right_rounded,
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
    return Semantics(
      liveRegion: true,
      button: onTap != null,
      label: detail.isEmpty ? title : '$title. $detail',
      excludeSemantics: true,
      onTap: onTap,
      child: onTap == null
          ? ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: row,
            )
          : InkWell(
              borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: row,
              ),
            ),
    );
  }

  Widget _technicalModeEntry(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: 'Modo técnico / desarrollo',
      hint: 'Información de modelos, GPS y rutas para desarrollo',
      excludeSemantics: true,
      onTap: () => _open(const TechnicalInfoScreen()),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        onTap: () => _open(const TechnicalInfoScreen()),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                Icon(
                  Icons.settings_outlined,
                  color: scheme.onSurfaceVariant,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Modo técnico / desarrollo',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _safetyNotice(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label:
          'Aviso de seguridad. NAVI-EYES es una herramienta complementaria. '
          'No sustituye el bastón blanco, el perro guía ni la orientación '
          'profesional.',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.shield_outlined,
              color: scheme.onSurfaceVariant,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'NAVI-EYES es una herramienta complementaria. No sustituye el '
                'bastón blanco, el perro guía ni la orientación profesional.',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        onTap: onPressed,
        // Área táctil de 48 dp aunque el icono sea pequeño.
        child: SizedBox(
          width: 48,
          height: 48,
          child: OutlinedButton(
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(48, 48),
              shape: const CircleBorder(),
              backgroundColor: scheme.surfaceContainerLowest.withValues(
                alpha: 0.7,
              ),
              side: BorderSide(color: scheme.outlineVariant),
              foregroundColor: scheme.onSurface,
            ),
            child: Icon(icon, size: 22),
          ),
        ),
      ),
    );
  }
}
