import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/action_menu.dart';
import '../shared/annotate_kit.dart';
import '../shared/cover_image.dart';
import '../shared/cover_thumb.dart';
import '../shared/focus_toolbar.dart';
import '../shared/platform_source_link.dart';
import '../shared/swipe_actions.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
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

  /// When set, the next Intent-change paint restores this offset instead of
  /// re-landing −2 (⇄ Focus from a past row — keep the clicked Release in view).
  double? _preserveScrollOffset;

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

    final preserve = _preserveScrollOffset;
    if (preserve != null) {
      if (_restorePreservedScroll(preserve)) {
        _preserveScrollOffset = null;
        _scrollIntentId = snapIntent;
        _landRetries = 0;
        return;
      }
      if (_landRetries >= 8) {
        _preserveScrollOffset = null;
        _scrollIntentId = snapIntent;
        _landRetries = 0;
        return;
      }
      _landRetries++;
      _scheduleScrollSync();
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

  /// ⇄ Focus: keep pane scroll so the clicked past Release stays put while
  /// upcoming Sequence rows swap under/above the fold.
  void _focusSwitchKeepingScroll(PlaylogRowView row) {
    if (_scroll.hasClients) {
      _preserveScrollOffset = _scroll.offset;
    }
    unawaited(_c.focusSwitchIntent(row));
  }

  /// Restore [offset] after an Intent switch (clamped). False until the
  /// scrollable has a real extent (same retry pattern as [_landDefault]).
  bool _restorePreservedScroll(double offset) {
    if (!_scroll.hasClients) {
      return false;
    }
    final max = _scroll.position.maxScrollExtent;
    // Empty → full Sequence: wait until Column laid out past a stub extent.
    if (max < 1 && _c.rows.length > 1) {
      return false;
    }
    final next = offset.clamp(0.0, max);
    if ((_scroll.offset - next).abs() >= 1) {
      _scroll.jumpTo(next);
    }
    return true;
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
    final wide =
        MediaQuery.sizeOf(context).width >= kShellWideBreakpoint;
    final toolbar = FocusToolbar(
      filters: _PlaylogFocusFilters(controller: _c),
    );
    // Column (not ListView) so every row mounts — lazy slivers leave the
    // −2 home key without a context when it starts below the fold
    // (window is past≤20 + upcoming≤99).
    final list = Expanded(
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
                  onFocusSwitchIntent: _focusSwitchKeepingScroll,
                ),
              ),
            if (_c.upcomingTruncated)
              _PlaylogUpcomingOverflow(
                remaining: _c.upcomingRemaining,
              ),
          ],
        ),
      ),
    );
    // Wide: toolbar above the list; narrow: below (above Player / bottom nav).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: wide ? [toolbar, list] : [list, toolbar],
    );
  }
}

/// Focus intent select + Play intent ▶/⏸ (UI-ACTIONS Playlog Filters).
class _PlaylogFocusFilters extends StatelessWidget {
  const _PlaylogFocusFilters({required this.controller});

  final PlaylogController controller;

  @override
  Widget build(BuildContext context) {
    final intents = controller.intents;
    final labelStyle = Theme.of(context).textTheme.bodySmall;
    final scheme = Theme.of(context).colorScheme;
    final h = shellToolbarControlHeight(context);
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            key: const Key('playlog-intent-pill'),
            height: h,
            child: DecoratedBox(
              decoration: BoxDecoration(
                // Same grey as FocusToolbar / PlayerBar so the pill doesn’t flash.
                color: scheme.surfaceContainerHigh,
                border: Border.all(color: scheme.outline),
                borderRadius: BorderRadius.circular(h / 2),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    isDense: true,
                    iconSize: 20,
                    dropdownColor: scheme.surfaceContainerHigh,
                    style: labelStyle?.copyWith(color: scheme.onSurface),
                    hint: Text('Intent', style: labelStyle),
                    value: intents.any((i) => i.id == controller.intentId)
                        ? controller.intentId
                        : null,
                    items: [
                      for (final intent in intents)
                        DropdownMenuItem(
                          value: intent.id,
                          child: Text(
                            intent.name.isEmpty ? intent.id : intent.name,
                            style: labelStyle,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: intents.isEmpty
                        ? null
                        : (id) {
                            if (id != null) {
                              unawaited(controller.selectIntent(id));
                            }
                          },
                  ),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          height: h,
          width: h,
          child: IconButton(
            tooltip: controller.playing ? 'Pause' : 'Play intent',
            icon: Icon(
              controller.playing ? Icons.pause : Icons.play_arrow,
            ),
            iconSize: 20,
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: controller.intentId == null
                ? null
                : () => unawaited(controller.playIntentOrPause()),
          ),
        ),
      ],
    );
  }
}

/// Truncation footer when core cut upcoming past the 99-offset window.
///
/// Mirrors Intent sequence overflow: `…` in the index column, cover placeholder,
/// and `N more release(s)`.
class _PlaylogUpcomingOverflow extends StatelessWidget {
  const _PlaylogUpcomingOverflow({required this.remaining});

  final int remaining;

  static const double _offsetWidth = 72.0;
  static const double _coverGap = 8.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = remaining > 0
        ? '$remaining more ${remaining == 1 ? 'release' : 'releases'}'
        : 'more releases';
    return Padding(
      key: const Key('playlog-upcoming-overflow'),
      padding: const EdgeInsets.only(right: 12, top: 6, bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _offsetWidth,
            height: _PlaylogCoverTransport.size,
            child: Align(
              alignment: Alignment.topRight,
              child: Text(
                '…',
                textAlign: TextAlign.right,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          const SizedBox(width: _coverGap),
          const CoverMissing(
            width: _PlaylogCoverTransport.size,
            height: _PlaylogCoverTransport.size,
          ),
          const SizedBox(width: _coverGap),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

void _onPlaylogCoverMenu(
  PlaylogController controller,
  PlaylogRowView row,
  String value, {
  void Function(PlaylogRowView row)? onFocusSwitchIntent,
}) {
  switch (value) {
    case 'play_now':
      unawaited(controller.playNow(row));
    case 'previous':
      unawaited(controller.playRow(row));
    case 'focus_intent':
      if (onFocusSwitchIntent != null) {
        onFocusSwitchIntent(row);
      } else {
        unawaited(controller.focusSwitchIntent(row));
      }
    case 'enqueue_front':
      unawaited(
        controller.queueOnBrowsedIntent(mixId: row.id, position: 'front'),
      );
    case 'enqueue_back':
      unawaited(
        controller.queueOnBrowsedIntent(mixId: row.id, position: 'back'),
      );
    case 'play':
      unawaited(controller.resumeCurrent());
    case 'pause':
      unawaited(controller.pauseCurrent());
    case 'mark_played':
      unawaited(controller.markPlayedCurrent());
    case 'stop':
      unawaited(controller.stopCurrent());
    case 'skip':
      unawaited(controller.skipCurrent());
  }
}

/// Long-press menu entries for a Playlog cover by sequence [offset].
List<PopupMenuEntry<String>> playlogCoverActionItems({
  required int offset,
  required bool canPlay,
  required bool livePlaying,
  required String? listeningMode,
  bool canSwitchIntent = false,
  bool canPrevious = false,
  bool canEnqueue = true,
}) {
  if (offset <= -1) {
    // Past: Previous-restore or ⇄ Focus — never Play now (core refuses Played/Skipped).
    if (canSwitchIntent) {
      return [
        actionMenuItem(
          value: 'focus_intent',
          icon: Icons.swap_horiz,
          label: 'Focus intent',
        ),
      ];
    }
    return [
      if (canPrevious)
        actionMenuItem(
          value: 'previous',
          icon: Icons.skip_previous,
          label: 'Play previous',
        ),
      if (canEnqueue)
        actionMenuQueueItem(
          value: 'enqueue_front',
          label: 'Enqueue front',
        ),
      if (canEnqueue)
        actionMenuQueueItem(
          value: 'enqueue_back',
          label: 'Enqueue back',
        ),
    ];
  }
  if (offset == 0) {
    final mode = listeningMode ?? (livePlaying ? 'playing' : 'stopped');
    final isPlaying = mode == 'playing' || livePlaying;
    return [
      actionMenuItem(
        value: 'play',
        icon: Icons.play_arrow,
        label: 'Play',
        enabled: !isPlaying,
      ),
      actionMenuItem(
        value: 'pause',
        icon: Icons.pause,
        label: 'Pause',
        enabled: isPlaying,
      ),
      actionMenuItem(
        value: 'mark_played',
        icon: Icons.done_all,
        label: 'Mark played',
      ),
      actionMenuItem(
        value: 'stop',
        icon: Icons.stop,
        label: 'Stop',
      ),
      actionMenuItem(
        value: 'skip',
        icon: Icons.skip_next,
        label: 'Skip',
      ),
    ];
  }
  if (offset == 1) {
    return [
      actionMenuItem(
        value: 'play_now',
        icon: Icons.play_arrow,
        label: 'Play now',
        enabled: canPlay,
      ),
    ];
  }
  // offset >= 2
  return [
    actionMenuItem(
      value: 'play_now',
      icon: Icons.play_arrow,
      label: 'Play now',
      enabled: canPlay,
    ),
    actionMenuQueueItem(
      value: 'enqueue_front',
      label: 'Enqueue front',
    ),
  ];
}

class _PlaylogRowTile extends StatelessWidget {
  const _PlaylogRowTile({
    required this.core,
    required this.controller,
    required this.row,
    required this.onFocusSwitchIntent,
  });

  final DeviceCoreClient core;
  final PlaylogController controller;
  final PlaylogRowView row;
  /// ⇄ Focus with pane scroll preserved (PlaylogScreen owns the offset).
  final void Function(PlaylogRowView row) onFocusSwitchIntent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final greyed = row.dropPending;
    final muted = row.muted || greyed;
    final textStyle = TextStyle(
      color: muted ? theme.disabledColor : null,
      fontWeight: row.isCurrent ? FontWeight.bold : null,
      decoration: row.rejectKind == PlaylogRejectKind.none
          ? null
          : TextDecoration.lineThrough,
    );
    final offset = row.offset;
    // Snapshot-level `playing` (not per-item): live transport for this Intent.
    final livePlaying = row.isCurrent && controller.playing;
    // Wide enough for sequence + one-line status/size (`✓12MB`, `⋮ pending`).
    const offsetWidth = 72.0;
    // Same gap either side of the cover (was 4 left / 12 right).
    const coverGap = 8.0;
    // Tight line box; optical lift (below) pulls ink flush with the cover top.
    final titleStyle = (Theme.of(context).textTheme.bodyMedium?.merge(textStyle) ??
            textStyle)
        .copyWith(height: 1.0);
    // Air above capital ink in the title line box — shared so `#` stays on the
    // same writing line when both are lifted to the cover top.
    final titleTopInset = _opticalTopInset(titleStyle);
    final offsetLabel = row.canDrop || row.dropPending
        ? _DropButton(
            offset: offset,
            enabled: row.canDrop,
            onDrop: () => controller.dropFromSequence(row.id),
            style: titleStyle,
            topInset: titleTopInset,
          )
        : _OffsetLabel(
            offset: offset,
            style: titleStyle,
            topInset: titleTopInset,
          );
    final canReject = row.rejectKind == PlaylogRejectKind.none &&
        !row.rejectPending;
    final SwipeAction? left = row.canDrop
        ? SwipeAction(
            id: 'drop',
            icon: Icons.remove_circle_outline,
            label: 'Drop from sequence',
            color: SwipeActionColors.drop,
            destructive: true,
            onCommit: () => unawaited(controller.dropFromSequence(row.id)),
          )
        : (canReject
            ? SwipeAction(
                id: 'reject',
                icon: Icons.delete_outline,
                label: 'Reject',
                color: SwipeActionColors.reject,
                destructive: true,
                onCommit: () => unawaited(
                  row.isCurrent
                      ? controller.rejectCurrentAndContinue()
                      : controller.reject(row.id),
                ),
              )
            : null);
    final SwipeAction? right;
    if (row.isCurrent) {
      right = SwipeAction(
        id: 'mark_played',
        icon: Icons.done_all,
        label: 'Mark played',
        color: SwipeActionColors.markPlayed,
        onCommit: () => unawaited(controller.markPlayedCurrent()),
      );
    } else if (row.canSwitchIntent) {
      right = SwipeAction(
        id: 'focus_intent',
        icon: Icons.swap_horiz,
        label: 'Focus intent',
        color: SwipeActionColors.play,
        onCommit: () => onFocusSwitchIntent(row),
      );
    } else if (row.canPrevious) {
      right = SwipeAction(
        id: 'previous',
        icon: Icons.skip_previous,
        label: 'Play previous',
        color: SwipeActionColors.play,
        onCommit: () => unawaited(controller.playRow(row)),
      );
    } else if (row.isUpcoming && row.canPlay) {
      right = SwipeAction(
        id: 'play_intent',
        icon: Icons.play_arrow,
        label: 'Play intent',
        color: SwipeActionColors.play,
        onCommit: () => unawaited(controller.playNow(row)),
      );
    } else if (row.canQueueNext ||
        (row.isUpcoming && row.rejectKind == PlaylogRejectKind.none)) {
      right = SwipeAction(
        id: 'enqueue',
        icon: Icons.reply,
        label: 'Enqueue',
        color: SwipeActionColors.queue,
        onCommit: () => unawaited(
          controller.queueOnBrowsedIntent(mixId: row.id, position: 'front'),
        ),
      );
    } else {
      right = null;
    }

    return SwipeActions(
      left: left,
      right: right,
      child: Opacity(
        opacity: greyed ? 0.4 : 1,
        child: Padding(
          padding: const EdgeInsets.only(right: 12, top: 6, bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Offset shares the title’s alphabetic baseline; status at cover bottom.
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: offsetWidth,
                      child: _OffsetGutter(
                        offsetLabel: offsetLabel,
                        row: row,
                      ),
                    ),
                    const SizedBox(width: coverGap),
                    Align(
                      alignment: Alignment.topCenter,
                      child: _PlaylogCoverTransport(
                        core: core,
                        mixId: row.id,
                        hasCover: row.data['has_cover'] == true,
                        row: row,
                        livePlaying: livePlaying,
                        listeningMode: controller.listeningMode,
                        onPlay: () => controller.playRow(row),
                        onPause: controller.pauseCurrent,
                        onQueueNext: () => controller.queueNext(row.id),
                        onSwitchIntent: () => onFocusSwitchIntent(row),
                        onMenuSelected: (value) => _onPlaylogCoverMenu(
                          controller,
                          row,
                          value,
                          onFocusSwitchIntent: onFocusSwitchIntent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: coverGap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Transform.translate(
                      offset: Offset(0, -titleTopInset),
                      // Inline WidgetSpan so the platform glyph wraps with the
                      // last line of the label (companion appendReleaseSourceLink).
                      child: _PlaylogReleaseTitle(
                        label: row.releaseLabel,
                        style: titleStyle,
                        platform: row.data['platform'] as String?,
                        url: row.data['url'] as String?,
                        artistUrl: row.data['artist_url'] as String?,
                      ),
                    ),
                    const SizedBox(height: 6),
                    AnnotateKit(
                      mix: row.data,
                      editorSection: ShellSection.playlog,
                      onRate: (stars) => controller.rate(row.id, stars),
                      onTag: (tag) => controller.tag(row.id, tag),
                      onUntag: (tag) => controller.untag(row.id, tag),
                      suggestTags: controller.suggestTags,
                      onReject: () => row.isCurrent
                          ? controller.rejectCurrentAndContinue()
                          : controller.reject(row.id),
                      onUnreject: () => controller.unreject(row.id),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Release label with an optional trailing platform glyph that wraps inline.
class _PlaylogReleaseTitle extends StatelessWidget {
  const _PlaylogReleaseTitle({
    required this.label,
    required this.style,
    required this.platform,
    this.url,
    this.artistUrl,
  });

  final String label;
  final TextStyle style;
  final String? platform;
  final String? url;
  final String? artistUrl;

  @override
  Widget build(BuildContext context) {
    final hasLink = resolveSourcePageHref(url: url, artistUrl: artistUrl) != null;
    if (!hasLink) {
      return Text(
        label,
        style: style,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textHeightBehavior: _playlogTitleHeightBehavior,
      );
    }
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: label),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: PlatformSourceLink(
              platform: platform,
              url: url,
              artistUrl: artistUrl,
            ),
          ),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textHeightBehavior: _playlogTitleHeightBehavior,
    );
  }
}

/// Drop extra leading above/below so title glyphs meet the cover top.
const _playlogTitleHeightBehavior = TextHeightBehavior(
  applyHeightToFirstAscent: false,
  applyHeightToLastDescent: false,
);

TextPainter _playlogMetricsPainter(String text, TextStyle style) {
  return TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textHeightBehavior: _playlogTitleHeightBehavior,
  )..layout();
}

/// Distance from the top of a line box to its alphabetic baseline.
double _ascentFor(TextStyle style) {
  return _playlogMetricsPainter('Hg', style)
      .computeDistanceToActualBaseline(TextBaseline.alphabetic);
}

/// Distance from the line-box top to the top of capital ink (`H`).
///
/// Line boxes still include ascent above caps; lifting by this puts title
/// glyphs on the cover top while keeping a shared writing line with `#`.
double _opticalTopInset(TextStyle style) {
  final painter = _playlogMetricsPainter('H', style);
  final boxes = painter.getBoxesForSelection(
    const TextSelection(baseOffset: 0, extentOffset: 1),
  );
  if (boxes.isEmpty) return 0;
  final top = boxes.first.top;
  return top > 0 ? top : 0;
}

/// Small cover with previous / skip / play / pause / queue / intent-switch as a
/// centered disc (PlayerBar-style). Upcoming uses skip — jumping ahead in
/// Sequence, not a normal play from idle. Past without a local File uses Queue
/// next when the browsed filter matches; otherwise ⇄ Focus intent.
class _PlaylogCoverTransport extends StatelessWidget {
  const _PlaylogCoverTransport({
    required this.core,
    required this.mixId,
    required this.hasCover,
    required this.row,
    required this.livePlaying,
    required this.listeningMode,
    required this.onPlay,
    required this.onPause,
    required this.onQueueNext,
    required this.onSwitchIntent,
    required this.onMenuSelected,
  });

  static const double size = 48;

  final DeviceCoreClient core;
  final String mixId;
  final bool hasCover;
  final PlaylogRowView row;
  /// True when this row is offset 0 and the Playlog Intent is actively playing.
  final bool livePlaying;
  final String? listeningMode;
  final VoidCallback onPlay;
  final VoidCallback onPause;
  final VoidCallback onQueueNext;
  final VoidCallback onSwitchIntent;
  final void Function(String value) onMenuSelected;

  @override
  Widget build(BuildContext context) {
    final thumb = CoverThumb(
      core: core,
      mixId: mixId,
      hasCover: hasCover,
      size: size,
    );

    final Widget glyph;
    final String tooltip;
    final VoidCallback onPressed;
    if (livePlaying) {
      glyph = const Icon(
        Icons.pause,
        color: kCoverTransportIconColor,
        size: kCoverTransportIcon,
      );
      tooltip = 'Pause';
      onPressed = onPause;
    } else if (row.canSwitchIntent) {
      glyph = const Icon(
        Icons.swap_horiz,
        color: kCoverTransportIconColor,
        size: kCoverTransportIcon,
      );
      tooltip = 'Focus intent';
      onPressed = onSwitchIntent;
    } else if (row.canPrevious) {
      glyph = const Icon(
        Icons.skip_previous,
        color: kCoverTransportIconColor,
        size: kCoverTransportIcon,
      );
      tooltip = 'Play previous';
      onPressed = onPlay;
    } else if (row.canQueueNext) {
      // Companion Catalog Queue front is ↪ + scaleY(-1). Material reply
      // rotated 180° matches that silhouette —
      // Android ignores VS-15 on U+21AA and substitutes Noto Color Emoji.
      glyph = Transform.scale(
        scaleX: -1,
        scaleY: -1,
        child: const Icon(
          Icons.reply,
          color: kCoverTransportIconColor,
          size: kCoverTransportIcon,
        ),
      );
      tooltip = 'Queue next';
      onPressed = onQueueNext;
    } else if (row.isUpcoming && row.canPlay) {
      glyph = const Icon(
        Icons.skip_next,
        color: kCoverTransportIconColor,
        size: kCoverTransportIcon,
      );
      tooltip = 'Skip to';
      onPressed = onPlay;
    } else if (row.canPlay) {
      glyph = const Icon(
        Icons.play_arrow,
        color: kCoverTransportIconColor,
        size: kCoverTransportIcon,
      );
      tooltip = 'Play';
      onPressed = onPlay;
    } else {
      // No short-tap disc; long-press on the thumb still opens the offset menu
      // (e.g. later upcoming without a local File → Play disabled + Enqueue).
      final menuItems = playlogCoverActionItems(
        offset: row.offset,
        canPlay: row.canPlay,
        livePlaying: livePlaying,
        listeningMode: listeningMode,
        canSwitchIntent: row.canSwitchIntent,
        canPrevious: row.canPrevious,
        canEnqueue: row.matchesIntentFilter,
      );
      if (menuItems.isEmpty || row.rejectKind != PlaylogRejectKind.none) {
        return thumb;
      }
      return SizedBox(
        width: size,
        height: size,
        child: Builder(
          builder: (discContext) => GestureDetector(
            key: Key('playlog-cover-action-$mixId'),
            onLongPress: () => unawaited(
              showActionMenu(
                context: discContext,
                items: menuItems,
                onSelected: onMenuSelected,
              ),
            ),
            child: thumb,
          ),
        ),
      );
    }

    final menuItems = playlogCoverActionItems(
      offset: row.offset,
      canPlay: row.canPlay,
      livePlaying: livePlaying,
      listeningMode: listeningMode,
      canSwitchIntent: row.canSwitchIntent,
      canPrevious: row.canPrevious,
      canEnqueue: row.matchesIntentFilter,
    );

    const disc = kCoverTransportDisc;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          thumb,
          Center(
            child: Material(
              color: kCoverTransportDiscColor,
              shape: const CircleBorder(),
              child: Tooltip(
                message: tooltip,
                child: Builder(
                  builder: (discContext) => InkWell(
                    key: Key('playlog-cover-action-$mixId'),
                    customBorder: const CircleBorder(),
                    onTap: onPressed,
                    onLongPress: menuItems.isEmpty
                        ? null
                        : () => unawaited(
                              showActionMenu(
                                context: discContext,
                                items: menuItems,
                                onSelected: onMenuSelected,
                              ),
                            ),
                    child: SizedBox(
                      width: disc,
                      height: disc,
                      child: Center(child: glyph),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Offset gutter: sequence # at cover top; duration + status/size at bottom.
class _OffsetGutter extends StatelessWidget {
  const _OffsetGutter({
    required this.offsetLabel,
    required this.row,
  });

  final Widget offsetLabel;
  final PlaylogRowView row;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
          fontSize: 10,
          height: 1.1,
        );
    final durationSec = row.data['duration_seconds'];
    final duration = durationSec is num && durationSec > 0
        ? formatPlaylogDuration(durationSec)
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        offsetLabel,
        const Spacer(),
        if (duration != null)
          Text(duration, style: style, textAlign: TextAlign.end),
        _OffsetStatus(row: row, style: style),
      ],
    );
  }
}

/// Cache glyph / download + size (one line) under the sequence offset.
class _OffsetStatus extends StatelessWidget {
  const _OffsetStatus({required this.row, required this.style});

  final PlaylogRowView row;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final showSize = row.showSize && row.sizeBytes != null;
    final glyph = row.statusGlyph;

    if (row.isDownloading) {
      final pct = row.downloadPercent;
      return Tooltip(
        message: row.cacheError ?? row.statusGlyph,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              row.progressLabel,
              style: style,
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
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
      );
    }
    if (glyph.isEmpty && !showSize) {
      return const SizedBox.shrink();
    }
    return Tooltip(
      message: row.cacheError ?? '',
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (glyph.isNotEmpty)
            Flexible(
              child: Text(
                glyph,
                style: style,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (glyph.isNotEmpty && showSize) const SizedBox(width: 2),
          if (showSize) _CompactSizeLabel(bytes: row.sizeBytes!, style: style),
        ],
      ),
    );
  }
}

/// Whole MB/KB with a smaller unit suffix (`12` + small `MB`).
class _CompactSizeLabel extends StatelessWidget {
  const _CompactSizeLabel({required this.bytes, required this.style});

  final int bytes;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final useMb = bytes >= 1024 * 1024;
    final value = useMb
        ? (bytes / (1024 * 1024)).round().toString()
        : (bytes / 1024).round().toString();
    final unit = useMb ? 'MB' : 'KB';
    final unitStyle = style?.copyWith(
      fontSize: (style?.fontSize ?? 10) * 0.75,
      height: 1.0,
    );
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: value, style: style),
          TextSpan(text: unit, style: unitStyle),
        ],
      ),
      textAlign: TextAlign.end,
    );
  }
}

/// Sequence `#`: same alphabetic baseline as the release title; larger digits
/// stick up like ascenders (`+`/`-` stay on the title’s “small letter” line).
class _OffsetLabel extends StatelessWidget {
  const _OffsetLabel({
    required this.offset,
    required this.style,
    this.topInset = 0,
  });

  final int offset;
  final TextStyle style;
  /// Same optical lift as the title so `#` stays on the title writing line.
  final double topInset;

  @override
  Widget build(BuildContext context) {
    final baseSize = style.fontSize ?? 14;
    final digitSize = baseSize + 5;
    // `+`/`-` read heavier than letters at the same size — keep them smaller.
    final signSize = baseSize - 2;
    final signStyle = style.copyWith(
      fontSize: signSize,
      height: 1.0,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final digitStyle = style.copyWith(
      fontSize: digitSize,
      height: 1.0,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // Current (0): non-interactive → instead of `+` (▶ reads poorly on mobile).
    final sign = offset == 0
        ? '→'
        : offset > 0
            ? '+'
            : '-';
    final digits = '${offset.abs()}';
    // Title is lifted by [topInset]; larger digits also need the ascent delta
    // so both share one alphabetic writing line at the cover top.
    final lift =
        topInset + (_ascentFor(digitStyle) - _ascentFor(style));
    return Transform.translate(
      offset: Offset(0, -lift),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(text: sign, style: signStyle),
            TextSpan(text: digits, style: digitStyle),
          ],
        ),
        textAlign: TextAlign.right,
        textHeightBehavior: _playlogTitleHeightBehavior,
      ),
    );
  }
}

/// Upcoming `#`: offset only until hover / tap reveals Drop (⊖ → 💥).
class _DropButton extends StatefulWidget {
  const _DropButton({
    required this.offset,
    required this.enabled,
    required this.onDrop,
    required this.style,
    this.topInset = 0,
  });

  final int offset;
  final bool enabled;
  final Future<void> Function() onDrop;
  final TextStyle style;
  final double topInset;

  @override
  State<_DropButton> createState() => _DropButtonState();
}

class _DropButtonState extends State<_DropButton> {
  bool _hovered = false;
  bool _revealed = false;
  bool _armed = false;
  Timer? _armTimer;

  /// Matches companion `bindConfirmClick` and TagEditor confirm-remove.
  static const _armTimeout = Duration(seconds: 4);

  bool get _showDrop => widget.enabled && (_hovered || _revealed || _armed);

  String get _offsetText {
    final offset = widget.offset;
    final sign = offset == 0
        ? '→'
        : offset > 0
            ? '+'
            : '-';
    return '$sign${offset.abs()}';
  }

  @override
  void dispose() {
    _armTimer?.cancel();
    super.dispose();
  }

  void _clearArm() {
    _armTimer?.cancel();
    _armTimer = null;
    _armed = false;
  }

  void _arm() {
    _armTimer?.cancel();
    setState(() => _armed = true);
    _armTimer = Timer(_armTimeout, () {
      if (!mounted) return;
      setState(() {
        _clearArm();
        if (!_hovered) {
          _revealed = false;
        }
      });
    });
  }

  void _onExit() {
    setState(() {
      _hovered = false;
      if (!_armed) {
        _revealed = false;
      }
    });
  }

  Future<void> _onTap() async {
    if (!widget.enabled) {
      return;
    }
    if (!_showDrop) {
      setState(() => _revealed = true);
      return;
    }
    if (!_armed) {
      _arm();
      return;
    }
    setState(() {
      _clearArm();
      _revealed = false;
    });
    await widget.onDrop();
  }

  @override
  Widget build(BuildContext context) {
    final label = _armed
        ? '💥'
        : _showDrop
            ? '⊖'
            : _offsetText;
    final semantics = _armed
        ? 'Confirm Drop from sequence'
        : _showDrop
            ? 'Drop from sequence'
            : 'Offset $_offsetText';
    // Idle: plain `_OffsetLabel` so alphabetic baseline reaches the title row.
    final idle = Semantics(
      label: semantics,
      child: _OffsetLabel(
        offset: widget.offset,
        style: widget.style,
        topInset: widget.topInset,
      ),
    );
    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) {
          setState(() => _hovered = true);
        }
      },
      onExit: (_) => _onExit(),
      child: Tooltip(
        message: _showDrop
            ? (_armed
                ? 'Confirm Drop from sequence'
                : 'Drop from sequence')
            : '',
        child: InkWell(
          onTap: widget.enabled ? _onTap : null,
          child: _showDrop
              ? Text(
                  label,
                  textAlign: TextAlign.right,
                  // Drop glyphs (⊖ / 💥) read larger than the offset digits.
                  style: Theme.of(context).textTheme.titleMedium,
                  semanticsLabel: semantics,
                )
              : idle,
        ),
      ),
    );
  }
}
