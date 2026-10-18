import 'package:flutter/material.dart';

import '../widgets/motion.dart';

/// Tokens visuales que Material 3 no cubre (tarjeta de navegación, estados,
/// colores del mapa y del overlay de detección). Las pantallas los leen con
/// `NaviColors.of(context)` en lugar de definir colores propios.
@immutable
class NaviColors extends ThemeExtension<NaviColors> {
  const NaviColors({
    required this.exploreGradient,
    required this.navigateGradient,
    required this.auroraA,
    required this.auroraB,
    required this.onNavigate,
    required this.navigateIconBackground,
    required this.success,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.route,
    required this.mapControlBackground,
    required this.mapControlForeground,
    required this.detectionBox,
    required this.detectionLabelText,
    required this.cameraScrim,
    required this.onCameraScrim,
  });

  /// Degradados de las tarjetas principales de Inicio. El texto blanco
  /// mantiene contraste ≥ 4.5:1 sobre el color más claro de cada degradado.
  final List<Color> exploreGradient;
  final List<Color> navigateGradient;

  /// Manchas de luz difusas del fondo animado de Inicio.
  final Color auroraA;
  final Color auroraB;
  final Color onNavigate;
  final Color navigateIconBackground;
  final Color success;
  final Color successContainer;
  final Color onSuccessContainer;
  final Color warning;
  final Color warningContainer;
  final Color onWarningContainer;
  final Color route;
  final Color mapControlBackground;
  final Color mapControlForeground;
  final Color detectionBox;
  final Color detectionLabelText;
  final Color cameraScrim;
  final Color onCameraScrim;

  static NaviColors of(BuildContext context) =>
      Theme.of(context).extension<NaviColors>() ?? NaviColors.light;

  static const light = NaviColors(
    exploreGradient: [Color(0xFF0B7A6C), Color(0xFF064A44)],
    navigateGradient: [Color(0xFF2B4FA8), Color(0xFF0F1F47)],
    auroraA: Color(0x5537D3BE),
    auroraB: Color(0x444F7DF0),
    onNavigate: Colors.white,
    navigateIconBackground: Color(0x29FFFFFF),
    success: Color(0xFF0B7A55),
    successContainer: Color(0xFFDDF4EA),
    onSuccessContainer: Color(0xFF053524),
    warning: Color(0xFF8A5300),
    warningContainer: Color(0xFFFFF0D6),
    onWarningContainer: Color(0xFF4A2D00),
    route: Color(0xFF1769E0),
    mapControlBackground: Colors.white,
    mapControlForeground: Color(0xFF12305A),
    detectionBox: Color(0xFF5EE6CF),
    detectionLabelText: Color(0xFF00201B),
    cameraScrim: Color(0xCC050A10),
    onCameraScrim: Colors.white,
  );

  static const dark = NaviColors(
    exploreGradient: [Color(0xFF0B7A6C), Color(0xFF053B37)],
    navigateGradient: [Color(0xFF2B4FA8), Color(0xFF0C1838)],
    auroraA: Color(0x4026C6B0),
    auroraB: Color(0x403D63D6),
    onNavigate: Colors.white,
    navigateIconBackground: Color(0xFF0F7A6C),
    success: Color(0xFF5FD7A6),
    successContainer: Color(0xFF0E3326),
    onSuccessContainer: Color(0xFFC4F3DE),
    warning: Color(0xFFFFC56B),
    warningContainer: Color(0xFF3D2A07),
    onWarningContainer: Color(0xFFFFE3B5),
    route: Color(0xFF6FA8FF),
    mapControlBackground: Color(0xFF152232),
    mapControlForeground: Color(0xFFE6EDF3),
    detectionBox: Color(0xFF5EE6CF),
    detectionLabelText: Color(0xFF00201B),
    cameraScrim: Color(0xCC050A10),
    onCameraScrim: Colors.white,
  );

  @override
  NaviColors copyWith() => this;

  @override
  NaviColors lerp(covariant NaviColors? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return NaviColors(
      exploreGradient: [
        c(exploreGradient[0], other.exploreGradient[0]),
        c(exploreGradient[1], other.exploreGradient[1]),
      ],
      auroraA: c(auroraA, other.auroraA),
      auroraB: c(auroraB, other.auroraB),
      navigateGradient: [
        c(navigateGradient[0], other.navigateGradient[0]),
        c(navigateGradient[1], other.navigateGradient[1]),
      ],
      onNavigate: c(onNavigate, other.onNavigate),
      navigateIconBackground: c(
        navigateIconBackground,
        other.navigateIconBackground,
      ),
      success: c(success, other.success),
      successContainer: c(successContainer, other.successContainer),
      onSuccessContainer: c(onSuccessContainer, other.onSuccessContainer),
      warning: c(warning, other.warning),
      warningContainer: c(warningContainer, other.warningContainer),
      onWarningContainer: c(onWarningContainer, other.onWarningContainer),
      route: c(route, other.route),
      mapControlBackground: c(mapControlBackground, other.mapControlBackground),
      mapControlForeground: c(mapControlForeground, other.mapControlForeground),
      detectionBox: c(detectionBox, other.detectionBox),
      detectionLabelText: c(detectionLabelText, other.detectionLabelText),
      cameraScrim: c(cameraScrim, other.cameraScrim),
      onCameraScrim: c(onCameraScrim, other.onCameraScrim),
    );
  }
}

/// Sistema visual de NAVI-EYES: azul marino + teal, Material 3, con
/// superficies redondeadas, degradados y movimiento (ver `motion.dart`).
abstract final class AppTheme {
  static const double radiusXLarge = 30;
  static const double radiusLarge = 24;
  static const double radiusMedium = 18;

  /// Alto mínimo de los botones principales. El objetivo táctil no depende
  /// del tamaño del texto: 56 dp supera holgadamente el mínimo de 48 dp.
  static const double minActionHeight = 56;

  /// Escala tipográfica de NAVI-EYES (sp con la fuente normal de Android).
  /// Todos los tamaños se multiplican por el escalado de texto del sistema;
  /// nunca se bloquea. Uso de cada rol:
  /// - headlineMedium 25: título principal de Inicio.
  /// - headlineSmall 21: marca NAVI-EYES, título de Estado de ubicación,
  ///   próxima indicación en navegación activa.
  /// - titleLarge 19: AppBar y distancia a la maniobra.
  /// - titleMedium 17: títulos de tarjetas, destinos y secciones.
  /// - titleSmall 15: estados («Sistema listo»), chips y métricas.
  /// - bodyLarge 15 / bodyMedium 14: texto y descripciones.
  /// - bodySmall 13: detalle secundario, direcciones, texto técnico.
  /// - labelLarge 15: botones. labelMedium 13: etiquetas de sección.
  static TextTheme _scale(TextTheme t) => t.copyWith(
    headlineMedium: t.headlineMedium?.copyWith(
      fontSize: 25,
      fontWeight: FontWeight.w700,
      height: 1.2,
      letterSpacing: -0.3,
    ),
    headlineSmall: t.headlineSmall?.copyWith(
      fontSize: 21,
      fontWeight: FontWeight.w700,
      height: 1.25,
    ),
    titleLarge: t.titleLarge?.copyWith(
      fontSize: 19,
      fontWeight: FontWeight.w700,
      height: 1.25,
    ),
    titleMedium: t.titleMedium?.copyWith(
      fontSize: 17,
      fontWeight: FontWeight.w700,
      height: 1.3,
      letterSpacing: 0,
    ),
    titleSmall: t.titleSmall?.copyWith(
      fontSize: 15,
      fontWeight: FontWeight.w600,
      height: 1.3,
      letterSpacing: 0,
    ),
    bodyLarge: t.bodyLarge?.copyWith(
      fontSize: 15,
      height: 1.4,
      letterSpacing: 0.1,
    ),
    bodyMedium: t.bodyMedium?.copyWith(
      fontSize: 14,
      height: 1.4,
      letterSpacing: 0.1,
    ),
    bodySmall: t.bodySmall?.copyWith(
      fontSize: 13,
      height: 1.35,
      letterSpacing: 0.1,
    ),
    labelLarge: t.labelLarge?.copyWith(
      fontSize: 15,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.1,
    ),
    labelMedium: t.labelMedium?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.2,
    ),
    labelSmall: t.labelSmall?.copyWith(
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
    ),
  );

  static const lightScheme = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF0B6E63),
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFD5F0EB),
    onPrimaryContainer: Color(0xFF07302B),
    secondary: Color(0xFF12305A),
    onSecondary: Colors.white,
    secondaryContainer: Color(0xFFE3ECF7),
    onSecondaryContainer: Color(0xFF0E2340),
    tertiary: Color(0xFF1769E0),
    onTertiary: Colors.white,
    error: Color(0xFFB3261E),
    onError: Colors.white,
    errorContainer: Color(0xFFFCE4E2),
    onErrorContainer: Color(0xFF5C1210),
    surface: Color(0xFFF7FAFB),
    onSurface: Color(0xFF0E1E33),
    onSurfaceVariant: Color(0xFF41526A),
    surfaceContainerLowest: Colors.white,
    surfaceContainerLow: Color(0xFFF0F5F7),
    surfaceContainer: Color(0xFFEAF1F4),
    surfaceContainerHigh: Color(0xFFE2EBEF),
    surfaceContainerHighest: Color(0xFFDAE5EA),
    outline: Color(0xFF6B7C8F),
    outlineVariant: Color(0xFFCAD8E1),
    inverseSurface: Color(0xFF14243A),
    onInverseSurface: Color(0xFFEAF1F7),
    inversePrimary: Color(0xFF4FD1BC),
  );

  static const darkScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFF4FD1BC),
    onPrimary: Color(0xFF00201B),
    primaryContainer: Color(0xFF0F3D38),
    onPrimaryContainer: Color(0xFFBDF2E7),
    secondary: Color(0xFF9CC3F5),
    onSecondary: Color(0xFF0A1F3A),
    secondaryContainer: Color(0xFF13294A),
    onSecondaryContainer: Color(0xFFD7E6FA),
    tertiary: Color(0xFF6FA8FF),
    onTertiary: Color(0xFF002A5C),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF5C1A16),
    onErrorContainer: Color(0xFFFFDAD6),
    surface: Color(0xFF070D14),
    onSurface: Color(0xFFE6EDF3),
    onSurfaceVariant: Color(0xFFA9B8C7),
    surfaceContainerLowest: Color(0xFF04080D),
    surfaceContainerLow: Color(0xFF0C1520),
    surfaceContainer: Color(0xFF101B28),
    surfaceContainerHigh: Color(0xFF152232),
    surfaceContainerHighest: Color(0xFF1B2B3D),
    outline: Color(0xFF7F91A4),
    outlineVariant: Color(0xFF243649),
    inverseSurface: Color(0xFFE6EDF3),
    onInverseSurface: Color(0xFF0E1E33),
    inversePrimary: Color(0xFF0B6E63),
  );

  static ThemeData get light => _build(lightScheme, NaviColors.light);
  static ThemeData get dark => _build(darkScheme, NaviColors.dark);

  static ThemeData _build(ColorScheme scheme, NaviColors navi) {
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      brightness: scheme.brightness,
    );
    final text = _scale(
      base.textTheme.apply(
        bodyColor: scheme.onSurface,
        displayColor: scheme.onSurface,
      ),
    );
    final rounded = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusMedium),
    );
    final buttonText = text.labelLarge;
    return base.copyWith(
      scaffoldBackgroundColor: scheme.surface,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      extensions: [navi],
      textTheme: text,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: NaviPageTransitionsBuilder(),
          TargetPlatform.iOS: NaviPageTransitionsBuilder(),
          TargetPlatform.windows: NaviPageTransitionsBuilder(),
          TargetPlatform.linux: NaviPageTransitionsBuilder(),
          TargetPlatform.macOS: NaviPageTransitionsBuilder(),
          TargetPlatform.fuchsia: NaviPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(64, minActionHeight),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: rounded,
          textStyle: buttonText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 52),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: rounded,
          foregroundColor: scheme.onSurface,
          side: BorderSide(color: scheme.outlineVariant),
          textStyle: buttonText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape: rounded,
          foregroundColor: scheme.onSurface,
          textStyle: buttonText,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLowest,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        labelStyle: TextStyle(color: scheme.onSurfaceVariant),
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusLarge),
          borderSide: BorderSide(color: scheme.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusLarge),
          borderSide: BorderSide(color: scheme.outline, width: 1.4),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusLarge),
          borderSide: BorderSide(color: scheme.primary, width: 2.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusLarge),
          borderSide: BorderSide(color: scheme.error, width: 2),
        ),
      ),
      expansionTileTheme: ExpansionTileThemeData(
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
        childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        iconColor: scheme.onSurfaceVariant,
        collapsedIconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        collapsedTextColor: scheme.onSurface,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: rounded,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: text.bodyMedium?.copyWith(
          color: scheme.onInverseSurface,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLarge),
        ),
      ),
    );
  }
}
