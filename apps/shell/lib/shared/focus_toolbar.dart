import 'package:flutter/material.dart';

/// Height for filter/action controls inside [FocusToolbar].
///
/// Matches compact [InputChip] height (Intent artist filter chips) so name
/// fields, source/status toggles, and symbol actions share one row rhythm.
const double kFocusToolbarControlHeight = 30.0;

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

  /// Compact [TextButton] style locked to [kFocusToolbarControlHeight].
  ///
  /// Uses horizontal-only density so height stays exactly
  /// [kFocusToolbarControlHeight] (full [VisualDensity.compact] shrinks it).
  static ButtonStyle get actionStyle => TextButton.styleFrom(
        fixedSize: const Size.fromHeight(kFocusToolbarControlHeight),
        minimumSize: const Size(0, kFocusToolbarControlHeight),
        maximumSize: const Size(double.infinity, kFocusToolbarControlHeight),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: const VisualDensity(horizontal: -2, vertical: 0),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      );

  /// Compact tonal style locked to [kFocusToolbarControlHeight] (Peers Sync).
  static ButtonStyle get tonalActionStyle => FilledButton.styleFrom(
        fixedSize: const Size.fromHeight(kFocusToolbarControlHeight),
        minimumSize: const Size(0, kFocusToolbarControlHeight),
        maximumSize: const Size(double.infinity, kFocusToolbarControlHeight),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: const VisualDensity(horizontal: -2, vertical: 0),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      );

  /// Square symbol action locked to [kFocusToolbarControlHeight] (✚ / ⬇ / ↻).
  static ButtonStyle get iconActionStyle => TextButton.styleFrom(
        fixedSize: const Size(
          kFocusToolbarControlHeight,
          kFocusToolbarControlHeight,
        ),
        minimumSize: const Size(
          kFocusToolbarControlHeight,
          kFocusToolbarControlHeight,
        ),
        maximumSize: const Size(
          kFocusToolbarControlHeight,
          kFocusToolbarControlHeight,
        ),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: const VisualDensity(horizontal: -2, vertical: 0),
        padding: EdgeInsets.zero,
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Match PlayerBar / nav chrome (surfaceContainerHigh), not bare surface.
    return Material(
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        child: SizedBox(
          height: kFocusToolbarControlHeight,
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
