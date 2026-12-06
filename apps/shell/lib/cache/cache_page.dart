import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';

class CachePage extends StatefulWidget {
  const CachePage({super.key, required this.core});

  final DeviceCoreClient core;

  @override
  State<CachePage> createState() => _CachePageState();
}

class _CachePageState extends State<CachePage> {
  CoreJson? _snapshot;
  CoreJson? _headline;
  String? _error;
  bool _metered = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final snap = await widget.core.cacheSnapshot();
      final headline = await widget.core.cacheSupplyHeadline();
      final metered = await widget.core.isMetered();
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _headline = headline;
        _metered = metered;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = (_snapshot?['groups'] as List?)?.cast<CoreJson>() ?? [];
    final summary = _snapshot?['cache_summary'] as CoreJson?;
    final filling = _snapshot?['fill_in_progress'] == true;

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_error != null)
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (_headline != null)
            MaterialBanner(
              content: Text(_headline!['message'] as String? ?? ''),
              leading: Icon(_iconForKind(_headline!['kind'] as String?)),
              actions: [
                if (filling)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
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
            value: _metered,
            onChanged: (v) async {
              await widget.core.setMetered(v);
              await _refresh();
            },
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () async {
                await widget.core.requestFill(overrideAllIntents: true);
                await _refresh();
              },
              child: const Text('Fill all'),
            ),
          ),
          const SizedBox(height: 8),
          ...groups.expand((group) {
            final mixes = (group['mixes'] as List?)?.cast<CoreJson>() ?? [];
            return [
              Text(
                group['name'] as String? ?? 'Intent',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              ...mixes.map(
                (mix) => ListTile(
                  dense: true,
                  title: Text(mix['title'] as String? ?? 'Mix'),
                  subtitle: Text(
                    '${mix['artist']} · ${mix['status']}',
                  ),
                ),
              ),
              const Divider(),
            ];
          }),
        ],
      ),
    );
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