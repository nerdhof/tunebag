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
    if (state == null || mixId == null) {
      return const SizedBox.shrink();
    }
    final coverPath = c.coverPath;
    final error = c.lastError;
    return Material(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (coverPath != null) ...[
                  CoverImage(path: coverPath, width: 56, height: 56),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.displayTitle,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text(state['artist'] as String? ?? ''),
                    ],
                  ),
                ),
              ],
            ),
            PlayerSeekbar(
              // New Release = fresh seekbar state.
              key: ValueKey(mixId),
              ticks: c.timelinePositions,
              snapshotSeconds:
                  (state['position_seconds'] as num?)?.toDouble() ?? 0,
              durationSeconds:
                  (state['duration_seconds'] as num?)?.toDouble() ?? 0,
              playing: c.playing,
              onSeek: c.seek,
            ),
            Row(
              children: [
                IconButton(
                  tooltip: c.playing ? 'Pause' : 'Play',
                  icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
                  onPressed: c.togglePlay,
                ),
                IconButton(
                  tooltip: 'Skip',
                  icon: const Icon(Icons.skip_next),
                  onPressed: c.skip,
                ),
                IconButton(
                  tooltip: 'Mark played',
                  icon: const Icon(Icons.done_all),
                  onPressed: c.markPlayed,
                ),
                IconButton(
                  tooltip: 'Stop',
                  icon: const Icon(Icons.stop),
                  onPressed: c.stop,
                ),
              ],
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
            if (error != null)
              Text(
                '$error',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    );
  }
}
