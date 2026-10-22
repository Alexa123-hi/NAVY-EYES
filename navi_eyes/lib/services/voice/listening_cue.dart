import 'dart:async';

import 'package:audioplayers/audioplayers.dart';

/// Sonido corto que avisa «ya te escucho, habla» (importante sin ver la
/// pantalla). Inyectable en tests.
abstract interface class ListeningCue {
  Future<void> play();
  Future<void> dispose();
}

/// Campanita de dos notas que suben (`assets/sounds/listening.wav`).
class AssetListeningCue implements ListeningCue {
  AssetListeningCue({AudioPlayer Function()? playerFactory})
    : _playerFactory = playerFactory ?? AudioPlayer.new;

  final AudioPlayer Function() _playerFactory;
  AudioPlayer? _player;

  Future<AudioPlayer> _ensurePlayer() async {
    final existing = _player;
    if (existing != null) return existing;
    final player = _player = _playerFactory();
    await player.setPlayerMode(PlayerMode.lowLatency);
    // Sin pedir el foco de audio: no pausa la voz ni el micrófono.
    await player.setAudioContext(
      AudioContext(
        android: const AudioContextAndroid(
          contentType: AndroidContentType.sonification,
          usageType: AndroidUsageType.assistanceSonification,
          audioFocus: AndroidAudioFocus.none,
        ),
      ),
    );
    await player.setReleaseMode(ReleaseMode.stop);
    return player;
  }

  @override
  Future<void> play() async {
    try {
      final player = await _ensurePlayer();
      await player.stop();
      await player.play(AssetSource('sounds/listening.wav'), volume: 0.9);
      // Se deja sonar casi entero antes de abrir el micrófono (si no, el
      // pitido del reconocedor se le monta encima).
      await Future<void>.delayed(const Duration(milliseconds: 280));
    } on Object {
      /* Sin sonido: la vibración y la barra siguen avisando. */
    }
  }

  @override
  Future<void> dispose() async {
    try {
      await _player?.dispose();
    } on Object {
      /* Ya cerrado. */
    }
    _player = null;
  }
}
