import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../device_music_dir.dart';

/// ISO-BMFF `sidx` fourcc — more than one means multi-index fragmented MP4
/// (SoundCloud HLS AAC), which ExoPlayer cannot seek.
const _sidxFourcc = [0x73, 0x69, 0x64, 0x78]; // sidx

const _sidecarSuffix = '.tunebag-seekable';

/// Paths confirmed seekable this process (L1; sidecars are durable).
final Set<String> _seekableMemory = {};

/// Clears the in-process seekable cache (tests).
@visibleForTesting
void clearSeekableMemoryCache() => _seekableMemory.clear();

/// Sidecar path for a music file (same directory, dot-prefixed).
@visibleForTesting
String seekableSidecarPath(String audioPath) {
  final dir = p.dirname(audioPath);
  final base = p.basename(audioPath);
  return p.join(dir, '.$base$_sidecarSuffix');
}

/// True when [header] looks like ISO-BMFF (`….ftyp` at offset 4).
@visibleForTesting
bool isIsoBmffFtyp(Uint8List header) {
  return header.length >= 8 &&
      header[4] == 0x66 && // f
      header[5] == 0x74 && // t
      header[6] == 0x79 && // y
      header[7] == 0x70; // p
}

/// True when [path] is an MP4/M4A candidate (has `ftyp`). Non-MP4 never needs remux.
@visibleForTesting
Future<bool> looksLikeMp4(String path) async {
  final file = File(path);
  if (!await file.exists()) {
    return false;
  }
  final raf = await file.open();
  try {
    final header = await raf.read(32);
    return isIsoBmffFtyp(header);
  } finally {
    await raf.close();
  }
}

@visibleForTesting
Future<bool> seekableSidecarValid(String path) async {
  final file = File(path);
  if (!await file.exists()) {
    return false;
  }
  final side = File(seekableSidecarPath(path));
  if (!await side.exists()) {
    return false;
  }
  try {
    final lines = (await side.readAsString()).trim().split('\n');
    if (lines.length < 2) {
      return false;
    }
    final size = int.tryParse(lines[0].trim());
    final mtimeMs = int.tryParse(lines[1].trim());
    if (size == null || mtimeMs == null) {
      return false;
    }
    final stat = await file.stat();
    return stat.size == size &&
        stat.modified.millisecondsSinceEpoch == mtimeMs;
  } catch (_) {
    return false;
  }
}

@visibleForTesting
Future<void> writeSeekableSidecar(String path) async {
  final file = File(path);
  if (!await file.exists()) {
    return;
  }
  final stat = await file.stat();
  final side = File(seekableSidecarPath(path));
  await side.writeAsString(
    '${stat.size}\n${stat.modified.millisecondsSinceEpoch}\n',
    flush: true,
  );
  _seekableMemory.add(path);
}

/// True when [path] has more than one `sidx` atom (needs progressive remux).
///
/// Callers should gate with [looksLikeMp4] first; this still no-ops on missing
/// files.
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
///
/// [onRemuxBusy] is invoked only around an actual remux (not probe/skip).
Future<void> ensureSeekableAudio(
  String path, {
  void Function(bool busy)? onRemuxBusy,
}) async {
  try {
    if (_seekableMemory.contains(path)) {
      return;
    }
    if (!await looksLikeMp4(path)) {
      _seekableMemory.add(path);
      return;
    }
    if (await seekableSidecarValid(path)) {
      _seekableMemory.add(path);
      return;
    }
    if (Platform.isAndroid) {
      await _ensureAndroid(path, onRemuxBusy: onRemuxBusy);
      return;
    }
    if (!await needsSeekableRemux(path)) {
      await writeSeekableSidecar(path);
      return;
    }
    debugPrint('seekable remux: multi-sidx detected at $path');
    onRemuxBusy?.call(true);
    try {
      await _remuxFfmpeg(path);
      await writeSeekableSidecar(path);
    } finally {
      onRemuxBusy?.call(false);
    }
  } catch (exc, stack) {
    debugPrint('seekable remux failed (playing original): $exc\n$stack');
    onRemuxBusy?.call(false);
  }
}

Future<void> _ensureAndroid(
  String path, {
  void Function(bool busy)? onRemuxBusy,
}) async {
  const channel = MethodChannel(kDevicePathsChannel);
  final needs = await channel.invokeMethod<bool>('needsSeekableAudio', {
    'path': path,
  });
  if (needs != true) {
    // Kotlin writes sidecar when progressive; refresh L1 either way.
    _seekableMemory.add(path);
    return;
  }
  debugPrint('seekable remux: multi-sidx detected at $path');
  onRemuxBusy?.call(true);
  try {
    final ok = await channel.invokeMethod<bool>('remuxSeekableAudio', {
      'path': path,
    });
    if (ok == true) {
      debugPrint('seekable remux: Android MediaMuxer rewrote $path');
    }
    _seekableMemory.add(path);
  } finally {
    onRemuxBusy?.call(false);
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
