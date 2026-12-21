import 'dart:async';

import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../playlog/playlog_controller.dart' show formatPlaylogDuration;
import '../shared/action_menu.dart';
import '../shared/annotate_kit.dart';
import '../shared/cover_thumb.dart';
import '../shared/focus_toolbar.dart';
import '../shared/list_filters.dart';
import '../shared/platform_source_link.dart';
import '../shared/release_label.dart';
import '../shared/reveal_expanded.dart';
import '../shared/swipe_actions.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'catalog_controller.dart';

class CatalogPage extends StatefulWidget {
  const CatalogPage({
    super.key,
    required this.core,
    this.playback,
    this.hub,
  });

  final DeviceCoreClient core;

  /// When set, artist cover ▶ / enqueue creates an adhoc Intent.
  final ShellPlaybackController? playback;

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  @override
  State<CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<CatalogPage> {
  /// Leading fold before cover; release rows indent by this so covers share
  /// the artist cover’s left edge.
  static const double _foldGlyphSize = 20;
  static const double _coverSize = 40;
  static const double _coverTitleGap = 8;

  late final CatalogController _controller = CatalogController(
    core: widget.core,
    hub: widget.hub ?? ShellViewHubScope.of(context),
  )..addListener(_onChanged);
  final ScrollController _scroll = ScrollController();
  final GlobalKey _revealKey = GlobalKey();

  /// Hosts [_revealKey] through expand and bottom-fold collapse so the
  /// artist line can be scrolled back into view after the mixes shrink away.
  String? _revealArtistId;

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

  void _onArtistExpansionChanged(String artistId, bool open) {
    _setArtistFold(artistId, open);
  }

  /// Session expand/collapse + reveal (tile header and end-fold both use this).
  void _setArtistFold(String artistId, bool open) {
    _revealArtistId = artistId;
    _controller.setArtistExpanded(artistId, open);
    scheduleRevealExpanded(
      key: _revealKey,
      scroll: _scroll,
      isMounted: () => mounted,
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    _controller
      ..removeListener(_onChanged)
      ..dispose();
    super.dispose();
  }

  Future<void> _showAddArtistsDialog(BuildContext context) async {
    final field = TextEditingController();
    final urls = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add artists'),
        content: TextField(
          controller: field,
          autofocus: true,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText:
                'Paste artist URLs (SoundCloud, hearthis, Bandcamp, YouTube)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              final parsed = field.text
                  .split(RegExp(r'[\s,]+'))
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .toList();
              Navigator.pop(ctx, parsed);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
    // After the dialog route finishes tearing down (not while it still listens).
    WidgetsBinding.instance.addPostFrameCallback((_) => field.dispose());
    if (urls == null || urls.isEmpty) return;
    await _controller.addArtists(urls);
  }

  Future<void> _confirmDeleteArtist(
    BuildContext context,
    String artistId,
    String artistName,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete artist'),
        content: Text('Delete “$artistName” and their Releases from the Catalog?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _controller.deleteArtist(artistId);
  }

  Future<void> _pickIntentAndQueue(String mixId) async {
    final intents = await _controller.matchingIntents(mixId);
    // null = invoke failure (lastError snackbar via listener); empty still opens.
    if (!mounted || intents == null) return;
    final picked = await showDialog<({String intentId, String position})>(
      context: context,
      builder: (ctx) => _QueueIntentDialog(intents: intents),
    );
    if (picked == null) return;
    await _controller.queue(
      mixId: mixId,
      intentId: picked.intentId,
      position: picked.position,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final groups = _controller.visibleArtistGroups;
    final wide =
        MediaQuery.sizeOf(context).width >= kShellWideBreakpoint;
    final toolbar = FocusToolbar(
      filters: FocusFilterStrip(
        children: [
          NameFilterField(
            fieldKey: const Key('catalog-filter-field'),
            value: _controller.nameFilter,
            hintText: 'Filter release or artist…',
            onChanged: (v) => _controller.nameFilter = v,
          ),
          TagListFilter(
            key: const Key('catalog-tag-filters'),
            tags: _controller.filterTags,
            suggestTags: _controller.suggestTags,
            onAdd: (tag) async {
              _controller.filterTags = [..._controller.filterTags, tag];
            },
            onRemove: (tag) async {
              _controller.filterTags = [
                for (final t in _controller.filterTags)
                  if (t != tag) t,
              ];
            },
          ),
          SourceFilterToggles(
            key: const Key('catalog-source-filters'),
            semanticsLabel: 'Catalog sources',
            selected: _controller.filterPlatforms,
            onChanged: (v) => _controller.filterPlatforms = v,
          ),
          StarFloorFilter(
            key: const Key('catalog-star-filters'),
            floor: _controller.minStars,
            onChanged: (v) => _controller.minStars = v,
          ),
          RejectedFilterToggle(
            showRejected: _controller.showRejected,
            onChanged: (v) => _controller.showRejected = v,
          ),
        ],
      ),
      actions: _controller.originFetch
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Tooltip(
                  message: 'Add artists',
                  child: TextButton(
                    key: const Key('catalog-add-artists'),
                    style: FocusToolbar.iconActionStyleOf(context),
                    onPressed: () => _showAddArtistsDialog(context),
                    child: const Text(
                      '✚',
                      style: TextStyle(fontSize: 18, height: 1),
                    ),
                  ),
                ),
                Tooltip(
                  message: 'Refresh all',
                  child: TextButton(
                    key: const Key('catalog-refresh-all'),
                    style: FocusToolbar.iconActionStyleOf(context),
                    onPressed: () => _controller.refreshArtists(),
                    child: const Text(
                      '↻',
                      style: TextStyle(fontSize: 18, height: 1),
                    ),
                  ),
                ),
              ],
            )
          : null,
    );
    final list = Expanded(
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.all(8),
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          final expanded = _controller.isArtistExpanded(group.artistId);
          // ValueKey (not PageStorageKey): Expansible PageStorage restore
          // would notify CatalogController during build → setState-during-build.
          // Session expand lives on CatalogController only.
          final cover = group.coverMix;
          // Header: fold | cover | name/count | …. Fold is display-only
          // (tile tap toggles). showTrailingIcon: false — no ListTile trailing.
          final tile = ExpansionTile(
            // Include open/shut so accordion collapse remounts the prior
            // tile (initiallyExpanded is initState-only).
            key: ValueKey<String>(
              'catalog-artist-${group.artistId}-${expanded ? 'open' : 'shut'}',
            ),
            initiallyExpanded: expanded,
            // Rebuild when controller expand state changes so children
            // are omitted while collapsed (expanded mix CoverThumbs only).
            onExpansionChanged: (open) =>
                _onArtistExpansionChanged(group.artistId, open),
            showTrailingIcon: false,
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            // Tight header: no ListTile minVerticalPadding above cover/name/….
            dense: true,
            visualDensity: VisualDensity.compact,
            title: SwipeActions(
              right: widget.playback == null
                  ? null
                  : SwipeAction(
                      id: 'artist_listen',
                      icon: _controller.artistHasLocal(group.artistId)
                          ? Icons.play_arrow
                          : Icons.reply,
                      label: _controller.artistHasLocal(group.artistId)
                          ? 'Play artist'
                          : 'Enqueue artist',
                      color: _controller.artistHasLocal(group.artistId)
                          ? SwipeActionColors.play
                          : SwipeActionColors.queue,
                      onCommit: () => unawaited(
                        _listenArtist(
                          group.artistId,
                          playNow:
                              _controller.artistHasLocal(group.artistId),
                        ),
                      ),
                    ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Fold centered on the cover column (not the taller name/… block).
                  SizedBox(
                    height: _coverSize,
                    child: Center(
                      child: Icon(
                        key: Key('catalog-artist-fold-${group.artistId}'),
                        expanded ? Icons.chevron_left : Icons.chevron_right,
                        size: _foldGlyphSize,
                      ),
                    ),
                  ),
                  _ArtistCoverListen(
                    key: Key('catalog-artist-cover-${group.artistId}'),
                    artistId: group.artistId,
                    core: widget.core,
                    mixId: cover?.id ?? '',
                    hasCover: cover != null,
                    size: _coverSize,
                    hasLocal: _controller.artistHasLocal(group.artistId),
                    onPlay: widget.playback == null
                        ? null
                        : () => unawaited(
                              _listenArtist(group.artistId, playNow: true),
                            ),
                    onEnqueue: widget.playback == null
                        ? null
                        : () => unawaited(
                              _listenArtist(group.artistId, playNow: false),
                            ),
                    onShowMenu: widget.playback == null
                        ? null
                        : (discContext) => unawaited(
                              _showArtistActionMenu(discContext, group),
                            ),
                  ),
                  const SizedBox(width: _coverTitleGap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _CatalogArtistTitle(
                          name: group.artistName,
                          platform: group.platform,
                          artistUrl: group.artistUrl,
                        ),
                        _CatalogArtistStats(
                          key: Key('catalog-artist-stats-${group.artistId}'),
                          stats: group.stats,
                        ),
                      ],
                    ),
                  ),
                  _artistOverflowMenu(context, group),
                ],
              ),
            ),
            children: expanded
                ? [
                    for (final row in group.mixes) _mixRow(context, row),
                    // End fold when unfolded (same as Intent sequence panel).
                    Center(
                      child: SizedBox(
                        width: 48,
                        child: IconButton(
                          key: Key(
                            'catalog-artist-collapse-${group.artistId}',
                          ),
                          tooltip: 'Hide releases',
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 28,
                          ),
                          iconSize: 20,
                          onPressed: () =>
                              _setArtistFold(group.artistId, false),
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
          return group.artistId == _revealArtistId
              ? KeyedSubtree(key: _revealKey, child: themed)
              : themed;
        },
      ),
    );
    // Wide: toolbar above; narrow: below (above Player / bottom nav).
    return Column(
      children: wide ? [toolbar, list] : [list, toolbar],
    );
  }

  Future<void> _listenArtist(String artistId, {required bool playNow}) async {
    final playback = widget.playback;
    if (playback == null) return;
    final message = playNow
        ? await _controller.playArtistAdhoc(artistId, playback)
        : await _controller.enqueueArtistAdhoc(artistId, playback);
    if (!mounted) return;
    if (message != null && message.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// … menu tap target (glyph stays 16).
  static const double _overflowRailWidth = 32;

  List<PopupMenuEntry<String>> _artistActionItems(CatalogArtistGroup group) {
    final canPlay = _controller.artistHasLocal(group.artistId);
    final listen = widget.playback != null;
    return [
      if (listen) ...[
        actionMenuItem(
          key: Key('catalog-artist-menu-play-${group.artistId}'),
          value: 'play',
          icon: Icons.play_arrow,
          label: 'Play artist',
          enabled: canPlay,
        ),
        actionMenuQueueItem(
          key: Key('catalog-artist-menu-enqueue-${group.artistId}'),
          value: 'enqueue',
          label: 'Enqueue artist',
        ),
      ],
      if (_controller.originFetch)
        actionMenuItem(
          value: 'refresh',
          icon: Icons.refresh,
          label: 'Refresh',
        ),
      actionMenuItem(
        value: 'delete',
        icon: Icons.delete_outline,
        label: 'Delete',
      ),
    ];
  }

  void _onArtistActionSelected(
    BuildContext context,
    CatalogArtistGroup group,
    String value,
  ) {
    switch (value) {
      case 'play':
        unawaited(_listenArtist(group.artistId, playNow: true));
      case 'enqueue':
        unawaited(_listenArtist(group.artistId, playNow: false));
      case 'refresh':
        _controller.refreshArtists(artistIds: [group.artistId]);
      case 'delete':
        unawaited(
          _confirmDeleteArtist(
            context,
            group.artistId,
            group.artistName,
          ),
        );
    }
  }

  Future<void> _showArtistActionMenu(
    BuildContext context,
    CatalogArtistGroup group,
  ) {
    return showActionMenu(
      context: context,
      items: _artistActionItems(group),
      onSelected: (value) => _onArtistActionSelected(context, group, value),
    );
  }

  Widget _artistOverflowMenu(BuildContext context, CatalogArtistGroup group) {
    return SizedBox(
      width: _overflowRailWidth,
      height: _overflowRailWidth,
      child: PopupMenuButton<String>(
        key: Key('catalog-artist-menu-${group.artistId}'),
        padding: EdgeInsets.zero,
        splashRadius: _overflowRailWidth / 2,
        tooltip: 'Actions',
        onSelected: (value) =>
            _onArtistActionSelected(context, group, value),
        itemBuilder: (_) => _artistActionItems(group),
        child: const Center(
          child: Icon(Icons.more_horiz, size: 16),
        ),
      ),
    );
  }

  /// Release cover with optional enqueue overlay (Playlog ↪ silhouette).
  Widget _mixCoverEnqueue({
    required String mixId,
    required bool hasCover,
    required bool canQueue,
  }) {
    final thumb = CoverThumb(
      core: widget.core,
      mixId: mixId,
      hasCover: hasCover,
      size: _coverSize,
    );
    if (!canQueue) return thumb;
    return SizedBox(
      width: _coverSize,
      height: _coverSize,
      child: Stack(
        fit: StackFit.expand,
        children: [
          thumb,
          Center(
            child: Material(
              color: kCoverTransportDiscColor,
              shape: const CircleBorder(),
              child: Tooltip(
                message: 'Queue',
                child: Builder(
                  builder: (discContext) => InkWell(
                    key: Key('catalog-mix-enqueue-$mixId'),
                    customBorder: const CircleBorder(),
                    onTap: () => unawaited(_pickIntentAndQueue(mixId)),
                    onLongPress: () => unawaited(
                      showActionMenu(
                        context: discContext,
                        items: [
                          actionMenuQueueItem(
                            key: Key('catalog-mix-menu-queue-$mixId'),
                            value: 'queue',
                            label: 'Queue',
                          ),
                        ],
                        onSelected: (_) =>
                            unawaited(_pickIntentAndQueue(mixId)),
                      ),
                    ),
                    child: SizedBox(
                      width: kCoverTransportDisc,
                      height: kCoverTransportDisc,
                      child: Center(
                        child: Transform.scale(
                          scaleX: -1,
                          scaleY: -1,
                          child: const Icon(
                            Icons.reply,
                            color: kCoverTransportIconColor,
                            size: kCoverTransportIcon,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mixRow(BuildContext context, CatalogMixView row) {
    final mix = row.data;
    final id = row.id;
    final durationSec = mix['duration_seconds'];
    final durationLabel =
        durationSec is num ? formatPlaylogDuration(durationSec) : null;
    final canQueue = !row.rejected && _controller.queueAvailable;
    return SwipeActions(
      left: row.rejected
          ? null
          : SwipeAction(
              id: 'reject',
              icon: Icons.delete_outline,
              label: 'Reject',
              color: SwipeActionColors.reject,
              destructive: true,
              onCommit: () => unawaited(_controller.reject(id)),
            ),
      right: canQueue
          ? SwipeAction(
              id: 'queue',
              icon: Icons.reply,
              label: 'Queue',
              color: SwipeActionColors.queue,
              onCommit: () => unawaited(_pickIntentAndQueue(id)),
            )
          : null,
      child: Opacity(
        opacity: row.soft ? 0.55 : 1,
        child: Padding(
          // Indent past the fold glyph so release covers share the artist
          // cover column (same size + left edge).
          padding: const EdgeInsets.fromLTRB(_foldGlyphSize, 6, 0, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _mixCoverEnqueue(
                mixId: id,
                hasCover: mix['has_cover'] == true,
                canQueue: canQueue,
              ),
              const SizedBox(width: _coverTitleGap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      formatCatalogTitle(
                        mix['title'] as String?,
                        mix['release_year'],
                        artist: mix['artist'] as String?,
                      ),
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    AnnotateKit(
                      mix: mix,
                      editorSection: ShellSection.mixes,
                      onRate: (s) => _controller.rate(id, s),
                      onTag: (t) => _controller.tag(id, t),
                      onUntag: (t) => _controller.untag(id, t),
                      suggestTags: _controller.suggestTags,
                      onReject: () => _controller.reject(id),
                      onUnreject: () => _controller.unreject(id),
                    ),
                  ],
                ),
              ),
              if (durationLabel != null) ...[
                const SizedBox(width: 8),
                Text(
                  durationLabel,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Queue dialog: front/back toggle (front default) then Intent list.
class _QueueIntentDialog extends StatefulWidget {
  const _QueueIntentDialog({required this.intents});

  final List<Map<String, dynamic>> intents;

  @override
  State<_QueueIntentDialog> createState() => _QueueIntentDialogState();
}

class _QueueIntentDialogState extends State<_QueueIntentDialog> {
  String _position = 'front';

  @override
  Widget build(BuildContext context) {
    final empty = widget.intents.isEmpty;
    return SimpleDialog(
      title: const Text('Queue in'),
      children: [
        if (empty)
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 16),
            child: Text(
              'No matching intents',
              key: Key('catalog-queue-empty'),
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: SegmentedButton<String>(
              key: const Key('catalog-queue-position'),
              segments: const [
                ButtonSegment<String>(
                  value: 'front',
                  label: Text('front'),
                ),
                ButtonSegment<String>(
                  value: 'back',
                  label: Text('back'),
                ),
              ],
              selected: {_position},
              onSelectionChanged: (next) {
                if (next.isEmpty) return;
                setState(() => _position = next.first);
              },
            ),
          ),
          for (final intent in widget.intents)
            SimpleDialogOption(
              key: Key('catalog-queue-intent-${intent['id']}'),
              onPressed: () => Navigator.pop(
                context,
                (
                  intentId: intent['id'] as String,
                  position: _position,
                ),
              ),
              child: Text(intent['name'] as String? ?? 'Intent'),
            ),
        ],
      ],
    );
  }
}

/// Artist name with optional trailing platform glyph (companion artist-fold link).
class _CatalogArtistTitle extends StatelessWidget {
  const _CatalogArtistTitle({
    required this.name,
    required this.platform,
    this.artistUrl,
  });

  final String name;
  final String? platform;
  final String? artistUrl;

  @override
  Widget build(BuildContext context) {
    final hasLink =
        resolveSourcePageHref(url: null, artistUrl: artistUrl) != null;
    final style = Theme.of(context).textTheme.titleMedium;
    if (!hasLink) {
      return Text(
        name,
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    // Inline WidgetSpan so the glyph sits behind the name like Playlog releases.
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: name),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: PlatformSourceLink(
              platform: platform,
              artistUrl: artistUrl,
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// Companion artist-fold vote stats: `N ♪` then colored %★ / %# / %✕ / %▸.
///
/// Each section right-aligns the pct digits in a fixed slot (companion
/// `artist-stat-pct`) so ★ # ✕ ▸ line up; rating keeps a wider avg slot.
/// Played uses ▸ (U+25B8), not ▶ — Flutter/mobile still draws ▶ as emoji
/// even with VS15, so tint never applies.
class _CatalogArtistStats extends StatelessWidget {
  const _CatalogArtistStats({super.key, required this.stats});

  /// Companion `--stat-*` hues, shown grey-tinted in the fold subtitle only.
  static const _ratingVivid = Color(0xFFE0A050);
  static const _taggedVivid = Color(0xFF6CB89A);
  static const _rejectVivid = Color(0xFFE57373);
  static const _playedVivid = Color(0xFF7C9CFF);

  /// Blend vivid companion tokens toward muted (halfway back from ~0.48).
  static const _greyMix = 0.24;

  final CatalogArtistGroupStats stats;

  static double _glyphWidth(String sample, TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: sample, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    return painter.width;
  }

  static Color _softStat(Color vivid, Color grey) =>
      Color.lerp(vivid, grey, _greyMix)!;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final grey = scheme.onSurfaceVariant;
    final rating = _softStat(_ratingVivid, grey);
    final tagged = _softStat(_taggedVivid, grey);
    final reject = _softStat(_rejectVivid, grey);
    final played = _softStat(_playedVivid, grey);
    final base = Theme.of(context).textTheme.bodyMedium;
    final normal = base?.copyWith(
      color: scheme.onSurface,
      fontFeatures: const [FontFeature.tabularFigures()],
      height: 1.2,
    );
    final muted = normal?.copyWith(color: grey);
    final digit = _glyphWidth('0', normal);
    // Fixed count slot (right-aligned) so ♪ and vote columns share an edge
    // across artist rows; 4 digits covers large catalogs.
    final countSlot = _glyphWidth('9999 ♪', normal);
    // 3 digits so 100 right-aligns with 0 / 50; rating avg gets extra room.
    final pctSlot = digit * 3;
    final avgSlot = digit * 3.5;
    // Room between sections so a leading "100" doesn't crowd the prior symbol.
    final gap = digit * 1.1;
    final avgSuffix =
        stats.avgStars != null ? stats.avgStars!.toStringAsFixed(1) : '0.0';
    final countLabel =
        '${stats.count} release${stats.count == 1 ? '' : 's'}';
    final ratingTip = stats.avgStars == null
        ? '${stats.ratedPct}% rated · no stars yet'
        : '${stats.ratedPct}% rated · avg ${avgSuffix}★';
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: countLabel,
            child: SizedBox(
              width: countSlot,
              child: Text(
                '${stats.count} ♪',
                style: muted,
                textAlign: TextAlign.right,
                maxLines: 1,
              ),
            ),
          ),
          if (stats.count > 0) ...[
            SizedBox(width: gap),
            _ArtistStatCell(
              pct: stats.ratedPct,
              symbol: '★',
              color: rating,
              pctSlot: pctSlot,
              style: normal,
              tip: ratingTip,
              suffix: avgSuffix,
              suffixSlot: avgSlot,
              suffixStyle: normal?.copyWith(color: rating),
            ),
            SizedBox(width: gap),
            _ArtistStatCell(
              pct: stats.taggedPct,
              symbol: '#',
              color: tagged,
              pctSlot: pctSlot,
              style: normal,
              tip: '${stats.taggedPct}% tagged',
            ),
            SizedBox(width: gap),
            _ArtistStatCell(
              pct: stats.rejectedPct,
              symbol: '✕',
              color: reject,
              pctSlot: pctSlot,
              style: normal,
              tip: '${stats.rejectedPct}% rejected',
            ),
            SizedBox(width: gap),
            _ArtistStatCell(
              pct: stats.playedPct,
              symbol: '▸',
              color: played,
              pctSlot: pctSlot,
              style: normal,
              tip: '${stats.playedPct}% played',
            ),
          ],
        ],
      ),
    );
  }
}

/// One companion artist-stat: right-aligned pct slot, then `%` + symbol (+ avg).
class _ArtistStatCell extends StatelessWidget {
  const _ArtistStatCell({
    required this.pct,
    required this.symbol,
    required this.color,
    required this.pctSlot,
    required this.style,
    required this.tip,
    this.suffix,
    this.suffixSlot,
    this.suffixStyle,
  });

  final int pct;
  final String symbol;
  final Color color;
  final double pctSlot;
  final TextStyle? style;
  final String tip;
  final String? suffix;
  final double? suffixSlot;
  final TextStyle? suffixStyle;

  @override
  Widget build(BuildContext context) {
    final colored = style?.copyWith(color: color);
    final pctSign = colored?.copyWith(fontSize: (style?.fontSize ?? 14) * 0.75);
    return Tooltip(
      message: tip,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: pctSlot,
            child: Text(
              '$pct',
              style: colored,
              textAlign: TextAlign.right,
              maxLines: 1,
            ),
          ),
          Text('%', style: pctSign),
          Text(symbol, style: colored),
          if (suffix != null)
            SizedBox(
              width: suffixSlot ?? pctSlot,
              child: Text(
                suffix!,
                style: suffixStyle ?? colored,
                textAlign: TextAlign.left,
                maxLines: 1,
              ),
            ),
        ],
      ),
    );
  }
}

/// Artist header cover with ▶ (local File) or enqueue (warm + Focus) overlay.
class _ArtistCoverListen extends StatelessWidget {
  const _ArtistCoverListen({
    super.key,
    required this.artistId,
    required this.core,
    required this.mixId,
    required this.hasCover,
    required this.size,
    required this.hasLocal,
    this.onPlay,
    this.onEnqueue,
    this.onShowMenu,
  });

  final String artistId;
  final DeviceCoreClient core;
  final String mixId;
  final bool hasCover;
  final double size;
  final bool hasLocal;
  final VoidCallback? onPlay;
  final VoidCallback? onEnqueue;
  final void Function(BuildContext discContext)? onShowMenu;

  @override
  Widget build(BuildContext context) {
    final thumb = CoverThumb(
      core: core,
      mixId: mixId,
      hasCover: hasCover,
      size: size,
    );
    final onPressed = hasLocal ? onPlay : onEnqueue;
    if (onPressed == null) {
      return thumb;
    }
    final glyph = hasLocal
        ? const Icon(
            Icons.play_arrow,
            color: kCoverTransportIconColor,
            size: kCoverTransportIcon,
          )
        : Transform.scale(
            scaleX: -1,
            scaleY: -1,
            child: const Icon(
              Icons.reply,
              color: kCoverTransportIconColor,
              size: kCoverTransportIcon,
            ),
          );
    final tooltip = hasLocal ? 'Play artist' : 'Enqueue artist';
    const disc = kCoverTransportDisc;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          thumb,
          Center(
            child: Material(
              color: kCoverTransportDiscColor,
              shape: const CircleBorder(),
              child: Tooltip(
                message: tooltip,
                child: Builder(
                  builder: (discContext) => InkWell(
                    key: Key(
                      hasLocal
                          ? 'catalog-artist-play-$artistId'
                          : 'catalog-artist-enqueue-$artistId',
                    ),
                    customBorder: const CircleBorder(),
                    onTap: onPressed,
                    onLongPress: onShowMenu == null
                        ? null
                        : () => onShowMenu!(discContext),
                    child: SizedBox(
                      width: disc,
                      height: disc,
                      child: Center(child: glyph),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
