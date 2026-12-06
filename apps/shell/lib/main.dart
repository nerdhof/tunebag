import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'cache/cache_page.dart';
import 'device_core/device_core_channel.dart';
import 'device_core/device_core_client.dart';
import 'device_name.dart';
import 'peers/peers_page.dart';
import 'shell_lifecycle.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final core = const DeviceCoreChannelClient();
  final lifecycle = ShellLifecycleController(
    stopHost: core.stop,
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
  runApp(TunebagShellApp(lifecycle: lifecycle, core: core));
}

class TunebagShellApp extends StatefulWidget {
  const TunebagShellApp({
    super.key,
    required this.lifecycle,
    required this.core,
  });

  final ShellLifecycleController lifecycle;
  final DeviceCoreClient core;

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
            PeersPage(core: widget.core),
            CachePage(core: widget.core),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (index) => setState(() => _tab = index),
          destinations: const [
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