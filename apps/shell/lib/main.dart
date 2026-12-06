import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'cache/cache_page.dart';
import 'device_core/device_core_channel.dart';
import 'device_core/device_core_client.dart';
import 'device_name.dart';
import 'playback/audio_service_media_session_port.dart';
import 'playback/just_audio_decode_port.dart';
import 'playback/media_session_port.dart';
import 'playback/production_media_session_port.dart';
import 'playback/shell_playback_controller.dart';
import 'playback/tunebag_audio_handler.dart';
import 'peers/peers_page.dart';
import 'playlog/playlog_controller.dart';
import 'playlog/playlog_screen.dart';
import 'shell_lifecycle.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isLinux || Platform.isWindows) {
    final handler = await initTunebagAudioService();
    AudioServiceMediaSessionPort.registerHandler(handler);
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
  const lifecycleChannel = MethodChannel('dev.tunebag/shell_lifecycle');
  lifecycleChannel.setMethodCallHandler((call) async {
    if (call.method == 'onAppQuit') {
      await lifecycle.onAppQuit();
    }
  });
  final deviceName = await resolveDeviceName();
  await core.start(deviceName: deviceName);
  playback = ShellPlaybackController(
    core: core,
    decode: _productionDecodePort(),
    media: _productionMediaSessionPort(),
  );
  await playback.bindMediaHandlers();
  final playlog = PlaylogController(core: core, playback: playback);
  runApp(
    TunebagShellApp(
      lifecycle: lifecycle,
      core: core,
      playlog: playlog,
    ),
  );
}

DecodePort _productionDecodePort() => JustAudioDecodePort();

MediaSessionPort _productionMediaSessionPort() => productionMediaSessionPort();

class TunebagShellApp extends StatefulWidget {
  const TunebagShellApp({
    super.key,
    required this.lifecycle,
    required this.core,
    required this.playlog,
  });

  final ShellLifecycleController lifecycle;
  final DeviceCoreClient core;
  final PlaylogController playlog;

  @override
  State<TunebagShellApp> createState() => _TunebagShellAppState();
}

class _TunebagShellAppState extends State<TunebagShellApp> {
  int _tab = 0;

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
        body: IndexedStack(
          index: _tab,
          children: [
            PlaylogScreen(controller: widget.playlog),
            PeersPage(core: widget.core),
            CachePage(core: widget.core),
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
              icon: Icon(Icons.devices),
              label: 'Peers',
            ),
            NavigationDestination(
              icon: Icon(Icons.folder),
              label: 'Cache',
            ),
          ],
        ),
      ),
    );
  }
}