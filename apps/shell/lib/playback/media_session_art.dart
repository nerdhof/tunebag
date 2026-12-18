import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Edge length for MediaSession album art (square, opaque).
///
/// Classic Bluetooth AVRCP BIP rescales whatever bitmap is in the session to
/// 200×200 JPEG. Matching the framework's ~320dp clamp keeps phone notification
/// quality without oversized parcels. See `.scratch/android-bt-cover-art/research.md`.
const int kMediaSessionArtEdge = 320;

/// Cache filename version — bump when the normalize pipeline changes.
const String kMediaSessionArtVersion = 'v2';

const ui.Color _kOpaqueBackdrop = ui.Color(0xFF000000);
const ui.Color _kPlaceholderFill = ui.Color(0xFF202020);

/// Returns a path to an opaque [edge]×[edge] centre-cropped PNG, or null on failure.
///
/// Always re-encodes (never returns [sourcePath]). [artKey] is the cover identity
/// (mix id), not a per-track media id.
Future<String?> prepareMediaSessionArt({
  required String sourcePath,
  required String artKey,
  int edge = kMediaSessionArtEdge,
  Directory? cacheDir,
}) async {
  final source = File(sourcePath);
  if (!await source.exists()) {
    return null;
  }
  try {
    final dir = cacheDir ?? await _mediaSessionArtCacheDir();
    await dir.create(recursive: true);
    final out = File(p.join(dir.path, _cachedArtFileName(artKey, edge)));

    if (await out.exists()) {
      final srcMtime = await source.lastModified();
      final outMtime = await out.lastModified();
      if (!srcMtime.isAfter(outMtime)) {
        return out.path;
      }
    }

    final bytes = await source.readAsBytes();
    if (bytes.isEmpty) {
      return null;
    }

    final pngBytes = await _normalizeToSquarePng(bytes, edge: edge);
    if (pngBytes == null) {
      return null;
    }
    await out.writeAsBytes(pngBytes, flush: true);
    return out.path;
  } catch (exc, stack) {
    debugPrint('prepareMediaSessionArt failed for $artKey: $exc\n$stack');
    return null;
  }
}

/// Solid opaque placeholder so every track has art (queue + Android 16 BT safety).
Future<String> mediaSessionPlaceholderArt({
  int edge = kMediaSessionArtEdge,
  Directory? cacheDir,
}) async {
  final dir = cacheDir ?? await _mediaSessionArtCacheDir();
  await dir.create(recursive: true);
  final out = File(
    p.join(dir.path, 'placeholder_${kMediaSessionArtVersion}_$edge.png'),
  );
  if (await out.exists()) {
    return out.path;
  }
  final pngBytes = await _solidSquarePng(edge: edge, color: _kPlaceholderFill);
  await out.writeAsBytes(pngBytes, flush: true);
  return out.path;
}

String _cachedArtFileName(String artKey, int edge) {
  final safeId = artKey.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  return '${safeId}_${kMediaSessionArtVersion}_$edge.png';
}

Future<Directory> _mediaSessionArtCacheDir() async {
  final base = await getTemporaryDirectory();
  return Directory(p.join(base.path, 'tunebag_media_session_art'));
}

Future<List<int>?> _normalizeToSquarePng(
  List<int> bytes, {
  required int edge,
}) async {
  final raw = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);

  // Probe native size, then decode with the shorter side ~2× edge (no upscale).
  final probe = await ui.instantiateImageCodec(raw);
  final probeFrame = await probe.getNextFrame();
  final srcW = probeFrame.image.width;
  final srcH = probeFrame.image.height;
  probeFrame.image.dispose();
  if (srcW <= 0 || srcH <= 0) {
    return null;
  }

  final shorter = math.min(srcW, srcH);
  final decodeTarget = math.min(shorter, edge * 2);
  final scale = decodeTarget / shorter;
  final decodeW = math.max(1, (srcW * scale).round());
  final decodeH = math.max(1, (srcH * scale).round());

  final codec = await ui.instantiateImageCodec(
    raw,
    targetWidth: decodeW,
    targetHeight: decodeH,
  );
  final frame = await codec.getNextFrame();
  final image = frame.image;

  final w = image.width.toDouble();
  final h = image.height.toDouble();
  final side = math.min(w, h);
  final src = ui.Rect.fromLTWH((w - side) / 2, (h - side) / 2, side, side);
  final dst = ui.Rect.fromLTWH(0, 0, edge.toDouble(), edge.toDouble());

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(dst, ui.Paint()..color = _kOpaqueBackdrop);
  canvas.drawImageRect(
    image,
    src,
    dst,
    ui.Paint()..filterQuality = ui.FilterQuality.high,
  );
  image.dispose();

  final picture = recorder.endRecording();
  final outImage = await picture.toImage(edge, edge);
  final png = await outImage.toByteData(format: ui.ImageByteFormat.png);
  outImage.dispose();
  if (png == null) {
    return null;
  }
  return png.buffer.asUint8List();
}

Future<List<int>> _solidSquarePng({
  required int edge,
  required ui.Color color,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, edge.toDouble(), edge.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(edge, edge);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}
