import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity/activity_page.dart';
import 'app_theme.dart';
import 'cache/cache_page.dart';
import 'cache/tunebag_online_coordinator.dart';
import 'cache/tunebag_online_port.dart';
import 'catalog/catalog_page.dart';
import 'device_bag_layout.dart';
import 'device_core/device_core_channel.dart';
import 'device_core/device_core_client.dart';
import 'device_library_prefs.dart';
import 'device_name.dart';
import 'intents/intents_page.dart';
import 'playback/just_audio_decode_port.dart';
import 'playback/linux_windows_audio_service_media_session_port.dart';
import 'playback/production_media_session_port.dart';
import 'playback/shell_playback_controller.dart';
import 'playback/tunebag_audio_handler.dart';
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
  if (Platform.isLinux || Platform.isWindows) {
    final handler = await initTunebagAudioService();
    LinuxWindowsAudioServiceMediaSessionPort.registerHandler(handler);
  }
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
  // Core only — hub.attach (EventChannel) + fill wait until after first frame
  // so notice subscribe / GIL work cannot block runApp.
  await session.startCore(deviceName: deviceName, dataDir: dataDir);
  // Music dir + cookies prefs before first fill (default music root if unset).
  await applyDeviceLibraryPrefs(core);
  // mixesSnapshot on this bag is ~30s+; keep soft mixes/cache off until those
  // tabs open so Playlog/Player/Intents MethodChannels are not starved.
  hub.deferHeavySoftRefresh();
  // Warm Tag picker catalog before Catalog's hard mixesSnapshot can starve
  // tagsSuggest on the host queue (projected available_tags; cheap RPC).
  unawaited(hub.prefetchAvailableTags());
  // Seed hub *before* first frame so surfaces paint from confirmed snapshots
  // instead of racing an empty hub + post-frame pulls on the host queue.
  final intents = await core.intents();
  if (intents.isNotEmpty) {
    hub.playbackIntentId ??= intents.first.id;
  }
  await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
  await hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
  if (hub.playbackIntentId != null) {
    await hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
  }
  // Rust playlog prefers mesh Focus over the pull hint; align hub scope so
  // Playlog remount / Player pulls do not stay on intents.first.
  final focused =
      hub.view(ShellSection.playlog).snapshot?['focused_intent_id'];
  if (focused is String) {
    hub.playbackIntentId = focused;
  }
  final media = await productionMediaSessionPort();
  playback = ShellPlaybackController(
    core: core,
    decode: JustAudioDecodePort(
      onRemuxBusy: (busy) {
        playback.remuxBusy.value = busy;
      },
    ),
    media: media,
  );
  await playback.bindMediaHandlers();
  onlineFgs?.attach();
  runApp(
    TunebagShellApp(
      lifecycle: lifecycle,
      core: core,
      hub: hub,
      playback: playback,
      onlineFgs: onlineFgs,
      coreSession: session,
      deviceName: deviceName,
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    // EventChannel subscribe after paint; leave heavy soft deferred until
    // Catalog/Cache tabs call allowHeavySoftRefresh (see TunebagShellApp).
    // Kick Cache fill after first frame (bridge_start uses kick_fill=False).
    await session.attachHub();
    unawaited(core.requestFill());
  });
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
          return CachePage(core: widget.core);
        case 4:
          return PeersPage(
            core: widget.core,
            coreSession: widget.coreSession,
            deviceName: widget.deviceName,
          );
        case 5:
          return ActivityPage(core: widget.core);
        default:
          return const SizedBox.shrink();
      }
    });
  }

  void _onDestinationSelected(int index) {
    // Catalog/Cache soft pulls are multi-second on a full bag; gate
    // them until the user opens those tabs.
    if (index == 2 || index == 3) {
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
          builder: (context, child) {
            return Stack(
              fit: StackFit.expand,
              children: [
                if (child != null) child,
                ValueListenableBuilder<bool>(
                  valueListenable: widget.playback.remuxBusy,
                  builder: (context, busy, _) {
                    if (!busy) {
                      return const SizedBox.shrink();
                    }
                    return const AbsorbPointer(
                      child: Material(
                        color: Color(0x88000000),
                        child: Center(
                          child: Card(
                            key: Key('seekable-remux-overlay'),
                            child: Padding(
                              padding: EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CircularProgressIndicator(),
                                  SizedBox(height: 16),
                                  Text('Preparing audio…'),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            );
          },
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
