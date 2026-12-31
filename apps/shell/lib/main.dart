import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity/activity_page.dart';
import 'app_theme.dart';
import 'cache/cache_page.dart';
import 'cache/tunebag_online_coordinator.dart';
import 'cache/tunebag_online_port.dart';
import 'catalog/catalog_page.dart';
import 'discover/discover_page.dart';
import 'device_bag_layout.dart';
import 'device_core/device_core_channel.dart';
import 'device_core/device_core_client.dart';
import 'device_name.dart';
import 'intents/intents_page.dart';
import 'playback/just_audio_decode_port.dart';
import 'playback/production_media_session_port.dart';
import 'playback/shell_playback_controller.dart';
import 'peers/peers_page.dart';
import 'playlog/playlog_screen.dart';
import 'shell_lifecycle.dart';
import 'shell_scaffold.dart';
import 'view_hub/hub_error_listener.dart';
import 'view_hub/shell_core_session.dart';
import 'view_hub/shell_view_hub.dart';
import 'view_hub/shell_view_hub_scope.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final core = const DeviceCoreChannelClient();
  // App-level ShellViewHub: built once here, attached by the core session
  // after every core.start (re-attached on restart), exposed to surfaces via
  // ShellViewHubScope. Surfaces never construct or attach it. Tag drafts
  // register editor focus on the hub itself (`beginEditing`), so soft applies
  // stay pendingOnly while one is open.
  final hub = ShellViewHub(core: core);
  final session = ShellCoreSession(core: core, hub: hub);
  final onlinePort = platformTunebagOnlinePort();
  final onlineFgs = onlinePort == null
      ? null
      : TunebagOnlineCoordinator(hub: hub, core: core, port: onlinePort);
  late final ShellPlaybackController playback;
  final lifecycle = ShellLifecycleController(
    stopHost: () async {
      await playback.onAppQuit();
      await onlineFgs?.dispose();
      await session.stop();
      await hub.dispose();
    },
    hideWindow: () {},
  );
  if (!Platform.isAndroid) {
    const lifecycleChannel = MethodChannel('dev.tunebag/shell_lifecycle');
    lifecycleChannel.setMethodCallHandler((call) async {
      if (call.method == 'onAppQuit') {
        await lifecycle.onAppQuit();
      }
    });
  }
  final bagParent = await resolveTunebagBagParent();
  final deviceName = await resolveDeviceName(bagParentForRename: bagParent);
  final dataDir = await resolveDeviceBagDirectory(deviceName);
  // Startup order lives in Shell interactive-ready, not here.
  await session.startInteractive(
    deviceName: deviceName,
    dataDir: dataDir,
    createMediaPort: productionMediaSessionPort,
    decode: JustAudioDecodePort(),
    onlineFgs: onlineFgs,
    mount: (controller) {
      playback = controller;
      runApp(
        TunebagShellApp(
          lifecycle: lifecycle,
          core: core,
          hub: hub,
          playback: controller,
          onlineFgs: onlineFgs,
          coreSession: session,
          deviceName: deviceName,
        ),
      );
      return WidgetsBinding.instance.endOfFrame;
    },
  );
}

class TunebagShellApp extends StatefulWidget {
  const TunebagShellApp({
    super.key,
    required this.lifecycle,
    required this.core,
    required this.hub,
    required this.playback,
    this.onlineFgs,
    this.coreSession,
    this.deviceName,
  });

  final ShellLifecycleController lifecycle;
  final DeviceCoreClient core;
  final ShellViewHub hub;
  final ShellPlaybackController playback;
  final TunebagOnlineCoordinator? onlineFgs;
  final ShellCoreSession? coreSession;
  final String? deviceName;

  @override
  State<TunebagShellApp> createState() => _TunebagShellAppState();
}

class _TunebagShellAppState extends State<TunebagShellApp> {
  int _tab = 0;
  /// Lazy tab bodies — IndexedStack mounted every surface on first frame and
  /// flooded Device-core with snapshot invokes (blocked paint / host queue).
  final Map<int, Widget> _tabBodies = {};

  // Do **not** map AppLifecycleState.detached → onAppQuit on Android/iOS.
  // AudioService keeps the Flutter engine alive after the Activity detaches;
  // stopping Device core there leaves Peers/Cache invokes as
  // `device core bridge not started` until the process is killed. Desktop quit
  // uses the `dev.tunebag/shell_lifecycle` MethodChannel. Process death tears
  // the core down with the VM.

  Widget _bodyForTab(int index) {
    return _tabBodies.putIfAbsent(index, () {
      switch (index) {
        case 0:
          return PlaylogScreen(
            core: widget.core,
            playback: widget.playback,
          );
        case 1:
          return IntentsPage(
            core: widget.core,
            playback: widget.playback,
          );
        case 2:
          return CatalogPage(
            core: widget.core,
            playback: widget.playback,
          );
        case 3:
          return DiscoverPage(core: widget.core);
        case 4:
          return CachePage(core: widget.core);
        case 5:
          return PeersPage(
            core: widget.core,
            coreSession: widget.coreSession,
            deviceName: widget.deviceName,
          );
        case 6:
          return ActivityPage(core: widget.core);
        default:
          return const SizedBox.shrink();
      }
    });
  }

  void _onDestinationSelected(int index) {
    // Catalog/Cache soft pulls are multi-second on a full bag; gate
    // them until the user opens those tabs.
    final label = (index >= 0 && index < kShellNavItems.length)
        ? kShellNavItems[index].label
        : null;
    if (label == 'Catalog' || label == 'Cache') {
      widget.hub.allowHeavySoftRefresh();
    }
    setState(() => _tab = index);
  }

  @override
  Widget build(BuildContext context) {
    return TunebagOnlineScope(
      coordinator: widget.onlineFgs,
      child: ShellViewHubScope(
        hub: widget.hub,
        child: MaterialApp(
          title: 'Tunebag',
          theme: tunebagLightTheme,
          darkTheme: tunebagDarkTheme,
          themeMode: ThemeMode.system,
          home: HubErrorListener(
            hub: widget.hub,
            child: ShellScaffold(
              selectedIndex: _tab,
              onDestinationSelected: _onDestinationSelected,
              body: _bodyForTab(_tab),
              core: widget.core,
              playback: widget.playback,
              hub: widget.hub,
            ),
          ),
        ),
      ),
    );
  }
}
