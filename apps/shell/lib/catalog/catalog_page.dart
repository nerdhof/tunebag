import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../shared/annotate_kit.dart';
import '../shared/cover_image.dart';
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
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(
                    labelText: 'Filter',
                    isDense: true,
                  ),
                  onChanged: (v) => _controller.filter = v,
                ),
              ),
              FilterChip(
                label: const Text('Rejected'),
                selected: _controller.showRejectedOnly,
                onSelected: (v) => _controller.showRejectedOnly = v,
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(8),
            children: [
              ExpansionTile(
                title: const Text('Artists'),
                children: [
                  if (_controller.originFetch)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => _controller.refreshArtists(),
                        child: const Text('Refresh all artists'),
                      ),
                    ),
                  ..._controller.artists.map(
                    (a) => ListTile(
                      dense: true,
                      title: Text(a['name'] as String? ?? ''),
                      subtitle: Text('${a['mixes']} mixes'),
                      trailing: _controller.originFetch
                          ? IconButton(
                              icon: const Icon(Icons.refresh),
                              onPressed: () => _controller.refreshArtists(
                                artistIds: [a['id'] as String],
                              ),
                            )
                          : null,
                    ),
                  ),
                ],
              ),
              const Divider(),
              ..._controller.visibleMixes.map((row) {
                final mix = row.data;
                final id = row.id;
                return Opacity(
                  opacity: row.soft ? 0.55 : 1,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              _CoverThumb(
                                core: widget.core,
                                mixId: id,
                                hasCover: mix['has_cover'] == true,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      mix['title'] as String? ?? '',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall,
                                    ),
                                    Text(
                                      '${mix['artist']} · ${mix['duration_seconds']}s',
                                    ),
                                  ],
                                ),
                              ),
                              if (!row.rejected)
                                PopupMenuButton<String>(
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
                                ),
                            ],
                          ),
                          AnnotateKit(
                            mix: mix,
                            editorSection: ShellSection.mixes,
                            onRate: (s) => _controller.rate(id, s),
                            onTag: (t) => _controller.tag(id, t),
                            onReject: () => _controller.reject(id),
                            onUnreject: () => _controller.unreject(id),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ],
          ),
        ),
      ],
    );
  }
}

/// Cover thumbnail; the cover path is looked up once per Release (hub-driven
/// rebuilds must not refetch it).
class _CoverThumb extends StatefulWidget {
  const _CoverThumb({
    required this.core,
    required this.mixId,
    required this.hasCover,
  });

  final DeviceCoreClient core;
  final String mixId;
  final bool hasCover;

  @override
  State<_CoverThumb> createState() => _CoverThumbState();
}

class _CoverThumbState extends State<_CoverThumb> {
  Future<String?>? _path;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_CoverThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mixId != widget.mixId ||
        oldWidget.hasCover != widget.hasCover) {
      _load();
    }
  }

  void _load() {
    _path = widget.hasCover ? widget.core.coverPath(widget.mixId) : null;
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    if (path == null) {
      return const Icon(Icons.album, size: 48);
    }
    return FutureBuilder<String?>(
      future: path,
      builder: (context, snap) {
        final data = snap.data;
        if (data == null || data.isEmpty) {
          return const Icon(Icons.album, size: 48);
        }
        return CoverImage(path: data);
      },
    );
  }
}
