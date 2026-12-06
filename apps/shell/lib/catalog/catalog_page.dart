import 'dart:io';

import 'package:flutter/material.dart';

import '../device_core/device_core_client.dart';
import '../shared/annotate_kit.dart';
import '../shared/reject_visibility.dart';
import 'catalog_controller.dart';

class CatalogPage extends StatefulWidget {
  const CatalogPage({super.key, required this.core});

  final DeviceCoreClient core;

  @override
  State<CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<CatalogPage> {
  late final CatalogController _controller = CatalogController(core: widget.core);

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      await _controller.refresh();
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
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
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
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
                  onChanged: (v) => setState(() => _controller.filter = v),
                ),
              ),
              FilterChip(
                label: const Text('Rejected'),
                selected: _controller.showRejectedOnly,
                onSelected: (v) {
                  setState(() => _controller.showRejectedOnly = v);
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _reload,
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
                ..._controller.visibleMixes.map((mix) {
                  final id = mix['id'] as String;
                  final soft = RejectVisibility.isSoftRejected(mix, now);
                  return Opacity(
                    opacity: soft ? 0.55 : 1,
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
                                if (!RejectVisibility.isRejected(mix))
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
                              onRate: (s) async {
                                await _controller.rate(id, s);
                                setState(() {});
                              },
                              onTag: (t) async {
                                await _controller.tag(id, t);
                                setState(() {});
                              },
                              onReject: () async {
                                await _controller.reject(id);
                                setState(() {});
                              },
                              onUnreject: () async {
                                await _controller.unreject(id);
                                setState(() {});
                              },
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
        ),
      ],
    );
  }
}

class _CoverThumb extends StatelessWidget {
  const _CoverThumb({
    required this.core,
    required this.mixId,
    required this.hasCover,
  });

  final DeviceCoreClient core;
  final String mixId;
  final bool hasCover;

  @override
  Widget build(BuildContext context) {
    if (!hasCover) {
      return const Icon(Icons.album, size: 48);
    }
    return FutureBuilder<String?>(
      future: core.coverPath(mixId),
      builder: (context, snap) {
        final path = snap.data;
        if (path == null || path.isEmpty) {
          return const Icon(Icons.album, size: 48);
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Image.file(
            File(path),
            width: 48,
            height: 48,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const Icon(Icons.broken_image),
          ),
        );
      },
    );
  }
}