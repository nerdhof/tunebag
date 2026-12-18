import 'dart:async';

import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../playlog/playlog_controller.dart' show formatPlaylogDuration;
import '../shared/annotate_kit.dart';
import '../shared/cover_thumb.dart';
import '../shared/focus_toolbar.dart';
import '../shared/list_filters.dart';
import '../shared/platform_source_link.dart';
import '../shared/release_label.dart';
import '../shared/reveal_expanded.dart';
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
  /// Artist fold chevron + cover; release rows indent by [_foldGlyphSize]
  /// so their covers share the artist cover's left edge and size.
  static const double _foldGlyphSize = 20;
  static const double _coverSize = 40;
  static const double _coverTitleGap = 8;

  late final CatalogController _controller = CatalogController(
    core: widget.core,
    hub: widget.hub ?? ShellViewHubScope.of(context),
  )..addListener(_onChanged);
  final ScrollController _scroll = ScrollController();
  final GlobalKey _revealKey = GlobalKey();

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
    _controller.setArtistExpanded(artistId, open);
    if (open) {
      scheduleRevealExpanded(
        key: _revealKey,
        scroll: _scroll,
        isMounted: () => mounted,
      );
    }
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

  Future<void> _pickIntentAndQueue(String mixId, String position) async {
    final intents = await _controller.matchingIntents(mixId);
    if (!mounted || intents.isEmpty) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Queue on intent'),
        children: intents
            .map(
              (i) => SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, i['id'] as String),
                child: Text(i['name'] as String? ?? 'Intent'),
              ),
            )
            .toList(),
      ),
    );
    if (picked == null) return;
    await _controller.queue(mixId: mixId, intentId: picked, position: position);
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
          // showTrailingIcon: false — a null trailing avoids ListTile's
          // min 32px trailing slot (SizedBox.shrink still reserved it).
          // Tight tilePadding + title gap: fold/cover/… use the row width.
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
            dense: wide,
            visualDensity:
                wide ? VisualDensity.compact : VisualDensity.standard,
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  key: Key('catalog-artist-fold-${group.artistId}'),
                  expanded ? Icons.chevron_left : Icons.chevron_right,
                  size: _foldGlyphSize,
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
                ),
              ],
            ),
            title: Row(
              children: [
                Expanded(
                  child: _CatalogArtistTitle(
                    name: group.artistName,
                    platform: group.platform,
                    artistUrl: group.artistUrl,
                  ),
                ),
                _artistOverflowMenu(context, group),
              ],
            ),
            subtitle: Text(
              '${group.mixCount} mix${group.mixCount == 1 ? '' : 'es'}',
            ),
            children: expanded
                ? [
                    for (final row in group.mixes) _mixRow(context, row),
                  ]
                : const <Widget>[],
          );
          return ListTileTheme(
            data: const ListTileThemeData(
              horizontalTitleGap: _coverTitleGap,
              minLeadingWidth: 0,
            ),
            child: expanded
                ? KeyedSubtree(key: _revealKey, child: tile)
                : tile,
          );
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

  Widget _artistOverflowMenu(BuildContext context, CatalogArtistGroup group) {
    return SizedBox(
      width: 20,
      height: 20,
      child: PopupMenuButton<String>(
        key: Key('catalog-artist-menu-${group.artistId}'),
        padding: EdgeInsets.zero,
        splashRadius: 10,
        tooltip: 'Actions',
        onSelected: (value) {
          switch (value) {
            case 'refresh':
              _controller.refreshArtists(artistIds: [group.artistId]);
            case 'delete':
              _confirmDeleteArtist(
                context,
                group.artistId,
                group.artistName,
              );
          }
        },
        itemBuilder: (_) => [
          if (_controller.originFetch)
            const PopupMenuItem(
              value: 'refresh',
              child: Text('Refresh'),
            ),
          const PopupMenuItem(
            value: 'delete',
            child: Text('Delete'),
          ),
        ],
        child: const Icon(Icons.more_horiz, size: 16),
      ),
    );
  }

  Widget _mixRow(BuildContext context, CatalogMixView row) {
    final mix = row.data;
    final id = row.id;
    final durationSec = mix['duration_seconds'];
    final durationLabel =
        durationSec is num ? formatPlaylogDuration(durationSec) : null;
    return Opacity(
      opacity: row.soft ? 0.55 : 1,
      child: Padding(
        // Indent past the fold glyph so release covers share the artist
        // cover column (same size + left edge).
        padding: const EdgeInsets.fromLTRB(_foldGlyphSize, 6, 0, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CoverThumb(
              core: widget.core,
              mixId: id,
              hasCover: mix['has_cover'] == true,
              size: _coverSize,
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
            if (durationLabel != null ||
                (!row.rejected && _controller.queueAvailable)) ...[
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (durationLabel != null)
                    Text(
                      durationLabel,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  if (!row.rejected && _controller.queueAvailable)
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: PopupMenuButton<String>(
                        padding: EdgeInsets.zero,
                        splashRadius: 10,
                        tooltip: 'Queue',
                        onSelected: (value) =>
                            _pickIntentAndQueue(id, value),
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'front',
                            child: Text('Queue at front'),
                          ),
                          PopupMenuItem(
                            value: 'back',
                            child: Text('Queue at back'),
                          ),
                        ],
                        child: const Icon(
                          Icons.more_horiz,
                          size: 16,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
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
  });

  final String artistId;
  final DeviceCoreClient core;
  final String mixId;
  final bool hasCover;
  final double size;
  final bool hasLocal;
  final VoidCallback? onPlay;
  final VoidCallback? onEnqueue;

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
            color: Colors.white,
            size: kCoverTransportIcon,
          )
        : Transform.scale(
            scaleX: -1,
            scaleY: -1,
            child: const Icon(
              Icons.reply,
              color: Colors.white,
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
              color: const Color(0x8C000000),
              shape: const CircleBorder(),
              child: Tooltip(
                message: tooltip,
                child: InkWell(
                  key: Key(
                    hasLocal
                        ? 'catalog-artist-play-$artistId'
                        : 'catalog-artist-enqueue-$artistId',
                  ),
                  customBorder: const CircleBorder(),
                  onTap: onPressed,
                  child: SizedBox(
                    width: disc,
                    height: disc,
                    child: Center(child: glyph),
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
