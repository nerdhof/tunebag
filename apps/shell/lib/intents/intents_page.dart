import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import 'intents_controller.dart';

class IntentsPage extends StatefulWidget {
  const IntentsPage({
    super.key,
    required this.core,
    required this.playback,
  });

  final DeviceCoreClient core;
  final ShellPlaybackController playback;

  @override
  State<IntentsPage> createState() => _IntentsPageState();
}

class _IntentsPageState extends State<IntentsPage> {
  late final IntentsController _controller =
      IntentsController(core: widget.core);
  String? _deviceId;

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    _deviceId = await widget.core.deviceId();
    await _controller.refresh();
    if (mounted) setState(() {});
  }

  Future<void> _reload() async {
    await _controller.refresh();
    if (mounted) setState(() {});
  }

  Future<void> _switchToIntent(String intentId) async {
    await widget.playback.selectIntent(intentId);
    final state = await widget.core.playerState(intentId: intentId);
    if (state['playing'] == true) {
      await widget.playback.pause();
    } else {
      final mixId = state['current_mix_id'] as String?;
      if (mixId != null) {
        await widget.playback.playMix(intentId: intentId, mixId: mixId);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(
        padding: const EdgeInsets.all(8),
        children: [
          Row(
            children: [
              TextButton(
                onPressed: () async {
                  final name = await _promptName(context, 'New intent');
                  if (name != null && _deviceId != null) {
                    await _controller.create(name, deviceId: _deviceId!);
                    setState(() {});
                  }
                },
                child: const Text('Create intent'),
              ),
              TextButton(
                onPressed: () async {
                  await _controller.fillAll();
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Fill all scheduled')),
                    );
                  }
                },
                child: const Text('Fill all'),
              ),
            ],
          ),
          ..._controller.intents.map((intent) {
            final id = intent['id'] as String;
            final expanded = _controller.expanded.contains(id);
            return Card(
              child: ExpansionTile(
                initiallyExpanded: expanded,
                onExpansionChanged: (open) {
                  setState(() {
                    if (open) {
                      _controller.expanded.add(id);
                    } else {
                      _controller.expanded.remove(id);
                    }
                  });
                },
                title: Text(intent['name'] as String? ?? ''),
                subtitle: Text(
                  'Hours: ${(intent['device_hours'] as List?)?.length ?? 0}',
                ),
                children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => _switchToIntent(id),
                        child: const Text('Switch to intent'),
                      ),
                      TextButton(
                        onPressed: () => _controller.fillNow(id),
                        child: const Text('Fill now'),
                      ),
                      TextButton(
                        onPressed: () => _controller.regenerateSequence(id),
                        child: const Text('Regenerate sequence'),
                      ),
                      TextButton(
                        onPressed: () async {
                          await _controller.delete(id);
                          setState(() {});
                        },
                        child: const Text('Delete'),
                      ),
                    ],
                  ),
                  FutureBuilder<Map<String, dynamic>>(
                    future: _controller.sequence(id),
                    builder: (context, snap) {
                      if (snap.hasError) {
                        return ListTile(
                          title: Text(
                            'Sequence unavailable',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        );
                      }
                      final entries = [
                        for (final raw in (snap.data?['entries'] as List? ?? []))
                          if (raw is Map) Map<String, dynamic>.from(raw),
                      ];
                      return Column(
                        children: entries
                            .map(
                              (e) => ListTile(
                                dense: true,
                                title: Text(
                                  e['title'] as String? ??
                                      e['mix_id']?.toString() ??
                                      '',
                                ),
                                trailing: IconButton(
                                  tooltip: 'Drop from sequence',
                                  icon: const Icon(Icons.remove_circle_outline),
                                  onPressed: () async {
                                    await _controller.dropFromSequence(
                                      intentId: id,
                                      mixId: e['mix_id'] as String,
                                    );
                                    setState(() {});
                                  },
                                ),
                              ),
                            )
                            .toList(),
                      );
                    },
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Future<String?> _promptName(BuildContext context, String title) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}