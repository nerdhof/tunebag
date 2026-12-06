import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'device_core/device_core_channel.dart';
import 'device_core/device_core_client.dart';
import 'device_name.dart';
import 'playback/decode_port.dart';
import 'playback/media_session_port.dart';
import 'playback/shell_playback_controller.dart';
import 'playlog/playlog_controller.dart';
import 'playlog/playlog_screen.dart';
import 'shell_lifecycle.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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

DecodePort _productionDecodePort() {
  // ``just_audio`` wiring lands with ticket 06 embed smoke; fakes cover unit tests.
  return FakeDecodePort();
}

MediaSessionPort _productionMediaSessionPort() {
  return FakeMediaSessionPort();
}

class TunebagShellApp extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tunebag',
      home: Scaffold(
        appBar: AppBar(title: const Text('Tunebag Shell')),
        body: Column(
          children: [
            FutureBuilder<String>(
              future: core.deviceId(),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text('Device core: ${snapshot.error}'),
                  );
                }
                if (!snapshot.hasData) {
                  return const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('Starting Device core…'),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text('Device ${snapshot.data}'),
                );
              },
            ),
            Expanded(child: PlaylogScreen(controller: playlog)),
          ],
        ),
      ),
    );
  }
}