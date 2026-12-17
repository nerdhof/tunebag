import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Max edge for MediaSession album art bitmaps.
///
/// Notification art is same-process; Bluetooth AVRCP copies metadata across the
/// binder (~1MB). audio_service also attaches the bitmap twice (ALBUM_ART +
/// DISPLAY_ICON), so decoded size must stay well under that limit.
const int kMediaSessionArtMaxEdge = 256;

/// Returns a path suitable for [MediaItem.artUri]: a PNG whose longest edge is
/// at most [maxEdge], or [sourcePath] when already small / resize fails.
Future<String?> prepareMediaSessionArt({
  required String sourcePath,
  required String mediaId,
  int maxEdge = kMediaSessionArtMaxEdge,
  Directory? cacheDir,
}) async {
  final source = File(sourcePath);
  if (!await source.exists()) {
    return null;
  }
  try {
    final bytes = await source.readAsBytes();
    if (bytes.isEmpty) {
      return null;
    }
    final probe = await ui.instantiateImageCodec(bytes);
    final probeFrame = await probe.getNextFrame();
    final srcW = probeFrame.image.width;
    final srcH = probeFrame.image.height;
    probeFrame.image.dispose();

    final longest = math.max(srcW, srcH);
    if (longest <= maxEdge) {
      return sourcePath;
    }

    final scale = maxEdge / longest;
    final targetW = math.max(1, (srcW * scale).round());
    final targetH = math.max(1, (srcH * scale).round());
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: targetW,
      targetHeight: targetH,
    );
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (png == null) {
      return sourcePath;
    }

    final dir = cacheDir ?? await _mediaSessionArtCacheDir();
    await dir.create(recursive: true);
    // Sanitize id for a single path segment.
    final safeId = mediaId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final out = File(p.join(dir.path, '$safeId.png'));
    await out.writeAsBytes(png.buffer.asUint8List(), flush: true);
    return out.path;
  } catch (exc, stack) {
    debugPrint('prepareMediaSessionArt failed for $mediaId: $exc\n$stack');
    return sourcePath;
  }
}

Future<Directory> _mediaSessionArtCacheDir() async {
  final base = await getTemporaryDirectory();
  return Directory(p.join(base.path, 'tunebag_media_session_art'));
}
