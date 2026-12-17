import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Square fill used when cover art is absent or failed to load.
///
/// Full-bleed muted square with the Tunebag note mark — same stems + falling
/// beam as the app icon, with normal noteheads below (the release out of the
/// bag, without the tote).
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
    final iconSize = width * 0.72;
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
        painter: _NotePictogramPainter(ink: ink),
      ),
    );
  }
}

/// Beamed eighth-note pair from the Tunebag mark (favicon stems + beam) with
/// oval heads instead of the tote.
///
/// Drawn opaque into a layer, then the muted [ink] alpha is applied once so
/// overlapping stem/beam/head joins do not stack brighter.
class _NotePictogramPainter extends CustomPainter {
  const _NotePictogramPainter({required this.ink});

  final Color ink;

  /// Favicon-space crop around stems + beam + heads (32×32 logo coords).
  /// Right head sits lower so both stems share the left stem's length
  /// (falling beam starts the right stem farther down).
  static const double _srcMinX = 5.8;
  static const double _srcMinY = 3.4;
  static const double _srcW = 15.4;
  static const double _srcH = 17.8;
  static const double _stemLen = 11.0;
  static const double _leftStemTop = 4.1;
  static const double _rightStemTop = 6.5;
  static const double _leftStemX = 9.5;
  // Tighter than favicon spacing (~11.6 → 9.6 between stem lefts).
  static const double _rightStemX = 19.1;
  static const double _stemW = 1.4;
  static const double _beamRightX = _rightStemX + _stemW;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint()..color = ink);

    final scale = math.min(size.width / _srcW, size.height / _srcH);
    final dx = (size.width - _srcW * scale) / 2;
    final dy = (size.height - _srcH * scale) / 2;
    canvas
      ..translate(dx, dy)
      ..scale(scale)
      ..translate(-_srcMinX, -_srcMinY);

    final fill = Paint()
      ..color = const Color(0xFF000000)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // Heavy falling beam (favicon shape, compressed horizontally).
    final beam = Path()
      ..moveTo(_leftStemX, 3.8)
      ..lineTo(_beamRightX, 6.5)
      ..lineTo(_beamRightX, 9.7)
      ..lineTo(_leftStemX, 7.0)
      ..close();
    canvas.drawPath(beam, fill);

    // Thin note stems — equal length; right foot drops with the beam.
    const leftBottom = _leftStemTop + _stemLen;
    const rightBottom = _rightStemTop + _stemLen;
    canvas.drawRect(
      const Rect.fromLTWH(_leftStemX, _leftStemTop, _stemW, _stemLen),
      fill,
    );
    canvas.drawRect(
      const Rect.fromLTWH(_rightStemX, _rightStemTop, _stemW, _stemLen),
      fill,
    );

    // Noteheads left of each stem foot (stems-up convention).
    _notehead(canvas, fill, stemLeft: _leftStemX, stemBottom: leftBottom);
    _notehead(canvas, fill, stemLeft: _rightStemX, stemBottom: rightBottom);

    canvas.restore();
  }

  static void _notehead(
    Canvas canvas,
    Paint paint, {
    required double stemLeft,
    required double stemBottom,
  }) {
    const headW = 5.4;
    const headH = 3.9;
    // Stem sits on the right edge of the oval.
    final cx = stemLeft - headW * 0.28;
    final cy = stemBottom - headH * 0.12;
    canvas.save();
    canvas
      ..translate(cx, cy)
      ..rotate(-0.38);
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: headW, height: headH),
      paint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _NotePictogramPainter oldDelegate) =>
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
