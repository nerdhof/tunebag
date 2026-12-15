import 'package:flutter/material.dart';

import '../view_hub/shell_view_hub.dart';
import 'tag_editor.dart';

/// Rate / Tag / Reject (confirm-click) / Un-reject controls for list rows.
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

  List<String> _tagsFromMix() {
    final raw = widget.mix['tags'];
    if (raw is! List) return const [];
    return raw.map((e) => e.toString()).toList();
  }

  Future<List<String>> _defaultSuggest({String query = ''}) async =>
      const <String>[];

  @override
  Widget build(BuildContext context) {
    final rejected = widget.mix['rejected'] == true;
    final stars = widget.mix['stars'] as int?;

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (!rejected)
          ...List.generate(5, (i) {
            final value = i + 1;
            return IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: widget.compact ? 18 : 24,
              tooltip: 'Rate $value',
              onPressed: () => widget.onRate(value),
              icon: Icon(
                value <= (stars ?? 0) ? Icons.star : Icons.star_border,
                color: value <= (stars ?? 0) ? Colors.amber : null,
              ),
            );
          }),
        if (!rejected)
          TagEditor(
            tags: _tagsFromMix(),
            compact: widget.compact,
            editorSection: widget.editorSection,
            onAdd: widget.onTag,
            onRemove: widget.onUntag ?? (_) async {},
            suggestTags: widget.suggestTags ?? _defaultSuggest,
          ),
        if (!rejected)
          TextButton(
            onPressed: () async {
              if (!_rejectArmed) {
                setState(() => _rejectArmed = true);
                return;
              }
              await widget.onReject();
              if (mounted) setState(() => _rejectArmed = false);
            },
            child: Text(_rejectArmed ? 'Confirm Reject' : 'Reject'),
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
