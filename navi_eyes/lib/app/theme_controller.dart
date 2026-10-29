import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Preferencia de tema. Empieza siguiendo al sistema; la persona puede
/// alternar claro/oscuro desde Inicio o pidiéndoselo a Ethan. La elección se
/// guarda en el teléfono ([load] la recupera al abrir la app).
class ThemeController extends ChangeNotifier {
  ThemeController({ThemeMode initialMode = ThemeMode.system})
    : _mode = initialMode;

  /// Preferencia guardada: `light` o `dark` (sin ella, la del sistema).
  static const prefsKey = 'theme.mode';

  ThemeMode _mode;
  ThemeMode get mode => _mode;

  /// El brillo que se ve ahora: el elegido o, si sigue al sistema, el del
  /// sistema ([platform]).
  Brightness resolve(Brightness platform) => switch (_mode) {
    ThemeMode.dark => Brightness.dark,
    ThemeMode.light => Brightness.light,
    ThemeMode.system => platform,
  };

  void toggle(Brightness current) => setBrightness(
    current == Brightness.dark ? Brightness.light : Brightness.dark,
  );

  /// Fija el modo claro u oscuro y lo guarda.
  void setBrightness(Brightness brightness) {
    final mode = brightness == Brightness.dark
        ? ThemeMode.dark
        : ThemeMode.light;
    if (mode == _mode) return;
    _mode = mode;
    notifyListeners();
    _save(mode);
  }

  /// Recupera la preferencia guardada, si la hay y la persona no eligió otra
  /// mientras tanto.
  Future<void> load() async {
    final initial = _mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = switch (prefs.getString(prefsKey)) {
        'dark' => ThemeMode.dark,
        'light' => ThemeMode.light,
        _ => null,
      };
      if (saved == null || _mode != initial || saved == _mode) return;
      _mode = saved;
      notifyListeners();
    } on Object {
      // Sin almacenamiento (p. ej. en tests): se sigue con el modo actual.
    }
  }

  Future<void> _save(ThemeMode mode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        prefsKey,
        mode == ThemeMode.dark ? 'dark' : 'light',
      );
    } on Object {
      // No guardarlo no impide cambiar el tema ahora.
    }
  }
}

class ThemeControllerScope extends InheritedNotifier<ThemeController> {
  const ThemeControllerScope({
    super.key,
    required ThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static ThemeController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ThemeControllerScope>()
      ?.notifier;
}
