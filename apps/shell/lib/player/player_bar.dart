import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/annotate_kit.dart';
import '../shared/cover_image.dart';
import '../view_hub/shell_view_hub.dart';
import 'player_controller.dart';
import 'player_seekbar.dart';

/// Now-playing chrome painted from the ShellViewHub `player` section.
///
/// Pass the app's [hub] (owned by Shell bootstrap). Without one, the bar builds
/// and attaches its own hub — a temporary stand-in until the Shell bootstrap
/// exposes a single hub to the tree.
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
  late final ShellViewHub _hub;
  late final bool _ownsHub;
  late final PlayerController _controller;

  @override
  void initState() {
    super.initState();
    _ownsHub = widget.hub == null;
    _hub = widget.hub ?? ShellViewHub(core: widget.core);
    if (_ownsHub) {
      _hub.attach();
    }
    _controller = PlayerController(
      core: widget.core,
      hub: _hub,
      playback: widget.playback,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    if (_ownsHub) {
      _hub.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _buildBar(context),
    );
  }

  Widget _buildBar(BuildContext context) {
    final c = _controller;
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
                        state['title'] as String? ?? 'Now playing',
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
              allowUnreject: false,
              onRate: c.rate,
              onTag: c.tag,
              onReject: c.reject,
              onUnreject: () async {},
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
