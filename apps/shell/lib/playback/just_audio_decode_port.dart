import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;

import 'decode_port.dart';
import 'seekable_audio.dart';

/// Production decode using ``just_audio`` (macOS/desktop path).
///
/// Tunebag blobs are extensionless or ``.bin``; AVFoundation needs a typed
/// suffix, so we stage a temp symlink (``.m4a`` / ``.mp3`` / …) before
/// ``setFilePath``.
class JustAudioDecodePort implements DecodePort {
  JustAudioDecodePort({this.onRemuxBusy}) : _player = AudioPlayer();

  final AudioPlayer _player;
  String? _stagedPath;

  /// Invoked only while a real remux runs (not probe/skip).
  final void Function(bool busy)? onRemuxBusy;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Stream<void> get completedStream => _player.processingStateStream
      .where((state) => state == ProcessingState.completed)
      .map((_) {});

  @override
  Future<Duration?> get duration async {
    // 0.10 removed durationFuture; sync duration is set after setFilePath.
    final known = _player.duration;
    if (known != null) {
      return known;
    }
    return _player.durationStream.first;
  }

  @override
  Future<bool> get isPlaying async => _player.playing;

  @override
  Future<void> load({required String path, required double startSeconds}) async {
    // Do not stop() after ProcessingState.completed: on macOS AVFoundation /
    // just_audio, stop()+setFilePath+play hangs forever (album track advance).
    // setFilePath replaces the source and clears completed.
    await _clearStaged();
    // SoundCloud HLS AAC is multi-sidx fMP4; ExoPlayer cannot seek it.
    // Remux in place once (download path also remuxes when ffmpeg exists).
    await ensureSeekableAudio(path, onRemuxBusy: onRemuxBusy);
    final playable = await _pathForDecoder(path);
    _stagedPath = playable == path ? null : playable;
    try {
      await _player.setFilePath(playable);
    } catch (exc) {
      // macOS: Bluetooth route changes can leave AVFoundation unable to open
      // once; a short delay + retry recovers without a full app restart.
      debugPrint('decode setFilePath failed, retrying: $exc');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await _player.setFilePath(playable);
    }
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
      // Some origin MP3s (e.g. hearthis) pad kilobytes of zeros before the
      // first MPEG frame; 16 bytes is not enough and defaulted to .m4a.
      final header = await raf.read(_sniffWindowBytes);
      return extensionForAudioHeader(header);
    } finally {
      await raf.close();
    }
  }
}

/// Bytes read from the blob start when staging a typed symlink for AVFoundation.
const int _sniffWindowBytes = 8192;

/// Exposed for tests — map file-prefix bytes to a decoder-friendly suffix.
String extensionForAudioHeader(Uint8List header) {
  final atStart = _extensionAt(header, 0);
  if (atStart != null) {
    return atStart;
  }
  // Leading zero padding (hearthis MP3s): skip nulls, then re-sniff.
  var i = 0;
  while (i < header.length && header[i] == 0) {
    i++;
  }
  if (i > 0 && i < header.length) {
    final afterPad = _extensionAt(header, i);
    if (afterPad != null) {
      return afterPad;
    }
  }
  // Non-zero junk before the first frame: still accept a validated MPEG sync.
  for (var j = 1; j < header.length - 2; j++) {
    if (_looksLikeMpegFrame(header, j)) {
      return '.mp3';
    }
  }
  return '.m4a';
}

String? _extensionAt(Uint8List header, int offset) {
  final n = header.length - offset;
  if (n >= 4 &&
      header[offset] == 0x1a &&
      header[offset + 1] == 0x45 &&
      header[offset + 2] == 0xdf &&
      header[offset + 3] == 0xa3) {
    return '.webm';
  }
  if (n >= 8) {
    final box = String.fromCharCodes(header.sublist(offset + 4, offset + 8));
    if (box == 'ftyp') {
      return '.m4a';
    }
  }
  if (n >= 3) {
    final id3 = String.fromCharCodes(header.sublist(offset, offset + 3));
    if (id3 == 'ID3') {
      return '.mp3';
    }
  }
  if (n >= 4 && _looksLikeMpegFrame(header, offset)) {
    return '.mp3';
  }
  if (n >= 4) {
    final magic = String.fromCharCodes(header.sublist(offset, offset + 4));
    if (magic == 'RIFF') {
      return '.wav';
    }
    if (magic == 'OggS') {
      return '.ogg';
    }
    if (magic == 'fLaC') {
      return '.flac';
    }
  }
  return null;
}

/// MPEG-1/2 Layer frame sync with reserved-field rejection (cuts random FF noise).
bool _looksLikeMpegFrame(Uint8List data, int i) {
  if (i + 2 >= data.length) {
    return false;
  }
  final b0 = data[i];
  final b1 = data[i + 1];
  final b2 = data[i + 2];
  if (b0 != 0xff || (b1 & 0xe0) != 0xe0) {
    return false;
  }
  final version = (b1 >> 3) & 0x03;
  final layer = (b1 >> 1) & 0x03;
  if (version == 0x01 || layer == 0x00) {
    return false;
  }
  final bitrate = (b2 >> 4) & 0x0f;
  final sampling = (b2 >> 2) & 0x03;
  if (bitrate == 0x0f || sampling == 0x03) {
    return false;
  }
  return true;
}
