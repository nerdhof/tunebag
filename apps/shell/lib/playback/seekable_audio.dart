import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../device_music_dir.dart';

/// ISO-BMFF `sidx` fourcc — more than one means multi-index fragmented MP4
/// (SoundCloud HLS AAC), which ExoPlayer cannot seek.
const _sidxFourcc = [0x73, 0x69, 0x64, 0x78]; // sidx

/// True when [path] has more than one `sidx` atom (needs progressive remux).
@visibleForTesting
Future<bool> needsSeekableRemux(String path) async {
  final file = File(path);
  if (!await file.exists()) {
    return false;
  }
  // Stream scan — Pingipung podcasts are ~70MB; avoid loading whole file.
  final raf = await file.open();
  try {
    var count = 0;
    final chunk = Uint8List(256 * 1024);
    var carry = <int>[];
    while (true) {
      final n = await raf.readInto(chunk);
      if (n <= 0) {
        break;
      }
      final bytes = n == chunk.length ? chunk : Uint8List.sublistView(chunk, 0, n);
      final window = carry.isEmpty
          ? bytes
          : Uint8List.fromList([...carry, ...bytes]);
      for (var i = 0; i + 4 <= window.length; i++) {
        if (window[i] == _sidxFourcc[0] &&
            window[i + 1] == _sidxFourcc[1] &&
            window[i + 2] == _sidxFourcc[2] &&
            window[i + 3] == _sidxFourcc[3]) {
          count++;
          if (count > 1) {
            return true;
          }
        }
      }
      // Keep last 3 bytes so a fourcc spanning chunks is still found.
      carry = window.length >= 3
          ? window.sublist(window.length - 3).toList()
          : window.toList();
    }
    return false;
  } finally {
    await raf.close();
  }
}

/// Remux multi-`sidx` fMP4 in place so decode can seek. No-op when already
/// progressive or remux is unavailable. Failures are logged and ignored.
Future<void> ensureSeekableAudio(String path) async {
  try {
    if (!await needsSeekableRemux(path)) {
      return;
    }
    debugPrint('seekable remux: multi-sidx detected at $path');
    if (Platform.isAndroid) {
      await _remuxAndroid(path);
      return;
    }
    await _remuxFfmpeg(path);
  } catch (exc, stack) {
    debugPrint('seekable remux failed (playing original): $exc\n$stack');
  }
}

Future<void> _remuxAndroid(String path) async {
  const channel = MethodChannel(kDevicePathsChannel);
  final ok = await channel.invokeMethod<bool>('ensureSeekableAudio', {
    'path': path,
  });
  if (ok == true) {
    debugPrint('seekable remux: Android MediaMuxer rewrote $path');
  }
}

Future<void> _remuxFfmpeg(String path) async {
  final ffmpeg = Platform.environment['TUNEBAG_FFMPEG']?.trim();
  final bin = (ffmpeg != null && ffmpeg.isNotEmpty) ? ffmpeg : 'ffmpeg';
  final dir = p.dirname(path);
  final base = p.basename(path);
  final tmp = p.join(dir, '.$base.tunebag-remux.tmp.m4a');
  final result = await Process.run(bin, [
    '-y',
    '-i',
    path,
    '-c',
    'copy',
    '-movflags',
    '+faststart',
    tmp,
  ]);
  if (result.exitCode != 0) {
    try {
      await File(tmp).delete();
    } catch (_) {}
    throw StateError(
      'ffmpeg remux exit ${result.exitCode}: ${result.stderr}',
    );
  }
  final out = File(tmp);
  if (!await out.exists()) {
    throw StateError('ffmpeg remux produced no output');
  }
  // Atomic replace when possible.
  try {
    await out.rename(path);
  } on FileSystemException {
    await out.copy(path);
    await out.delete();
  }
  debugPrint('seekable remux: ffmpeg rewrote $path');
}
