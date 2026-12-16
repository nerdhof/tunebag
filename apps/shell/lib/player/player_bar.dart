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
/// Layout: intent select beside transport on top, then cover + meta/annotate
/// and seekbar when something is playing. The hub comes from
/// `ShellViewHubScope.of(context)` (Shell bootstrap owns construction +
/// attach); [hub] is an optional injection for tests.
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
            Row(
              children: [
                Expanded(child: _intentSelect(c)),
                if (hasNowPlaying) ...[
                  _transportButton(
                    tooltip: c.playing ? 'Pause' : 'Play',
                    icon: c.playing ? Icons.pause : Icons.play_arrow,
                    onPressed: c.togglePlay,
                  ),
                  _transportButton(
                    tooltip: 'Skip',
                    icon: Icons.skip_next,
                    onPressed: c.skip,
                  ),
                  _transportButton(
                    tooltip: 'Mark played',
                    icon: Icons.done_all,
                    onPressed: c.markPlayed,
                  ),
                  _transportButton(
                    tooltip: 'Stop',
                    icon: Icons.stop,
                    onPressed: c.stop,
                  ),
                ],
              ],
            ),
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

  Widget _transportButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon),
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onPressed,
    );
  }

  Widget _intentSelect(PlayerController c) {
    final intents = c.intents;
    final labelStyle = Theme.of(context).textTheme.bodySmall;
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        isExpanded: true,
        isDense: true,
        style: labelStyle,
        hint: Text('Intent', style: labelStyle),
        value: intents.any((i) => i.id == c.intentId) ? c.intentId : null,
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
                  c.selectIntent(id);
                }
              },
      ),
    );
  }
}
