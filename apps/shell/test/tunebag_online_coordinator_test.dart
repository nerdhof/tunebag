import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/cache/tunebag_online_coordinator.dart';
import 'package:tunebag_shell/cache/tunebag_online_port.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeDeviceCoreClient core;
  late ShellViewHub hub;
  late FakeTunebagOnlinePort port;
  late TunebagOnlineCoordinator coordinator;

  setUp(() {
    core = FakeDeviceCoreClient();
    hub = ShellViewHub(core: core);
    port = FakeTunebagOnlinePort();
    coordinator = TunebagOnlineCoordinator(
      hub: hub,
      core: core,
      port: port,
      pollInterval: const Duration(days: 1),
    );
  });

  tearDown(() async {
    await coordinator.dispose();
    await hub.dispose();
  });

  test('starts online FGS on unmetered Wi-Fi after attach', () async {
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();
    expect(port.starts, contains('online'));
    expect(port.stops, 0);
  });

  test('kicks requestFill when becoming online', () async {
    port.unmeteredWifi = true;
    expect(core.fillAllRequests, isEmpty);
    coordinator.attach();
    await pumpEventQueue();
    expect(core.fillAllRequests, isNotEmpty);

    final fillsAfterAttach = core.fillAllRequests.length;
    await port.emitUnmeteredWifi(false);
    await pumpEventQueue();
    await port.emitUnmeteredWifi(true);
    await pumpEventQueue();
    expect(core.fillAllRequests.length, greaterThan(fillsAfterAttach));
  });

  test('does not start when Wi-Fi is metered', () async {
    port.unmeteredWifi = false;
    coordinator.attach();
    await pumpEventQueue();
    expect(port.starts, isEmpty);
    expect(core.fillAllRequests, isEmpty);
  });

  test('sync and fill only change notification state while online', () async {
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();
    expect(port.starts, isNotEmpty);

    await coordinator.runWhileSyncing(() async {});
    expect(port.states, contains('sync'));
    // After sync with fill idle, reason returns to online.
    expect(port.states, contains('online'));
    expect(port.stops, 0);

    core.fillInProgress = true;
    await coordinator.runWhileSyncing(() async {});
    expect(port.states, contains('fill'));
    expect(port.stops, 0);
  });

  test('user Exit stops FGS and blocks restart until resume', () async {
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();
    expect(port.starts, isNotEmpty);

    await port.emitUserExited();
    await pumpEventQueue();
    expect(port.stops, 1);

    final startsAfterExit = port.starts.length;
    await port.emitUnmeteredWifi(true);
    await pumpEventQueue();
    expect(port.starts.length, startsAfterExit);

    coordinator.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(port.starts.length, greaterThan(startsAfterExit));
  });

  test('losing unmetered Wi-Fi stops FGS; regain restarts', () async {
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();
    expect(port.starts, isNotEmpty);

    await port.emitUnmeteredWifi(false);
    await pumpEventQueue();
    expect(port.stops, 1);

    await port.emitUnmeteredWifi(true);
    await pumpEventQueue();
    expect(port.starts.length, greaterThan(1));
  });

  test('dispose stops FGS', () async {
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();
    await coordinator.dispose();
    expect(port.stops, 1);
  });
}
