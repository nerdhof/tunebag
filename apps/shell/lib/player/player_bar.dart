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
/// Layout matches Figma: cover + meta/annotate, seekbar, then intent select
/// beside transport. The hub comes from `ShellViewHubScope.of(context)` (Shell
/// bootstrap owns construction + attach); [hub] is an optional injection for
/// tests.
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

    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 1,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasNowPlaying) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (coverPath != null) ...[
                    CoverImage(path: coverPath, width: 72, height: 72),
                    const SizedBox(width: 12),
                  ] else ...[
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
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
                          state['artist'] as String? ?? '',
                          style: Theme.of(context).textTheme.bodySmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        AnnotateKit(
                          mix: c.annotateMix,
                          editorSection: ShellSection.player,
                          onRate: c.rate,
                          onTag: c.tag,
                          onUntag: c.untag,
                          suggestTags: c.suggestTags,
                          onReject: c.reject,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              PlayerSeekbar(
                key: ValueKey(mixId),
                ticks: c.timelinePositions,
                snapshotSeconds:
                    (state['position_seconds'] as num?)?.toDouble() ?? 0,
                durationSeconds:
                    (state['duration_seconds'] as num?)?.toDouble() ?? 0,
                playing: c.playing,
                onSeek: c.seek,
              ),
            ],
            Row(
              children: [
                Expanded(child: _intentSelect(c)),
                if (hasNowPlaying) ...[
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

  Widget _intentSelect(PlayerController c) {
    final intents = c.intents;
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        isExpanded: true,
        hint: const Text('Intent'),
        value: intents.any((i) => i.id == c.intentId) ? c.intentId : null,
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
        onChanged: intents.isEmpty
            ? null
            : (id) {
                if (id != null) {
                  c.selectIntent(id);
                }
              },
      ),
    );
  }
}
