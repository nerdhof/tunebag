import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/cache/tunebag_online_coordinator.dart';
import 'package:tunebag_shell/cache/tunebag_online_port.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/view_hub/shell_core_session.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

/// Records the order of the cold-start calls into [log].
class _LoggingCore extends FakeDeviceCoreClient {
  final List<String> log = <String>[];

  /// When set, `start` waits for it.
  Completer<void>? startGate;

  /// `coverPath` never answers: interactive-ready only needs it issued.
  final Completer<String?> coverReply = Completer<String?>();

  @override
  Future<void> start({String? deviceName, String? dataDir}) async {
    log.add('start');
    await startGate?.future;
    log.add('started');
    await super.start(deviceName: deviceName, dataDir: dataDir);
  }

  @override
  Future<Map<String, dynamic>> playlog(String intentId) {
    log.add('seed:playlog');
    return super.playlog(intentId);
  }

  @override
  Stream<String> sectionNotices() {
    log.add('hub.attach');
    return super.sectionNotices();
  }

  @override
  Future<String?> coverPath(String mixId) {
    log.add('coverPath:$mixId');
    return coverReply.future;
  }

  @override
  Future<Map<String, dynamic>> requestFill({
    String? overrideIntentId,
    bool overrideAllIntents = false,
  }) {
    log.add('requestFill');
    return super.requestFill(
      overrideIntentId: overrideIntentId,
      overrideAllIntents: overrideAllIntents,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _LoggingCore core;
  late ShellViewHub hub;
  late ShellCoreSession session;
  late FakeMediaSessionPort media;

  setUp(() {
    core = _LoggingCore()
      ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Explore')];
    core.snapshotHooks['player'] = () async => {'current_mix_id': 'm1'};
    hub = ShellViewHub(core: core);
    session = ShellCoreSession(core: core, hub: hub);
    media = FakeMediaSessionPort();
  });

  tearDown(() => hub.dispose());

  Future<void> run({
    Future<MediaSessionPort> Function()? createMediaPort,
    Future<void> Function()? firstFrame,
    TunebagOnlineCoordinator? onlineFgs,
  }) =>
      session.startInteractive(
        applyPrefs: (_) async => core.log.add('prefs'),
        createMediaPort: createMediaPort ??
            () async {
              core.log.add('media');
              return media;
            },
        decode: FakeDecodePort(),
        onlineFgs: onlineFgs,
        mount: (playback) {
          core.log.add(media.onPlay != null ? 'mount:bound' : 'mount:unbound');
          return firstFrame?.call() ?? Future<void>.value();
        },
      );

  test('ready once seeded, media bound, hub attached, Current cover issued',
      () async {
    await run();

    expect(
      core.log.where((e) => e != 'media'),
      [
        'start',
        'started',
        'prefs',
        'seed:playlog',
        'mount:bound',
        'hub.attach',
        'coverPath:m1',
        'requestFill',
      ],
    );
    expect(hub.view(ShellSection.intents).snapshot, isNotNull);
    expect(hub.view(ShellSection.player).snapshot, isNotNull);
    expect(hub.view(ShellSection.playlog).snapshot, isNotNull);
  });

  test('UI mounts before interactive-ready; hub attaches after first frame',
      () async {
    final frame = Completer<void>();
    var ready = false;
    final done = run(firstFrame: () => frame.future).then((_) => ready = true);
    await pumpEventQueue();

    expect(core.log, contains('mount:bound'));
    expect(core.log, isNot(contains('hub.attach')));
    expect(ready, isFalse);

    frame.complete();
    await done;
    expect(ready, isTrue);
  });

  test('media init overlaps core start and hub seed', () async {
    final port = Completer<MediaSessionPort>();
    core.startGate = Completer<void>();
    final done = run(
      createMediaPort: () {
        core.log.add('media');
        return port.future;
      },
    );
    await pumpEventQueue();
    // Port creation does not wait for Device core.
    expect(core.log, ['media', 'start']);

    core.startGate!.complete();
    await pumpEventQueue();
    // Hub seed does not wait for the port; mount does.
    expect(core.log, contains('seed:playlog'));
    expect(core.log.any((e) => e.startsWith('mount')), isFalse);

    port.complete(media);
    await done;
    expect(core.log, contains('mount:bound'));
  });

  test('media keys are not bound before core has started', () async {
    core.startGate = Completer<void>();
    final done = run();
    await pumpEventQueue();
    expect(media.onPlay, isNull);

    core.startGate!.complete();
    await done;
    expect(media.onPlay, isNotNull);
  });

  test('no Current means no coverPath to wait for', () async {
    core.snapshotHooks['player'] = () async => <String, dynamic>{};
    await run();
    expect(core.log.any((e) => e.startsWith('coverPath')), isFalse);
    expect(core.log, contains('hub.attach'));
  });

  test('cold path with peer-online attached never walks the Cache', () async {
    final port = FakeTunebagOnlinePort()..unmeteredWifi = true;
    final onlineFgs = TunebagOnlineCoordinator(
      hub: hub,
      core: core,
      port: port,
      pollInterval: const Duration(days: 1),
    );
    addTearDown(onlineFgs.dispose);

    await run(onlineFgs: onlineFgs);
    await pumpEventQueue();

    expect(port.starts, isNotEmpty);
    expect(core.snapshotPulls, isNot(contains('cache')));
  });
}
