import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Renders Tunebag cover blobs (extensionless JPEG/PNG) via raw bytes.
///
/// Caches the read [Future] across rebuilds (a new future every [build] would
/// re-read disk and stack decodes). Decodes at thumbnail pixel size via
/// [Image.memory] `cacheWidth` / `cacheHeight` so full 640² PNG bitmaps are
/// not retained for 40–56px thumbs.
class CoverImage extends StatefulWidget {
  const CoverImage({
    super.key,
    required this.path,
    this.width = 48,
    this.height = 48,
    this.fit = BoxFit.cover,
    this.borderRadius = const BorderRadius.all(Radius.circular(4)),
    this.placeholder,
  });

  final String path;
  final double width;
  final double height;
  final BoxFit fit;
  final BorderRadius borderRadius;
  final Widget? placeholder;

  @override
  State<CoverImage> createState() => _CoverImageState();
}

class _CoverImageState extends State<CoverImage> {
  Future<Uint8List?>? _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = _readBytes(widget.path);
  }

  @override
  void didUpdateWidget(CoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _bytes = _readBytes(widget.path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final placeholder =
        widget.placeholder ?? Icon(Icons.album, size: widget.width);
    final future = _bytes;
    if (future == null) {
      return placeholder;
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cacheW = (widget.width * dpr).round().clamp(1, 512);
    final cacheH = (widget.height * dpr).round().clamp(1, 512);
    return FutureBuilder<Uint8List?>(
      future: future,
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null || bytes.isEmpty) {
          return placeholder;
        }
        return ClipRRect(
          borderRadius: widget.borderRadius,
          child: Image.memory(
            bytes,
            width: widget.width,
            height: widget.height,
            cacheWidth: cacheW,
            cacheHeight: cacheH,
            fit: widget.fit,
            gaplessPlayback: true,
            filterQuality: FilterQuality.low,
            errorBuilder: (_, __, ___) =>
                widget.placeholder ??
                Icon(Icons.broken_image, size: widget.width),
          ),
        );
      },
    );
  }

  static Future<Uint8List?> _readBytes(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) {
        return null;
      }
      // Guard: cover files are images (≤~2MB here). Never slurpan audio blob.
      final len = await file.length();
      if (len > 5 * 1024 * 1024) {
        debugPrint(
          'CoverImage refusing oversized path ($len bytes): $path',
        );
        return null;
      }
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }
}
