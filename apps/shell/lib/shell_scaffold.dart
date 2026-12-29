import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'device_core/device_core_client.dart';
import 'playback/shell_playback_controller.dart';
import 'player/player_bar.dart';
import 'view_hub/shell_view_hub.dart';

/// Width at which shell chrome switches from bottom nav + bottom player to
/// top player + side [NavigationRail].
const double kShellWideBreakpoint = 840;

/// Nav destinations with cyberpunk section accents.
///
/// Playlog is pink; Intents is blue; Cache is cyan; Peers (remote) is violet.
const List<({IconData icon, String label, ShellAccentRole? accent})>
    kShellNavItems = [
  (icon: Icons.queue_music, label: 'Playlog', accent: ShellAccentRole.playlog),
  (icon: Icons.flag_outlined, label: 'Intents', accent: ShellAccentRole.intents),
  (
    icon: Icons.library_music_outlined,
    label: 'Catalog',
    accent: ShellAccentRole.catalog,
  ),
  (
    icon: Icons.search,
    label: 'Discover',
    accent: ShellAccentRole.discover,
  ),
  (icon: Icons.folder, label: 'Cache', accent: ShellAccentRole.cache),
  (icon: Icons.devices, label: 'Peers', accent: ShellAccentRole.remote),
  (icon: Icons.history, label: 'Activity', accent: ShellAccentRole.activity),
];

/// Backward-compatible destinations (icons uncolored; prefer [kShellNavItems]).
final List<NavigationDestination> kShellNavDestinations = [
  for (final item in kShellNavItems)
    NavigationDestination(
      icon: Icon(item.icon),
      label: item.label,
    ),
];

Color _shellNavAccent(
  ShellAccentRole? role, {
  required bool selected,
  required ShellAccentPalette accents,
  required ColorScheme scheme,
}) {
  if (role == null) {
    return selected ? scheme.onSurface : scheme.onSurfaceVariant;
  }
  final accent = accents.resolve(role);
  return selected ? accent : accent.withValues(alpha: 0.55);
}

List<NavigationDestination> _shellNavBarDestinations({
  required ShellAccentPalette accents,
  required ColorScheme scheme,
}) {
  return [
    for (final item in kShellNavItems)
      NavigationDestination(
        icon: Icon(
          item.icon,
          color: _shellNavAccent(
            item.accent,
            selected: false,
            accents: accents,
            scheme: scheme,
          ),
        ),
        selectedIcon: Icon(
          item.icon,
          color: _shellNavAccent(
            item.accent,
            selected: true,
            accents: accents,
            scheme: scheme,
          ),
        ),
        label: item.label,
      ),
  ];
}

List<NavigationRailDestination> _shellNavRailDestinations({
  required ShellAccentPalette accents,
  required ColorScheme scheme,
}) {
  return [
    for (final item in kShellNavItems)
      NavigationRailDestination(
        icon: Icon(
          item.icon,
          color: _shellNavAccent(
            item.accent,
            selected: false,
            accents: accents,
            scheme: scheme,
          ),
        ),
        selectedIcon: Icon(
          item.icon,
          color: _shellNavAccent(
            item.accent,
            selected: true,
            accents: accents,
            scheme: scheme,
          ),
        ),
        label: Text(
          item.label,
          style: TextStyle(
            color: item.accent != null
                ? accents.resolve(item.accent!)
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
  ];
}

/// Adaptive shell chrome matching the Figma layout:
/// - narrow: tab body, [PlayerBar], icon [NavigationBar] under player
/// - wide: [PlayerBar] on top, [NavigationRail] + tab body
class ShellScaffold extends StatelessWidget {
  const ShellScaffold({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.body,
    required this.core,
    required this.playback,
    this.hub,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final Widget body;
  final DeviceCoreClient core;
  final ShellPlaybackController playback;
  final ShellViewHub? hub;

  @override
  Widget build(BuildContext context) {
    final wide =
        MediaQuery.sizeOf(context).width >= kShellWideBreakpoint;
    final player = PlayerBar(core: core, playback: playback, hub: hub);
    // Match PlayerBar (surfaceContainerHigh) on nav chrome.
    final scheme = Theme.of(context).colorScheme;
    final accents = ShellAccents.of(context);
    final navBackground = scheme.surfaceContainerHigh;
    final selectedRole = (selectedIndex >= 0 &&
            selectedIndex < kShellNavItems.length)
        ? kShellNavItems[selectedIndex].accent
        : null;
    final selectedAccent =
        selectedRole != null ? accents.resolve(selectedRole) : null;
    final indicator =
        (selectedAccent ?? scheme.primary).withValues(alpha: 0.18);

    if (wide) {
      return Scaffold(
        // Keep PlayerBar / rail clear of status / cutout / home-indicator.
        body: SafeArea(
          child: Column(
            children: [
              player,
              Expanded(
                child: Row(
                  children: [
                    // Seven destinations can exceed short windows; scroll the rail.
                    LayoutBuilder(
                      builder: (context, constraints) {
                        return SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: constraints.maxHeight,
                            ),
                            child: IntrinsicHeight(
                              child: NavigationRail(
                                backgroundColor: navBackground,
                                selectedIndex: selectedIndex,
                                onDestinationSelected: onDestinationSelected,
                                labelType: NavigationRailLabelType.all,
                                indicatorColor: indicator,
                                selectedLabelTextStyle: TextStyle(
                                  color: selectedAccent ?? scheme.onSurface,
                                  fontSize: 12,
                                ),
                                unselectedLabelTextStyle: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 12,
                                ),
                                destinations: _shellNavRailDestinations(
                                  accents: accents,
                                  scheme: scheme,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: body),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      // Top/sides only — Scaffold pads bottomNavigationBar for the home
      // indicator; padding the body bottom would double-count.
      body: SafeArea(bottom: false, child: body),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          player,
          NavigationBar(
            backgroundColor: navBackground,
            selectedIndex: selectedIndex,
            onDestinationSelected: onDestinationSelected,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
            height: 56,
            indicatorColor: indicator,
            destinations: _shellNavBarDestinations(
              accents: accents,
              scheme: scheme,
            ),
          ),
        ],
      ),
    );
  }
}
