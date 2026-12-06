import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/annotate_kit.dart';
import '../shared/cover_image.dart';

class PlayerBar extends StatefulWidget {
  const PlayerBar({
    super.key,
    required this.core,
    required this.playback,
  });

  final DeviceCoreClient core;
  final ShellPlaybackController playback;

  @override
  State<PlayerBar> createState() => _PlayerBarState();
}

class _PlayerBarState extends State<PlayerBar> {
  Map<String, dynamic>? _state;
  String? _coverPath;

  @override
  void initState() {
    super.initState();
    _poll();
  }

  Future<void> _poll() async {
    try {
      final state = await widget.core.playerState();
      final mixId = state['current_mix_id'] as String?;
      String? cover;
      if (mixId != null) {
        cover = await widget.core.coverPath(mixId);
      }
      if (mounted) {
        setState(() {
          _state = state;
          _coverPath = cover;
        });
      }
    } catch (_) {}
    await Future<void>.delayed(const Duration(seconds: 1));
    if (mounted) _poll();
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    if (state == null || state['current_mix_id'] == null) {
      return const SizedBox.shrink();
    }
    final mixId = state['current_mix_id'] as String;
    final mix = {
      'rejected': state['rejected'],
      'stars': state['stars'],
      'tags': state['tags'] ?? [],
    };
    final coverPath = _coverPath;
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
            Row(
              children: [
                IconButton(
                  icon: Icon(
                    state['playing'] == true ? Icons.pause : Icons.play_arrow,
                  ),
                  onPressed: () async {
                    if (state['playing'] == true) {
                      await widget.playback.pause();
                    } else {
                      final intent = state['intent_id'] as String?;
                      if (intent != null) {
                        await widget.playback.playMix(
                          intentId: intent,
                          mixId: mixId,
                        );
                      } else {
                        // Core often has a current mix with null intent until
                        // transport begins — resume picks Explore / last intent.
                        await widget.playback.resumeOrPlayCurrent();
                      }
                    }
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.skip_next),
                  onPressed: () => widget.playback.skip(),
                ),
                IconButton(
                  icon: const Icon(Icons.stop),
                  onPressed: () => widget.playback.stop(),
                ),
              ],
            ),
            AnnotateKit(
              mix: mix,
              onRate: (s) => widget.core.mixRate(mixId, s),
              onTag: (t) => widget.core.mixTag(mixId, t),
              onReject: () => widget.core.mixReject(mixId),
              onUnreject: () => widget.core.mixUnreject(mixId),
            ),
          ],
        ),
      ),
    );
  }
}