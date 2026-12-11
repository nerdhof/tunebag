import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;

import 'decode_port.dart';

/// Production decode using ``just_audio`` (macOS/desktop path).
///
/// Tunebag blobs are extensionless or ``.bin``; AVFoundation needs a typed
/// suffix, so we stage a temp symlink (``.m4a`` / ``.mp3`` / …) before
/// ``setFilePath``.
class JustAudioDecodePort implements DecodePort {
  JustAudioDecodePort() : _player = AudioPlayer();

  final AudioPlayer _player;
  String? _stagedPath;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Stream<void> get completedStream => _player.processingStateStream
      .where((state) => state == ProcessingState.completed)
      .map((_) {});

  @override
  Future<Duration?> get duration async =>
      await _player.durationFuture ?? _player.duration;

  @override
  Future<bool> get isPlaying async => _player.playing;

  @override
  Future<void> load({required String path, required double startSeconds}) async {
    // Do not stop() after ProcessingState.completed: on macOS AVFoundation /
    // just_audio, stop()+setFilePath+play hangs forever (album track advance).
    // setFilePath replaces the source and clears completed.
    await _clearStaged();
    final playable = await _pathForDecoder(path);
    _stagedPath = playable == path ? null : playable;
    await _player.setFilePath(playable);
    // Always seek (including zero) so we leave any prior completed/end state.
    final start = Duration(milliseconds: (startSeconds * 1000).round());
    await _player.seek(start);
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> play() async {
    // just_audio's Future completes only on pause/stop/complete on Darwin.
    // DecodePort.play means "start playback"; awaiting the hang blocked
    // Now Playing setPlaybackState(playing: true) for the whole track.
    if (_player.playing) {
      return;
    }
    unawaited(_player.play());
  }

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() async {
    await _player.stop();
  }

  Future<void> dispose() async {
    await _positionCleanup();
    await _player.dispose();
  }

  Future<void> _positionCleanup() async {
    await _clearStaged();
  }

  Future<void> _clearStaged() async {
    final staged = _stagedPath;
    _stagedPath = null;
    if (staged == null) {
      return;
    }
    final link = Link(staged);
    if (!await link.exists()) {
      return;
    }
    try {
      await link.delete();
    } on FileSystemException catch (exc, stack) {
      // Staged symlink may already be removed by a concurrent load/dispose.
      debugPrint('staged decode symlink cleanup: $exc\n$stack');
    }
  }

  Future<String> _pathForDecoder(String path) async {
    final target = File(path);
    if (!await target.exists()) {
      return path;
    }
    final ext = await _sniffExtension(path);
    final base = p.basename(path);
    final staged = p.join(
      Directory.systemTemp.path,
      'tunebag_play_${base.hashCode.abs()}$ext',
    );
    final link = Link(staged);
    if (await link.exists()) {
      await link.delete();
    }
    await link.create(path);
    return staged;
  }

  Future<String> _sniffExtension(String path) async {
    final raf = await File(path).open();
    try {
      final header = await raf.read(16);
      return extensionForAudioHeader(header);
    } finally {
      await raf.close();
    }
  }
}

/// Exposed for tests — map a few file-header bytes to a decoder-friendly suffix.
String extensionForAudioHeader(Uint8List header) {
  if (header.length >= 4 &&
      header[0] == 0x1a &&
      header[1] == 0x45 &&
      header[2] == 0xdf &&
      header[3] == 0xa3) {
    return '.webm';
  }
  if (header.length >= 12) {
    final box = String.fromCharCodes(header.sublist(4, 8));
    if (box == 'ftyp') {
      return '.m4a';
    }
  }
  if (header.length >= 3) {
    final id3 = String.fromCharCodes(header.sublist(0, 3));
    if (id3 == 'ID3') {
      return '.mp3';
    }
  }
  if (header.length >= 2 && header[0] == 0xff && (header[1] & 0xe0) == 0xe0) {
    return '.mp3';
  }
  if (header.length >= 4) {
    final riff = String.fromCharCodes(header.sublist(0, 4));
    if (riff == 'RIFF') {
      return '.wav';
    }
    if (riff == 'OggS') {
      return '.ogg';
    }
    if (riff == 'fLaC') {
      return '.flac';
    }
  }
  return '.m4a';
}
