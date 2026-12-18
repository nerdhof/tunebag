import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../playlog/playlog_controller.dart' show formatPlaylogDuration;
import '../shared/annotate_kit.dart';
import '../shared/cover_thumb.dart';
import '../shared/focus_toolbar.dart';
import '../shared/release_label.dart';
import '../shell_scaffold.dart' show kShellWideBreakpoint;
import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';
import 'catalog_controller.dart';

class CatalogPage extends StatefulWidget {
  const CatalogPage({super.key, required this.core, this.hub});

  final DeviceCoreClient core;

  /// Test override; in the app tree the hub comes from [ShellViewHubScope].
  final ShellViewHub? hub;

  @override
  State<CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<CatalogPage> {
  late final CatalogController _controller = CatalogController(
    core: widget.core,
    hub: widget.hub ?? ShellViewHubScope.of(context),
  )..addListener(_onChanged);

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

  @override
  void dispose() {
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
    final scheme = Theme.of(context).colorScheme;
    final labelStyle = Theme.of(context).textTheme.labelLarge;
    // Slightly under TextButton min (40) so the filled stadium matches the
    // visual weight of transparent TextButtons in this strip.
    const filterHeight = 36.0;
    final toolbar = FocusToolbar(
      filters: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: SizedBox(
              height: filterHeight,
              child: Material(
                key: const Key('catalog-filter-field'),
                color: scheme.surface,
                shape: StadiumBorder(
                  side: BorderSide(color: scheme.outline),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Center(
                    child: TextField(
                      style: labelStyle?.copyWith(color: scheme.onSurface),
                      cursorHeight: labelStyle?.fontSize,
                      decoration: InputDecoration(
                        hintText: 'Filter',
                        hintStyle: labelStyle?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                        isCollapsed: true,
                        border: InputBorder.none,
                      ),
                      onChanged: (v) => _controller.filter = v,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilterChip(
            label: const Text('Rejected'),
            selected: _controller.showRejectedOnly,
            onSelected: (v) => _controller.showRejectedOnly = v,
          ),
        ],
      ),
      actions: _controller.originFetch
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: () => _showAddArtistsDialog(context),
                  child: const Text('Add artists'),
                ),
                TextButton(
                  onPressed: () => _controller.refreshArtists(),
                  child: const Text('Refresh all artists'),
                ),
              ],
            )
          : null,
    );
    final list = Expanded(
      child: ListView.builder(
        padding: const EdgeInsets.all(8),
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          final expanded = _controller.isArtistExpanded(group.artistId);
          // ValueKey (not PageStorageKey): Expansible PageStorage restore
          // would notify CatalogController during build → setState-during-build.
          // Session expand lives on CatalogController only.
          return ExpansionTile(
            key: ValueKey<String>('catalog-artist-${group.artistId}'),
            initiallyExpanded: expanded,
            // Rebuild when controller expand state changes so children
            // are omitted while collapsed (no CoverThumb / coverPath).
            onExpansionChanged: (open) =>
                _controller.setArtistExpanded(group.artistId, open),
            title: Row(
              children: [
                Expanded(child: Text(group.artistName)),
                if (_controller.originFetch)
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: 'Refresh artist',
                    onPressed: () => _controller.refreshArtists(
                      artistIds: [group.artistId],
                    ),
                  ),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: 'Delete artist',
                  onPressed: () => _confirmDeleteArtist(
                    context,
                    group.artistId,
                    group.artistName,
                  ),
                ),
              ],
            ),
            subtitle: Text(
              '${group.mixCount} mix${group.mixCount == 1 ? '' : 'es'}',
            ),
            children: expanded
                ? [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: Card(
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            for (final row in group.mixes)
                              _mixRow(context, row),
                          ],
                        ),
                      ),
                    ),
                  ]
                : const <Widget>[],
          );
        },
      ),
    );
    // Wide: toolbar above; narrow: below (above Player / bottom nav).
    return Column(
      children: wide ? [toolbar, list] : [list, toolbar],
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
        padding: const EdgeInsets.all(8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CoverThumb(
              core: widget.core,
              mixId: id,
              hasCover: mix['has_cover'] == true,
              size: 48,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    formatCatalogTitle(
                      mix['title'] as String?,
                      mix['release_year'],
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
