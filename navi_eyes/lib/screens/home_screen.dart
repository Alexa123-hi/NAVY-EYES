import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/theme_controller.dart';
import '../services/location/location_service_activator.dart';
import '../services/system/system_status_service.dart';
import '../theme/app_theme.dart';
import '../widgets/feature_action.dart';
import '../widgets/motion.dart';
import '../widgets/navi_components.dart';
import '../widgets/voice_screen.dart';
import '../widgets/walking_logo.dart';
import 'camera_preview_screen.dart';
import 'location_status_screen.dart';
import 'navigation_screen.dart';
import 'technical_info_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.statusService, this.locationActivator});

  final SystemStatusService? statusService;

  /// Pide permiso y activación de la ubicación al llegar a Inicio.
  final LocationServiceActivator? locationActivator;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with
        WidgetsBindingObserver,
        SingleTickerProviderStateMixin,
        VoiceScreen<HomeScreen> {
  @override
  String get voiceScreenName => 'Inicio';

  @override
  String get voiceScreenHelp =>
      'Estás en el inicio. Puedes decir: llévame a, y el nombre del lugar; '
      'abrir cámara; qué hay frente a mí; o dónde estoy.';

  /// Inicio no se anuncia al abrir la app: la presentación de Mark se dice
  /// solo la primera vez (ver [_welcomeOnce]); después, silencio.
  @override
  String? get voiceEnterMessage => null;

  /// Preferencia guardada en el teléfono: ya se presentó Mark.
  static const _welcomedKey = 'voice.welcomed';

  /// La primera vez que se usa la app, Mark se presenta y explica cómo
  /// hablarle. Las siguientes no dice nada (para eso está «ayuda»).
  Future<void> _welcomeOnce() async {
    final voice = voiceAssistant;
    if (voice == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_welcomedKey) ?? false) return;
      await prefs.setBool(_welcomedKey, true);
    } on Object {
      return;
    }
    if (!mounted) return;
    await voice.say(
      'Hola, soy Mark. ${voice.howToTalk} Por ejemplo: llévame a la '
      'biblioteca, o dónde estoy. Y si necesitas ayuda, solo dime: ayuda.',
    );
  }

  late final SystemStatusService _statusService =
      widget.statusService ?? const PlatformSystemStatusService();
  late final LocationServiceActivator _locationActivator =
      widget.locationActivator ?? const GeolocatorLocationServiceActivator();
  SystemStatus? _status;
  bool _checking = false;

  /// La solicitud automática se hace una sola vez por sesión para no
  /// insistir si el usuario la rechaza; después sigue disponible desde
  /// «Estado de ubicación».
  bool _askedLocation = false;

  /// Movimiento ambiental (fondo y pulsos del logo). Se repite un número
  /// limitado de ciclos: da vida al entrar sin gastar batería indefinidamente
  /// y permite que los tests lleguen a un estado estable.
  late final AnimationController _ambient = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 8),
  );
  bool _ambientStarted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _welcomeOnce());
    _refreshStatus();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_ambientStarted && Motion.enabled(context)) {
      _ambientStarted = true;
      _ambient.repeat(count: 2);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ambient.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    if (_checking) return;
    _checking = true;
    SystemStatus? fresh;
    try {
      fresh = await _statusService.check();
      if (mounted) setState(() => _status = fresh);
    } on Object {
      /* Si falla la consulta se mantiene el último estado conocido. */
    } finally {
      _checking = false;
    }
    if (fresh != null && mounted) await _maybeAskLocation(fresh);
  }

  /// Muestra el diálogo de permiso de Android y, si el GPS está apagado, el
  /// diálogo oficial «Activar ubicación», sin que el usuario tenga que buscar
  /// la opción.
  Future<void> _maybeAskLocation(SystemStatus status) async {
    if (_askedLocation) return;
    final needsAccess =
        status.location == LocationPanelState.permissionDenied ||
        status.location == LocationPanelState.serviceDisabled;
    if (!needsAccess) return;
    _askedLocation = true;
    try {
      await _locationActivator.requestActivation();
    } on Object {
      /* Sin plugin o sin respuesta: el aviso de Inicio sigue ofreciendo
         activarla manualmente. */
    }
    if (mounted) await _refreshStatus();
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));
    if (mounted) _refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(child: _AuroraBackground(animation: _ambient)),
          SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Entrance(child: _header(context)),
                      const SizedBox(height: 32),
                      Entrance(
                        delay: const Duration(milliseconds: 80),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SectionOverline(
                              '¿Qué quieres hacer?',
                              uppercase: false,
                            ),
                            const SizedBox(height: 6),
                            Semantics(
                              header: true,
                              child: ShaderMask(
                                blendMode: BlendMode.srcIn,
                                shaderCallback: (bounds) => LinearGradient(
                                  colors: [scheme.onSurface, scheme.primary],
                                  stops: const [0.55, 1],
                                ).createShader(bounds),
                                child: Text(
                                  'Muévete con mayor confianza',
                                  style: textTheme.headlineMedium?.copyWith(
                                    fontSize: 30,
                                    height: 1.12,
                                    letterSpacing: -0.6,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                      Entrance(
                        delay: const Duration(milliseconds: 140),
                        child: _systemStatus(context),
                      ),
                      const SizedBox(height: 20),
                      Entrance(
                        delay: const Duration(milliseconds: 200),
                        child: FeatureAction(
                          label: 'Explorar entorno',
                          description: 'Identifica lo que está frente a ti',
                          icon: Icons.photo_camera_outlined,
                          onPressed: () => _open(const CameraPreviewScreen()),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Entrance(
                        delay: const Duration(milliseconds: 280),
                        child: FeatureAction(
                          label: 'Navegar a un destino',
                          description:
                              'Encuentra una ruta peatonal hacia tu destino',
                          icon: Icons.near_me_outlined,
                          style: FeatureActionStyle.emphasized,
                          onPressed: () => _open(const NavigationScreen()),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Entrance(
                        delay: const Duration(milliseconds: 360),
                        child: _technicalModeEntry(context),
                      ),
                      const SizedBox(height: 12),
                      Entrance(
                        delay: const Duration(milliseconds: 420),
                        child: _safetyNotice(context),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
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
        _PulsingLogo(animation: _ambient),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'NAVI-EYES',
                  style: textTheme.headlineSmall?.copyWith(
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w800,
                  ),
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
            icon: dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
            label: dark ? 'Activar modo claro' : 'Activar modo oscuro',
            onPressed: () =>
                themeController.toggle(Theme.of(context).brightness),
          ),
          const SizedBox(width: 6),
        ],
        _HeaderButton(
          icon: Icons.location_on_rounded,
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
    final accent = tone.foreground(context);
    final radius = BorderRadius.circular(AppTheme.radiusLarge);
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
      child: Row(
        children: [
          ExcludeSemantics(
            child: tone == StatusTone.loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  )
                : _StatusBeacon(color: accent, icon: tone.icon),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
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
              child: Icon(Icons.chevron_right_rounded, color: accent),
            ),
        ],
      ),
    );
    final card = AnimatedContainer(
      duration: Motion.medium,
      curve: Motion.curve,
      decoration: BoxDecoration(
        borderRadius: radius,
        color: Color.alphaBlend(
          accent.withValues(alpha: 0.08),
          scheme.surfaceContainerLowest.withValues(alpha: 0.85),
        ),
        border: Border.all(color: accent.withValues(alpha: 0.28)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: AnimatedSwitcher(
              duration: Motion.enabled(context) ? Motion.medium : Duration.zero,
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.centerLeft,
                children: [...previous, ?current],
              ),
              child: KeyedSubtree(key: ValueKey('$tone$title'), child: row),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      liveRegion: true,
      button: onTap != null,
      label: detail.isEmpty ? title : '$title. $detail',
      excludeSemantics: true,
      onTap: onTap,
      child: card,
    );
  }

  Widget _technicalModeEntry(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppTheme.radiusMedium);
    return Semantics(
      button: true,
      label: 'Modo técnico / desarrollo',
      hint: 'Información de modelos, GPS y rutas para desarrollo',
      excludeSemantics: true,
      onTap: () => _open(const TechnicalInfoScreen()),
      child: PressableScale(
        child: Material(
          color: scheme.surfaceContainerLowest.withValues(alpha: 0.7),
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: scheme.outlineVariant),
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: () => _open(const TechnicalInfoScreen()),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    IconTile(
                      icon: Icons.memory_rounded,
                      size: 36,
                      background: scheme.secondaryContainer,
                      foreground: scheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Modo técnico / desarrollo',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurface,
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
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow.withValues(alpha: 0.8),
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

/// Fondo con dos manchas de luz difusas que se desplazan lentamente.
class _AuroraBackground extends StatelessWidget {
  const _AuroraBackground({required this.animation});

  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final navi = NaviColors.of(context);
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: animation,
          builder: (context, _) {
            final a = animation.value * 2 * math.pi;
            return DecoratedBox(
              decoration: BoxDecoration(color: scheme.surface),
              child: Stack(
                children: [
                  _blob(
                    Alignment(
                      -0.9 + 0.25 * math.sin(a),
                      -1.0 + 0.1 * math.cos(a),
                    ),
                    navi.auroraA,
                    1.3,
                  ),
                  _blob(
                    Alignment(
                      1.0 + 0.2 * math.cos(a),
                      -0.45 + 0.15 * math.sin(a),
                    ),
                    navi.auroraB,
                    1.1,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _blob(Alignment center, Color color, double radius) => Positioned.fill(
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: center,
          radius: radius,
          colors: [color, color.withValues(alpha: 0)],
        ),
      ),
    ),
  );
}

/// Logo con ondas concéntricas tipo radar: evoca la «visión» de la app.
class _PulsingLogo extends StatelessWidget {
  const _PulsingLogo({required this.animation});

  final Animation<double> animation;

  /// Proporción del logo (1066×695) con un margen blanco: cabe completo, sin
  /// recortar el ojo ni el pin.
  static const _width = 78.0;
  static const _height = 54.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: SizedBox(
        width: _width,
        height: _height,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: animation,
              builder: (context, _) {
                // Tres pulsos por ciclo, desfasados en dos ondas.
                final running = animation.isAnimating;
                return Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    for (final phase in const [0.0, 0.5])
                      if (running)
                        _ring(
                          (animation.value * 3 + phase) % 1,
                          scheme.primary,
                        ),
                  ],
                );
              },
            ),
            Container(
              width: _width,
              height: _height,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.30),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              // Unos pasos al entrar y luego quieto; un toque repite.
              child: const Center(
                child: WalkingLogo(cycles: 5, replayOnTap: true),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _ring(double t, Color color) => IgnorePointer(
    child: Container(
      width: _width + 26 * t,
      height: _height + 26 * t,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16 + 10 * t),
        border: Border.all(
          color: color.withValues(alpha: 0.45 * (1 - t)),
          width: 2,
        ),
      ),
    ),
  );
}

/// Punto de estado con halo suave detrás del icono.
class _StatusBeacon extends StatelessWidget {
  const _StatusBeacon({required this.color, required this.icon});

  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 36,
    height: 36,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color.withValues(alpha: 0.14),
      boxShadow: [
        BoxShadow(color: color.withValues(alpha: 0.25), blurRadius: 12),
      ],
    ),
    child: Icon(icon, color: color, size: 20),
  );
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
        child: PressableScale(
          scale: 0.9,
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
                  alpha: 0.75,
                ),
                side: BorderSide(color: scheme.outlineVariant),
                foregroundColor: scheme.onSurface,
              ),
              child: AnimatedSwitcher(
                duration: Motion.enabled(context)
                    ? Motion.medium
                    : Duration.zero,
                transitionBuilder: (child, animation) => RotationTransition(
                  turns: Tween<double>(begin: -0.25, end: 0).animate(animation),
                  child: ScaleTransition(scale: animation, child: child),
                ),
                child: Icon(icon, key: ValueKey(icon), size: 22),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
