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

  test('mirrors OS metered into Device-core on attach and network change', () async {
    port.meteredNetwork = true;
    coordinator.attach();
    await pumpEventQueue();
    expect(core.meteredSets, contains(true));
    expect(core.metered, isTrue);

    await port.emitMetered(false);
    await pumpEventQueue();
    expect(core.metered, isFalse);
    expect(core.meteredSets.last, isFalse);

    await port.emitMetered(true);
    await pumpEventQueue();
    expect(core.metered, isTrue);
  });

  test('user metered flip is overwritten by next OS edge', () async {
    port.meteredNetwork = false;
    coordinator.attach();
    await pumpEventQueue();
    expect(core.metered, isFalse);

    await core.setMetered(true);
    expect(core.metered, isTrue);

    await port.emitMetered(false);
    await pumpEventQueue();
    // Same OS value as last push — coordinator skips; simulate edge by true then false.
    await port.emitMetered(true);
    await pumpEventQueue();
    expect(core.metered, isTrue);
    await port.emitMetered(false);
    await pumpEventQueue();
    expect(core.metered, isFalse);
  });

  test('failed setMetered is retried on the next OS poll', () async {
    port.meteredNetwork = true;
    core.setMeteredFailRemaining = 1;
    coordinator.attach();
    await pumpEventQueue();
    expect(core.metered, isFalse);
    expect(core.meteredSets, isEmpty);

    // Same OS value as the failed edge — must retry because _lastOsMetered stayed unset.
    port.meteredNetwork = true;
    await port.emitMetered(true);
    await pumpEventQueue();
    expect(core.metered, isTrue);
    expect(core.meteredSets, contains(true));
  });

  test('does not start when Wi-Fi is metered', () async {
    port.unmeteredWifi = false;
    coordinator.attach();
    await pumpEventQueue();
    expect(port.starts, isEmpty);
    expect(core.fillAllRequests, isEmpty);
  });

  test('idle notif shows N/M peers online', () async {
    core.peers = [
      {'id': 'a', 'name': 'laptop', 'status': 'online'},
      {'id': 'b', 'name': 'tablet', 'status': 'offline'},
      {'id': 'c', 'name': 'phone', 'status': 'no_locator'},
    ];
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();

    final online = [...port.startDetails, ...port.stateDetails]
        .lastWhere((d) => d['reason'] == 'online');
    expect(online['text'], '1/3 peers online');
  });

  test('idle notif shows No peers paired when empty', () async {
    core.peers = [];
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();

    final online = [...port.startDetails, ...port.stateDetails]
        .lastWhere((d) => d['reason'] == 'online');
    expect(online['text'], 'No peers paired');
  });

  test('sync notif includes online peer name', () async {
    core.peers = [
      {'id': 'a', 'name': 'laptop', 'status': 'online'},
      {'id': 'b', 'name': 'tablet', 'status': 'offline'},
    ];
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();

    await coordinator.runWhileSyncing(() async {});
    final sync = port.stateDetails.firstWhere((d) => d['reason'] == 'sync');
    expect(sync['text'], 'Syncing catalog with laptop');
  });

  test('fill notif shows title and progress', () async {
    core.cacheGroups = [
      {
        'id': 'g1',
        'mixes': [
          {'id': 'm1', 'title': 'Night Drive', 'status': 'loading'},
        ],
      },
    ];
    core.cacheDownloads = [
      {'mix_id': 'm1', 'downloaded_bytes': 40, 'total_bytes': 100},
    ];
    core.fillInProgress = true;
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();

    final fill = [...port.startDetails, ...port.stateDetails]
        .lastWhere((d) => d['reason'] == 'fill');
    expect(fill['title'], 'Night Drive');
    expect(fill['text'], '40%');
    expect(fill['progress'], 40);
    expect(fill['max'], 100);
  });

  test('unchanged payload does not re-push setState', () async {
    core.peers = [
      {'id': 'a', 'name': 'laptop', 'status': 'online'},
    ];
    port.unmeteredWifi = true;
    coordinator.attach();
    await pumpEventQueue();

    await coordinator.runWhileSyncing(() async {});
    final afterSync = port.stateDetails.length;

    // Same detail → reconcile must not append another setState.
    await port.emitUnmeteredWifi(true);
    await pumpEventQueue();
    expect(port.stateDetails.length, afterSync);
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

  test('peersSnapshot poll is single-flight', () async {
    core.peersSnapshotDelay = const Duration(milliseconds: 80);
    port.unmeteredWifi = true;
    coordinator = TunebagOnlineCoordinator(
      hub: hub,
      core: core,
      port: port,
      pollInterval: const Duration(milliseconds: 20),
    );
    coordinator.attach();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await pumpEventQueue();
    final calls = core.peersSnapshotCalls;
    expect(calls, greaterThan(0));
    // Overlapping ticks must not stack another pull while one is in flight.
    expect(calls, lessThan(6));
  });

  test('periodic poll does not pull cacheSnapshot', () async {
    port.unmeteredWifi = true;
    coordinator = TunebagOnlineCoordinator(
      hub: hub,
      core: core,
      port: port,
      pollInterval: const Duration(milliseconds: 20),
    );
    coordinator.attach();
    await pumpEventQueue();
    final cacheAfterAttach =
        core.snapshotPulls.where((s) => s == 'cache').length;
    expect(cacheAfterAttach, greaterThan(0)); // one-shot attach fill chrome

    await Future<void>.delayed(const Duration(milliseconds: 100));
    await pumpEventQueue();
    final cacheAfterPoll =
        core.snapshotPulls.where((s) => s == 'cache').length;
    expect(cacheAfterPoll, cacheAfterAttach);
    expect(core.peersSnapshotCalls, greaterThan(1));
  });
}
