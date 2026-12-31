import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../playback/soft_skip_policy.dart';
import '../shared/action_menu.dart';
import '../shared/annotate_kit.dart';
import '../shared/cover_image.dart';
import '../shared/platform_source_link.dart';
import '../shared/release_label.dart';
import '../shared/shell_density.dart';
import '../shared/swipe_actions.dart';
import '../shell_scaffold.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'player_controller.dart';
import 'player_seekbar.dart';

/// Now-playing chrome painted from the ShellViewHub `player` section.
///
/// Layout when something is playing: cover with transport overlay beside title /
/// attribution / annotate. Wide (≥ [kShellWideBreakpoint]): seekbar stays in the
/// text column under annotate. Narrow: seekbar is full-width under the cover row
/// so the rail stretches and title / annotate keep the cover height. One strip
/// along the cover bottom: bigger play/pause on the left, mark played (or stop
/// while paused) + skip joined on the right. Focus intent select lives on Playlog.
/// The hub comes from `ShellViewHubScope.of(context)` (Shell bootstrap owns
/// construction + attach); [hub] is an optional injection for tests.
class PlayerBar extends StatefulWidget {
  const PlayerBar({
    super.key,
    required this.core,
    required this.playback,
    this.hub,
  });

  final DeviceCoreClient core;
  final ShellPlaybackController playback;
  final ShellViewHub? hub;

  @override
  State<PlayerBar> createState() => _PlayerBarState();
}

class _PlayerBarState extends State<PlayerBar> {
  PlayerController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final hub = widget.hub ?? ShellViewHubScope.of(context);
    if (_controller == null) {
      _controller = PlayerController(
        core: widget.core,
        hub: hub,
        playback: widget.playback,
      );
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller!,
      builder: (context, _) => _buildBar(context),
    );
  }

  Widget _buildBar(BuildContext context) {
    final c = _controller!;
    final state = c.state;
    final mixId = c.currentMixId;
    final hasNowPlaying = state != null && mixId != null;
    final coverPath = c.coverPath;
    final error = c.lastError;
    final scheme = Theme.of(context).colorScheme;
    const coverSize = 124.0;
    final wide =
        MediaQuery.sizeOf(context).width >= kShellWideBreakpoint;

    if (!hasNowPlaying) {
      if (error == null) {
        return const SizedBox.shrink();
      }
      return Material(
        color: scheme.surfaceContainerHigh,
        elevation: 1,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: Text('$error', style: TextStyle(color: scheme.error)),
        ),
      );
    }

    final seekbar = _seekbar(
      mixId: mixId,
      state: state,
      controller: c,
    );

    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 1,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _coverWithTransport(
                  coverPath: coverPath,
                  coverSize: coverSize,
                  playing: c.playing,
                  onTogglePlay: c.togglePlay,
                  onMarkPlayed: c.markPlayed,
                  onStop: c.stop,
                  onSkip: c.skip,
                  onMenuPlay: () {
                    if (!c.playing) {
                      unawaited(c.togglePlay());
                    }
                  },
                  onMenuPause: () {
                    if (c.playing) {
                      unawaited(c.togglePlay());
                    }
                  },
                  remoteListening: c.remoteListening,
                  remotePaused: state['listening_mode'] == 'paused',
                  onRemoteToggle:
                      c.remoteListening ? c.remoteTogglePlay : null,
                  onRemoteMarkPlayed:
                      c.remoteListening ? c.remoteMarkPlayed : null,
                  onRemoteSkip:
                      c.remoteListening ? c.remoteSkip : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: coverSize,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Title + annotate share Reject / Mark played swipe;
                        // cover and seekbar stay outside.
                        SwipeActions(
                          left: SwipeAction(
                            id: 'reject',
                            icon: Icons.delete_outline,
                            label: 'Reject',
                            color: SwipeActionColors.reject,
                            destructive: true,
                            onCommit: () => unawaited(c.reject()),
                          ),
                          right: SwipeAction(
                            id: 'mark_played',
                            icon: Icons.done_all,
                            label: 'Mark played',
                            color: SwipeActionColors.markPlayed,
                            onCommit: () => unawaited(c.markPlayed()),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      c.displayTitle,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  PlatformSourceLink(
                                    platform: state['platform'] as String?,
                                    url: state['url'] as String?,
                                    artistUrl:
                                        state['artist_url'] as String?,
                                  ),
                                ],
                              ),
                              Text(
                                _artistLine(state),
                                style: Theme.of(context).textTheme.bodySmall,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              AnnotateKit(
                                mix: c.annotateMix,
                                editorSection: ShellSection.player,
                                compact: false,
                                onRate: c.rate,
                                onTag: c.tag,
                                onUntag: c.untag,
                                suggestTags: c.suggestTags,
                                onReject: c.reject,
                              ),
                            ],
                          ),
                        ),
                        if (wide) ...[
                          const Spacer(),
                          seekbar,
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (!wide) ...[
              const SizedBox(height: 6),
              seekbar,
            ],
            if (error != null)
              Text(
                '$error',
                style: TextStyle(color: scheme.error),
              ),
          ],
        ),
      ),
    );
  }

  Widget _seekbar({
    required String mixId,
    required Map<String, dynamic> state,
    required PlayerController controller,
  }) {
    final remoteLive = controller.remoteListening;
    // Remote: Event-log Playhead only (no peerPlayhead poll — battery/network).
    final snapshot = (state['position_seconds'] as num?)?.toDouble() ?? 0;
    return PlayerSeekbar(
      key: ValueKey(mixId),
      ticks: controller.timelinePositions,
      snapshotSeconds: snapshot,
      durationSeconds:
          (state['duration_seconds'] as num?)?.toDouble() ?? 0,
      playing: remoteLive
          ? state['listening_mode'] == 'playing'
          : controller.playing,
      onSeek: controller.seek,
      tracks: _playerTracks(state['tracks']),
      albumIndex: state['album_index'] is int
          ? state['album_index'] as int
          : null,
      artist: state['artist'] as String?,
      releaseYear: state['release_year'],
      bookmarkSeconds: controller.bookmarkSeconds,
      remoteStatusLabel: controller.remoteStatusLabel,
      remoteStatusOffline: controller.remoteStatusOffline,
      remoteUncertainty:
          remoteLive && state['listening_mode'] == 'playing',
      // Offline remote is display-only status; seek stays local/Stop-capable.
      seekEnabled: !remoteLive,
    );
  }

  List<PopupMenuEntry<String>> _transportMenuItems({required bool playing}) {
    return [
      actionMenuItem(
        value: 'play',
        icon: Icons.play_arrow,
        label: 'Play',
        enabled: !playing,
      ),
      actionMenuItem(
        value: 'pause',
        icon: Icons.pause,
        label: 'Pause',
        enabled: playing,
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

  void _onTransportMenuSelected({
    required String value,
    required VoidCallback onMenuPlay,
    required VoidCallback onMenuPause,
    required VoidCallback onMarkPlayed,
    required VoidCallback onStop,
    required VoidCallback onSkip,
  }) {
    switch (value) {
      case 'play':
        onMenuPlay();
      case 'pause':
        onMenuPause();
      case 'mark_played':
        onMarkPlayed();
      case 'stop':
        onStop();
      case 'skip':
        onSkip();
    }
  }

  Widget _coverWithTransport({
    required String? coverPath,
    required double coverSize,
    required bool playing,
    required VoidCallback onTogglePlay,
    required VoidCallback onMarkPlayed,
    required VoidCallback onStop,
    required VoidCallback onSkip,
    required VoidCallback onMenuPlay,
    required VoidCallback onMenuPause,
    bool remoteListening = false,
    bool remotePaused = false,
    VoidCallback? onRemoteToggle,
    VoidCallback? onRemoteMarkPlayed,
    VoidCallback? onRemoteSkip,
  }) {
    const radius = BorderRadius.all(Radius.circular(4));
    final cover = coverPath != null
        ? CoverImage(
            path: coverPath,
            width: coverSize,
            height: coverSize,
            borderRadius: radius,
          )
        : CoverMissing(
            width: coverSize,
            height: coverSize,
            borderRadius: radius,
          );

    final menuItems = _transportMenuItems(playing: playing);
    void onMenu(String value) => _onTransportMenuSelected(
          value: value,
          onMenuPlay: onMenuPlay,
          onMenuPause: onMenuPause,
          onMarkPlayed: onMarkPlayed,
          onStop: onStop,
          onSkip: onSkip,
        );

    // Larger play on the left + joined mark/skip on the right; one union fill.
    // Remote: mark-sized local Play above remote play (same overlap join).
    const small = 36.0;
    const big = 56.0;
    const overlap = 10.0;
    const playLeft = 0.0;
    const markLeft = playLeft + big - overlap;
    const skipLeft = markLeft + small - overlap;
    const stripWidth = skipLeft + small;
    // Mark/skip vertically centered on the play disc.
    const sideTop = (big - small) / 2;
    final remote = remoteListening && onRemoteToggle != null;
    // Same overlap as mark↔play, but vertically above the play disc.
    const takeoverLeft = playLeft + (big - small) / 2;
    final playTop = remote ? small - overlap : 0.0;
    final stripHeight = playTop + big;
    // Cover disc already darkens the art — neon dark accents, not light inks.
    final coverAccents = ShellAccents.cover;
    final remoteAccent = coverAccents.remotePlayback;
    final localAccent = coverAccents.localPlayback;

    final strip = Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
      child: SizedBox(
        width: stripWidth,
        height: stripHeight,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            CustomPaint(
              size: Size(stripWidth, stripHeight),
              painter: _MergedTransportBackdrop(
                small: small,
                big: big,
                markLeft: markLeft,
                playLeft: playLeft,
                playTop: playTop,
                skipLeft: skipLeft,
                sideTop: sideTop,
                takeoverLeft: remote ? takeoverLeft : null,
                takeoverTop: remote ? 0.0 : null,
              ),
            ),
            if (remote)
              Positioned(
                left: takeoverLeft,
                top: 0,
                child: _chipButton(
                  size: small,
                  tooltip: 'Play here',
                  icon: Icons.play_arrow,
                  iconSize: 20,
                  onPressed: onTogglePlay,
                  menuItems: menuItems,
                  onMenuSelected: onMenu,
                  iconColor: localAccent,
                ),
              ),
            Positioned(
              left: markLeft,
              top: playTop + sideTop,
              child: remote && onRemoteMarkPlayed != null
                  ? _chipButton(
                      size: small,
                      tooltip: 'Mark played on peer',
                      icon: Icons.done_all,
                      iconSize: 20,
                      onPressed: onRemoteMarkPlayed,
                      menuItems: menuItems,
                      onMenuSelected: onMenu,
                      iconColor: remoteAccent,
                    )
                  : playing
                      ? _chipButton(
                          size: small,
                          tooltip: 'Mark played',
                          icon: Icons.done_all,
                          iconSize: 20,
                          onPressed: onMarkPlayed,
                          menuItems: menuItems,
                          onMenuSelected: onMenu,
                        )
                      : _chipButton(
                          size: small,
                          tooltip: 'Stop',
                          icon: Icons.stop,
                          iconSize: 20,
                          onPressed: onStop,
                          menuItems: menuItems,
                          onMenuSelected: onMenu,
                        ),
            ),
            Positioned(
              left: skipLeft,
              top: playTop + sideTop,
              child: remote && onRemoteSkip != null
                  ? _chipButton(
                      size: small,
                      tooltip: 'Skip on peer',
                      icon: Icons.skip_next,
                      iconSize: 20,
                      onPressed: onRemoteSkip,
                      menuItems: menuItems,
                      onMenuSelected: onMenu,
                      iconColor: remoteAccent,
                    )
                  : _SoftSkipChip(
                      size: small,
                      chromeListenable: widget.playback.softSkipChrome,
                      onPressed: onSkip,
                      menuItems: menuItems,
                      onMenuSelected: onMenu,
                    ),
            ),
            Positioned(
              left: playLeft,
              top: playTop,
              child: remote
                  ? _chipButton(
                      size: big,
                      tooltip: remotePaused ? 'Play on peer' : 'Pause on peer',
                      icon: remotePaused ? Icons.play_arrow : Icons.pause,
                      iconSize: 36,
                      onPressed: onRemoteToggle,
                      menuItems: menuItems,
                      onMenuSelected: onMenu,
                      iconColor: remoteAccent,
                    )
                  : _chipButton(
                      size: big,
                      tooltip: playing ? 'Pause' : 'Play',
                      icon: playing ? Icons.pause : Icons.play_arrow,
                      iconSize: 36,
                      onPressed: onTogglePlay,
                      menuItems: menuItems,
                      onMenuSelected: onMenu,
                    ),
            ),
          ],
        ),
      ),
    );

    return SizedBox(
      width: coverSize,
      height: coverSize,
      child: Stack(
        fit: StackFit.expand,
        children: [
          cover,
          Column(
            children: [const Spacer(), strip],
          ),
        ],
      ),
    );
  }

  /// Player section `tracks` rows as maps (empty when absent / non-album).
  static List<Map<String, dynamic>> _playerTracks(Object? raw) {
    if (raw is! List) {
      return const [];
    }
    return [
      for (final item in raw)
        if (item is Map<String, dynamic>)
          item
        else if (item is Map)
          Map<String, dynamic>.from(item),
    ];
  }

  /// Artist · year, plus release name when the top line is an album track.
  ///
  /// Non-album: `Artist · 2003`. Album (track title on top): also the release
  /// name so it is not missing — `Artist · 2003 · Album Title`.
  static String _artistLine(Map<String, dynamic> state) {
    final artist = (state['artist'] as String? ?? '').trim();
    final releaseYear = state['release_year'];
    final n = releaseYear is num
        ? releaseYear
        : num.tryParse('${releaseYear ?? ''}'.trim());
    final year = n == null ? '' : '${n.truncate()}';
    final parts = <String>[
      if (artist.isNotEmpty) artist,
      if (year.isNotEmpty) year,
    ];
    if (_isAlbumRelease(state)) {
      final release = displayTitleCleanup(
        state['title'] as String?,
        artist: state['artist'] as String?,
        releaseYear: releaseYear,
      );
      if (release.isNotEmpty) {
        parts.add(release);
      }
    }
    return parts.join(' · ');
  }

  static bool _isAlbumRelease(Map<String, dynamic> state) {
    final index = state['album_index'];
    final tracks = state['tracks'];
    return index is int &&
        tracks is List &&
        index >= 0 &&
        index < tracks.length;
  }

  Widget _chipButton({
    required double size,
    required String tooltip,
    required IconData icon,
    required double iconSize,
    required VoidCallback onPressed,
    required List<PopupMenuEntry<String>> menuItems,
    required void Function(String value) onMenuSelected,
    Color? iconColor,
  }) {
    return SizedBox(
      width: size,
      height: size,
      child: Builder(
        builder: (chipContext) => IconButton(
          tooltip: tooltip,
          icon: Icon(
            icon,
            // Accent remote / takeover: mostly solid, slight see-through.
            color: iconColor?.withValues(alpha: 0.82) ??
                kCoverTransportIconColor,
          ),
          iconSize: iconSize,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: kCoverTransportIconColor,
            minimumSize: Size(size, size),
            maximumSize: Size(size, size),
          ),
          onPressed: onPressed,
          onLongPress: () => unawaited(
            showActionMenu(
              context: chipContext,
              items: menuItems,
              onSelected: onMenuSelected,
            ),
          ),
        ),
      ),
    );
  }
}

/// Skip chip: cyan cue in the first 10s (bookmark seek). Default glyph is
/// `>>` (in-Release soft seek); after a soft Skip the glyph becomes `>|`
/// (next Release) with a primary-colored highlight that fades until the
/// policy's arm expires ([SoftSkipChrome.armedUntil]), then reverts to `>>`.
class _SoftSkipChip extends StatefulWidget {
  const _SoftSkipChip({
    required this.size,
    required this.chromeListenable,
    required this.onPressed,
    required this.menuItems,
    required this.onMenuSelected,
  });

  final double size;
  final ValueListenable<SoftSkipChrome> chromeListenable;
  final VoidCallback onPressed;
  final List<PopupMenuEntry<String>> menuItems;
  final void Function(String value) onMenuSelected;

  @override
  State<_SoftSkipChip> createState() => _SoftSkipChipState();
}

class _SoftSkipChipState extends State<_SoftSkipChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _armFade;
  SoftSkipChrome _chrome = SoftSkipChrome.idle;
  /// True while the arm fade is running; cleared when the animation completes
  /// so `>|` flips back to `>>` even if the chrome notifier lags.
  bool _armVisual = false;
  /// Pointer still over the chip — click dismisses Tooltip; we re-show when
  /// the message flips (Seek track → Skip release) without requiring re-entry.
  bool _hovering = false;
  final GlobalKey<TooltipState> _tooltipKey = GlobalKey<TooltipState>();

  @override
  void initState() {
    super.initState();
    // Duration comes from the policy's `armedUntil` in [_syncArm].
    _armFade = AnimationController(vsync: this)
      ..addStatusListener(_onArmFadeStatus);
    _chrome = widget.chromeListenable.value;
    widget.chromeListenable.addListener(_onChrome);
    _syncArm(_chrome);
  }

  @override
  void didUpdateWidget(covariant _SoftSkipChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chromeListenable != widget.chromeListenable) {
      oldWidget.chromeListenable.removeListener(_onChrome);
      widget.chromeListenable.addListener(_onChrome);
      _chrome = widget.chromeListenable.value;
      _syncArm(_chrome);
    }
  }

  void _onChrome() {
    final next = widget.chromeListenable.value;
    if (next == _chrome) {
      return;
    }
    setState(() {
      _chrome = next;
      _syncArm(next);
    });
    _reshowTooltipIfHovering();
  }

  void _onArmFadeStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !_armVisual) {
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() => _armVisual = false);
    _reshowTooltipIfHovering();
  }

  /// Tap hides the overlay; while the cursor stays put, push the new message.
  void _reshowTooltipIfHovering() {
    if (!_hovering) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_hovering) {
        return;
      }
      Tooltip.dismissAllToolTips();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_hovering) {
          return;
        }
        _tooltipKey.currentState?.ensureTooltipVisible();
      });
    });
  }

  void _syncArm(SoftSkipChrome chrome) {
    final until = chrome.armedUntil;
    if (until == null || !DateTime.now().isBefore(until)) {
      _armVisual = false;
      _armFade
        ..stop()
        ..value = 0;
      return;
    }
    final remaining = until.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      _armVisual = false;
      _armFade.value = 0;
      return;
    }
    _armVisual = true;
    _armFade.duration = remaining;
    // 0 → 1 over remaining; opacity uses 1 - value (full → clear).
    unawaited(_armFade.forward(from: 0));
  }

  @override
  void dispose() {
    widget.chromeListenable.removeListener(_onChrome);
    _armFade
      ..removeStatusListener(_onArmFadeStatus)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chrome = _chrome;
    // Icon follows the fade, not only chrome.isArmed — otherwise >| sticks after
    // the highlight finishes if the notifier rebuild lags.
    final armed = _armVisual;
    // `>>` = soft in-Release seek; `>|` = hard next-Release while armed.
    final icon = armed ? Icons.skip_next : Icons.fast_forward;
    final tooltip = armed
        ? 'Skip release'
        : chrome.bookmarkCue
            ? 'Skip to bookmark'
            : 'Seek track';

    // Keep IconButton as AnimatedBuilder.child so fade ticks only repaint the
    // fill — rebuilding IconButton every frame stacked glyphs on top of each other.
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: MouseRegion(
        onEnter: (_) => _hovering = true,
        onExit: (_) => _hovering = false,
        child: AnimatedBuilder(
          animation: _armFade,
          builder: (context, child) {
            Color? fill;
            if (armed && _armFade.value < 1.0) {
              final t = (1.0 - _armFade.value).clamp(0.0, 1.0);
              // Cover-disc Playlog pink (same family as local seek / takeover).
              fill = ShellAccents.cover.localPlayback
                  .withValues(alpha: 0.92 * t);
            } else if (!armed && chrome.bookmarkCue) {
              // Bookmark cue: Cache cyan (distinct from pink seek chrome).
              fill = ShellAccents.cover.cache.withValues(alpha: 0.5);
            }
            return DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: fill,
              ),
              child: child,
            );
          },
          child: Tooltip(
            key: _tooltipKey,
            message: tooltip,
            child: Builder(
              builder: (chipContext) => IconButton(
                icon: Icon(
                  icon,
                  key: ValueKey<IconData>(icon),
                  color: kCoverTransportIconColor,
                ),
                iconSize: 20,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                style: IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: kCoverTransportIconColor,
                  minimumSize: Size(widget.size, widget.size),
                  maximumSize: Size(widget.size, widget.size),
                  // Instant icon swap — no theme-duration crossfade of both glyphs.
                  animationDuration: Duration.zero,
                ),
                onPressed: widget.onPressed,
                onLongPress: () => unawaited(
                  showActionMenu(
                    context: chipContext,
                    items: widget.menuItems,
                    onSelected: widget.onMenuSelected,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One fill for the mark / skip / play disc union (overlaps stay even opacity).
/// Optional takeover disc above [playTop] unions with the same overlap join.
class _MergedTransportBackdrop extends CustomPainter {
  const _MergedTransportBackdrop({
    required this.small,
    required this.big,
    required this.markLeft,
    required this.playLeft,
    this.playTop = 0,
    required this.skipLeft,
    required this.sideTop,
    this.takeoverLeft,
    this.takeoverTop,
  });

  final double small;
  final double big;
  final double markLeft;
  final double playLeft;
  final double playTop;
  final double skipLeft;
  final double sideTop;
  final double? takeoverLeft;
  final double? takeoverTop;

  static final Paint _fill = Paint()
    ..color = kCoverTransportDiscColor
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    // Straight stadium from mark→skip (no concave join), unioned with play
    // (and optional takeover above play with the same overlap).
    final bar = Path()
      ..addRRect(
        RRect.fromLTRBR(
          markLeft,
          playTop + sideTop,
          skipLeft + small,
          playTop + sideTop + small,
          Radius.circular(small / 2),
        ),
      );
    final play = Path()
      ..addOval(Rect.fromLTWH(playLeft, playTop, big, big));
    var merged = Path.combine(PathOperation.union, bar, play);
    final tLeft = takeoverLeft;
    final tTop = takeoverTop;
    if (tLeft != null && tTop != null) {
      final takeover = Path()
        ..addOval(Rect.fromLTWH(tLeft, tTop, small, small));
      merged = Path.combine(PathOperation.union, merged, takeover);
    }
    canvas.drawPath(merged, _fill);
  }

  @override
  bool shouldRepaint(covariant _MergedTransportBackdrop oldDelegate) =>
      small != oldDelegate.small ||
      big != oldDelegate.big ||
      markLeft != oldDelegate.markLeft ||
      playLeft != oldDelegate.playLeft ||
      playTop != oldDelegate.playTop ||
      skipLeft != oldDelegate.skipLeft ||
      sideTop != oldDelegate.sideTop ||
      takeoverLeft != oldDelegate.takeoverLeft ||
      takeoverTop != oldDelegate.takeoverTop;
}
