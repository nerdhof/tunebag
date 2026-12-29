import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../device_core/device_core_client.dart';
import '../shared/focus_toolbar.dart';
import '../shared/list_filters.dart';
import '../shared/platform_source_link.dart';
import '../shared/shell_density.dart';
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'discover_controller.dart';

/// Platform artist name search → Add via `artistsAdd`.
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key, this.core, this.hub, this.openUrl});

  final DeviceCoreClient? core;
  final ShellViewHub? hub;

  /// Test seam; defaults to [launchUrl] external application.
  final Future<bool> Function(Uri uri)? openUrl;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  DiscoverController? _controller;
  final Set<String> _expanded = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) {
      return;
    }
    final hub = widget.hub ?? ShellViewHubScope.of(context);
    final core = widget.core ?? hub.core;
    _controller = DiscoverController(core: core, hub: hub)
      ..addListener(_onChanged);
    _controller!.loadCapabilities();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    final c = _controller;
    if (c == null) return;
    final err = c.lastError;
    final notice = c.lastNotice;
    if (err != null && err.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(err)),
      );
      c.clearMessages();
    } else if (notice != null && notice.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(notice)),
      );
      c.clearMessages();
    }
  }

  @override
  void dispose() {
    _controller
      ?..removeListener(_onChanged)
      ..dispose();
    super.dispose();
  }

  String _hitKey(DiscoverHit hit) => '${hit.platform}-${hit.platformId}';

  Future<void> _openUrl(String raw) async {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return;
    }
    final open = widget.openUrl ??
        ((u) => launchUrl(u, mode: LaunchMode.externalApplication));
    await open(uri);
  }

  Future<void> _openArtistPage(DiscoverHit hit) => _openUrl(hit.url);

  Future<void> _openUpload(DiscoverUpload upload) => _openUrl(upload.url);

  Future<void> _showPasteUrlsDialog(BuildContext context) async {
    final c = _controller;
    if (c == null || !c.originFetch) return;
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
    WidgetsBinding.instance.addPostFrameCallback((_) => field.dispose());
    if (urls == null || urls.isEmpty) return;
    await c.addUrls(urls);
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    if (c == null) {
      return const SizedBox.shrink();
    }
    final wide = shellIsWide(context);
    final toolbar = FocusToolbar(
      filters: FocusFilterStrip(
        children: [
          NameFilterField(
            fieldKey: const Key('discover-search-field'),
            value: c.query,
            hintText: 'Search artists…',
            onChanged: (v) => c.query = v,
            onSubmitted: (_) {
              if (c.originFetch && !c.searching) {
                c.search();
              }
            },
          ),
          SourceFilterToggles(
            key: const Key('discover-source-filters'),
            semanticsLabel: 'Discover sources',
            selected: c.platforms,
            onChanged: (v) => c.platforms = v,
          ),
          TextButton(
            key: const Key('discover-search-submit'),
            style: FocusToolbar.actionStyleOf(context),
            onPressed: c.originFetch && !c.searching ? () => c.search() : null,
            child: c.searching
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Search'),
          ),
        ],
      ),
      actions: c.originFetch
          ? Tooltip(
              message: 'Paste artist URLs',
              child: TextButton(
                key: const Key('discover-paste-urls'),
                style: FocusToolbar.iconActionStyleOf(context),
                onPressed: () => _showPasteUrlsDialog(context),
                child: const Text(
                  '✚',
                  style: TextStyle(fontSize: 18, height: 1),
                ),
              ),
            )
          : null,
    );

    final body = !c.originFetch
        ? const Center(
            key: Key('discover-origin-disabled'),
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Origin discovery needs a full SKU.\n'
                'Catalog still arrives via Peer Sync.',
                textAlign: TextAlign.center,
              ),
            ),
          )
        : c.hits.isEmpty
            ? Center(
                child: Text(
                  c.query.trim().isEmpty
                      ? 'Search SoundCloud, hearthis, Bandcamp, or YouTube'
                      : (c.searching ? 'Searching…' : 'No artists found'),
                  textAlign: TextAlign.center,
                ),
              )
            : ListView.builder(
                key: const Key('discover-results'),
                itemCount: c.hits.length,
                itemBuilder: (context, index) {
                  final hit = c.hits[index];
                  return KeyedSubtree(
                    key: Key('discover-hit-${hit.platform}-${hit.platformId}'),
                    child: _DiscoverHitTile(
                      hit: hit,
                      expanded: _expanded.contains(_hitKey(hit)),
                      adding: c.adding,
                      uploads: c.uploadsFor(hit),
                      onExpansionChanged: (open) {
                        setState(() {
                          final key = _hitKey(hit);
                          if (open) {
                            _expanded.add(key);
                            c.ensureUploads(hit);
                          } else {
                            _expanded.remove(key);
                          }
                        });
                      },
                      onOpenArtist: () => _openArtistPage(hit),
                      onOpenUpload: (upload) => _openUpload(upload),
                      onAdd: () => c.addHit(hit),
                    ),
                  );
                },
              );

    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          toolbar,
          Expanded(child: body),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: body),
        toolbar,
      ],
    );
  }
}

class _DiscoverHitTile extends StatelessWidget {
  const _DiscoverHitTile({
    required this.hit,
    required this.expanded,
    required this.adding,
    required this.uploads,
    required this.onExpansionChanged,
    required this.onOpenArtist,
    required this.onOpenUpload,
    required this.onAdd,
  });

  final DiscoverHit hit;
  final bool expanded;
  final bool adding;
  final DiscoverUploadsState? uploads;
  final ValueChanged<bool> onExpansionChanged;
  final VoidCallback onOpenArtist;
  final ValueChanged<DiscoverUpload> onOpenUpload;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final stats = hit.statsLine;
    final desc = hit.description?.trim();
    final platformLabel =
        platformLabels[hit.platform] ?? (hit.platform.isEmpty ? 'source' : hit.platform);
    // Collapsed: followers · releases only (never bio).
    final collapsedSubtitle = stats ?? platformLabel;

    // ValueKey includes open/shut so initiallyExpanded remounts correctly
    // (ExpansionTile only reads it in initState).
    final tile = ExpansionTile(
      key: ValueKey<String>(
        'discover-hit-${hit.platform}-${hit.platformId}-${expanded ? 'open' : 'shut'}',
      ),
      initiallyExpanded: expanded,
      onExpansionChanged: onExpansionChanged,
      showTrailingIcon: false,
      shape: const Border(),
      collapsedShape: const Border(),
      tilePadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      childrenPadding: const EdgeInsets.fromLTRB(56, 0, 12, 12),
      dense: true,
      visualDensity: VisualDensity.compact,
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            key: Key('discover-fold-${hit.platformId}'),
            expanded ? Icons.chevron_left : Icons.chevron_right,
            size: 20,
          ),
          const SizedBox(width: 4),
          _HitAvatar(
            hit: hit,
            onOpen: onOpenArtist,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(hit.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  key: Key('discover-stats-${hit.platformId}'),
                  collapsedSubtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Tooltip(
            message: hit.inCatalog ? 'Already in catalog' : 'Add to catalog',
            child: TextButton(
              key: Key('discover-add-${hit.platformId}'),
              onPressed: (hit.inCatalog || adding) ? null : onAdd,
              child: const Text('Add'),
            ),
          ),
        ],
      ),
      children: expanded
          ? [
              if (desc != null && desc.isNotEmpty) ...[
                Text(
                  key: Key('discover-description-${hit.platformId}'),
                  desc,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  PlatformSourceLink(
                    platform: hit.platform,
                    artistUrl: hit.url,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      key: Key('discover-url-${hit.platformId}'),
                      hit.url,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              if (desc == null || desc.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'No bio from $platformLabel search',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              _UploadsSection(
                hit: hit,
                uploads: uploads,
                onOpenUpload: onOpenUpload,
              ),
            ]
          : const <Widget>[],
    );

    return ListTileTheme(
      data: const ListTileThemeData(
        minVerticalPadding: 0,
        horizontalTitleGap: 0,
        minLeadingWidth: 0,
        mouseCursor: WidgetStateMouseCursor.adaptiveClickable,
      ),
      child: tile,
    );
  }
}

class _UploadsSection extends StatelessWidget {
  const _UploadsSection({
    required this.hit,
    required this.uploads,
    required this.onOpenUpload,
  });

  final DiscoverHit hit;
  final DiscoverUploadsState? uploads;
  final ValueChanged<DiscoverUpload> onOpenUpload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );

    if (uploads is DiscoverUploadsLoading || uploads == null) {
      return Padding(
        key: Key('discover-uploads-loading-${hit.platformId}'),
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Text('Loading releases…', style: muted),
          ],
        ),
      );
    }
    if (uploads is DiscoverUploadsError) {
      return Text(
        key: Key('discover-uploads-error-${hit.platformId}'),
        'Could not load releases',
        style: muted,
      );
    }
    final loaded = uploads as DiscoverUploadsLoaded;
    if (loaded.uploads.isEmpty) {
      return Text(
        key: Key('discover-uploads-empty-${hit.platformId}'),
        'No releases listed',
        style: muted,
      );
    }
    return Column(
      key: Key('discover-uploads-${hit.platformId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Releases',
          style: theme.textTheme.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        for (final upload in loaded.uploads)
          InkWell(
            key: Key(
              'discover-upload-${hit.platformId}-${upload.platformId}',
            ),
            onTap: () => onOpenUpload(upload),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    upload.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                  if (upload.metaLine != null)
                    Text(
                      upload.metaLine!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _HitAvatar extends StatelessWidget {
  const _HitAvatar({required this.hit, required this.onOpen});

  final DiscoverHit hit;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final img = hit.imageUrl;
    final label = platformLabels[hit.platform] ?? 'source';
    return Tooltip(
      message: 'Open artist page on $label',
      child: InkWell(
        key: Key('discover-avatar-${hit.platformId}'),
        onTap: onOpen,
        customBorder: const CircleBorder(),
        child: Semantics(
          button: true,
          label: 'Open ${hit.name} on $label',
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              CircleAvatar(
                backgroundColor: scheme.surfaceContainerHighest,
                backgroundImage: img != null && img.startsWith('http')
                    ? NetworkImage(img)
                    : null,
                child: img == null || !img.startsWith('http')
                    ? Text(hit.name.isNotEmpty ? hit.name[0] : '?')
                    : null,
              ),
              Positioned(
                right: -2,
                bottom: -2,
                child: PlatformSymbol(platform: hit.platform, size: 14),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
