import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity/activity_page.dart';
import 'cache/cache_page.dart';
import 'catalog/catalog_page.dart';
import 'device_bag_layout.dart';
import 'device_core/device_core_channel.dart';
import 'device_core/device_core_client.dart';
import 'device_name.dart';
import 'intents/intents_page.dart';
import 'playback/decode_port.dart';
import 'playback/just_audio_decode_port.dart';
import 'playback/linux_windows_audio_service_media_session_port.dart';
import 'playback/production_media_session_port.dart';
import 'playback/shell_playback_controller.dart';
import 'playback/tunebag_audio_handler.dart';
import 'peers/peers_page.dart';
import 'player/player_bar.dart';
import 'playlog/playlog_screen.dart';
import 'shell_lifecycle.dart';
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
  late final ShellPlaybackController playback;
  final lifecycle = ShellLifecycleController(
    stopHost: () async {
      await playback.onAppQuit();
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
  final deviceName = await resolveDeviceName();
  final dataDir = await resolveDeviceBagDirectory(deviceName);
  await session.start(deviceName: deviceName, dataDir: dataDir);
  final media = await productionMediaSessionPort();
  playback = ShellPlaybackController(
    core: core,
    decode: _productionDecodePort(),
    media: media,
  );
  await playback.bindMediaHandlers();
  runApp(
    TunebagShellApp(
      lifecycle: lifecycle,
      core: core,
      hub: hub,
      playback: playback,
    ),
  );
  // bridge_start leaves Cache fill idle so first paint is not stuck behind
  // intent-folder / origin work; kick once the first frame has been scheduled.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(core.requestFill());
  });
}

DecodePort _productionDecodePort() => JustAudioDecodePort();

class TunebagShellApp extends StatefulWidget {
  const TunebagShellApp({
    super.key,
    required this.lifecycle,
    required this.core,
    required this.hub,
    required this.playback,
  });

  final ShellLifecycleController lifecycle;
  final DeviceCoreClient core;
  final ShellViewHub hub;
  final ShellPlaybackController playback;

  @override
  State<TunebagShellApp> createState() => _TunebagShellAppState();
}

class _TunebagShellAppState extends State<TunebagShellApp>
    with WidgetsBindingObserver {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid || Platform.isIOS) {
      WidgetsBinding.instance.addObserver(this);
    }
  }

  @override
  void dispose() {
    if (Platform.isAndroid || Platform.isIOS) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      widget.lifecycle.onAppQuit();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ShellViewHubScope(
      hub: widget.hub,
      child: MaterialApp(
        title: 'Tunebag',
        home: Scaffold(
          appBar: AppBar(
            title: FutureBuilder<String>(
              future: widget.core.deviceId(),
              builder: (context, snapshot) {
                final id = snapshot.data;
                if (id == null || id.isEmpty) {
                  return const Text('Tunebag Shell');
                }
                return Text('Tunebag · ${id.substring(0, 8)}');
              },
            ),
          ),
          body: Column(
            children: [
              PlayerBar(core: widget.core, playback: widget.playback),
              Expanded(
                child: IndexedStack(
                  index: _tab,
                  children: [
                    PlaylogScreen(core: widget.core, playback: widget.playback),
                    IntentsPage(core: widget.core, playback: widget.playback),
                    CatalogPage(core: widget.core),
                    CachePage(core: widget.core),
                    PeersPage(core: widget.core),
                    const ActivityPage(),
                  ],
                ),
              ),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (index) => setState(() => _tab = index),
            destinations: const [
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
            ],
          ),
        ),
      ),
    );
  }
}
