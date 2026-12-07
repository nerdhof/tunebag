import 'package:flutter/material.dart';

/// Rate / Tag / Reject (confirm-click) / Un-reject controls for list rows.
class AnnotateKit extends StatefulWidget {
  const AnnotateKit({
    super.key,
    required this.mix,
    required this.onRate,
    required this.onTag,
    required this.onReject,
    required this.onUnreject,
    this.compact = true,
    this.allowUnreject = true,
  });

  final Map<String, dynamic> mix;
  final Future<void> Function(int stars) onRate;
  final Future<void> Function(String tag) onTag;
  final Future<void> Function() onReject;
  final Future<void> Function() onUnreject;
  final bool compact;

  /// Player is Reject-only (UI-ACTIONS matrix); recovery is Catalog / Playlog.
  final bool allowUnreject;

  @override
  State<AnnotateKit> createState() => _AnnotateKitState();
}

class _AnnotateKitState extends State<AnnotateKit> {
  bool _rejectArmed = false;

  @override
  Widget build(BuildContext context) {
    final rejected = widget.mix['rejected'] == true;
    final stars = widget.mix['stars'] as int?;

    return Wrap(
      spacing: 4,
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
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Tag',
            onPressed: () async {
              final tag = await _promptTag(context);
              if (tag != null && tag.isNotEmpty) {
                await widget.onTag(tag);
              }
            },
            icon: const Icon(Icons.label_outline),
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
        if (rejected && widget.allowUnreject)
          TextButton(
            onPressed: widget.onUnreject,
            child: const Text('Un-reject'),
          ),
      ],
    );
  }

  Future<String?> _promptTag(BuildContext context) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tag'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Tag name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }
}