import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import 'cover_image.dart';

/// Cover thumbnail; the cover path is looked up once per Release (hub-driven
/// rebuilds must not refetch it while [mixId] / [hasCover] stay the same).
class CoverThumb extends StatefulWidget {
  const CoverThumb({
    super.key,
    required this.core,
    required this.mixId,
    required this.hasCover,
    this.size = 40,
  });

  final DeviceCoreClient core;
  final String mixId;
  final bool hasCover;

  /// Square edge length (Playlog default 40; Catalog uses 48).
  final double size;

  @override
  State<CoverThumb> createState() => _CoverThumbState();
}

class _CoverThumbState extends State<CoverThumb> {
  Future<String?>? _path;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CoverThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mixId != widget.mixId ||
        oldWidget.hasCover != widget.hasCover) {
      _load();
    }
  }

  void _load() {
    _path = widget.hasCover ? widget.core.coverPath(widget.mixId) : null;
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    final placeholder = CoverMissing(
      width: widget.size,
      height: widget.size,
    );
    if (path == null) {
      return placeholder;
    }
    return FutureBuilder<String?>(
      future: path,
      builder: (context, snap) {
        final data = snap.data;
        if (data == null || data.isEmpty) {
          return placeholder;
        }
        return CoverImage(
          path: data,
          width: widget.size,
          height: widget.size,
        );
      },
    );
  }
}
