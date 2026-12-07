import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'cache_controller.dart';

class CachePage extends StatefulWidget {
  const CachePage({super.key, required this.core, this.hub});

  final DeviceCoreClient core;

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  @override
  State<CachePage> createState() => _CachePageState();
}

class _CachePageState extends State<CachePage> {
  late final CacheController _controller = CacheController(
      core: widget.core, hub: widget.hub ?? ShellViewHubScope.of(context));

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final c = _controller;
    final headline = c.headline;
    final summary = c.summary;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (c.error != null)
          Text(c.error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (headline != null)
          MaterialBanner(
            content: Text(headline['message'] as String? ?? ''),
            leading: Icon(_iconForKind(headline['kind'] as String?)),
            // MaterialBanner asserts on an empty actions list.
            actions: [
              if (c.filling)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                const SizedBox.shrink(),
            ],
          ),
        if (summary != null)
          Text(
            'Local files: ${summary['count']} · '
            '${summary['duration_seconds']}s · '
            '${summary['size_bytes']} bytes',
          ),
        SwitchListTile(
          title: const Text('Metered'),
          subtitle: const Text('Limit background cache fill'),
          value: c.metered,
          onChanged: c.setMetered,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: c.fillAll,
            child: const Text('Fill all'),
          ),
        ),
        const SizedBox(height: 8),
        ...c.groups.expand((group) {
          final mixes = asCoreJsonList(group['mixes']);
          return [
            Text(
              group['name'] as String? ?? 'Intent',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            ...mixes.map(
              (mix) => ListTile(
                dense: true,
                title: Text(mix['title'] as String? ?? 'Mix'),
                subtitle: Text(_mixSubtitle(mix)),
              ),
            ),
            const Divider(),
          ];
        }),
      ],
    );
  }

  String _mixSubtitle(CoreJson mix) {
    final base = '${mix['artist']} · ${mix['status']}';
    final done = mix['downloaded_bytes'];
    final total = mix['total_bytes'];
    if (mix['status'] == 'loading' && done is num) {
      return total is num && total > 0
          ? '$base · ${(100 * done / total).clamp(0, 100).round()}%'
          : '$base · $done bytes';
    }
    return base;
  }

  IconData _iconForKind(String? kind) {
    switch (kind) {
      case 'waiting_for_peer':
        return Icons.cloud_off;
      case 'origin_unavailable':
        return Icons.block;
      case 'filling':
        return Icons.download;
      default:
        return Icons.info_outline;
    }
  }
}
