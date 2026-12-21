import 'dart:async';

import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import 'cover_image.dart';

/// Cover thumbnail; the cover path is looked up once per id.
///
/// When [hasCover] is true but the first [coverPath] / [artistCoverPath] returns
/// null (background ensure still running), a Mixes/Intents/Player section notice
/// retries the lookup so Catalog headers fill without scrolling remounts.
class CoverThumb extends StatefulWidget {
  const CoverThumb({
    super.key,
    required this.core,
    required this.hasCover,
    this.mixId,
    this.artistId,
    this.size = 40,
  }) : assert(
          (mixId != null) != (artistId != null),
          'Provide exactly one of mixId or artistId',
        );

  final DeviceCoreClient core;

  /// Release cover id (mutually exclusive with [artistId]).
  final String? mixId;

  /// Artist image id (mutually exclusive with [mixId]).
  final String? artistId;

  final bool hasCover;

  /// Square edge length (Playlog default 40; Catalog uses 48).
  final double size;

  @override
  State<CoverThumb> createState() => _CoverThumbState();
}

class _CoverThumbState extends State<CoverThumb> {
  Future<String?>? _path;
  StreamSubscription<String>? _notices;
  var _awaitingPath = false;

  @override
  void initState() {
    super.initState();
    _load(notify: false);
    _notices = widget.core.sectionNotices().listen(_onSectionNotice);
  }

  @override
  void dispose() {
    unawaited(_notices?.cancel() ?? Future<void>.value());
    _notices = null;
    super.dispose();
  }

  @override
  void didUpdateWidget(CoverThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mixId != widget.mixId ||
        oldWidget.artistId != widget.artistId ||
        oldWidget.hasCover != widget.hasCover) {
      _load();
    }
  }

  void _onSectionNotice(String section) {
    if (!_awaitingPath || !widget.hasCover || !mounted) {
      return;
    }
    if (section != 'mixes' &&
        section != 'intents' &&
        section != 'player') {
      return;
    }
    _load();
  }

  void _load({bool notify = true}) {
    if (!widget.hasCover) {
      _path = null;
      _awaitingPath = false;
      if (notify && mounted) {
        setState(() {});
      }
      return;
    }
    final artistId = widget.artistId;
    final future = artistId != null
        ? widget.core.artistCoverPath(artistId)
        : widget.core.coverPath(widget.mixId!);
    _awaitingPath = true;
    _path = future.then((path) {
      final ok = path != null && path.isNotEmpty;
      if (mounted) {
        _awaitingPath = !ok;
      }
      return path;
    });
    if (notify && mounted) {
      setState(() {});
    }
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
