import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'device_core/device_core_channel.dart';
import 'device_core/device_core_client.dart';
import 'device_name.dart';
import 'shell_lifecycle.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final core = const DeviceCoreChannelClient();
  final lifecycle = ShellLifecycleController(
    stopHost: core.stop,
    hideWindow: () {
      // macOS Runner hides the window on close; Dart-side hook for tests/other OS.
    },
  );
  const lifecycleChannel = MethodChannel('dev.tunebag/shell_lifecycle');
  lifecycleChannel.setMethodCallHandler((call) async {
    if (call.method == 'onAppQuit') {
      await lifecycle.onAppQuit();
    }
  });
  final deviceName = await resolveDeviceName();
  await core.start(deviceName: deviceName);
  runApp(TunebagShellApp(lifecycle: lifecycle, core: core));
}

class TunebagShellApp extends StatelessWidget {
  const TunebagShellApp({
    super.key,
    required this.lifecycle,
    required this.core,
  });

  final ShellLifecycleController lifecycle;
  final DeviceCoreClient core;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tunebag',
      home: Scaffold(
        appBar: AppBar(title: const Text('Tunebag Shell')),
        body: Center(
          child: FutureBuilder<String>(
            future: core.deviceId(),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text('Device core: ${snapshot.error}');
              }
              if (!snapshot.hasData) {
                return const Text('Starting Device core…');
              }
              return Text('Device ${snapshot.data}');
            },
          ),
        ),
      ),
    );
  }
}