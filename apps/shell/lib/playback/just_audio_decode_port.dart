import 'dart:async';

import 'package:just_audio/just_audio.dart';

import 'decode_port.dart';

/// Production decode using ``just_audio`` (macOS/desktop path).
class JustAudioDecodePort implements DecodePort {
  JustAudioDecodePort() : _player = AudioPlayer();

  final AudioPlayer _player;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Future<Duration?> get duration => _player.duration;

  @override
  Future<bool> get isPlaying async => _player.playing;

  @override
  Future<void> load({required String path, required double startSeconds}) async {
    await _player.setFilePath(path);
    final start = Duration(milliseconds: (startSeconds * 1000).round());
    if (start > Duration.zero) {
      await _player.seek(start);
    }
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() async {
    await _player.stop();
  }

  Future<void> dispose() async {
    await _player.dispose();
  }
}