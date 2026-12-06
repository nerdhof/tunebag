import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/annotate_kit.dart';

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

  @override
  void initState() {
    super.initState();
    _poll();
  }

  Future<void> _poll() async {
    try {
      final state = await widget.core.playerState();
      if (mounted) setState(() => _state = state);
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
    return Material(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              state['title'] as String? ?? 'Now playing',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(state['artist'] as String? ?? ''),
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