import '../voice/voice_assistant.dart';

/// Pausa la escucha de fondo de Ethan mientras dura una captura, para que el
/// micrófono no gaste CPU ni vibre como los avisos de inicio y fin. Solo toca
/// lo que Ethan oye: lo que dice (peligros incluidos) sigue igual.
abstract interface class ResearchVoicePause {
  /// True si queda sin escucha de fondo.
  bool pause();

  /// Devuelve lo que había antes de [pause]. Repetirlo no hace nada.
  void resume();
}

class AssistantVoicePause implements ResearchVoicePause {
  AssistantVoicePause(this._voice);
  final VoiceAssistant _voice;
  bool _paused = false;

  @override
  bool pause() {
    if (_voice.handsFree) {
      _voice.setHandsFree(false);
      _paused = true;
    }
    return !_voice.handsFree;
  }

  /// Si la persona ya la había apagado, sigue apagada.
  @override
  void resume() {
    if (!_paused) return;
    _paused = false;
    _voice.setHandsFree(true);
  }
}
