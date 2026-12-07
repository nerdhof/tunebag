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
import 'playback/media_session_port.dart';
import 'playback/production_media_session_port.dart';
import 'playback/shell_playback_controller.dart';
import 'playback/tunebag_audio_handler.dart';
import 'peers/peers_page.dart';
import 'player/player_bar.dart';
import 'playlog/playlog_controller.dart';
import 'playlog/playlog_screen.dart';
import 'shell_lifecycle.dart';
import 'view_hub/shell_view_hub.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isLinux || Platform.isWindows) {
    final handler = await initTunebagAudioService();
    LinuxWindowsAudioServiceMediaSessionPort.registerHandler(handler);
  }
  final core = const DeviceCoreChannelClient();
  late final ShellPlaybackController playback;
  final lifecycle = ShellLifecycleController(
    stopHost: () async {
      await playback.onAppQuit();
      await core.stop();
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
  await core.start(deviceName: deviceName, dataDir: dataDir);
  // Ticket 04 owns hub bootstrap; 06 only needs a hub for Peers/Cache/Activity.
  final hub = ShellViewHub(core: core);
  await hub.attach();
  final media = await productionMediaSessionPort();
  playback = ShellPlaybackController(
    core: core,
    decode: _productionDecodePort(),
    media: media,
  );
  await playback.bindMediaHandlers();
  final playlog = PlaylogController(core: core, playback: playback);
  runApp(
    TunebagShellApp(
      lifecycle: lifecycle,
      core: core,
      hub: hub,
      playback: playback,
      playlog: playlog,
    ),
  );
}

DecodePort _productionDecodePort() => JustAudioDecodePort();

class TunebagShellApp extends StatefulWidget {
  const TunebagShellApp({
    super.key,
    required this.lifecycle,
    required this.core,
    required this.hub,
    required this.playback,
    required this.playlog,
  });

  final ShellLifecycleController lifecycle;
  final DeviceCoreClient core;
  final ShellViewHub hub;
  final ShellPlaybackController playback;
  final PlaylogController playlog;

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
    return MaterialApp(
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
                  PlaylogScreen(controller: widget.playlog),
                  IntentsPage(core: widget.core, playback: widget.playback),
                  CatalogPage(core: widget.core),
                  CachePage(core: widget.core, hub: widget.hub),
                  PeersPage(core: widget.core, hub: widget.hub),
                  ActivityPage(hub: widget.hub),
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
    );
  }
}