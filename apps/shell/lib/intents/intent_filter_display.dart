import 'package:flutter/material.dart';

import '../shared/platform_source_link.dart';
import '../shared/tag_editor.dart';
import '../view_hub/shell_view_hub_scope.dart';

/// Intent-only sentinel: `tags == [untaggedTag]` means untagged-only.
const untaggedTag = '—';

/// Companion `DEFAULT_INTENT_PLATFORMS` (app.js).
const defaultIntentPlatforms = <String>[
  'soundcloud',
  'hearthisat',
  'bandcamp',
  'youtube',
];

/// Companion `normalizeIntentTags`: real tags OR-only; bare [untaggedTag] kept;
/// sentinel dropped when any real tag is present.
List<String> normalizeIntentTags(Iterable<dynamic>? tags) {
  final out = <String>[];
  var hasUntagged = false;
  if (tags != null) {
    for (final tag in tags) {
      final cleaned = (tag?.toString() ?? '').trim().toLowerCase();
      if (cleaned.isEmpty) continue;
      if (cleaned == untaggedTag) {
        hasUntagged = true;
        continue;
      }
      if (!out.contains(cleaned)) out.add(cleaned);
    }
  }
  if (out.isNotEmpty) return out;
  if (hasUntagged) return const [untaggedTag];
  return const <String>[];
}

/// Active platforms to show in the filters cell; empty when all are on.
///
/// Mirrors companion `intentFilterPlatforms`.
List<String> intentFilterPlatforms(Iterable<dynamic>? platforms) {
  final active = <String>{};
  if (platforms != null) {
    for (final p in platforms) {
      final s = p?.toString().trim() ?? '';
      if (s.isNotEmpty) active.add(s);
    }
  }
  if (active.isEmpty) {
    active.addAll(defaultIntentPlatforms);
  }
  final ordered = [
    for (final p in defaultIntentPlatforms)
      if (active.contains(p)) p,
  ];
  if (ordered.length == defaultIntentPlatforms.length) {
    return const <String>[];
  }
  return ordered;
}

List<String> _stringList(dynamic raw) {
  if (raw is! List) return const <String>[];
  return [
    for (final e in raw)
      if (e != null && e.toString().isNotEmpty) e.toString(),
  ];
}

/// Companion Intent meta-row: tags | artists | platform symbols (or `—`).
class IntentFilterCriteria extends StatelessWidget {
  const IntentFilterCriteria({
    super.key,
    required this.intent,
    required this.artistName,
  });

  final Map<String, dynamic> intent;
  final String Function(String artistId) artistName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    final adhoc = intent['adhoc'] == true;
    final tags = _stringList(intent['tags']);
    final artistIds = _stringList(intent['artist_ids']);
    final artistNames = [
      for (final id in artistIds) artistName(id),
    ];
    final platforms = intentFilterPlatforms(intent['platforms'] as List?);

    if (!adhoc &&
        tags.isEmpty &&
        artistNames.isEmpty &&
        platforms.isEmpty) {
      return Text('—', style: muted, key: const Key('intent-filter-empty'));
    }

    final children = <Widget>[];
    void sep() {
      if (children.isNotEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text('|', style: muted),
          ),
        );
      }
    }

    if (adhoc) {
      children.add(
        Tooltip(
          key: const Key('intent-filter-adhoc'),
          message: 'Adhoc — deleted when Focus moves elsewhere',
          child: Icon(
            Icons.bolt,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    if (tags.isNotEmpty) {
      sep();
      final catalog =
          ShellViewHubScope.maybeOf(context)?.availableTags ?? const <String>[];
      final colorCtx = [
        ...catalog,
        for (final t in tags)
          if (t != untaggedTag) t,
      ];
      children.add(
        Wrap(
          key: const Key('intent-filter-tags'),
          spacing: 4,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final tag in tags)
              _FilterTagChip(tag: tag, colorContext: colorCtx),
          ],
        ),
      );
    }
    if (artistNames.isNotEmpty) {
      sep();
      children.add(
        Text(
          artistNames.join(', '),
          key: const Key('intent-filter-artists'),
          style: muted,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      );
    }
    if (platforms.isNotEmpty) {
      sep();
      children.add(
        Wrap(
          key: const Key('intent-filter-platforms'),
          spacing: 4,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final p in platforms)
              PlatformSymbol(key: Key('intent-filter-platform-$p'), platform: p),
          ],
        ),
      );
    }

    return Wrap(
      key: const Key('intent-filter-criteria'),
      spacing: 0,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
  }
}

class _FilterTagChip extends StatelessWidget {
  const _FilterTagChip({required this.tag, required this.colorContext});

  final String tag;
  final List<String> colorContext;

  @override
  Widget build(BuildContext context) {
    final untagged = tag == untaggedTag;
    final scheme = Theme.of(context).colorScheme;
    final swatch = untagged
        ? TagChipSwatch(
            border: scheme.outlineVariant,
            fill: scheme.outlineVariant.withValues(alpha: 0.55),
          )
        : tagChipSwatch(tag, allTags: colorContext);
    return Tooltip(
      message: untagged ? 'Untagged only' : tag,
      child: Material(
        color: swatch.fill,
        shape: StadiumBorder(side: BorderSide(color: swatch.border)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            tag,
            style: const TextStyle(fontSize: 11, height: 1.0),
          ),
        ),
      ),
    );
  }
}
