import 'dart:async';

import 'package:flutter/material.dart';

import '../app_theme.dart';
import 'focus_toolbar.dart';
import 'platform_source_link.dart';
import 'reject_visibility.dart';
import 'shell_density.dart';
import 'tag_editor.dart';

/// Companion `DEFAULT_INTENT_PLATFORMS` (same order as Intent filters).
const _sourceFilterPlatforms = <String>[
  'soundcloud',
  'hearthisat',
  'bandcamp',
  'youtube',
];

/// Stadium name filter with clear × (companion `.name-filter`).
class NameFilterField extends StatefulWidget {
  const NameFilterField({
    super.key,
    required this.value,
    required this.onChanged,
    required this.hintText,
    this.fieldKey,
    this.onSubmitted,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final String hintText;
  final Key? fieldKey;

  /// Fired on keyboard submit (Enter / search action). Catalog filters omit this.
  final ValueChanged<String>? onSubmitted;

  @override
  State<NameFilterField> createState() => _NameFilterFieldState();
}

class _NameFilterFieldState extends State<NameFilterField> {
  late final TextEditingController _controller;
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
    _focus = FocusNode();
  }

  @override
  void didUpdateWidget(covariant NameFilterField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _clear() {
    _controller.clear();
    widget.onChanged('');
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labelStyle = Theme.of(context).textTheme.labelLarge;
    final hasText = _controller.text.isNotEmpty;
    final h = shellToolbarControlHeight(context);

    return SizedBox(
      width: 180,
      height: h,
      child: Material(
        key: widget.fieldKey,
        color: scheme.surface,
        shape: StadiumBorder(side: BorderSide(color: scheme.outline)),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  focusNode: _focus,
                  style: labelStyle?.copyWith(color: scheme.onSurface),
                  cursorHeight: labelStyle?.fontSize,
                  textInputAction: widget.onSubmitted != null
                      ? TextInputAction.search
                      : TextInputAction.done,
                  decoration: InputDecoration(
                    hintText: widget.hintText,
                    hintStyle: labelStyle?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    isCollapsed: true,
                    border: InputBorder.none,
                  ),
                  onChanged: (v) {
                    setState(() {});
                    widget.onChanged(v);
                  },
                  onSubmitted: widget.onSubmitted,
                ),
              ),
              if (hasText)
                IconButton(
                  tooltip: 'Clear',
                  icon: const Icon(Icons.close, size: 16),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  constraints: BoxConstraints(
                    minWidth: 28,
                    minHeight: h,
                  ),
                  onPressed: _clear,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Platform SVG toggles; empty selection = any source.
class SourceFilterToggles extends StatelessWidget {
  const SourceFilterToggles({
    super.key,
    required this.selected,
    required this.onChanged,
    this.semanticsLabel = 'Sources',
  });

  final List<String> selected;
  final ValueChanged<List<String>> onChanged;
  final String semanticsLabel;

  void _toggle(String platform) {
    final next = List<String>.from(selected);
    if (next.contains(platform)) {
      next.remove(platform);
    } else {
      next.add(platform);
    }
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final h = shellToolbarControlHeight(context);
    return Semantics(
      label: semanticsLabel,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final platform in _sourceFilterPlatforms)
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Tooltip(
                message: platformLabels[platform] ?? platform,
                child: Material(
                  color: selected.contains(platform)
                      ? scheme.secondaryContainer
                      : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(
                      color: selected.contains(platform)
                          ? scheme.outline
                          : scheme.outlineVariant,
                    ),
                  ),
                  child: InkWell(
                    key: Key('source-filter-$platform'),
                    onTap: () => _toggle(platform),
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      height: h,
                      width: h,
                      child: Center(
                        child: Opacity(
                          opacity: selected.isEmpty ||
                                  selected.contains(platform)
                              ? 1
                              : 0.45,
                          child: PlatformSymbol(platform: platform, size: 16),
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
}

/// Catalog star floor: click N★ for ≥N; click again to clear.
class StarFloorFilter extends StatelessWidget {
  const StarFloorFilter({
    super.key,
    required this.floor,
    required this.onChanged,
  });

  final int? floor;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    final h = shellToolbarControlHeight(context);
    // Packed 22×height on every width — Material's default 48dp pad left
    // huge horizontal gaps. Skip VisualDensity.compact — it shrinks mins.
    return Semantics(
      label: floor != null ? '$floor★ and up' : 'Any rating',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var s = 1; s <= 5; s++)
            IconButton(
              key: Key('star-floor-$s'),
              tooltip: floor == s ? 'Clear rating filter' : '$s★ and up',
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.standard,
              constraints: BoxConstraints(
                minWidth: 22,
                minHeight: h,
              ),
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              iconSize: 18,
              icon: Icon(
                floor != null && s <= floor! ? Icons.star : Icons.star_border,
                color: floor != null && s <= floor!
                    ? ShellAccents.of(context).warning
                    : null,
              ),
              onPressed: () => onChanged(floor == s ? null : s),
            ),
        ],
      ),
    );
  }
}

/// Cache status toggles (companion ✓ / ← / ⋮ / !); empty = any.
class CacheStatusFilterToggles extends StatelessWidget {
  const CacheStatusFilterToggles({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  static const statuses = <({String key, String label, String title})>[
    (key: 'cached', label: '✓', title: 'Cached'),
    (key: 'loading', label: '←', title: 'Downloading'),
    (key: 'pending', label: '⋮', title: 'Pending'),
    (key: 'failed', label: '!', title: 'Failed'),
  ];

  final List<String> selected;
  final ValueChanged<List<String>> onChanged;

  void _toggle(String status) {
    final next = List<String>.from(selected);
    if (next.contains(status)) {
      next.remove(status);
    } else {
      next.add(status);
    }
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final h = shellToolbarControlHeight(context);
    return Semantics(
      label: 'Cache status',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final status in statuses)
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Tooltip(
                message: status.title,
                child: Material(
                  color: selected.contains(status.key)
                      ? scheme.secondaryContainer
                      : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(
                      color: selected.contains(status.key)
                          ? scheme.outline
                          : scheme.outlineVariant,
                    ),
                  ),
                  child: InkWell(
                    key: Key('cache-status-filter-${status.key}'),
                    onTap: () => _toggle(status.key),
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      height: h,
                      width: h,
                      child: Center(
                        child: Text(
                          status.label,
                          style: TextStyle(
                            fontSize: 16,
                            height: 1,
                            color: scheme.onSurface,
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
}

/// Catalog Rejected filter: mute hard → include → only rejected.
class RejectedFilterToggle extends StatelessWidget {
  const RejectedFilterToggle({
    super.key,
    required this.filter,
    required this.onCycle,
  });

  /// Companion reject accent (artist-fold %✕ / only-rejected chrome).
  static const rejectAccent = Color(0xFFE57373);

  /// Unfilled recycle (VS15); keeps plain text presentation on all states.
  static const _recycle = '♲\uFE0E';

  final CatalogRejectedFilter filter;
  final VoidCallback onCycle;

  String get _tooltip => switch (filter) {
        CatalogRejectedFilter.muteHard => 'Mute hard-rejected releases',
        CatalogRejectedFilter.include => 'Include rejected releases',
        CatalogRejectedFilter.onlyRejected => 'Only rejected releases',
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final h = shellToolbarControlHeight(context);
    final Color fill;
    final Color border;
    final Color labelColor;
    final FontWeight weight;
    switch (filter) {
      case CatalogRejectedFilter.muteHard:
        fill = Colors.transparent;
        border = scheme.outlineVariant;
        labelColor = scheme.onSurface;
        weight = FontWeight.normal;
      case CatalogRejectedFilter.include:
        fill = scheme.secondaryContainer;
        border = scheme.outline;
        labelColor = scheme.onSurface;
        weight = FontWeight.w700;
      case CatalogRejectedFilter.onlyRejected:
        fill = rejectAccent;
        border = rejectAccent;
        labelColor = Colors.white;
        weight = FontWeight.w700;
    }
    return Tooltip(
      message: _tooltip,
      child: Material(
        color: fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: border),
        ),
        child: InkWell(
          key: const Key('catalog-show-rejected'),
          onTap: onCycle,
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            height: h,
            width: h,
            child: Center(
              child: Text(
                _recycle,
                style: TextStyle(
                  fontSize: 16,
                  height: 1,
                  fontWeight: weight,
                  color: labelColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact artist chips for Intent list filters (OR; empty = any).
class ArtistListFilter extends StatelessWidget {
  const ArtistListFilter({
    super.key,
    required this.artistIds,
    required this.artistName,
    required this.artists,
    required this.onAdd,
    required this.onRemove,
  });

  final List<String> artistIds;
  final String Function(String artistId) artistName;
  final List<Map<String, String>> artists;
  final Future<void> Function(String artistId) onAdd;
  final Future<void> Function(String artistId) onRemove;

  Future<void> _openPicker(BuildContext context) async {
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => ArtistPickerDialog(
        owned: artistIds.toSet(),
        artists: artists,
        title: 'Filter artists',
      ),
    );
    if (chosen == null) return;
    await onAdd(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final id in artistIds)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: InputChip(
              key: Key('intent-list-artist-$id'),
              label: Text(artistName(id)),
              onDeleted: () => unawaited(onRemove(id)),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: EdgeInsets.zero,
              labelPadding: const EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
        Tooltip(
          message: 'Filter artists',
          child: Material(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            shape: StadiumBorder(side: BorderSide(color: scheme.outlineVariant)),
            child: InkWell(
              key: const Key('intent-list-artist-add'),
              customBorder: const StadiumBorder(),
              onTap: () => unawaited(_openPicker(context)),
              // Same padding / icon as TagEditor add (non-compact / player).
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                child: Icon(
                  Icons.add,
                  size: 13,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Shared artist search dialog (Intent meta + list filters).
class ArtistPickerDialog extends StatefulWidget {
  const ArtistPickerDialog({
    super.key,
    required this.owned,
    required this.artists,
    this.title = 'Filter artists',
  });

  final Set<String> owned;
  final List<Map<String, String>> artists;
  final String title;

  @override
  State<ArtistPickerDialog> createState() => _ArtistPickerDialogState();
}

class _ArtistPickerDialogState extends State<ArtistPickerDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<Map<String, String>> _matches() {
    final needle = _controller.text.trim().toLowerCase();
    return [
      for (final a in widget.artists)
        if (!widget.owned.contains(a['id']) &&
            (needle.isEmpty ||
                (a['name'] ?? '').toLowerCase().contains(needle)))
          a,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final matches = _matches();
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Search artists',
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 320,
              child: matches.isEmpty
                  ? const Align(
                      alignment: Alignment.centerLeft,
                      child: Text('No matching artists'),
                    )
                  : ListView.builder(
                      itemCount: matches.length,
                      itemBuilder: (ctx, i) {
                        final a = matches[i];
                        return ListTile(
                          dense: true,
                          title: Text(a['name'] ?? a['id']!),
                          onTap: () => Navigator.pop(context, a['id']),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

/// Horizontal filter strip that stays inside [shellToolbarControlHeight].
class FocusFilterStrip extends StatelessWidget {
  const FocusFilterStrip({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// List-filter TagEditor wrapper with companion “Filter tags” chrome.
class TagListFilter extends StatelessWidget {
  const TagListFilter({
    super.key,
    required this.tags,
    required this.onAdd,
    required this.onRemove,
    required this.suggestTags,
  });

  final List<String> tags;
  final Future<void> Function(String tag) onAdd;
  final Future<void> Function(String tag) onRemove;
  final Future<List<String>> Function({String query}) suggestTags;

  @override
  Widget build(BuildContext context) {
    return TagEditor(
      tags: tags,
      onAdd: onAdd,
      onRemove: onRemove,
      suggestTags: suggestTags,
      // Same chip size as player AnnotateKit (`compact: false`).
      compact: false,
      confirmRemove: false,
      addLabel: 'Filter tags',
    );
  }
}
