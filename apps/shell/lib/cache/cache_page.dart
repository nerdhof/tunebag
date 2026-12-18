import 'dart:math' as math;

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
    final totalOverview = cacheOverviewAggregate([
      for (final group in groups) asCoreJson(group['overview']),
    ]);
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
    final list = Expanded(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (c.error != null)
            Text(c.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (groups.isNotEmpty) ...[
            _totalRow(context, totalOverview, maxDurationSeconds: maxDuration),
            const SizedBox(height: 8),
          ],
          for (final group in groups)
            _intentFold(context, group, maxDurationSeconds: maxDuration),
        ],
      ),
    );
    // Wide: toolbar above; narrow: below (above Player / bottom nav).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: wide ? [toolbar, list] : [list, toolbar],
    );
  }

  /// Leading fold before the intent name (same glyph size as Catalog).
  static const double _foldGlyphSize = 20;

  /// Aggregate Total row: same chrome as an intent fold, no chevron.
  Widget _totalRow(
    BuildContext context,
    CoreJson overview, {
    required int maxDurationSeconds,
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
                ),
                const SizedBox(height: 4),
                _CacheIntentOverviewBar(
                  key: const Key('cache-overview-bar-total'),
                  overview: overview,
                  maxDurationSeconds: maxDurationSeconds,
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
      onExpansionChanged: (open) => _controller.setGroupExpanded(key, open),
      showTrailingIcon: false,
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
                ListTile(
                  dense: true,
                  // Indent past the fold glyph so mixes line up with the name.
                  contentPadding: const EdgeInsets.only(left: _foldGlyphSize),
                  title: Text(_mixDisplayTitle(mix)),
                  subtitle: Text(_mixSubtitle(mix)),
                ),
            ]
          : const <Widget>[],
    );
    return ListTileTheme(
      data: const ListTileThemeData(
        minVerticalPadding: 0,
        horizontalTitleGap: 0,
        minLeadingWidth: 0,
      ),
      child: tile,
    );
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

}

/// Companion-style overview: non-empty status buckets only (a11y / tooltip).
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

/// Sum status buckets across intent overviews (Cache Total row).
CoreJson cacheOverviewAggregate(Iterable<CoreJson?> overviews) {
  const keys = ['cached', 'failed', 'pending', 'loading'];
  final out = <String, Map<String, int>>{
    for (final key in keys)
      key: {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
  };
  for (final overview in overviews) {
    if (overview == null) continue;
    for (final key in keys) {
      final bucket = asCoreJson(overview[key]);
      if (bucket == null) continue;
      final dest = out[key]!;
      for (final field in const ['count', 'duration_seconds', 'size_bytes']) {
        final raw = bucket[field];
        if (raw is num && raw > 0) dest[field] = dest[field]! + raw.round();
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

/// Horizontal origin for the size label on the intent title row.
double cacheOverviewSizeLeft({
  required double maxWidth,
  required double sizeWidth,
  required double nameWidth,
  required double barEndX,
}) {
  const gap = 6.0;
  final double left;
  if (barEndX <= nameWidth) {
    // Bar shorter than the name → sit directly behind the name.
    left = nameWidth + gap;
  } else {
    // Prefer centered on the bar end.
    left = barEndX - sizeWidth / 2;
  }
  final maxLeft = math.max(0.0, maxWidth - sizeWidth);
  // Clamp into the area (leftmost when centering would overflow left).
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
    final base = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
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
  });

  final String name;
  final CoreJson overview;
  final int maxDurationSeconds;

  @override
  Widget build(BuildContext context) {
    final cachedRaw = asCoreJson(overview['cached'])?['size_bytes'];
    final sizeBytes =
        cachedRaw is num && cachedRaw > 0 ? cachedRaw.round() : 0;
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

        if (sizeBytes <= 0) {
          return Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: nameStyle,
          );
        }

        final sizeLabel = CacheOverviewSizeLabel(
          key: const Key('cache-overview-cached-size'),
          bytes: sizeBytes,
        );
        final sizePainter = TextPainter(
          text: TextSpan(
            children: [
              TextSpan(
                text: cacheOverviewSizeParts(sizeBytes).value,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              TextSpan(
                text: cacheOverviewSizeParts(sizeBytes).unit,
                style: const TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        final sizeWidth = sizePainter.width;

        // Same geometry as the bar track under the title (lead + gap + fill),
        // leaving room for the trailing `N♪` count.
        const lead = _CacheIntentOverviewBar.durationLeadWidth;
        const gap = 6.0;
        const trail = _CacheIntentOverviewBar.releaseCountTrailWidth + 6.0;
        final track = math.max(0.0, maxWidth - trail);
        final inner = math.max(0.0, track - lead - gap);
        final barEndX = lead + gap + inner * fraction;

        final left = cacheOverviewSizeLeft(
          maxWidth: maxWidth,
          sizeWidth: sizeWidth,
          nameWidth: nameWidth,
          barEndX: barEndX,
        );

        return SizedBox(
          width: maxWidth,
          height: math.max(
            namePainter.height,
            sizePainter.height,
          ),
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
              Positioned(
                left: left,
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

/// Per-status duration bars (layered vertically), sqrt-scaled vs max bucket.
class _CacheIntentOverviewBar extends StatelessWidget {
  const _CacheIntentOverviewBar({
    super.key,
    required this.overview,
    required this.maxDurationSeconds,
  });

  final CoreJson overview;

  /// Max bucket/total duration among visible intents (shared sqrt scale).
  final int maxDurationSeconds;

  static const _barHeight = 8.0;
  static const _barGap = 2.0;
  /// Fixed lead so all fills share a left edge (`h:mm` tabular).
  static const durationLeadWidth = 32.0;
  /// Fixed trail so bars shrink and `999 ♪` aligns across intents.
  static const releaseCountTrailWidth = 40.0;
  /// Fits inside [_barHeight] without clipping the glyph.
  static const _durationFontSize = 8.5;

  /// Companion `--cache-stat-*` hues. Order: cached → failed → pending → loading.
  static const _statuses = <({String key, Color color})>[
    (key: 'cached', color: Color(0xFF7C9CFF)),
    (key: 'failed', color: Color(0xFFE57373)),
    (key: 'pending', color: Color(0xFFE0A050)),
    (key: 'loading', color: Color(0xFF6CB89A)),
  ];

  Widget _durationLead(BuildContext context, int seconds) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: durationLeadWidth,
      child: Text(
        seconds > 0 ? formatCacheDuration(seconds) : '',
        maxLines: 1,
        softWrap: false,
        textAlign: TextAlign.right,
        style: TextStyle(
          color: scheme.onSurfaceVariant,
          fontSize: _durationFontSize,
          height: 1,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _statusRow({
    required String key,
    required int leadSeconds,
    required double fraction,
    required Widget fill,
    /// Shown on this row immediately after the fill (cached row carries `N♪`).
    Widget? afterBar,
  }) {
    return SizedBox(
      key: Key('cache-overview-row-$key'),
      height: _barHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Builder(builder: (context) => _durationLead(context, leadSeconds)),
          const SizedBox(width: 6),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Same trail on every row so fills share a track; longest bar
                // shrinks to leave room for `N♪` on the cached line.
                const trailGap = 6.0;
                final track = math.max(
                  0.0,
                  constraints.maxWidth - trailGap - releaseCountTrailWidth,
                );
                final barWidth = (track * fraction).clamp(0.0, track);
                final padAfterBar = math.max(0.0, track - barWidth);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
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
                    // Count directly behind this row's fill (`N ♪` on every status).
                    const SizedBox(width: trailGap),
                    SizedBox(
                      width: releaseCountTrailWidth,
                      child: afterBar,
                    ),
                    SizedBox(width: padAfterBar),
                  ],
                );
              },
            ),
          ),
        ],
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
    final bars = <({String key, Color color, int seconds, int count})>[];
    for (final status in _statuses) {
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

    final countStyle = TextStyle(
      color: scheme.onSurfaceVariant,
      fontSize: _durationFontSize,
      height: 1,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // Per-status release count when non-zero (`3 ♪` cached, `1 ♪` failed, …).
    Widget? countLabelFor(String statusKey, int count) {
      if (count <= 0) return null;
      return Text(
        '$count ♪',
        key: Key('cache-overview-release-count-$statusKey'),
        maxLines: 1,
        softWrap: false,
        style: countStyle,
      );
    }

    final trackChildren = <Widget>[];
    for (var i = 0; i < bars.length; i++) {
      if (i > 0) trackChildren.add(const SizedBox(height: _barGap));
      final bar = bars[i];
      if (bar.key == 'cached') {
        // Blue = cached; grey = still missing toward intended (all statuses).
        final cachedSeconds = bar.seconds;
        final missing = intended > cachedSeconds ? intended - cachedSeconds : 0;
        final fraction = cacheOverviewSqrtFraction(intended, scale);
        trackChildren.add(
          _statusRow(
            key: bar.key,
            leadSeconds: cachedSeconds,
            fraction: fraction,
            afterBar: countLabelFor(bar.key, bar.count),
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
          leadSeconds: bar.seconds,
          fraction: cacheOverviewSqrtFraction(bar.seconds, scale),
          afterBar: countLabelFor(bar.key, bar.count),
          fill: ColoredBox(
            key: Key('cache-overview-seg-${bar.key}'),
            color: bar.color,
          ),
        ),
      );
    }

    return Tooltip(
      message: a11y.isEmpty ? 'Cache overview' : a11y,
      child: Semantics(
        label: a11y.isEmpty ? 'Cache overview' : a11y,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: trackChildren,
        ),
      ),
    );
  }
}
