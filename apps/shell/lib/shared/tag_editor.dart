import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';

/// Trim + lower-case; empty string when blank (matches core / companion).
String normalizeTag(String raw) => raw.trim().toLowerCase();

/// Companion-style release tag chips: display, add (suggest + create), confirm-remove.
class TagEditor extends StatefulWidget {
  const TagEditor({
    super.key,
    required this.tags,
    required this.onAdd,
    required this.onRemove,
    required this.suggestTags,
    this.editorSection,
    this.compact = true,
  });

  final List<String> tags;
  final Future<void> Function(String tag) onAdd;
  final Future<void> Function(String tag) onRemove;
  final Future<List<String>> Function({String query}) suggestTags;
  final ShellSection? editorSection;
  final bool compact;

  @override
  State<TagEditor> createState() => _TagEditorState();
}

class _TagEditorState extends State<TagEditor> {
  String? _confirming;
  Timer? _confirmTimer;
  bool _saving = false;

  @override
  void dispose() {
    _confirmTimer?.cancel();
    super.dispose();
  }

  List<String> get _tags =>
      widget.tags.map(normalizeTag).where((t) => t.isNotEmpty).toList();

  Color _chipColor(String tag) {
    // Deterministic pastel from FNV-ish hash (surgical; not full companion OKLCH).
    var hash = 2166136261;
    for (final unit in tag.codeUnits) {
      hash ^= unit;
      hash = (hash * 16777619) & 0xffffffff;
    }
    final hue = (hash % 360).toDouble();
    return HSLColor.fromAHSL(1, hue, 0.45, 0.78).toColor();
  }

  void _clearConfirm() {
    _confirmTimer?.cancel();
    _confirmTimer = null;
    _confirming = null;
  }

  void _armConfirm(String tag) {
    _clearConfirm();
    setState(() => _confirming = tag);
    _confirmTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(_clearConfirm);
    });
  }

  Future<void> _remove(String tag) async {
    final cleaned = normalizeTag(tag);
    if (cleaned.isEmpty || _saving) return;
    _clearConfirm();
    setState(() => _saving = true);
    try {
      await widget.onRemove(cleaned);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openPicker() async {
    _clearConfirm();
    final section = widget.editorSection;
    final release = section == null
        ? null
        : ShellViewHubScope.maybeOf(context)?.beginEditing(section);
    try {
      final chosen = await showDialog<String>(
        context: context,
        builder: (ctx) => _TagPickerDialog(
          owned: _tags.toSet(),
          suggestTags: widget.suggestTags,
        ),
      );
      if (chosen == null || !mounted) return;
      final cleaned = normalizeTag(chosen);
      if (cleaned.isEmpty || _tags.contains(cleaned) || _saving) return;
      setState(() => _saving = true);
      try {
        await widget.onAdd(cleaned);
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    } finally {
      release?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tags = _tags;
    final fontSize = _tagFontSize(widget.compact);
    final scheme = Theme.of(context).colorScheme;

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final tag in tags)
          _TagChip(
            tag: tag,
            compact: widget.compact,
            color: _chipColor(tag),
            confirming: _confirming == tag,
            enabled: !_saving,
            onDelete: () {
              if (_confirming == tag) {
                unawaited(_remove(tag));
              } else {
                _armConfirm(tag);
              }
            },
          ),
        // Same padding / stadium shape as [_TagChip] so height matches.
        Tooltip(
          message: 'Add tag',
          child: Material(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            shape: StadiumBorder(side: BorderSide(color: scheme.outlineVariant)),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: _saving ? null : _openPicker,
              child: Padding(
                padding: _tagChipPadding(widget.compact),
                child: Icon(
                  Icons.add,
                  size: fontSize,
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

double _tagFontSize(bool compact) => compact ? 12.0 : 13.0;

/// Vertical pad so natural chip height lines up with AnnotateKit stars (~28).
EdgeInsets _tagChipPadding(bool compact) => compact
    ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6)
    : const EdgeInsets.symmetric(horizontal: 10, vertical: 7);

/// Label chip; cover-style × disc overlays the trailing end on hover / tap.
class _TagChip extends StatefulWidget {
  const _TagChip({
    required this.tag,
    required this.compact,
    required this.color,
    required this.confirming,
    required this.enabled,
    required this.onDelete,
  });

  final String tag;
  final bool compact;
  final Color color;
  final bool confirming;
  final bool enabled;
  final VoidCallback onDelete;

  @override
  State<_TagChip> createState() => _TagChipState();
}

class _TagChipState extends State<_TagChip> {
  bool _hovered = false;
  bool _revealed = false;

  bool get _showDelete =>
      widget.confirming || _hovered || _revealed;

  @override
  void didUpdateWidget(covariant _TagChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.confirming && !widget.confirming && !_hovered) {
      _revealed = false;
    }
  }

  void _reveal() {
    if (!widget.enabled || _showDelete) return;
    setState(() => _revealed = true);
  }

  @override
  Widget build(BuildContext context) {
    final deleteTooltip = widget.confirming
        ? 'Really remove “${widget.tag}”?'
        : 'Remove “${widget.tag}”';
    // Same disc chrome as playlog cover transport (`_PlaylogCoverTransport`).
    const discColor = Color(0x8C000000);
    const disc = 18.0;

    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        setState(() {
          _hovered = false;
          if (!widget.confirming) _revealed = false;
        });
      },
      child: Stack(
        alignment: Alignment.centerRight,
        children: [
          Material(
            color: widget.color.withValues(alpha: 0.55),
            shape: StadiumBorder(side: BorderSide(color: widget.color)),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: widget.enabled && !_showDelete ? _reveal : null,
              child: Padding(
                padding: _tagChipPadding(widget.compact),
                child: Text(
                  widget.tag,
                  style: TextStyle(
                    fontSize: _tagFontSize(widget.compact),
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ),
          if (_showDelete)
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Tooltip(
                message: deleteTooltip,
                child: Material(
                  color: discColor,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: widget.enabled ? widget.onDelete : null,
                    child: SizedBox(
                      width: disc,
                      height: disc,
                      child: Icon(
                        widget.confirming ? Icons.check : Icons.close,
                        size: 12,
                        color: Colors.white,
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

class _TagPickerDialog extends StatefulWidget {
  const _TagPickerDialog({
    required this.owned,
    required this.suggestTags,
  });

  final Set<String> owned;
  final Future<List<String>> Function({String query}) suggestTags;

  @override
  State<_TagPickerDialog> createState() => _TagPickerDialogState();
}

class _TagPickerDialogState extends State<_TagPickerDialog> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  List<String> _catalog = const [];
  bool _loading = true;
  int _highlight = 0;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
    _controller.addListener(() {
      setState(() => _highlight = 0);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    try {
      final tags = await widget.suggestTags(query: '');
      if (!mounted) return;
      setState(() {
        _catalog = tags.map(normalizeTag).where((t) => t.isNotEmpty).toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _catalog = const [];
        _loading = false;
      });
    }
  }

  List<({String tag, bool create})> _rows() {
    final owned = widget.owned;
    final needle = normalizeTag(_controller.text);
    final catalogSet = _catalog.toSet();
    final matches = _catalog
        .where((tag) => !owned.contains(tag) && (needle.isEmpty || tag.contains(needle)))
        .toList();
    matches.sort((a, b) {
      final ap = needle.isNotEmpty && a.startsWith(needle) ? 0 : 1;
      final bp = needle.isNotEmpty && b.startsWith(needle) ? 0 : 1;
      return ap.compareTo(bp);
    });
    final rows = matches
        .take(6)
        .map((tag) => (tag: tag, create: false))
        .toList();
    if (needle.isNotEmpty && !owned.contains(needle)) {
      if (!rows.any((r) => r.tag == needle)) {
        final create = !catalogSet.contains(needle);
        if (rows.length < 6) {
          rows.add((tag: needle, create: create));
        } else {
          rows[rows.length - 1] = (tag: needle, create: create);
        }
      }
    }
    return rows;
  }

  void _select(String tag) => Navigator.pop(context, tag);

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final rows = _rows();
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (rows.isEmpty) return KeyEventResult.ignored;
      setState(() => _highlight = (_highlight + 1) % rows.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (rows.isEmpty) return KeyEventResult.ignored;
      setState(
        () => _highlight = (_highlight - 1 + rows.length) % rows.length,
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      if (rows.isNotEmpty) {
        _select(rows[_highlight.clamp(0, rows.length - 1)].tag);
      } else {
        final needle = normalizeTag(_controller.text);
        if (needle.isNotEmpty) _select(needle);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows();
    if (_highlight >= rows.length) {
      _highlight = rows.isEmpty ? 0 : rows.length - 1;
    }

    return AlertDialog(
      title: const Text('Add tag'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Focus(
              onKeyEvent: _onKey,
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'tag',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else if (rows.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('Type to create a tag'),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: rows.length,
                  itemBuilder: (ctx, i) {
                    final row = rows[i];
                    return ListTile(
                      dense: true,
                      selected: i == _highlight,
                      title: Text(row.tag),
                      trailing: row.create ? const Text('create') : null,
                      onTap: () => _select(row.tag),
                      onFocusChange: (focused) {
                        if (focused) setState(() => _highlight = i);
                      },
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
