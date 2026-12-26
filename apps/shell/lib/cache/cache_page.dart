import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../playlog/playlog_controller.dart';
import '../shared/focus_toolbar.dart';
import '../shared/list_filters.dart';
import '../shared/platform_source_link.dart';
import '../shared/release_label.dart';
import '../shared/reveal_expanded.dart';
import '../shared/swipe_actions.dart';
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
  final ScrollController _scroll = ScrollController();
  final GlobalKey _revealKey = GlobalKey();

  /// Hosts [_revealKey] through expand and bottom-fold collapse so the
  /// intent line can be scrolled back into view after the mixes shrink away.
  String? _revealGroupId;

  /// Session expand/collapse + reveal (tile header and end-fold both use this).
  void _setGroupFold(String groupId, bool open) {
    _revealGroupId = groupId;
    _controller.setGroupExpanded(groupId, open);
    scheduleRevealExpanded(
      key: _revealKey,
      scroll: _scroll,
      isMounted: () => mounted,
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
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
    final groups = c.visibleGroups;
    // Total is bag-wide and mix-id unique (one File shared across Intents).
    final totalOverview = cacheOverviewAggregateUniqueMixes(c.groups);
    // Shared sqrt scale: intents + Total so equal minutes match width.
    var maxDuration = 0;
    for (final overview in [
      totalOverview,
      for (final group in groups) asCoreJson(group['overview']),
    ]) {
      final peak = cacheOverviewMaxBucketDuration(overview);
      final total = cacheOverviewTotalDuration(overview);
      final scaleFor = peak > total ? peak : total;
      if (scaleFor > maxDuration) maxDuration = scaleFor;
    }
    final hasTotal = c.groups.isNotEmpty;
    final totalChrome = hasTotal
        ? Material(
            color: Theme.of(context).colorScheme.surface,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _totalRow(
                    context,
                    totalOverview,
                    maxDurationSeconds: maxDuration,
                    freeSpaceBytes: _dataFreeBytes(c.snapshot),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 4),
                    child: _CacheOverviewDurationAxis(
                      maxDurationSeconds: maxDuration,
                    ),
                  ),
                ],
              ),
            ),
          )
        : null;
    // Narrow: axis above Total so it sits between the scroller and Total.
    final totalChromeNarrow = hasTotal
        ? Material(
            color: Theme.of(context).colorScheme.surface,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 6),
                    child: _CacheOverviewDurationAxis(
                      maxDurationSeconds: maxDuration,
                    ),
                  ),
                  _totalRow(
                    context,
                    totalOverview,
                    maxDurationSeconds: maxDuration,
                    freeSpaceBytes: _dataFreeBytes(c.snapshot),
                  ),
                ],
              ),
            ),
          )
        : null;
    final list = Expanded(
      child: ListView(
        controller: _scroll,
        padding: const EdgeInsets.all(16),
        children: [
          if (c.error != null)
            Text(c.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          for (final group in groups)
            _intentFold(context, group, maxDurationSeconds: maxDuration),
        ],
      ),
    );
    // Wide: toolbar + sticky Total above; narrow: sticky Total above toolbar.
    // Only the intent list scrolls.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: wide
          ? [
              toolbar,
              if (totalChrome != null) totalChrome,
              list,
            ]
          : [
              list,
              if (totalChromeNarrow != null) totalChromeNarrow,
              toolbar,
            ],
    );
  }

  /// Leading fold before the intent name (same glyph size as Catalog).
  static const double _foldGlyphSize = 20;

  /// Local-device assigned listening budget for a Cache intent group.
  static int? _groupAssignedSeconds(CoreJson group) {
    final raw = group['budget_seconds'];
    if (raw is! num || raw <= 0) return null;
    return raw.round();
  }

  /// Free bytes on the bag data partition (`cache_snapshot.data_free_bytes`).
  static int? _dataFreeBytes(CoreJson? snapshot) {
    final raw = snapshot?['data_free_bytes'];
    if (raw is! num || raw < 0) return null;
    return raw.round();
  }

  /// Aggregate Total row: same chrome as an intent fold, no chevron.
  Widget _totalRow(
    BuildContext context,
    CoreJson overview, {
    required int maxDurationSeconds,
    int? freeSpaceBytes,
  }) {
    return Padding(
      key: const Key('cache-overview-total'),
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Match intent content inset (fold glyph width) without a chevron.
          const SizedBox(width: _foldGlyphSize),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _CacheIntentTitle(
                  key: const Key('cache-overview-title-total'),
                  name: 'Total',
                  overview: overview,
                  maxDurationSeconds: maxDurationSeconds,
                  freeSpaceBytes: freeSpaceBytes,
                ),
                const SizedBox(height: 4),
                _CacheIntentOverviewBar(
                  key: const Key('cache-overview-bar-total'),
                  overview: overview,
                  maxDurationSeconds: maxDurationSeconds,
                  freeSpaceBytes: freeSpaceBytes,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _intentFold(
    BuildContext context,
    CoreJson group, {
    required int maxDurationSeconds,
  }) {
    final key = CacheController.groupKey(group);
    final expanded = _controller.isGroupExpanded(key);
    final mixes = asCoreJsonList(group['mixes']);
    final overview = asCoreJson(group['overview']);

    // ValueKey (not PageStorageKey): Expansible restores expand from PageStorage
    // on remount, which fires onExpansionChanged during build and notifies this
    // page's ListenableBuilder → setState-during-build. Session expand lives on
    // CacheController only. Include open/shut so initiallyExpanded remounts.
    final name = group['name'] as String? ?? 'Intent';
    final titleBody = overview == null
        ? Text(name)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CacheIntentTitle(
                key: Key('cache-overview-title-$key'),
                name: name,
                overview: overview,
                maxDurationSeconds: maxDurationSeconds,
              ),
              const SizedBox(height: 4),
              _CacheIntentOverviewBar(
                key: Key('cache-overview-bar-$key'),
                overview: overview,
                maxDurationSeconds: maxDurationSeconds,
                assignedSeconds: _groupAssignedSeconds(group),
              ),
            ],
          );
    // Header: fold | name (+ bars). Fold is display-only (tile tap toggles).
    // showTrailingIcon: false — no ListTile trailing (Catalog-style).
    final tile = ExpansionTile(
      key: ValueKey<String>(
        'cache-intent-$key-${expanded ? 'open' : 'shut'}',
      ),
      initiallyExpanded: expanded,
      onExpansionChanged: (open) => _setGroupFold(key, open),
      showTrailingIcon: false,
      // No Material expand dividers above/below the open block.
      shape: const Border(),
      collapsedShape: const Border(),
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      dense: true,
      visualDensity: VisualDensity.compact,
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            key: Key('cache-intent-fold-$key'),
            expanded ? Icons.chevron_left : Icons.chevron_right,
            size: _foldGlyphSize,
          ),
          Expanded(child: titleBody),
        ],
      ),
      children: expanded
          ? [
              for (final mix in mixes)
                _cacheMixSwipeTile(context, mix),
              // End fold when unfolded (same as Catalog / Intent sequence).
              Center(
                child: SizedBox(
                  width: 48,
                  child: IconButton(
                    key: Key('cache-intent-collapse-$key'),
                    tooltip: 'Hide releases',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 28,
                    ),
                    iconSize: 20,
                    onPressed: () => _setGroupFold(key, false),
                    icon: const Icon(Icons.expand_less),
                  ),
                ),
              ),
            ]
          : const <Widget>[],
    );
    // Match InkWell (Intents): no hand cursor on desktop; click on web.
    final themed = ListTileTheme(
      data: const ListTileThemeData(
        minVerticalPadding: 0,
        horizontalTitleGap: 0,
        minLeadingWidth: 0,
        mouseCursor: WidgetStateMouseCursor.adaptiveClickable,
      ),
      child: tile,
    );
    return key == _revealGroupId
        ? KeyedSubtree(key: _revealKey, child: themed)
        : themed;
  }

  Widget _cacheMixSwipeTile(BuildContext context, CoreJson mix) {
    final mixId = mix['id']?.toString();
    final annotate = _controller.annotateMix(mix);
    final canReject =
        mixId != null && mixId.isNotEmpty && annotate['rejected'] != true;
    return SwipeActions(
      left: canReject
          ? SwipeAction(
              id: 'reject',
              icon: Icons.delete_outline,
              label: 'Reject',
              color: SwipeActionColors.reject,
              destructive: true,
              onCommit: () => unawaited(_controller.reject(mixId)),
            )
          : null,
      child: ListTile(
        dense: true,
        // Indent past the fold glyph so mixes line up with the name.
        contentPadding: const EdgeInsets.only(left: _foldGlyphSize),
        title: _mixTitleRow(context, mix),
        subtitle: _mixSubtitleColumn(context, mix),
      ),
    );
  }

  /// First line: release label + platform link + Reject.
  Widget _mixTitleRow(BuildContext context, CoreJson mix) {
    final label = formatReleaseLabel(
      artist: mix['artist'] as String?,
      title: mix['title'] as String?,
      releaseYear: mix['release_year'],
    );
    final annotate = _controller.annotateMix(mix);
    final mixId = mix['id']?.toString();
    final showReject =
        mixId != null && mixId.isNotEmpty && annotate['rejected'] != true;
    return Row(
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  label.isEmpty ? 'Mix' : label,
                  style: Theme.of(context).textTheme.titleSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              PlatformSourceLink(
                platform: mix['platform'] as String?,
                url: mix['url'] as String?,
                artistUrl: mix['artist_url'] as String?,
              ),
            ],
          ),
        ),
        if (showReject)
          _CacheRejectButton(
            mixId: mixId,
            onReject: () => _controller.reject(mixId),
          ),
      ],
    );
  }

  /// Second line: duration · status · size/%; failure on its own line.
  Widget _mixSubtitleColumn(BuildContext context, CoreJson mix) {
    final statusStyle = Theme.of(context).textTheme.bodySmall;
    final errorStyle = statusStyle?.copyWith(
      color: Theme.of(context).colorScheme.error,
    );
    final failure = _mixFailure(mix);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_mixStatusLine(mix), style: statusStyle),
        if (failure != null)
          Text(failure, style: errorStyle),
      ],
    );
  }

  String _mixStatusLine(CoreJson mix) {
    final parts = <String>[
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
    }

    return parts.join(' · ');
  }

  String? _mixFailure(CoreJson mix) {
    if (mix['status'] != 'failed') {
      return null;
    }
    final err = mix['cache_error'];
    if (err is String && err.isNotEmpty) {
      return err;
    }
    return null;
  }

}

/// Confirm-click Reject (🗑 → 💥) beside a Cache mix status line.
///
/// Same arm/confirm timeout as [AnnotateKit]; Cache only exposes Reject here.
class _CacheRejectButton extends StatefulWidget {
  const _CacheRejectButton({
    required this.mixId,
    required this.onReject,
  });

  final String mixId;
  final Future<void> Function() onReject;

  @override
  State<_CacheRejectButton> createState() => _CacheRejectButtonState();
}

class _CacheRejectButtonState extends State<_CacheRejectButton> {
  bool _armed = false;
  Timer? _confirmTimer;

  static const _confirmTimeout = Duration(seconds: 4);

  @override
  void dispose() {
    _confirmTimer?.cancel();
    super.dispose();
  }

  void _clearArm() {
    _confirmTimer?.cancel();
    _confirmTimer = null;
    _armed = false;
  }

  void _arm() {
    _confirmTimer?.cancel();
    setState(() => _armed = true);
    _confirmTimer = Timer(_confirmTimeout, () {
      if (mounted) setState(_clearArm);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const iconSize = 16.0;
    return IconButton(
      key: Key('cache-mix-reject-${widget.mixId}'),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      visualDensity: VisualDensity.compact,
      iconSize: iconSize,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ).copyWith(
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (_armed) return null;
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.pressed)) {
            return Colors.red;
          }
          return scheme.onSurface;
        }),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.pressed)) {
            return Colors.red.withValues(alpha: 0.12);
          }
          return null;
        }),
      ),
      tooltip: _armed ? 'Confirm Reject (tap again)' : 'Reject',
      onPressed: () async {
        if (!_armed) {
          _arm();
          return;
        }
        if (mounted) setState(_clearArm);
        await widget.onReject();
      },
      icon: _armed
          ? Text('💥', style: TextStyle(fontSize: iconSize, height: 1))
          : const Icon(Icons.delete_outline),
    );
  }
}

/// Companion-style overview: non-empty status buckets only (a11y).
String cacheOverviewLine(CoreJson? overview) {
  if (overview == null) {
    return '';
  }
  const statuses = [
    (key: 'cached', showSize: true),
    (key: 'failed', showSize: false),
    (key: 'pending', showSize: false),
    (key: 'loading', showSize: false),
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

/// Largest status-bucket `duration_seconds` on one intent overview.
int cacheOverviewMaxBucketDuration(CoreJson? overview) {
  if (overview == null) return 0;
  var peak = 0;
  for (final key in const ['cached', 'failed', 'pending', 'loading']) {
    final bucket = asCoreJson(overview[key]);
    final raw = bucket?['duration_seconds'];
    if (raw is num && raw.round() > peak) peak = raw.round();
  }
  return peak;
}

/// Sum of all status-bucket durations (intended cache for one intent).
int cacheOverviewTotalDuration(CoreJson? overview) {
  if (overview == null) return 0;
  var total = 0;
  for (final key in const ['cached', 'failed', 'pending', 'loading']) {
    final bucket = asCoreJson(overview[key]);
    final raw = bucket?['duration_seconds'];
    if (raw is num && raw > 0) total += raw.round();
  }
  return total;
}

/// Cache Total from all Intent mixes, counting each mix id once.
///
/// A Release assigned to two Intents shares one File; summing per-intent
/// overviews would double duration and size.
CoreJson cacheOverviewAggregateUniqueMixes(Iterable<CoreJson> groups) {
  const keys = ['cached', 'failed', 'pending', 'loading'];
  final out = <String, Map<String, int>>{
    for (final key in keys)
      key: {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
  };
  final seen = <String>{};
  for (final group in groups) {
    for (final mix in asCoreJsonList(group['mixes'])) {
      if (mix['rejected'] == true) continue;
      final id = mix['id']?.toString();
      if (id == null || id.isEmpty || !seen.add(id)) continue;
      final status = mix['status']?.toString() ?? 'pending';
      final dest = out[status];
      if (dest == null) continue;
      dest['count'] = dest['count']! + 1;
      final duration = mix['duration_seconds'];
      if (duration is num && duration > 0) {
        dest['duration_seconds'] =
            dest['duration_seconds']! + duration.round();
      }
      if (status == 'cached') {
        final size = mix['size_bytes'];
        if (size is num && size > 0) {
          dest['size_bytes'] = dest['size_bytes']! + size.round();
        }
      }
    }
  }
  return {
    for (final e in out.entries) e.key: Map<String, Object?>.from(e.value),
  };
}

/// Sqrt width factor so equal minutes match across intents (`√s/√max`).
double cacheOverviewSqrtFraction(int seconds, int maxSeconds) {
  if (seconds <= 0 || maxSeconds <= 0) return 0;
  return (math.sqrt(seconds) / math.sqrt(maxSeconds)).clamp(0.0, 1.0);
}

/// Nice duration ticks for the Cache overview axis, spaced on the √ scale.
///
/// Day marks: `1/3/7/14/28/42/70/140/280/420/700d`. Hour marks: `1/2/4/8/12h`.
/// At most 8 ticks including `0` (7 without). When more candidates fit under
/// max, snap a subset onto even √-fractions. No awkward forced max.
List<int> cacheOverviewAxisTicks(int maxSeconds) {
  if (maxSeconds <= 0) return const [0];
  const hour = 3600;
  const day = 24 * hour;
  const maxTicks = 8; // including 0
  const maxNonZero = maxTicks - 1;
  const dayMarks = <int>[
    1 * day,
    3 * day,
    7 * day,
    14 * day,
    28 * day,
    42 * day,
    70 * day,
    140 * day,
    280 * day,
    420 * day,
    700 * day,
  ];
  const hourMarks = <int>[
    1 * hour,
    2 * hour,
    4 * hour,
    8 * hour,
    12 * hour,
  ];
  const minuteMarks = <int>[
    5 * 60,
    10 * 60,
    15 * 60,
    30 * 60,
  ];

  final List<int> pool;
  if (maxSeconds >= 3 * day) {
    pool = dayMarks;
  } else if (maxSeconds >= 2 * hour) {
    pool = hourMarks;
  } else {
    pool = minuteMarks;
  }
  final candidates = [
    for (final t in pool)
      if (t <= maxSeconds) t,
  ];
  if (candidates.isEmpty) {
    final fallback = maxSeconds >= hour ? hourMarks : minuteMarks;
    candidates.addAll([
      for (final t in fallback)
        if (t <= maxSeconds) t,
    ]);
  }
  if (candidates.isEmpty) return const [0];
  if (candidates.length <= maxNonZero) {
    return <int>[0, ...candidates];
  }

  // Too many candidates: snap onto even √-track targets (always include end).
  final targets = <double>[
    for (var i = 1; i <= maxNonZero; i++) i / maxNonZero,
  ];
  final picked = <int>{};
  for (final f in targets) {
    var best = candidates.first;
    var bestDist = double.infinity;
    for (final c in candidates) {
      final dist = (cacheOverviewSqrtFraction(c, maxSeconds) - f).abs();
      if (dist < bestDist) {
        bestDist = dist;
        best = c;
      }
    }
    picked.add(best);
  }
  final out = <int>[0, ...picked]..sort();
  return out;
}

/// Axis tick label: prefer `1d` / `2d`, else `1h` / `8h`, else `30m`.
String formatCacheOverviewAxisTick(int seconds) {
  if (seconds <= 0) return '0';
  const hour = 3600;
  const day = 24 * hour;
  if (seconds >= day && seconds % day == 0) {
    return '${seconds ~/ day}d';
  }
  if (seconds >= hour && seconds % hour == 0) {
    return '${seconds ~/ hour}h';
  }
  if (seconds % 60 == 0) {
    return '${seconds ~/ 60}m';
  }
  return formatCacheDuration(seconds);
}

/// Compact size parts for title overlay: `3.5`+`GB` or `123`+`MB`.
({String value, String unit}) cacheOverviewSizeParts(int bytes) {
  const gb = 1024 * 1024 * 1024;
  const mb = 1024 * 1024;
  if (bytes >= gb) {
    final n = bytes / gb;
    final value = n >= 10 ? n.round().toString() : n.toStringAsFixed(1);
    return (value: value, unit: 'GB');
  }
  if (bytes >= mb) {
    return (value: (bytes / mb).round().toString(), unit: 'MB');
  }
  return (value: math.max(1, (bytes / 1024).round()).toString(), unit: 'KB');
}

/// Free-space cyan (light local sibling); prefer [ShellAccents.of].cacheFree.
Color get cacheOverviewFreeSpaceCyan => ShellAccents.light.cacheFree;

/// Cached-status fill (light local); prefer [ShellAccents.of].cacheCached.
Color get cacheOverviewCachedBlue => ShellAccents.light.cacheCached;

/// Total-line free-space chrome: `12` + smaller `GB` + ` free`.
class CacheOverviewFreeSpaceLabel extends StatelessWidget {
  const CacheOverviewFreeSpaceLabel({
    super.key,
    required this.bytes,
    this.valueFontSize = 12,
    this.unitFontSize = 9,
    this.color,
  });

  final int bytes;
  final double valueFontSize;
  final double unitFontSize;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final parts = cacheOverviewSizeParts(bytes);
    final tint = color ?? ShellAccents.of(context).cacheFree;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: parts.value,
            style: TextStyle(
              color: tint,
              fontSize: valueFontSize,
              height: 1,
              fontWeight: FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          TextSpan(
            text: parts.unit,
            style: TextStyle(
              color: tint,
              fontSize: unitFontSize,
              height: 1,
              fontWeight: FontWeight.w500,
            ),
          ),
          TextSpan(
            text: ' free',
            style: TextStyle(
              color: tint,
              fontSize: valueFontSize,
              height: 1,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
      maxLines: 1,
      softWrap: false,
    );
  }
}

/// Laid-out size of [CacheOverviewSizeLabel] for [bytes] (value + unit glyphs).
Size cacheOverviewSizeLabelExtent(
  int bytes, {
  double valueFontSize = 13,
  double unitFontSize = 9,
}) {
  final parts = cacheOverviewSizeParts(bytes);
  final painter = TextPainter(
    text: TextSpan(
      children: [
        TextSpan(
          text: parts.value,
          style: TextStyle(
            fontSize: valueFontSize,
            fontWeight: FontWeight.w600,
          ),
        ),
        TextSpan(
          text: parts.unit,
          style: TextStyle(
            fontSize: unitFontSize,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  return painter.size;
}

/// Laid-out size of [CacheOverviewFreeSpaceLabel] (`N` + unit + ` free`).
Size cacheOverviewFreeSpaceLabelExtent(
  int bytes, {
  double valueFontSize = 12,
  double unitFontSize = 9,
}) {
  final parts = cacheOverviewSizeParts(bytes);
  final painter = TextPainter(
    text: TextSpan(
      children: [
        TextSpan(
          text: parts.value,
          style: TextStyle(
            fontSize: valueFontSize,
            fontWeight: FontWeight.w500,
          ),
        ),
        TextSpan(
          text: parts.unit,
          style: TextStyle(
            fontSize: unitFontSize,
            fontWeight: FontWeight.w500,
          ),
        ),
        TextSpan(
          text: ' free',
          style: TextStyle(
            fontSize: valueFontSize,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  return painter.size;
}

/// Free-space bar width as a multiple of the cached Total bar.
///
/// Uses `√(free/cached)` (may exceed 1). [maxRatio] is how far past the
/// cached bar the free row may grow (1 = cached width only; >1 when the
/// Total size label width is added). [truncated] when the √ width still
/// does not fit in that extended max.
({double ratio, bool truncated}) cacheOverviewFreeSpaceBarRatio({
  required int freeBytes,
  required int cachedBytes,
  double maxRatio = 1.0,
}) {
  if (freeBytes <= 0 || cachedBytes <= 0 || maxRatio <= 0) {
    return (ratio: 0.0, truncated: false);
  }
  final trueRatio = math.sqrt(freeBytes) / math.sqrt(cachedBytes);
  if (trueRatio <= maxRatio) {
    return (ratio: trueRatio, truncated: false);
  }
  return (ratio: maxRatio, truncated: true);
}

/// Horizontal origin for the free-space label on the Total title row.
///
/// Prefers the slot between [nameWidth] and the size label; when the cached
/// bar end sits in that slot, centers on [barEndX] instead.
double cacheOverviewFreeSpaceLeft({
  required double maxWidth,
  required double freeWidth,
  required double nameWidth,
  required double sizeLeft,
  required bool hasSize,
  required double barEndX,
}) {
  const gap = 6.0;
  final minLeft = nameWidth + gap;
  final sizeEdge = hasSize ? sizeLeft : maxWidth;
  final maxLeft = math.max(0.0, maxWidth - freeWidth);
  final cappedMax = hasSize
      ? math.max(minLeft, sizeLeft - gap - freeWidth)
      : maxLeft;

  if (barEndX > nameWidth && barEndX < sizeEdge) {
    return (barEndX - freeWidth / 2).clamp(minLeft, math.max(minLeft, cappedMax));
  }
  final mid = (minLeft + sizeEdge) / 2 - freeWidth / 2;
  return mid.clamp(minLeft, math.max(minLeft, cappedMax));
}

/// Horizontal origin for the size label on the intent title row.
double cacheOverviewSizeLeft({
  required double maxWidth,
  required double sizeWidth,
  required double nameWidth,
  required double barEndX,
}) {
  const gap = 6.0;
  final behindName = nameWidth + gap;
  final double left;
  if (barEndX <= nameWidth) {
    // Bar shorter than the name → sit directly behind the name.
    left = behindName;
  } else {
    // Prefer centered on the bar end, but never overlap the name
    // (short names + mid-length bars used to slide the size under the text).
    left = math.max(barEndX - sizeWidth / 2, behindName);
  }
  final maxLeft = math.max(0.0, maxWidth - sizeWidth);
  return left.clamp(0.0, maxLeft);
}

/// Value + smaller unit (`3.5` `GB`).
class CacheOverviewSizeLabel extends StatelessWidget {
  const CacheOverviewSizeLabel({
    super.key,
    required this.bytes,
    this.valueFontSize = 13,
    this.unitFontSize = 9,
    this.color,
  });

  final int bytes;
  final double valueFontSize;
  final double unitFontSize;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final parts = cacheOverviewSizeParts(bytes);
    final base = color ?? ShellAccents.of(context).cacheCached;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: parts.value,
            style: TextStyle(
              color: base,
              fontSize: valueFontSize,
              height: 1,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          TextSpan(
            text: parts.unit,
            style: TextStyle(
              color: base,
              fontSize: unitFontSize,
              height: 1,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
      maxLines: 1,
      softWrap: false,
    );
  }
}

/// Intent name with cached size placed relative to the overview bar end.
class _CacheIntentTitle extends StatelessWidget {
  const _CacheIntentTitle({
    super.key,
    required this.name,
    required this.overview,
    required this.maxDurationSeconds,
    this.freeSpaceBytes,
  });

  final String name;
  final CoreJson overview;
  final int maxDurationSeconds;

  /// Bag data-partition free space (Total row only).
  final int? freeSpaceBytes;

  @override
  Widget build(BuildContext context) {
    final cachedRaw = asCoreJson(overview['cached'])?['size_bytes'];
    final sizeBytes =
        cachedRaw is num && cachedRaw > 0 ? cachedRaw.round() : 0;
    final freeBytes =
        freeSpaceBytes != null && freeSpaceBytes! > 0 ? freeSpaceBytes : null;
    final nameStyle = Theme.of(context).textTheme.titleMedium;
    final namePainter = TextPainter(
      text: TextSpan(text: name, style: nameStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    );

    final intended = cacheOverviewTotalDuration(overview);
    var scale = maxDurationSeconds;
    if (scale <= 0) scale = intended;
    final fraction = cacheOverviewSqrtFraction(intended, scale);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        namePainter.layout(maxWidth: maxWidth);
        final nameWidth = namePainter.width;

        if (sizeBytes <= 0 && freeBytes == null) {
          return Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: nameStyle,
          );
        }

        // Same geometry as the bar track under the title (count lead + fill).
        const lead = _CacheIntentOverviewBar.releaseCountLeadWidth;
        const gap = 6.0;
        const trail = _CacheIntentOverviewBar.durationTrailWidth + 6.0;
        final track = math.max(0.0, maxWidth - trail);
        final inner = math.max(0.0, track - lead - gap);
        final barEndX = lead + gap + inner * fraction;

        Widget? sizeLabel;
        var sizeWidth = 0.0;
        var sizeHeight = 0.0;
        if (sizeBytes > 0) {
          sizeLabel = CacheOverviewSizeLabel(
            key: const Key('cache-overview-cached-size'),
            bytes: sizeBytes,
          );
          final sizeExtent = cacheOverviewSizeLabelExtent(sizeBytes);
          sizeWidth = sizeExtent.width;
          sizeHeight = sizeExtent.height;
        }

        Widget? freeLabel;
        var freeWidth = 0.0;
        if (freeBytes != null) {
          const valueSize = 12.0;
          const unitSize = 9.0;
          freeWidth = cacheOverviewFreeSpaceLabelExtent(freeBytes).width;
          freeLabel = CacheOverviewFreeSpaceLabel(
            key: const Key('cache-overview-free-space'),
            bytes: freeBytes,
            valueFontSize: valueSize,
            unitFontSize: unitSize,
          );
        }

        // When free ≫ cached, put free in the size slot (near bar end) and
        // cached size in the free slot so the larger figure sits right.
        final swapPositions =
            freeLabel != null && sizeLabel != null && freeBytes! > sizeBytes;
        final sizeSlotWidth = swapPositions ? freeWidth : sizeWidth;
        final freeSlotWidth = swapPositions ? sizeWidth : freeWidth;
        final hasSizeSlot = sizeLabel != null;
        final sizeSlotLeft = hasSizeSlot
            ? cacheOverviewSizeLeft(
                maxWidth: maxWidth,
                sizeWidth: sizeSlotWidth,
                nameWidth: nameWidth,
                barEndX: barEndX,
              )
            : 0.0;
        final freeSlotLeft = freeLabel != null
            ? cacheOverviewFreeSpaceLeft(
                maxWidth: maxWidth,
                freeWidth: freeSlotWidth,
                nameWidth: nameWidth,
                sizeLeft: sizeSlotLeft,
                hasSize: hasSizeSlot,
                barEndX: barEndX,
              )
            : 0.0;
        final sizeLeft = swapPositions ? freeSlotLeft : sizeSlotLeft;
        final freeLeft = swapPositions ? sizeSlotLeft : freeSlotLeft;

        return SizedBox(
          width: maxWidth,
          height: math.max(namePainter.height, sizeHeight),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                bottom: 0,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: nameStyle,
                  ),
                ),
              ),
              if (freeLabel != null)
                Positioned(
                  left: freeLeft,
                  top: 0,
                  bottom: 0,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: freeLabel,
                  ),
                ),
              if (sizeLabel != null)
                Positioned(
                  left: sizeLeft,
                  top: 0,
                  bottom: 0,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: sizeLabel,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Duration axis under/over Total: baseline + ticks aligned to the bar track.
class _CacheOverviewDurationAxis extends StatelessWidget {
  const _CacheOverviewDurationAxis({required this.maxDurationSeconds});

  final int maxDurationSeconds;

  static const _tickHeight = 4.0;
  static const _labelFontSize = 8.5;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ticks = cacheOverviewAxisTicks(maxDurationSeconds);
    final labelStyle = TextStyle(
      color: scheme.onSurfaceVariant,
      fontSize: _labelFontSize,
      height: 1,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      key: const Key('cache-overview-duration-axis'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Match intent/Total content inset (fold glyph width).
        const SizedBox(width: _CachePageState._foldGlyphSize),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              const lead = _CacheIntentOverviewBar.releaseCountLeadWidth;
              const gap = 6.0;
              const trailGap = 6.0;
              const trail = _CacheIntentOverviewBar.durationTrailWidth;
              final trackLeft = lead + gap;
              final trackW = math.max(
                0.0,
                constraints.maxWidth - trackLeft - trailGap - trail,
              );
              final axisColor = scheme.outlineVariant;
              return SizedBox(
                height: _tickHeight + 2 + _labelFontSize + 2,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: trackLeft,
                      width: trackW,
                      top: 0,
                      height: _tickHeight + 1,
                      child: CustomPaint(
                        painter: _CacheOverviewAxisPainter(
                          color: axisColor,
                          fractions: [
                            for (final t in ticks)
                              cacheOverviewSqrtFraction(
                                t,
                                maxDurationSeconds,
                              ),
                          ],
                          tickHeight: _tickHeight,
                        ),
                      ),
                    ),
                    for (final t in ticks)
                      _axisLabel(
                        seconds: t,
                        trackLeft: trackLeft,
                        trackW: trackW,
                        maxSeconds: maxDurationSeconds,
                        style: labelStyle,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _axisLabel({
    required int seconds,
    required double trackLeft,
    required double trackW,
    required int maxSeconds,
    required TextStyle style,
  }) {
    final label = formatCacheOverviewAxisTick(seconds);
    final painter = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final fraction = cacheOverviewSqrtFraction(seconds, maxSeconds);
    final double left;
    if (fraction <= 0.001) {
      left = trackLeft;
    } else if (fraction >= 0.999) {
      left = trackLeft + trackW - painter.width;
    } else {
      left = trackLeft + trackW * fraction - painter.width / 2;
    }
    return Positioned(
      left: left.clamp(0.0, math.max(0.0, trackLeft + trackW)),
      top: _tickHeight + 2,
      child: Text(
        label,
        key: Key('cache-overview-axis-tick-$seconds'),
        maxLines: 1,
        softWrap: false,
        style: style,
      ),
    );
  }
}

class _CacheOverviewAxisPainter extends CustomPainter {
  _CacheOverviewAxisPainter({
    required this.color,
    required this.fractions,
    required this.tickHeight,
  });

  final Color color;
  final List<double> fractions;
  final double tickHeight;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square;
    final y = tickHeight;
    canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    for (final f in fractions) {
      final x = (size.width * f.clamp(0.0, 1.0));
      canvas.drawLine(Offset(x, y), Offset(x, y - tickHeight), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CacheOverviewAxisPainter old) =>
      color != old.color ||
      tickHeight != old.tickHeight ||
      !_listEquals(fractions, old.fractions);

  static bool _listEquals(List<double> a, List<double> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Cyan free-space fill with a striped end break (√ width exceeds extended max).
class _FreeSpaceTruncatedBarPainter extends CustomPainter {
  const _FreeSpaceTruncatedBarPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final solid = Paint()..color = color;
    // Solid body; overflow cut-off stripes only on the right end.
    final stripeStart = size.width * 0.72;
    canvas.drawRect(Rect.fromLTRB(0, 0, stripeStart, size.height), solid);

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(stripeStart, 0, size.width, size.height));
    final stripe = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    const step = 4.0;
    for (var x = stripeStart - size.height;
        x < size.width + size.height;
        x += step) {
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x + size.height, 0),
        stripe,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _FreeSpaceTruncatedBarPainter old) =>
      color != old.color;
}

/// Per-status duration bars (layered vertically), sqrt-scaled vs max bucket.
class _CacheIntentOverviewBar extends StatelessWidget {
  const _CacheIntentOverviewBar({
    super.key,
    required this.overview,
    required this.maxDurationSeconds,
    this.assignedSeconds,
    this.freeSpaceBytes,
  });

  final CoreJson overview;

  /// Max bucket/total duration among visible intents (shared sqrt scale).
  final int maxDurationSeconds;

  /// Local-device Intent hours (`budget_seconds`); draws a tick on the track.
  final int? assignedSeconds;

  /// Bag data free bytes (Total row only); cyan bar above cached.
  final int? freeSpaceBytes;

  static const _barHeight = 8.0;
  /// Taller than the fill so `N♪` (descenders) is not clipped on mobile.
  static const _rowHeight = 10.0;
  static const _barGap = 2.0;
  /// Fixed lead so all fills share a left edge (`999 ♪` tabular).
  static const releaseCountLeadWidth = 40.0;
  /// Fixed trail so bars shrink and `h:mm` aligns across intents.
  static const durationTrailWidth = 32.0;
  static const _durationFontSize = 8.5;

  /// Companion `--cache-stat-*` hues. Order: cached → failed → pending → loading.
  static List<({String key, Color color})> _statusesFor(
    ShellAccentPalette accents,
  ) =>
      [
        (key: 'cached', color: accents.cacheCached),
        (key: 'failed', color: const Color(0xFFE57373)),
        (key: 'pending', color: accents.warning),
        (key: 'loading', color: const Color(0xFF6CB89A)),
      ];

  TextStyle _labelStyle(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TextStyle(
      color: scheme.onSurfaceVariant,
      fontSize: _durationFontSize,
      height: 1,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  Widget _countLead(BuildContext context, String statusKey, int count) {
    return SizedBox(
      width: releaseCountLeadWidth,
      child: count <= 0
          ? null
          : Align(
              alignment: Alignment.centerRight,
              child: Text(
                '$count ♪',
                key: Key('cache-overview-release-count-$statusKey'),
                maxLines: 1,
                softWrap: false,
                style: _labelStyle(context),
              ),
            ),
    );
  }

  Widget? _durationTrail(
    BuildContext context,
    String statusKey,
    int seconds,
  ) {
    if (seconds <= 0) return null;
    return Text(
      formatCacheDuration(seconds),
      key: Key('cache-overview-duration-$statusKey'),
      maxLines: 1,
      softWrap: false,
      style: _labelStyle(context),
    );
  }

  static String _barCategoryLabel(String key) {
    if (key.isEmpty) return key;
    return '${key[0].toUpperCase()}${key.substring(1)}';
  }

  Widget _statusRow({
    required String key,
    required int count,
    required int trailSeconds,
    required double fraction,
    required Widget fill,
  }) {
    return Tooltip(
      message: _barCategoryLabel(key),
      child: SizedBox(
        key: Key('cache-overview-row-$key'),
        height: _rowHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Builder(builder: (context) => _countLead(context, key, count)),
            const SizedBox(width: 6),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // Same trail on every row so fills share a track; longest bar
                  // shrinks to leave room for duration after the fill.
                  const trailGap = 6.0;
                  final track = math.max(
                    0.0,
                    constraints.maxWidth - trailGap - durationTrailWidth,
                  );
                  final barWidth = (track * fraction).clamp(0.0, track);
                  final padAfterBar = math.max(0.0, track - barWidth);
                  final duration = Builder(
                    builder: (context) =>
                        _durationTrail(context, key, trailSeconds) ??
                        const SizedBox.shrink(),
                  );
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Thin fill centered in the taller label row.
                      SizedBox(
                        width: barWidth,
                        height: _barHeight,
                        child: fraction <= 0
                            ? null
                            : ClipRRect(
                                borderRadius:
                                    BorderRadius.circular(_barHeight / 2),
                                child: fill,
                              ),
                      ),
                      // Duration directly behind this row's fill.
                      const SizedBox(width: trailGap),
                      SizedBox(
                        width: durationTrailWidth,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: duration,
                        ),
                      ),
                      SizedBox(width: padAfterBar),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Free-space row: no duration trail; bar may grow past the cached fill by
  /// the Total size-label width (into that empty trail). Stripes only when
  /// √(free/cached) still exceeds that extended max.
  Widget _freeSpaceRow({
    required double cachedBarFraction,
    required int freeBytes,
    required int cachedBytes,
    required double sizeLabelWidth,
  }) {
    return Tooltip(
      message: 'Free',
      child: SizedBox(
        key: const Key('cache-overview-row-free'),
        height: _rowHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const SizedBox(width: releaseCountLeadWidth),
            const SizedBox(width: 6),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  const trailGap = 6.0;
                  final track = math.max(
                    0.0,
                    constraints.maxWidth - trailGap - durationTrailWidth,
                  );
                  final cachedBarW = track * cachedBarFraction;
                  final maxFreeW = math
                      .min(constraints.maxWidth, cachedBarW + sizeLabelWidth)
                      .clamp(0.0, constraints.maxWidth);
                  final maxRatio =
                      cachedBarW > 0 ? maxFreeW / cachedBarW : 1.0;
                  final freeMeta = cacheOverviewFreeSpaceBarRatio(
                    freeBytes: freeBytes,
                    cachedBytes: cachedBytes,
                    maxRatio: maxRatio,
                  );
                  final freeW =
                      (cachedBarW * freeMeta.ratio).clamp(0.0, maxFreeW);
                  if (freeW <= 0) return const SizedBox.shrink();
                  final freeColor = ShellAccents.of(context).cacheFree;
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: freeW,
                      height: _barHeight,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(_barHeight / 2),
                        child: freeMeta.truncated
                            ? CustomPaint(
                                key: const Key('cache-overview-seg-free'),
                                painter: _FreeSpaceTruncatedBarPainter(
                                  color: freeColor,
                                ),
                              )
                            : ColoredBox(
                                key: const Key('cache-overview-seg-free'),
                                color: freeColor,
                              ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final a11y = cacheOverviewLine(overview);
    final cachedBucket = asCoreJson(overview['cached']);
    final cachedSize = cachedBucket?['size_bytes'];
    final sizeBytes =
        cachedSize is num && cachedSize > 0 ? cachedSize.round() : 0;

    // Always reserve all four status rows so heights/positions stay stable.
    final accents = ShellAccents.of(context);
    final bars = <({String key, Color color, int seconds, int count})>[];
    for (final status in _statusesFor(accents)) {
      final bucket = asCoreJson(overview[status.key]);
      final rawSeconds = bucket?['duration_seconds'];
      final rawCount = bucket?['count'];
      final seconds = rawSeconds is num ? rawSeconds.round() : 0;
      final count = rawCount is num ? rawCount.round() : 0;
      bars.add((
        key: status.key,
        color: status.color,
        seconds: seconds,
        count: count,
      ));
    }

    final intended = cacheOverviewTotalDuration(overview);
    final hasAnyDuration = intended > 0;
    if (a11y.isEmpty && sizeBytes <= 0 && !hasAnyDuration) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    var scale = maxDurationSeconds;
    if (scale <= 0) {
      scale = intended;
      for (final bar in bars) {
        if (bar.seconds > scale) scale = bar.seconds;
      }
    }

    final trackChildren = <Widget>[];
    final cachedBarFraction = cacheOverviewSqrtFraction(intended, scale);
    final freeBytes =
        freeSpaceBytes != null && freeSpaceBytes! > 0 ? freeSpaceBytes! : 0;
    if (freeBytes > 0 && sizeBytes > 0) {
      trackChildren.add(
        _freeSpaceRow(
          cachedBarFraction: cachedBarFraction,
          freeBytes: freeBytes,
          cachedBytes: sizeBytes,
          sizeLabelWidth: cacheOverviewSizeLabelExtent(sizeBytes).width,
        ),
      );
      trackChildren.add(const SizedBox(height: _barGap));
    }
    for (var i = 0; i < bars.length; i++) {
      if (i > 0) trackChildren.add(const SizedBox(height: _barGap));
      final bar = bars[i];
      if (bar.key == 'cached') {
        // Blue = cached; grey = still missing toward intended (all statuses).
        final cachedSeconds = bar.seconds;
        final missing = intended > cachedSeconds ? intended - cachedSeconds : 0;
        trackChildren.add(
          _statusRow(
            key: bar.key,
            count: bar.count,
            trailSeconds: cachedSeconds,
            fraction: cachedBarFraction,
            fill: intended <= 0
                ? const SizedBox.expand()
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (cachedSeconds > 0)
                        Expanded(
                          flex: cachedSeconds,
                          child: ColoredBox(
                            key: const Key('cache-overview-seg-cached'),
                            color: bar.color,
                          ),
                        ),
                      if (missing > 0)
                        Expanded(
                          flex: missing,
                          child: ColoredBox(
                            key: const Key('cache-overview-seg-cached-missing'),
                            color: scheme.outlineVariant,
                          ),
                        ),
                    ],
                  ),
          ),
        );
        continue;
      }
      trackChildren.add(
        _statusRow(
          key: bar.key,
          count: bar.count,
          trailSeconds: bar.seconds,
          fraction: cacheOverviewSqrtFraction(bar.seconds, scale),
          fill: ColoredBox(
            key: Key('cache-overview-seg-${bar.key}'),
            color: bar.color,
          ),
        ),
      );
    }

    final assigned = assignedSeconds;
    final assignedFraction = assigned != null && assigned > 0
        ? cacheOverviewSqrtFraction(assigned, scale)
        : null;

    final barsColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: trackChildren,
    );

    // Assigned tick only crosses the cached fill (not free/failed/… rows).
    final hasFreeRow = freeBytes > 0 && sizeBytes > 0;
    final cachedRowTop = hasFreeRow ? _rowHeight + _barGap : 0.0;
    final assignedMarkTop =
        cachedRowTop + (_rowHeight - _barHeight) / 2;

    final marked = assignedFraction == null
        ? barsColumn
        : LayoutBuilder(
            builder: (context, constraints) {
              const trailGap = 6.0;
              final track = math.max(
                0.0,
                constraints.maxWidth -
                    releaseCountLeadWidth -
                    6.0 -
                    trailGap -
                    durationTrailWidth,
              );
              final x = releaseCountLeadWidth +
                  6.0 +
                  (track * assignedFraction).clamp(0.0, track);
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  barsColumn,
                  // Small vertical mark at assigned hours (cached bar only).
                  Positioned(
                    key: const Key('cache-overview-assigned-mark'),
                    left: x - 0.5,
                    top: assignedMarkTop,
                    height: _barHeight,
                    width: 1,
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: scheme.onSurface.withValues(alpha: 0.55),
                      ),
                    ),
                  ),
                ],
              );
            },
          );

    // Dense breakdown stays on Semantics only; hover is per-row category.
    return Semantics(
      label: a11y.isEmpty ? 'Cache overview' : a11y,
      child: marked,
    );
  }
}
