import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/annotate_kit.dart';
import '../shared/cover_image.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'player_controller.dart';
import 'player_seekbar.dart';

/// Now-playing chrome painted from the ShellViewHub `player` section.
///
/// Layout: cover with transport overlay beside title / attribution / annotate /
/// seekbar when something is playing. One strip along the cover bottom: bigger
/// play/pause on the left, mark played (or stop while paused) + skip joined on
/// the right. Focus intent select lives on Playlog.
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
    const coverSize = 112.0;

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
                  scheme: scheme,
                  coverPath: coverPath,
                  coverSize: coverSize,
                  playing: c.playing,
                  onTogglePlay: c.togglePlay,
                  onMarkPlayed: c.markPlayed,
                  onStop: c.stop,
                  onSkip: c.skip,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: coverSize,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.displayTitle,
                          style: Theme.of(context).textTheme.titleSmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          _artistLine(
                            state['artist'] as String?,
                            state['release_year'],
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        AnnotateKit(
                          mix: c.annotateMix,
                          editorSection: ShellSection.player,
                          onRate: c.rate,
                          onTag: c.tag,
                          onUntag: c.untag,
                          suggestTags: c.suggestTags,
                          onReject: c.reject,
                        ),
                        const Spacer(),
                        PlayerSeekbar(
                          key: ValueKey(mixId),
                          ticks: c.timelinePositions,
                          snapshotSeconds:
                              (state['position_seconds'] as num?)
                                      ?.toDouble() ??
                                  0,
                          durationSeconds:
                              (state['duration_seconds'] as num?)
                                      ?.toDouble() ??
                                  0,
                          playing: c.playing,
                          onSeek: c.seek,
                          tracks: _playerTracks(state['tracks']),
                          albumIndex: state['album_index'] is int
                              ? state['album_index'] as int
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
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

  Widget _coverWithTransport({
    required ColorScheme scheme,
    required String? coverPath,
    required double coverSize,
    required bool playing,
    required VoidCallback onTogglePlay,
    required VoidCallback onMarkPlayed,
    required VoidCallback onStop,
    required VoidCallback onSkip,
  }) {
    const radius = BorderRadius.all(Radius.circular(4));
    final cover = coverPath != null
        ? CoverImage(
            path: coverPath,
            width: coverSize,
            height: coverSize,
            borderRadius: radius,
          )
        : Container(
            width: coverSize,
            height: coverSize,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: radius,
            ),
          );

    // Larger play on the left + joined mark/skip on the right; one union fill.
    const small = 28.0;
    const big = 48.0;
    const overlap = 8.0;
    const playLeft = 0.0;
    const markLeft = playLeft + big - overlap;
    const skipLeft = markLeft + small - overlap;
    const stripWidth = skipLeft + small;
    // Mark/skip vertically centered on the play disc.
    const sideTop = (big - small) / 2;
    final strip = Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
      child: SizedBox(
        width: stripWidth,
        height: big,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            CustomPaint(
              size: Size(stripWidth, big),
              painter: const _MergedTransportBackdrop(
                small: small,
                big: big,
                markLeft: markLeft,
                playLeft: playLeft,
                skipLeft: skipLeft,
                sideTop: sideTop,
              ),
            ),
            Positioned(
              left: markLeft,
              top: sideTop,
              child: playing
                  ? _chipButton(
                      size: small,
                      tooltip: 'Mark played',
                      icon: Icons.done_all,
                      iconSize: 16,
                      onPressed: onMarkPlayed,
                    )
                  : _chipButton(
                      size: small,
                      tooltip: 'Stop',
                      icon: Icons.stop,
                      iconSize: 16,
                      onPressed: onStop,
                    ),
            ),
            Positioned(
              left: skipLeft,
              top: sideTop,
              child: _chipButton(
                size: small,
                tooltip: 'Skip',
                icon: Icons.skip_next,
                iconSize: 16,
                onPressed: onSkip,
              ),
            ),
            Positioned(
              left: playLeft,
              top: 0,
              child: _chipButton(
                size: big,
                tooltip: playing ? 'Pause' : 'Play',
                icon: playing ? Icons.pause : Icons.play_arrow,
                iconSize: 32,
                onPressed: onTogglePlay,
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

  /// Artist with optional release year behind it (`Artist · 2003`).
  static String _artistLine(String? artist, Object? releaseYear) {
    final name = (artist ?? '').trim();
    final n = releaseYear is num
        ? releaseYear
        : num.tryParse('${releaseYear ?? ''}'.trim());
    final year = n == null ? '' : '${n.truncate()}';
    if (name.isEmpty) {
      return year;
    }
    if (year.isEmpty) {
      return name;
    }
    return '$name · $year';
  }

  Widget _chipButton({
    required double size,
    required String tooltip,
    required IconData icon,
    required double iconSize,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: size,
      height: size,
      child: IconButton(
        tooltip: tooltip,
        icon: Icon(icon, color: Colors.white),
        iconSize: iconSize,
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: Colors.white,
          minimumSize: Size(size, size),
          maximumSize: Size(size, size),
        ),
        onPressed: onPressed,
      ),
    );
  }
}

/// One fill for the mark / skip / play disc union (overlaps stay even opacity).
class _MergedTransportBackdrop extends CustomPainter {
  const _MergedTransportBackdrop({
    required this.small,
    required this.big,
    required this.markLeft,
    required this.playLeft,
    required this.skipLeft,
    required this.sideTop,
  });

  final double small;
  final double big;
  final double markLeft;
  final double playLeft;
  final double skipLeft;
  final double sideTop;

  static final Paint _fill = Paint()
    ..color = const Color(0x8C000000) // black @ ~0.55
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    // Straight stadium from mark→skip (no concave join), unioned with play.
    final bar = Path()
      ..addRRect(
        RRect.fromLTRBR(
          markLeft,
          sideTop,
          skipLeft + small,
          sideTop + small,
          Radius.circular(small / 2),
        ),
      );
    final play = Path()
      ..addOval(Rect.fromLTWH(playLeft, 0, big, big));
    canvas.drawPath(
      Path.combine(PathOperation.union, bar, play),
      _fill,
    );
  }

  @override
  bool shouldRepaint(covariant _MergedTransportBackdrop oldDelegate) =>
      small != oldDelegate.small ||
      big != oldDelegate.big ||
      markLeft != oldDelegate.markLeft ||
      playLeft != oldDelegate.playLeft ||
      skipLeft != oldDelegate.skipLeft ||
      sideTop != oldDelegate.sideTop;
}
