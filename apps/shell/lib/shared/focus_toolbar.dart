import 'package:flutter/material.dart';

import 'shell_density.dart';

export 'shell_density.dart'
    show
        kCoverTransportDisc,
        kCoverTransportDiscColor,
        kCoverTransportIcon,
        kCoverTransportIconColor,
        kFocusToolbarControlHeight,
        kFocusToolbarControlHeightNarrow,
        shellIsWide,
        shellToolbarControlHeight;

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

  /// Compact [TextButton] style locked to [shellToolbarControlHeight].
  ///
  /// Uses horizontal-only density so height stays exact (full
  /// [VisualDensity.compact] shrinks it).
  static ButtonStyle actionStyleOf(BuildContext context) {
    final h = shellToolbarControlHeight(context);
    return TextButton.styleFrom(
      fixedSize: Size.fromHeight(h),
      minimumSize: Size(0, h),
      maximumSize: Size(double.infinity, h),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: const VisualDensity(horizontal: -2, vertical: 0),
      padding: const EdgeInsets.symmetric(horizontal: 12),
    );
  }

  /// Compact tonal style locked to toolbar height (Peers Sync).
  static ButtonStyle tonalActionStyleOf(BuildContext context) {
    final h = shellToolbarControlHeight(context);
    return FilledButton.styleFrom(
      fixedSize: Size.fromHeight(h),
      minimumSize: Size(0, h),
      maximumSize: Size(double.infinity, h),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: const VisualDensity(horizontal: -2, vertical: 0),
      padding: const EdgeInsets.symmetric(horizontal: 12),
    );
  }

  /// Square symbol action locked to toolbar height (✚ / ⬇ / ↻).
  static ButtonStyle iconActionStyleOf(BuildContext context) {
    final h = shellToolbarControlHeight(context);
    return TextButton.styleFrom(
      fixedSize: Size(h, h),
      minimumSize: Size(h, h),
      maximumSize: Size(h, h),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: const VisualDensity(horizontal: -2, vertical: 0),
      padding: EdgeInsets.zero,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final h = shellToolbarControlHeight(context);
    // Match PlayerBar / nav chrome (surfaceContainerHigh), not bare surface.
    return Material(
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        child: SizedBox(
          height: h,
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
      ),
    );
  }
}
