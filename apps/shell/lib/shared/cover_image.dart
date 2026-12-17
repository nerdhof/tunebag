import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Square fill used when cover art is absent or failed to load.
///
/// Full-bleed muted square with a vinyl pictogram (outer ring, opposite
/// reflection wedges, center label + spindle hole) — no tonearm.
class CoverMissing extends StatelessWidget {
  const CoverMissing({
    super.key,
    this.width = 48,
    this.height = 48,
    this.borderRadius = const BorderRadius.all(Radius.circular(4)),
  });

  final double width;
  final double height;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = scheme.surfaceContainerHighest;
    final ink = scheme.onSurfaceVariant.withValues(alpha: 0.45);
    final iconSize = width * 0.95;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: borderRadius,
      ),
      alignment: Alignment.center,
      child: CustomPaint(
        size: Size.square(iconSize),
        painter: _VinylPictogramPainter(ink: ink),
      ),
    );
  }
}

/// Flat vinyl disc: ring + two reflection wedges + label/spindle.
///
/// Drawn opaque into a layer, then the muted [ink] alpha is applied once so
/// overlapping wedges/label do not stack brighter in the middle.
class _VinylPictogramPainter extends CustomPainter {
  const _VinylPictogramPainter({required this.ink});

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint()..color = ink);

    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2;
    final stroke = Paint()
      ..color = const Color(0xFF000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.0, radius * 0.055)
      ..isAntiAlias = true;
    final fill = Paint()
      ..color = const Color(0xFF000000)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final discR = radius * 0.96;
    canvas.drawCircle(center, discR, stroke);

    // Equal opposite reflection wedges (mirrored so the open side sits
    // toward bottom-left, clearer under player transport controls).
    const sweep = 48 * math.pi / 180;
    _wedge(canvas, center, discR * 0.98, -70 * math.pi / 180, sweep, fill);
    _wedge(canvas, center, discR * 0.98, 110 * math.pi / 180, sweep, fill);

    final labelR = radius * 0.22;
    canvas.drawCircle(center, labelR, fill);
    // Spindle hole punches through the layer so the grey square shows.
    canvas.drawCircle(
      center,
      labelR * 0.28,
      Paint()
        ..blendMode = BlendMode.clear
        ..isAntiAlias = true,
    );

    canvas.restore();
  }

  static void _wedge(
    Canvas canvas,
    Offset center,
    double radius,
    double start,
    double sweep,
    Paint paint,
  ) {
    final path = Path()
      ..moveTo(center.dx, center.dy)
      ..arcTo(
        Rect.fromCircle(center: center, radius: radius),
        start,
        sweep,
        false,
      )
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _VinylPictogramPainter oldDelegate) =>
      oldDelegate.ink != ink;
}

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

  Widget get _defaultPlaceholder => CoverMissing(
        width: widget.width,
        height: widget.height,
        borderRadius: widget.borderRadius,
      );

  @override
  Widget build(BuildContext context) {
    final placeholder = widget.placeholder ?? _defaultPlaceholder;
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
                widget.placeholder ?? _defaultPlaceholder,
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
