import 'package:flutter/material.dart';

import 'device_core/device_core_client.dart';
import 'playback/shell_playback_controller.dart';
import 'player/player_bar.dart';
import 'view_hub/shell_view_hub.dart';

/// Width at which shell chrome switches from bottom nav + bottom player to
/// top player + side [NavigationRail].
const double kShellWideBreakpoint = 840;

const List<NavigationDestination> kShellNavDestinations = [
  NavigationDestination(
    icon: Icon(Icons.queue_music),
    label: 'Playlog',
  ),
  NavigationDestination(
    icon: Icon(Icons.flag_outlined),
    label: 'Intents',
  ),
  NavigationDestination(
    icon: Icon(Icons.library_music_outlined),
    label: 'Catalog',
  ),
  NavigationDestination(
    icon: Icon(Icons.folder),
    label: 'Cache',
  ),
  NavigationDestination(
    icon: Icon(Icons.devices),
    label: 'Peers',
  ),
  NavigationDestination(
    icon: Icon(Icons.history),
    label: 'Activity',
  ),
];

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
    // Match mobile NavigationBar (surfaceContainer) on the desktop rail.
    final navBackground = Theme.of(context).colorScheme.surfaceContainer;

    if (wide) {
      return Scaffold(
        body: Column(
          children: [
            player,
            Expanded(
              child: Row(
                children: [
                  NavigationRail(
                    backgroundColor: navBackground,
                    selectedIndex: selectedIndex,
                    onDestinationSelected: onDestinationSelected,
                    labelType: NavigationRailLabelType.all,
                    destinations: [
                      for (final d in kShellNavDestinations)
                        NavigationRailDestination(
                          icon: d.icon,
                          selectedIcon: d.selectedIcon ?? d.icon,
                          label: Text(d.label),
                        ),
                    ],
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: body),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: body,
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
            destinations: kShellNavDestinations,
          ),
        ],
      ),
    );
  }
}
