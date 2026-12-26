import 'dart:async';

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../view_hub/shell_view_hub.dart';
import 'shell_density.dart';
import 'tag_editor.dart';

/// Rate / Tag / Reject (confirm-click 🗑 → 💥) / Un-reject controls for list rows.
///
/// Un-reject is optional: a surface that has no Un-reject verb (Player is
/// Reject-only per the UI-ACTIONS matrix) leaves [onUnreject] `null` and the
/// button is not shown.
class AnnotateKit extends StatefulWidget {
  const AnnotateKit({
    super.key,
    required this.mix,
    required this.onRate,
    required this.onTag,
    required this.onReject,
    this.onUntag,
    this.suggestTags,
    this.onUnreject,
    this.compact = true,
    this.editorSection,
  });

  final Map<String, dynamic> mix;
  final Future<void> Function(int stars) onRate;
  final Future<void> Function(String tag) onTag;
  final Future<void> Function(String tag)? onUntag;
  /// Catalog tag suggestions for the picker. Defaults to empty when omitted
  /// (tests that never open the picker).
  final Future<List<String>> Function({String query})? suggestTags;
  final Future<void> Function() onReject;
  final Future<void> Function()? onUnreject;
  final bool compact;

  /// Section whose surface hosts this kit. While the Tag picker is open the
  /// hub keeps that section's soft applies `pendingOnly` (stories 14 / 16).
  final ShellSection? editorSection;

  @override
  State<AnnotateKit> createState() => _AnnotateKitState();
}

class _AnnotateKitState extends State<AnnotateKit> {
  bool _rejectArmed = false;
  Timer? _rejectConfirmTimer;

  /// Matches companion `bindConfirmClick` and TagEditor confirm-remove.
  static const _confirmTimeout = Duration(seconds: 4);

  List<String> _tagsFromMix() {
    final raw = widget.mix['tags'];
    if (raw is! List) return const [];
    return raw.map((e) => e.toString()).toList();
  }

  Future<List<String>> _defaultSuggest({String query = ''}) async =>
      const <String>[];

  @override
  void dispose() {
    _rejectConfirmTimer?.cancel();
    super.dispose();
  }

  void _clearRejectConfirm() {
    _rejectConfirmTimer?.cancel();
    _rejectConfirmTimer = null;
    _rejectArmed = false;
  }

  void _armRejectConfirm() {
    _rejectConfirmTimer?.cancel();
    setState(() => _rejectArmed = true);
    _rejectConfirmTimer = Timer(_confirmTimeout, () {
      if (mounted) setState(_clearRejectConfirm);
    });
  }

  @override
  Widget build(BuildContext context) {
    final rejected = widget.mix['rejected'] == true;
    final stars = widget.mix['stars'] as int?;
    // Compact: denser than Material defaults so list rows stay cover-scale.
    // Non-compact (player): 22×32 — same height as narrow toolbar, packed
    // horizontally like star-floor. Narrow + compact: same 32 height.
    final wide = shellIsWide(context);
    final roomy = !widget.compact || !wide;
    final iconSize = widget.compact ? (wide ? 14.0 : 18.0) : 18.0;
    final hitW = widget.compact && wide ? 20.0 : 22.0;
    final hitH = roomy ? kFocusToolbarControlHeightNarrow : 20.0;
    // Compact density shrinks min constraints; skip it when aiming for 32dp.
    final density =
        roomy ? VisualDensity.standard : VisualDensity.compact;
    final scheme = Theme.of(context).colorScheme;

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (!rejected)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ...List.generate(5, (i) {
                final value = i + 1;
                return IconButton(
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints(minWidth: hitW, minHeight: hitH),
                  visualDensity: density,
                  style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  iconSize: iconSize,
                  tooltip: 'Rate $value',
                  onPressed: () => widget.onRate(value),
                  icon: Icon(
                    value <= (stars ?? 0) ? Icons.star : Icons.star_border,
                    color: value <= (stars ?? 0)
                        ? ShellAccents.of(context).warning
                        : null,
                  ),
                );
              }),
              SizedBox(width: widget.compact ? 2 : 6),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: BoxConstraints(minWidth: hitW, minHeight: hitH),
                visualDensity: density,
                iconSize: iconSize,
                style: IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ).copyWith(
                  foregroundColor: WidgetStateProperty.resolveWith((states) {
                    // Idle trash: normal; red only on hover/press. Armed 💥
                    // keeps its own glyph color.
                    if (_rejectArmed) return null;
                    if (states.contains(WidgetState.hovered) ||
                        states.contains(WidgetState.pressed)) {
                      return Colors.red;
                    }
                    return scheme.onSurface;
                  }),
                  overlayColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.hovered) ||
                        states.contains(WidgetState.pressed)) {
                      return Colors.red.withValues(alpha: 0.12);
                    }
                    return null;
                  }),
                ),
                tooltip: _rejectArmed ? 'Confirm Reject' : 'Reject',
                onPressed: () async {
                  if (!_rejectArmed) {
                    _armRejectConfirm();
                    return;
                  }
                  if (mounted) setState(_clearRejectConfirm);
                  await widget.onReject();
                },
                icon: _rejectArmed
                    ? Text(
                        '💥',
                        style: TextStyle(fontSize: iconSize, height: 1),
                      )
                    : const Icon(Icons.delete_outline),
              ),
              SizedBox(
                height: roomy ? 22 : 14,
                child: VerticalDivider(
                  width: widget.compact && wide ? 6 : 8,
                  thickness: 1,
                  color: scheme.onSurface.withValues(alpha: 0.24),
                ),
              ),
            ],
          ),
        if (!rejected)
          TagEditor(
            tags: _tagsFromMix(),
            compact: widget.compact,
            editorSection: widget.editorSection,
            onAdd: widget.onTag,
            onRemove: widget.onUntag ?? (_) async {},
            suggestTags: widget.suggestTags ?? _defaultSuggest,
          ),
        if (rejected && widget.onUnreject != null)
          TextButton(
            onPressed: widget.onUnreject,
            child: const Text('Un-reject'),
          ),
      ],
    );
  }
}
