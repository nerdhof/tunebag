import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../playlog/playlog_controller.dart';
import '../shared/focus_toolbar.dart';
import '../shared/list_filters.dart';
import '../shared/release_label.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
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
    final wide =
        MediaQuery.sizeOf(context).width >= kShellWideBreakpoint;
    final toolbar = FocusToolbar(
      filters: Row(
        children: [
          Expanded(
            child: FocusFilterStrip(
              children: [
                NameFilterField(
                  fieldKey: const Key('cache-name-filter'),
                  value: c.nameFilter,
                  hintText: 'Filter release or artist…',
                  onChanged: (v) => c.nameFilter = v,
                ),
                CacheStatusFilterToggles(
                  key: const Key('cache-status-filters'),
                  selected: c.filterStatuses,
                  onChanged: (v) => c.filterStatuses = v,
                ),
                SourceFilterToggles(
                  key: const Key('cache-source-filters'),
                  semanticsLabel: 'Cache sources',
                  selected: c.filterPlatforms,
                  onChanged: (v) => c.filterPlatforms = v,
                ),
              ],
            ),
          ),
          // Pinned trailing (companion metered sits at the filter-row end).
          const SizedBox(width: 8),
          SizedBox(
            height: shellToolbarControlHeight(context),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Metered',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                Transform.scale(
                  // Fit toolbar control height (artist-chip row).
                  scale: 0.7,
                  child: Switch(
                    value: c.metered,
                    onChanged: c.setMetered,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      actions: Tooltip(
        message: 'Fill all',
        child: TextButton(
          key: const Key('cache-fill-all'),
          style: FocusToolbar.iconActionStyleOf(context),
          onPressed: c.fillAll,
          child: Icon(
            Icons.arrow_downward,
            size: 18,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      ),
    );
    final list = Expanded(
      child: ListView(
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
          if (summary != null) Text(_summaryLine(summary)),
          const SizedBox(height: 8),
          for (final group in c.visibleGroups) _intentFold(context, group),
        ],
      ),
    );
    // Wide: toolbar above; narrow: below (above Player / bottom nav).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: wide ? [toolbar, list] : [list, toolbar],
    );
  }

  Widget _intentFold(BuildContext context, CoreJson group) {
    final key = CacheController.groupKey(group);
    final expanded = _controller.isGroupExpanded(key);
    final mixes = asCoreJsonList(group['mixes']);
    final overview = asCoreJson(group['overview']);
    final overviewLine = _overviewLine(overview);

    // ValueKey (not PageStorageKey): Expansible restores expand from PageStorage
    // on remount, which fires onExpansionChanged during build and notifies this
    // page's ListenableBuilder → setState-during-build. Session expand lives on
    // CacheController only.
    return ExpansionTile(
      key: ValueKey<String>('cache-intent-$key'),
      initiallyExpanded: expanded,
      onExpansionChanged: (open) => _controller.setGroupExpanded(key, open),
      title: Text(group['name'] as String? ?? 'Intent'),
      subtitle: overviewLine.isEmpty ? null : Text(overviewLine),
      children: expanded
          ? [
              for (final mix in mixes)
                ListTile(
                  dense: true,
                  title: Text(_mixDisplayTitle(mix)),
                  subtitle: Text(_mixSubtitle(mix)),
                ),
            ]
          : const <Widget>[],
    );
  }

  String _summaryLine(CoreJson summary) {
    final count = summary['count'];
    final duration = summary['duration_seconds'];
    final size = summary['size_bytes'];
    final parts = <String>['Local files: ${count ?? 0}'];
    if (duration is num) {
      parts.add(formatCacheDuration(duration));
    }
    if (size is num) {
      parts.add(formatCacheBytes(size.round()));
    }
    return parts.join(' · ');
  }

  /// Companion-style overview: non-empty status buckets only.
  String _overviewLine(CoreJson? overview) {
    if (overview == null) {
      return '';
    }
    const statuses = [
      (key: 'cached', showSize: true),
      (key: 'loading', showSize: false),
      (key: 'pending', showSize: false),
      (key: 'failed', showSize: false),
    ];
    final parts = <String>[];
    for (final status in statuses) {
      final bucket = asCoreJson(overview[status.key]);
      final count = bucket?['count'];
      final n = count is num ? count.round() : 0;
      if (n <= 0) {
        continue;
      }
      final duration = bucket?['duration_seconds'];
      final chunk = <String>[
        '$n ${status.key}',
        if (duration is num) formatCacheDuration(duration),
      ];
      if (status.showSize) {
        final size = bucket?['size_bytes'];
        if (size is num && size > 0) {
          chunk.add(formatCacheBytes(size.round()));
        }
      }
      parts.add(chunk.join(' · '));
    }
    return parts.join(' · ');
  }

  String _mixDisplayTitle(CoreJson mix) {
    final cleaned = displayTitleCleanup(
      mix['title'] as String?,
      artist: mix['artist'] as String?,
      releaseYear: mix['release_year'],
    );
    return cleaned.isEmpty ? 'Mix' : cleaned;
  }

  String _mixSubtitle(CoreJson mix) {
    final parts = <String>[
      if (mix['artist'] != null) '${mix['artist']}',
      if (mix['duration_seconds'] is num)
        formatCacheDuration(mix['duration_seconds'] as num),
      '${mix['status'] ?? 'pending'}',
    ];

    final status = mix['status'];
    if (status == 'cached' && mix['size_bytes'] is num) {
      parts.add(formatCacheBytes((mix['size_bytes'] as num).round()));
    } else if (status == 'loading') {
      final done = mix['downloaded_bytes'];
      final total = mix['total_bytes'];
      if (done is num && total is num && total > 0) {
        parts.add('${(100 * done / total).clamp(0, 100).round()}%');
      } else if (total is num && total > 0) {
        parts.add(formatCacheBytes(total.round()));
      } else if (done is num) {
        parts.add(formatCacheBytes(done.round()));
      }
    } else if (status == 'failed') {
      final err = mix['cache_error'];
      if (err is String && err.isNotEmpty) {
        parts.add(err);
      }
    }

    return parts.join(' · ');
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
