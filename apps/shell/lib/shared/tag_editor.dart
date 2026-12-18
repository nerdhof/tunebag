import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../view_hub/shell_view_hub.dart';
import '../view_hub/shell_view_hub_scope.dart';

/// Trim + lower-case; empty string when blank (matches core / companion).
String normalizeTag(String raw) => raw.trim().toLowerCase();

/// Companion Intent untagged-only sentinel (`—`); excluded from color slots.
const _untaggedSentinel = '—';

/// Border + fill for a tag chip (companion `--tag-chip-border` / `--tag-chip-fill`).
class TagChipSwatch {
  const TagChipSwatch({required this.border, required this.fill});

  final Color border;
  final Color fill;
}

class _Oklch {
  const _Oklch(this.l, this.c, this.hue);

  final double l;
  final double c;
  final double hue;
}

/// Categorical OKLCH swatches (N=64) — same construction as companion `app.js`.
final List<_Oklch> _tagChipPalette = () {
  const ls = [0.44, 0.52, 0.6, 0.68];
  const cs = [0.1, 0.135, 0.17, 0.2];
  final candidates = <_Oklch>[
    for (final l in ls)
      for (final c in cs)
        for (var hue = 0; hue < 360; hue += 8)
          _Oklch(l, c, hue.toDouble()),
  ];

  double oklchDist(_Oklch a, _Oklch b) {
    final dL = (a.l - b.l) * 2.8;
    final dC = (a.c - b.c) * 2.2;
    final dh = math.min((a.hue - b.hue).abs(), 360 - (a.hue - b.hue).abs());
    final dH =
        2 * math.sqrt(math.max(a.c * b.c, 0)) * math.sin((dh * math.pi) / 360);
    return math.sqrt(dL * dL + dC * dC + (dH * 3.2) * (dH * 3.2));
  }

  final out = <_Oklch>[];
  var seedIdx = 0;
  var seedScore = double.infinity;
  for (var i = 0; i < candidates.length; i++) {
    final c = candidates[i];
    final score = math.sqrt(
      math.pow(c.l - 0.52, 2) +
          math.pow(c.c - 0.135, 2) +
          math.pow(math.min(c.hue, 360 - c.hue) / 180, 2),
    );
    if (score < seedScore) {
      seedScore = score;
      seedIdx = i;
    }
  }
  out.add(candidates[seedIdx]);
  final taken = <int>{seedIdx};
  const n = 64;
  while (out.length < n) {
    var bestIdx = -1;
    var bestMin = -1.0;
    for (var i = 0; i < candidates.length; i++) {
      if (taken.contains(i)) continue;
      var minD = double.infinity;
      for (final sw in out) {
        final d = oklchDist(candidates[i], sw);
        if (d < minD) minD = d;
      }
      if (minD > bestMin ||
          (minD == bestMin &&
              bestIdx >= 0 &&
              candidates[i].hue < candidates[bestIdx].hue)) {
        bestMin = minD;
        bestIdx = i;
      }
    }
    if (bestIdx < 0) break;
    taken.add(bestIdx);
    out.add(candidates[bestIdx]);
  }
  return out;
}();

const _tagChipCreateSwatch = _Oklch(0.58, 0.01, 0);

Color _oklchToColor(_Oklch swatch, {double alpha = 1}) {
  final h = swatch.hue * math.pi / 180;
  final a = swatch.c * math.cos(h);
  final b = swatch.c * math.sin(h);
  final l_ = swatch.l + 0.3963377774 * a + 0.2158037573 * b;
  final m_ = swatch.l - 0.1055613458 * a - 0.0638541728 * b;
  final s_ = swatch.l - 0.0894841775 * a - 1.2914855480 * b;
  final l = l_ * l_ * l_;
  final m = m_ * m_ * m_;
  final s = s_ * s_ * s_;
  final rLin = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s;
  final gLin = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s;
  final bLin = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s;

  double enc(double x) {
    final c = x.clamp(0.0, 1.0);
    if (c <= 0.0031308) return 12.92 * c;
    return 1.055 * math.pow(c, 1 / 2.4) - 0.055;
  }

  return Color.fromRGBO(
    (enc(rLin) * 255).round(),
    (enc(gLin) * 255).round(),
    (enc(bLin) * 255).round(),
    alpha.clamp(0.0, 1.0),
  );
}

TagChipSwatch _swatchCss(_Oklch swatch) {
  final fillL = math.min(swatch.l + 0.1, 0.78);
  return TagChipSwatch(
    border: _oklchToColor(swatch),
    fill: _oklchToColor(_Oklch(fillL, swatch.c, swatch.hue), alpha: 0.2),
  );
}

/// FNV-1a 32-bit (companion `tagChipHash`).
int tagChipHash(String tag) {
  var hash = 2166136261;
  for (final unit in tag.codeUnits) {
    hash ^= unit;
    hash = (hash * 16777619) & 0xffffffff;
  }
  return hash;
}

/// Unique palette slots for a tag set (companion `assignTagChipSlots`).
Map<String, int> assignTagChipSlots(Iterable<String> allTags) {
  final n = _tagChipPalette.length;
  final keys = allTags
      .map(normalizeTag)
      .where((t) => t.isNotEmpty && t != _untaggedSentinel)
      .toSet()
      .toList()
    ..sort();
  final slots = <String, int>{};
  final used = <int>{};
  for (final key in keys) {
    final preferred = tagChipHash(key) % n;
    var slot = preferred;
    if (used.length < n) {
      for (var k = 0; k < n; k++) {
        final cand = (preferred + k) % n;
        if (!used.contains(cand)) {
          slot = cand;
          break;
        }
      }
      used.add(slot);
    }
    slots[key] = slot;
  }
  return slots;
}

/// Soft OKLCH border/fill for a tag given the catalog∪in-view tag set.
TagChipSwatch tagChipSwatch(
  String tag, {
  Iterable<String>? allTags,
  bool create = false,
}) {
  if (create) return _swatchCss(_tagChipCreateSwatch);
  final key = normalizeTag(tag);
  if (key.isEmpty || key == _untaggedSentinel) {
    return _swatchCss(_tagChipCreateSwatch);
  }
  final context = allTags != null ? [...allTags, key] : [key];
  final slots = assignTagChipSlots(context);
  final slot = slots[key] ?? tagChipHash(key) % _tagChipPalette.length;
  return _swatchCss(_tagChipPalette[slot]);
}

/// Border color only (companion `--tag-chip-border`). Prefer [tagChipSwatch].
Color tagChipColor(String tag, {Iterable<String>? allTags}) =>
    tagChipSwatch(tag, allTags: allTags).border;

/// Companion-style release tag chips: display, add (suggest + create), confirm-remove.
class TagEditor extends StatefulWidget {
  const TagEditor({
    super.key,
    required this.tags,
    required this.onAdd,
    required this.onRemove,
    required this.suggestTags,
    this.catalogTags,
    this.editorSection,
    this.compact = true,
    this.confirmRemove = true,
    this.addLabel = 'Add tag',
  });

  final List<String> tags;
  final Future<void> Function(String tag) onAdd;
  final Future<void> Function(String tag) onRemove;
  final Future<List<String>> Function({String query}) suggestTags;

  /// Catalog∪context for unique OKLCH slot assignment. When null, uses
  /// [ShellViewHub.availableTags] when a hub is in scope (companion cache).
  final Iterable<String>? catalogTags;

  final ShellSection? editorSection;
  final bool compact;

  /// When false, chip × removes immediately (companion list filters).
  final bool confirmRemove;

  /// Tooltip / picker title for the add control.
  final String addLabel;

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

  /// Catalog ∪ editor tags (+ extras) for unique color assignment.
  List<String> _colorContextTags([Iterable<String> extra = const []]) {
    final catalog = widget.catalogTags ??
        ShellViewHubScope.maybeOf(context)?.availableTags ??
        const <String>[];
    final out = <String>[];
    for (final t in [...catalog, ..._tags, ...extra]) {
      final n = normalizeTag(t);
      if (n.isNotEmpty && n != _untaggedSentinel) out.add(n);
    }
    return out;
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
          colorContextTags: _colorContextTags(),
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
    final colorCtx = _colorContextTags();
    final slots = assignTagChipSlots(colorCtx);

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final tag in tags)
          _TagChip(
            tag: tag,
            compact: widget.compact,
            swatch: _swatchCss(
              _tagChipPalette[
                  slots[tag] ?? tagChipHash(tag) % _tagChipPalette.length],
            ),
            confirming: _confirming == tag,
            enabled: !_saving,
            onDelete: () {
              if (!widget.confirmRemove || _confirming == tag) {
                unawaited(_remove(tag));
              } else {
                _armConfirm(tag);
              }
            },
          ),
        // Same padding / stadium shape as [_TagChip] so height matches.
        Tooltip(
          message: widget.addLabel,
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

/// Compact matches Intent filter chips (`_FilterTagChip`).
double _tagFontSize(bool compact) => compact ? 11.0 : 13.0;

EdgeInsets _tagChipPadding(bool compact) => compact
    ? const EdgeInsets.symmetric(horizontal: 8, vertical: 3)
    : const EdgeInsets.symmetric(horizontal: 10, vertical: 5);

/// Label chip; cover-style × disc overlays the trailing end on hover / tap.
class _TagChip extends StatefulWidget {
  const _TagChip({
    required this.tag,
    required this.compact,
    required this.swatch,
    required this.confirming,
    required this.enabled,
    required this.onDelete,
  });

  final String tag;
  final bool compact;
  final TagChipSwatch swatch;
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
            color: widget.swatch.fill,
            shape: StadiumBorder(side: BorderSide(color: widget.swatch.border)),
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
    required this.colorContextTags,
  });

  final Set<String> owned;
  final Future<List<String>> Function({String query}) suggestTags;
  final List<String> colorContextTags;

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
    final rows = matches.map((tag) => (tag: tag, create: false)).toList();
    if (needle.isNotEmpty && !owned.contains(needle)) {
      if (!rows.any((r) => r.tag == needle)) {
        rows.add((tag: needle, create: !catalogSet.contains(needle)));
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
              Builder(
                builder: (ctx) {
                  final suggestCtx = [
                    ...widget.colorContextTags,
                    ..._catalog,
                    for (final row in rows)
                      if (!row.create) row.tag,
                  ];
                  final slots = assignTagChipSlots(suggestCtx);
                  return ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: rows.length,
                      itemBuilder: (ctx, i) {
                        final row = rows[i];
                        final swatch = row.create
                            ? _swatchCss(_tagChipCreateSwatch)
                            : _swatchCss(
                                _tagChipPalette[slots[normalizeTag(row.tag)] ??
                                    tagChipHash(normalizeTag(row.tag)) %
                                        _tagChipPalette.length],
                              );
                        return ListTile(
                          dense: true,
                          selected: i == _highlight,
                          title: Align(
                            alignment: Alignment.centerLeft,
                            child: Material(
                              color: swatch.fill,
                              shape: StadiumBorder(
                                side: BorderSide(color: swatch.border),
                              ),
                              child: Padding(
                                // Same non-compact size as player AnnotateKit.
                                padding: _tagChipPadding(false),
                                child: Text(
                                  row.tag,
                                  style: TextStyle(
                                    fontSize: _tagFontSize(false),
                                    height: 1.0,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          trailing: row.create ? const Text('create') : null,
                          onTap: () => _select(row.tag),
                          onFocusChange: (focused) {
                            if (focused) setState(() => _highlight = i);
                          },
                        );
                      },
                    ),
                  );
                },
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
