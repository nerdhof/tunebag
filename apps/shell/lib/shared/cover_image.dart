import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Renders Tunebag cover blobs (extensionless JPEG/PNG) via raw bytes.
class CoverImage extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _readBytes(path),
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null || bytes.isEmpty) {
          return placeholder ?? Icon(Icons.album, size: width);
        }
        return ClipRRect(
          borderRadius: borderRadius,
          child: Image.memory(
            bytes,
            width: width,
            height: height,
            fit: fit,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) =>
                placeholder ?? Icon(Icons.broken_image, size: width),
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
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }
}
