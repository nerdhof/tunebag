import 'package:flutter/material.dart';

/// Sticky Filters | Actions strip above (or below) a focus-tab list.
///
/// Mirrors companion `.focus-toolbar-filters` (left, expands) and
/// `.focus-toolbar-actions` (right). Omit [actions] when the tab has none.
class FocusToolbar extends StatelessWidget {
  const FocusToolbar({
    super.key,
    required this.filters,
    this.actions,
  });

  final Widget filters;
  final Widget? actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Match PlayerBar / nav chrome (surfaceContainerHigh), not bare surface.
    return Material(
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: filters),
            if (actions != null) ...[
              const SizedBox(width: 8),
              actions!,
            ],
          ],
        ),
      ),
    );
  }
}
