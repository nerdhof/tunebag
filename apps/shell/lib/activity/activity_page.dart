import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'activity_controller.dart';

/// Catalog Event feed (newest first, page [kEventsPageSize], load more on scroll).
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
              Center(child: Text('No events yet')),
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
            final summary = e['summary'] as String? ?? e['type'] as String? ?? '';
            final at = e['created_at'] as String? ?? '';
            final type = e['type'] as String? ?? '';
            return ListTile(
              title: Text(summary),
              subtitle: Text(at.isEmpty ? type : (type.isEmpty ? at : '$type · $at')),
            );
          },
        );
      },
    );
  }
}
