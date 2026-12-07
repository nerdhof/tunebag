import 'dart:async';

import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/release_label.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'intents_controller.dart';

class IntentsPage extends StatefulWidget {
  const IntentsPage({
    super.key,
    required this.core,
    required this.playback,
    this.hub,
  });

  final DeviceCoreClient core;
  final ShellPlaybackController playback;

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  @override
  State<IntentsPage> createState() => _IntentsPageState();
}

class _IntentsPageState extends State<IntentsPage> {
  late final IntentsController _controller = IntentsController(
    core: widget.core,
    hub: widget.hub ?? ShellViewHubScope.of(context),
  )..addListener(_onChanged);
  String? _deviceId;

  @override
  void initState() {
    super.initState();
    unawaited(_boot());
  }

  Future<void> _boot() async {
    final id = await widget.core.deviceId();
    if (mounted) setState(() => _deviceId = id);
  }

  void _onChanged() {
    final error = _controller.lastError;
    if (error != null) {
      _controller.clearError();
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onChanged)
      ..dispose();
    super.dispose();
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
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(8),
      children: [
        Row(
          children: [
            TextButton(
              onPressed: () async {
                final name = await _promptName(context, 'New intent');
                final deviceId = _deviceId;
                if (name != null && name.isNotEmpty && deviceId != null) {
                  await _controller.create(name, deviceId: deviceId);
                }
              },
              child: const Text('Create intent'),
            ),
            TextButton(
              onPressed: () async {
                await _controller.fillAll();
                if (mounted && _controller.lastError == null) {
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
          final entries =
              _controller.sequenceEntries(id) ?? const <Map<String, dynamic>>[];
          return Card(
            key: ValueKey(id),
            child: ExpansionTile(
              initiallyExpanded: _controller.isExpanded(id),
              onExpansionChanged: (open) => _controller.setExpanded(id, open),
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
                      onPressed: () => _controller.delete(id),
                      child: const Text('Delete'),
                    ),
                  ],
                ),
                Column(
                  children: [
                    for (final e in entries)
                      ListTile(
                        dense: true,
                        title: Text(_sequenceEntryLabel(e)),
                        trailing: IconButton(
                          tooltip: 'Drop from sequence',
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: () => _controller.dropFromSequence(
                            intentId: id,
                            mixId: e['mix_id'] as String,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  String _sequenceEntryLabel(Map<String, dynamic> entry) {
    final title = entry['title'] as String?;
    final artist = entry['artist'] as String?;
    if ((title == null || title.isEmpty) &&
        (artist == null || artist.isEmpty)) {
      return entry['mix_id']?.toString() ?? 'Missing release';
    }
    return formatReleaseLabelFromMap(entry);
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
