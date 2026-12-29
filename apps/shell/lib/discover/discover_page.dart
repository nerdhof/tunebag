import 'package:flutter/material.dart';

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
  const DiscoverPage({super.key, this.core, this.hub});

  final DeviceCoreClient? core;
  final ShellViewHub? hub;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  DiscoverController? _controller;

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
                  return ListTile(
                    key: Key('discover-hit-${hit.platform}-${hit.platformId}'),
                    leading: _HitAvatar(hit: hit),
                    title: Text(hit.name),
                    subtitle: Text(hit.url, maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: hit.inCatalog
                        ? const Text('In catalog')
                        : TextButton(
                            key: Key('discover-add-${hit.platformId}'),
                            onPressed: c.adding ? null : () => c.addHit(hit),
                            child: const Text('Add'),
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

class _HitAvatar extends StatelessWidget {
  const _HitAvatar({required this.hit});

  final DiscoverHit hit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final img = hit.imageUrl;
    return Stack(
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
    );
  }
}
