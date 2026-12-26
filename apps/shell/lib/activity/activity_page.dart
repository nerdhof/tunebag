import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../device_core/device_core_client.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'activity_controller.dart';

/// Companion `--stat-tagged` / `--cache-stat-loading`.
const Color kActivityInfoGreen = Color(0xFF6CB89A);

/// WARNING logs — same orange as Activity tab / cache pending / stars.
///
/// Prefer [ShellAccents.of]; this alias tracks the light palette for tests.
Color get kActivityWarningOrange => ShellAccents.light.warning;

/// Catalog Event + operational note feed (newest first, page [kEventsPageSize]).
class ActivityPage extends StatefulWidget {
  const ActivityPage({super.key, this.core, this.hub});

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  /// Test override; in the app tree passed from [TunebagApp].
  final DeviceCoreClient? core;

  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  ActivityController? _controller;
  final ScrollController _scroll = ScrollController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) {
      return;
    }
    final hub = widget.hub ?? ShellViewHubScope.of(context);
    final core = widget.core ?? hub.core;
    _controller = ActivityController(core: core, hub: hub);
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    final c = _controller;
    if (c == null || !c.hasMore || c.loadingMore) {
      return;
    }
    if (!_scroll.hasClients) {
      return;
    }
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - 240) {
      c.loadMore();
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _openDetail(
    BuildContext context,
    Map<String, dynamic> entry,
  ) async {
    if (entry['kind'] == 'note') {
      await _openNoteDetail(context, entry);
      return;
    }
    await _openEventDetail(context, entry);
  }

  Future<void> _openNoteDetail(
    BuildContext context,
    Map<String, dynamic> entry,
  ) async {
    final message = entry['message'] as String? ?? '';
    final level = entry['level'] as String? ?? '';
    final ts = entry['ts'] as String? ?? '';
    final color = _noteColor(context, level);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        final bottom = MediaQuery.viewInsetsOf(ctx).bottom;
        return Padding(
          padding: EdgeInsets.only(bottom: bottom),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Text(
                message,
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      color: color,
                    ),
              ),
              const SizedBox(height: 8),
              if (level.isNotEmpty) Text('Level: $level'),
              if (ts.isNotEmpty) Text('At: $ts'),
            ],
          ),
        );
      },
    );
  }

  Future<void> _openEventDetail(
    BuildContext context,
    Map<String, dynamic> entry,
  ) async {
    final summary = entry['summary'] as String? ?? entry['type'] as String? ?? '';
    final source = _sourceLabel(entry);
    final type = entry['type'] as String? ?? '';
    final at = entry['created_at'] as String? ?? '';
    final id = entry['id'] as String? ?? '';
    final deviceId = entry['device_id'] as String? ?? '';
    final seq = entry['seq'];
    final payloadJson = _prettyPayload(entry['payload']);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        final bottom = MediaQuery.viewInsetsOf(ctx).bottom;
        return Padding(
          padding: EdgeInsets.only(bottom: bottom),
          child: DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.65,
            minChildSize: 0.35,
            maxChildSize: 0.95,
            builder: (ctx, scroll) {
              return ListView(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                children: [
                  Text(
                    summary,
                    style: Theme.of(ctx).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text('Source: $source'),
                  if (type.isNotEmpty) Text('Type: $type'),
                  if (at.isNotEmpty) Text('At: $at'),
                  if (seq != null) Text('Seq: $seq'),
                  if (id.isNotEmpty) Text('Id: $id'),
                  if (deviceId.isNotEmpty) Text('Device id: $deviceId'),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text(
                        'Payload',
                        style: Theme.of(ctx).textTheme.titleSmall,
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: payloadJson),
                          );
                          if (ctx.mounted) {
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              const SnackBar(
                                content: Text('Payload copied'),
                                duration: Duration(seconds: 1),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.copy, size: 16),
                        label: const Text('Copy'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    payloadJson,
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                        ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  static String _sourceLabel(Map<String, dynamic> entry) {
    final name = entry['device_name'] as String?;
    if (name != null && name.isNotEmpty) {
      return name;
    }
    final id = entry['device_id'] as String? ?? '';
    if (id.length >= 8) {
      return id.substring(0, 8);
    }
    return id.isEmpty ? 'unknown' : id;
  }

  static String _prettyPayload(Object? raw) {
    if (raw == null) {
      return '{}';
    }
    try {
      return const JsonEncoder.withIndent('  ').convert(raw);
    } catch (_) {
      return raw.toString();
    }
  }

  static String _eventSubtitle(Map<String, dynamic> entry) {
    final source = _sourceLabel(entry);
    final type = entry['type'] as String? ?? '';
    final at = entry['created_at'] as String? ?? '';
    final parts = <String>[
      if (source.isNotEmpty) source,
      if (type.isNotEmpty) type,
      if (at.isNotEmpty) at,
    ];
    return parts.join(' · ');
  }

  static String _noteSubtitle(Map<String, dynamic> entry) {
    final level = entry['level'] as String? ?? '';
    final ts = entry['ts'] as String? ?? '';
    final parts = <String>[
      if (level.isNotEmpty) level,
      if (ts.isNotEmpty) ts,
    ];
    return parts.join(' · ');
  }

  static Color? _noteColor(BuildContext context, String? level) {
    switch (level) {
      case 'INFO':
        return kActivityInfoGreen;
      case 'WARNING':
        return ShellAccents.of(context).warning;
      case 'ERROR':
      case 'CRITICAL':
        return Theme.of(context).colorScheme.error;
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.loadingInitial && controller.entries.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
        final entries = controller.entries;
        if (entries.isEmpty) {
          return ListView(
            controller: _scroll,
            children: const [
              SizedBox(height: 120),
              Center(child: Text('No activity yet')),
            ],
          );
        }
        final footer = controller.hasMore || controller.loadingMore;
        return ListView.separated(
          controller: _scroll,
          itemCount: entries.length + (footer ? 1 : 0),
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, i) {
            if (i >= entries.length) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: controller.loadingMore
                      ? const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const SizedBox(height: 24),
                ),
              );
            }
            final e = entries[i];
            if (e['kind'] == 'note') {
              final message = e['message'] as String? ?? '';
              final level = e['level'] as String?;
              final color = _noteColor(context, level);
              return ListTile(
                title: Text(message, style: TextStyle(color: color)),
                subtitle: Text(
                  _noteSubtitle(e),
                  style: color == null ? null : TextStyle(color: color),
                ),
                onTap: () => _openDetail(context, e),
              );
            }
            final summary =
                e['summary'] as String? ?? e['type'] as String? ?? '';
            return ListTile(
              title: Text(summary),
              subtitle: Text(_eventSubtitle(e)),
              onTap: () => _openDetail(context, e),
            );
          },
        );
      },
    );
  }
}
