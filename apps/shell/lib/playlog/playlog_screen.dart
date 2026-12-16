import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/annotate_kit.dart';
import '../shared/cover_thumb.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'playlog_controller.dart';

/// Playlog paints only from [PlaylogController] (hub-driven); there is no
/// manual refresh.
///
/// Like every other surface, the screen owns its controller (build in
/// `didChangeDependencies`, `start()` once, `dispose()` with the screen). The
/// hub comes from `ShellViewHubScope.of(context)`; [hub] is a test override.
class PlaylogScreen extends StatefulWidget {
  const PlaylogScreen({
    super.key,
    required this.core,
    required this.playback,
    this.hub,
  });

  final DeviceCoreClient core;
  final ShellPlaybackController playback;
  final ShellViewHub? hub;

  @override
  State<PlaylogScreen> createState() => _PlaylogScreenState();
}

class _PlaylogScreenState extends State<PlaylogScreen> {
  PlaylogController? _controller;
  PlaylogController get _c => _controller!;

  final ScrollController _scroll = ScrollController();
  final GlobalKey _homeRowKey = GlobalKey();

  /// Snapshot intent id last used for −2 home land (companion parity).
  String? _scrollIntentId;

  /// Caps layout retries so a missing home row cannot spin forever.
  int _landRetries = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) {
      return;
    }
    _controller = PlaylogController(
      core: widget.core,
      playback: widget.playback,
      hub: widget.hub ?? ShellViewHubScope.of(context),
    )..addListener(_onChanged);
    unawaited(_c.start());
  }

  @override
  void dispose() {
    _scroll.dispose();
    _controller
      ?..removeListener(_onChanged)
      ..dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
    _scheduleScrollSync();
    final error = _c.lastError;
    if (error != null) {
      _c.clearError();
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(error)));
    }
  }

  /// Companion: −2, else −1, else 0 (playing/paused), else +1 (idle upcoming), else first.
  static int? _defaultHomeOffset(List<PlaylogRowView> rows) {
    for (final offset in const [-2, -1, 0, 1]) {
      if (rows.any((row) => row.offset == offset)) {
        return offset;
      }
    }
    return rows.isEmpty ? null : rows.first.offset;
  }

  void _scheduleScrollSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _syncScroll();
    });
  }

  void _syncScroll() {
    final rows = _c.rows;
    final snapIntent = _c.snapshotIntentId;
    if (rows.isEmpty || snapIntent == null) {
      return;
    }

    // ScrollController keeps the pane position across same-intent hub
    // repaints; only re-land when the applied snapshot Intent changes.
    if (snapIntent == _scrollIntentId) {
      return;
    }

    if (_landDefault(rows)) {
      _scrollIntentId = snapIntent;
      _landRetries = 0;
      return;
    }

    if (_landRetries >= 8) {
      _scrollIntentId = snapIntent;
      _landRetries = 0;
      return;
    }
    _landRetries++;
    _scheduleScrollSync();
  }

  /// Scroll so the home row (−2 fallback chain) sits at the top of the list.
  /// Returns false if layout is not ready yet.
  bool _landDefault(List<PlaylogRowView> rows) {
    if (!_scroll.hasClients) {
      return false;
    }
    final homeOffset = _defaultHomeOffset(rows);
    if (homeOffset == null) {
      return false;
    }
    final homeIndex = rows.indexWhere((row) => row.offset == homeOffset);
    final target = _homeRowKey.currentContext?.findRenderObject();
    if (target == null || !target.attached) {
      return false;
    }
    final viewport = RenderAbstractViewport.maybeOf(target);
    if (viewport == null) {
      return false;
    }
    final reveal = viewport.getOffsetToReveal(target, 0);
    final max = _scroll.position.maxScrollExtent;
    // Before children have real extents, reveal stays at 0 even when the home
    // row is not the first — retry until layout catches up.
    if (homeIndex > 0 && max < 1) {
      return false;
    }
    final next = reveal.offset.clamp(0.0, max);
    if (homeIndex > 0 && next < 1 && max >= 1) {
      return false;
    }
    if ((_scroll.offset - next).abs() >= 1) {
      _scroll.jumpTo(next);
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _c.rows;
    final homeOffset = _defaultHomeOffset(rows);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Toolbar(controller: _c),
        Expanded(
          // Column (not ListView) so every row mounts — lazy slivers leave the
          // −2 home key without a context when it starts below the fold
          // (window is past≤20 + upcoming≤50).
          child: SingleChildScrollView(
            controller: _scroll,
            child: Column(
              children: [
                for (final row in rows)
                  KeyedSubtree(
                    // Offset is part of the key: fillup may re-queue a Played/Skipped
                    // Release into upcoming while it still has a past row (same mix id).
                    key: row.offset == homeOffset
                        ? _homeRowKey
                        : ValueKey<String>('playlog-${row.id}@${row.offset}'),
                    child: _PlaylogRowTile(
                      core: widget.core,
                      controller: _c,
                      row: row,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// `[Focus intent select] [▶ Play intent]` (UI-ACTIONS Playlog Filters).
class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.controller});

  final PlaylogController controller;

  @override
  Widget build(BuildContext context) {
    final intents = controller.intents;
    final playing = controller.playing;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              hint: const Text('Intent'),
              value: intents.any((i) => i.id == controller.intentId)
                  ? controller.intentId
                  : null,
              items: [
                for (final intent in intents)
                  DropdownMenuItem(
                    value: intent.id,
                    child: Text(
                      intent.name.isEmpty ? intent.id : intent.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (id) {
                if (id != null) {
                  controller.selectIntent(id);
                }
              },
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: playing ? 'Pause' : 'Play intent',
            onPressed: controller.intentId == null ? null : controller.playIntentOrPause,
            icon: Icon(playing ? Icons.pause : Icons.play_arrow),
          ),
        ],
      ),
    );
  }
}

class _PlaylogRowTile extends StatelessWidget {
  const _PlaylogRowTile({
    required this.core,
    required this.controller,
    required this.row,
  });

  final DeviceCoreClient core;
  final PlaylogController controller;
  final PlaylogRowView row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final greyed = row.dropPending;
    final muted = row.muted || greyed;
    final textStyle = TextStyle(
      color: muted ? theme.disabledColor : null,
      decoration: row.rejectKind == PlaylogRejectKind.none
          ? null
          : TextDecoration.lineThrough,
    );
    final offset = row.offset;
    final offsetLabel = row.canDrop || row.dropPending
        ? _DropButton(
            offset: offset,
            enabled: row.canDrop,
            onDrop: () => controller.dropFromSequence(row.id),
          )
        : Text(offset >= 0 ? '+$offset' : '$offset');
    return Opacity(
      opacity: greyed ? 0.4 : 1,
      child: ListTile(
        isThreeLine: true,
        minLeadingWidth: 88,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            offsetLabel,
            const SizedBox(width: 4),
            CoverThumb(
              core: core,
              mixId: row.id,
              hasCover: row.data['has_cover'] == true,
            ),
          ],
        ),
        title: Text(row.releaseLabel, style: textStyle),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _StatusLine(row: row),
            AnnotateKit(
              mix: row.data,
              editorSection: ShellSection.playlog,
              onRate: (stars) => controller.rate(row.id, stars),
              onTag: (tag) => controller.tag(row.id, tag),
              onUntag: (tag) => controller.untag(row.id, tag),
              suggestTags: controller.suggestTags,
              onReject: () => controller.reject(row.id),
              onUnreject: () => controller.unreject(row.id),
            ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (row.isPast && row.canPlay)
              IconButton(
                tooltip: 'Play previous',
                icon: const Icon(Icons.skip_previous),
                onPressed: () => controller.playRow(row),
              ),
            if (row.playing)
              IconButton(
                tooltip: 'Pause',
                icon: const Icon(Icons.pause),
                onPressed: controller.pauseCurrent,
              )
            else if (row.canPlay && !row.isPast)
              IconButton(
                tooltip: 'Play',
                icon: const Icon(Icons.play_arrow),
                onPressed: () => controller.playRow(row),
              ),
          ],
        ),
      ),
    );
  }
}

/// Length/Cache stack line: companion-style download progress (MB + bar) when
/// filling; otherwise the Cache glyph (+ size for Soft Rejected / cached).
class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.row});

  final PlaylogRowView row;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    if (row.isDownloading) {
      final pct = row.downloadPercent;
      return Tooltip(
        message: row.cacheError ?? row.statusGlyph,
        child: SizedBox(
          width: 88,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(row.progressLabel, style: style),
              const SizedBox(height: 2),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: pct == null ? null : pct / 100,
                  minHeight: 3,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final glyph = row.statusGlyph;
    if (glyph.isEmpty) {
      return const SizedBox.shrink();
    }
    final size = row.showSize && row.sizeBytes != null
        ? formatCacheBytes(row.sizeBytes!)
        : null;
    final text = [glyph, if (size != null) size].join(' ');
    return Tooltip(
      message: row.cacheError ?? '',
      child: Text(text, style: style),
    );
  }
}

/// Upcoming `#` with confirm-click Drop (⊖ → 💥).
class _DropButton extends StatefulWidget {
  const _DropButton({
    required this.offset,
    required this.enabled,
    required this.onDrop,
  });

  final int offset;
  final bool enabled;
  final Future<void> Function() onDrop;

  @override
  State<_DropButton> createState() => _DropButtonState();
}

class _DropButtonState extends State<_DropButton> {
  bool _armed = false;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: widget.enabled
          ? () async {
              if (!_armed) {
                setState(() => _armed = true);
                return;
              }
              setState(() => _armed = false);
              await widget.onDrop();
            }
          : null,
      child: Text(
        _armed ? '💥' : '⊖ +${widget.offset}',
        semanticsLabel:
            _armed ? 'Confirm Drop from sequence' : 'Drop from sequence',
      ),
    );
  }
}
