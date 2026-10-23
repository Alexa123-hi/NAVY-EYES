import 'package:flutter/widgets.dart';

import '../services/voice/voice_assistant.dart';
import '../services/voice/voice_commands.dart';

/// Registra la pantalla en el asistente de voz mientras está abierta: así
/// sabe dónde está la persona, lo anuncia al llegar y al volver, y le pasa
/// primero las órdenes de esta pantalla.
mixin VoiceScreen<T extends StatefulWidget> on State<T>
    implements VoiceCommandHandler {
  VoidCallback? _unregisterVoice;
  bool _voiceRegistered = false;

  /// El asistente de la app (`null` en tests que montan la pantalla sola).
  VoiceAssistant? get voiceAssistant => _voiceAssistant;
  VoiceAssistant? _voiceAssistant;

  /// Lo que se dice al llegar; `null` para no decir nada.
  String? get voiceEnterMessage => '$voiceScreenName.';

  /// False en vistas incrustadas en otra pantalla: usan el asistente para
  /// hablar, pero no se registran como pantalla; la que las contiene les pasa
  /// sus órdenes.
  bool get registersVoiceScreen => true;

  @override
  Future<bool> handleVoiceCommand(VoiceCommand command) async => false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_voiceRegistered) return;
    _voiceRegistered = true;
    final voice = _voiceAssistant = VoiceScope.read(context);
    if (!registersVoiceScreen) return;
    _unregisterVoice = voice?.register(this, enterMessage: voiceEnterMessage);
  }

  @override
  void dispose() {
    _unregisterVoice?.call();
    super.dispose();
  }
}

/// Para pantallas sin órdenes propias: solo nombre y ayuda.
class VoiceScreenArea extends StatefulWidget {
  const VoiceScreenArea({
    super.key,
    required this.name,
    required this.help,
    required this.child,
  });

  final String name;
  final String help;
  final Widget child;

  @override
  State<VoiceScreenArea> createState() => _VoiceScreenAreaState();
}

class _VoiceScreenAreaState extends State<VoiceScreenArea>
    with VoiceScreen<VoiceScreenArea> {
  @override
  String get voiceScreenName => widget.name;

  @override
  String get voiceScreenHelp => widget.help;

  @override
  Widget build(BuildContext context) => widget.child;
}
