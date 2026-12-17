import 'dart:async';

import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/focus_toolbar.dart';
import '../shared/intent_cover_stack.dart';
import '../shared/release_label.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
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

  /// Play intent: Focus + Sequence head becomes Current (peers yield). Never
  /// just a Pause, even when another Intent is playing.
  Future<void> _playIntent(String intentId) async {
    await widget.playback.selectIntent(intentId);
    final message = await widget.playback.playIntent(intentId: intentId);
    if (message != null && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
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
    final wide =
        MediaQuery.sizeOf(context).width >= kShellWideBreakpoint;
    final toolbar = FocusToolbar(
      filters: const SizedBox.shrink(),
      actions: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            key: const Key('intents-create'),
            style: FocusToolbar.actionStyle,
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
            key: const Key('intents-fill-all'),
            style: FocusToolbar.actionStyle,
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
    );
    final list = Expanded(
      child: ListView(
        padding: const EdgeInsets.all(8),
        children: [
          ..._controller.intents.map((intent) {
          final id = intent['id'] as String;
          final entries =
              _controller.sequenceEntries(id) ?? const <Map<String, dynamic>>[];
          final coverIds = _controller.coverMixIds(id);
          final hours = _deviceHours(intent);
          final editor = _controller.hoursEditors[id];
          return Card(
            key: ValueKey(id),
            child: ExpansionTile(
              initiallyExpanded: _controller.isExpanded(id),
              onExpansionChanged: (open) => _controller.setExpanded(id, open),
              leading: IntentCoverStack(
                key: Key('intent-cover-stack-$id'),
                core: widget.core,
                mixIds: coverIds,
              ),
              title: Text(intent['name'] as String? ?? ''),
              subtitle: hours.isEmpty
                  ? const Text('No device hours')
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final dh in hours)
                          Text(
                            _assignmentLabel(intent, dh),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                      ],
                    ),
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => _playIntent(id),
                      child: const Text('Play intent'),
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
                for (final dh in hours)
                  ListTile(
                    dense: true,
                    title: Text(_assignmentLabel(intent, dh)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Edit hours',
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => _controller.openEditHours(
                            id,
                            dh['device_id'] as String,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Remove hours',
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: () => _controller.removeHours(
                            intentId: id,
                            deviceId: dh['device_id'] as String,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (editor != null)
                  _HoursEditor(
                    intent: intent,
                    editor: editor,
                    controller: _controller,
                    localDeviceId: _deviceId,
                  )
                else
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => _controller.openAddHours(id),
                      child: const Text('Add hours'),
                    ),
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
      ),
    );
    // Wide: toolbar above; narrow: below (above Player / bottom nav).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: wide ? [toolbar, list] : [list, toolbar],
    );
  }

  List<Map<String, dynamic>> _deviceHours(Map<String, dynamic> intent) {
    final raw = intent['device_hours'];
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }

  String _assignmentLabel(
    Map<String, dynamic> intent,
    Map<String, dynamic> dh,
  ) {
    final deviceId = dh['device_id'] as String? ?? '';
    final name = _controller.deviceName(deviceId);
    final budget = dh['budget_seconds'];
    final budgetSeconds = budget is int
        ? budget
        : budget is num
            ? budget.toInt()
            : 0;
    final buf = StringBuffer('$name: ${_formatDuration(budgetSeconds)}');
    final cov = _controller.coverageFor(intent, deviceId);
    if (cov != null) {
      final count = cov['mix_count'];
      final assigned = cov['assigned_seconds'];
      final mixCount = count is int
          ? count
          : count is num
              ? count.toInt()
              : 0;
      final assignedSeconds = assigned is int
          ? assigned
          : assigned is num
              ? assigned.toInt()
              : 0;
      buf.write(' ($mixCount→${_formatDuration(assignedSeconds)})');
    }
    final expiry = _expirySuffix(dh['expires_at'] as String?);
    if (expiry != null) buf.write(expiry);
    return buf.toString();
  }

  String? _expirySuffix(String? expiresAt) {
    if (expiresAt == null || expiresAt.isEmpty) return null;
    final until = DateTime.tryParse(expiresAt);
    if (until == null) return null;
    final hours = until.toUtc().difference(DateTime.now().toUtc()).inMinutes / 60.0;
    if (hours <= 0) return ' · expired';
    final rounded = hours < 10
        ? (hours * 2).round() / 2.0
        : hours.roundToDouble();
    final label = rounded == rounded.roundToDouble()
        ? '${rounded.toInt()}'
        : rounded.toStringAsFixed(1);
    return ' · expires in ${label}h';
  }

  String _formatDuration(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    return '$h:${m.toString().padLeft(2, '0')}';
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

class _HoursEditor extends StatefulWidget {
  const _HoursEditor({
    required this.intent,
    required this.editor,
    required this.controller,
    required this.localDeviceId,
  });

  final Map<String, dynamic> intent;
  final HoursEditorState editor;
  final IntentsController controller;
  final String? localDeviceId;

  @override
  State<_HoursEditor> createState() => _IntentHoursEditorState();
}

class _IntentHoursEditorState extends State<_HoursEditor> {
  late String? _deviceId;
  late final TextEditingController _hours;
  late final TextEditingController _expires;

  @override
  void initState() {
    super.initState();
    final assigned = <String>{};
    final raw = widget.intent['device_hours'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map && e['device_id'] is String) {
          assigned.add(e['device_id'] as String);
        }
      }
    }

    if (widget.editor.mode == HoursEditorMode.edit) {
      _deviceId = widget.editor.deviceId;
      final existing = _existingHours(_deviceId);
      final budget = existing?['budget_seconds'];
      final budgetSeconds = budget is int
          ? budget
          : budget is num
              ? budget.toInt()
              : 3600;
      _hours = TextEditingController(
        text: _hoursFromSeconds(budgetSeconds),
      );
      _expires = TextEditingController(
        text: _expiresInHours(existing?['expires_at'] as String?),
      );
    } else {
      final available = widget.controller.devices
          .where((d) => d['id'] is String && !assigned.contains(d['id']))
          .toList();
      _deviceId = available.isNotEmpty
          ? available.first['id'] as String
          : widget.localDeviceId;
      final defaultHours =
          _deviceId != null && _deviceId == widget.localDeviceId ? '8' : '2';
      _hours = TextEditingController(text: defaultHours);
      _expires = TextEditingController();
    }
  }

  @override
  void dispose() {
    _hours.dispose();
    _expires.dispose();
    super.dispose();
  }

  Map<String, dynamic>? _existingHours(String? deviceId) {
    if (deviceId == null) return null;
    final raw = widget.intent['device_hours'];
    if (raw is! List) return null;
    for (final e in raw) {
      if (e is Map && e['device_id'] == deviceId) {
        return Map<String, dynamic>.from(e);
      }
    }
    return null;
  }

  String _hoursFromSeconds(int seconds) {
    final h = seconds / 3600.0;
    if (h == h.roundToDouble()) return '${h.toInt()}';
    return h.toStringAsFixed(1);
  }

  String _expiresInHours(String? expiresAt) {
    if (expiresAt == null || expiresAt.isEmpty) return '';
    final until = DateTime.tryParse(expiresAt);
    if (until == null) return '';
    final hours =
        until.toUtc().difference(DateTime.now().toUtc()).inMinutes / 60.0;
    if (hours <= 0) return '0';
    if (hours == hours.roundToDouble()) return '${hours.toInt()}';
    return hours.toStringAsFixed(1);
  }

  Future<void> _save() async {
    final deviceId = _deviceId;
    if (deviceId == null) return;
    final hours = double.tryParse(_hours.text.trim());
    if (hours == null || hours <= 0) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Hours must be greater than 0')),
        );
      return;
    }
    final budgetSeconds = (hours * 3600).round();
    final expiresRaw = _expires.text.trim();
    String? expiresAt;
    var clearExpiresAt = false;
    if (widget.editor.mode == HoursEditorMode.edit && expiresRaw.isEmpty) {
      clearExpiresAt = true;
    } else if (expiresRaw.isNotEmpty) {
      final until = double.tryParse(expiresRaw);
      if (until == null || until < 0) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Expires in must be a non-negative number of hours'),
            ),
          );
        return;
      }
      if (until > 0) {
        expiresAt = DateTime.now()
            .toUtc()
            .add(Duration(milliseconds: (until * 3600 * 1000).round()))
            .toIso8601String();
      } else {
        clearExpiresAt = true;
      }
    }
    await widget.controller.setHours(
      intentId: widget.intent['id'] as String,
      deviceId: deviceId,
      budgetSeconds: budgetSeconds,
      expiresAt: expiresAt,
      clearExpiresAt: clearExpiresAt,
    );
  }

  @override
  Widget build(BuildContext context) {
    final assigned = <String>{};
    final raw = widget.intent['device_hours'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map && e['device_id'] is String) {
          assigned.add(e['device_id'] as String);
        }
      }
    }
    final available = widget.controller.devices
        .where((d) => d['id'] is String && !assigned.contains(d['id']))
        .toList();

    if (widget.editor.mode == HoursEditorMode.add &&
        _deviceId != null &&
        assigned.contains(_deviceId)) {
      // Soft/hard apply assigned the selected device while this editor is still
      // mounted — close instead of rebuilding a Dropdown whose value is gone
      // from `items` (that assertion strands the Intent card).
      final intentId = widget.intent['id'] as String;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.controller.cancelHoursEditor(intentId);
      });
      return const SizedBox.shrink();
    }

    if (widget.editor.mode == HoursEditorMode.add &&
        available.isEmpty &&
        _deviceId == null) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            const Expanded(
              child: Text('All known devices already have hours'),
            ),
            TextButton(
              onPressed: () => widget.controller
                  .cancelHoursEditor(widget.intent['id'] as String),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    }

    // Never pass a value that is not in `items` (Flutter asserts and breaks paint).
    final dropdownValue =
        available.any((d) => d['id'] == _deviceId) ? _deviceId : null;

    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.editor.mode == HoursEditorMode.add)
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Device'),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: dropdownValue,
                  items: [
                    for (final d in available)
                      DropdownMenuItem(
                        value: d['id'] as String,
                        child: Text(
                          (d['name'] as String?)?.isNotEmpty == true
                              ? d['name'] as String
                              : d['id'] as String,
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    setState(() {
                      _deviceId = v;
                      if (v != null && v == widget.localDeviceId) {
                        _hours.text = '8';
                      } else if (v != null) {
                        _hours.text = '2';
                      }
                    });
                  },
                ),
              ),
            )
          else
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Device'),
              child: Text(widget.controller.deviceName(_deviceId ?? '')),
            ),
          TextField(
            controller: _hours,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Hours'),
          ),
          TextField(
            controller: _expires,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Expires in (hours)',
              hintText: 'optional',
            ),
          ),
          Row(
            children: [
              TextButton(
                onPressed: _save,
                child: Text(
                  widget.editor.mode == HoursEditorMode.edit
                      ? 'Save hours'
                      : 'Add hours',
                ),
              ),
              TextButton(
                onPressed: () => widget.controller
                    .cancelHoursEditor(widget.intent['id'] as String),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
