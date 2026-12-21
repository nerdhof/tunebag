import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_library_prefs.dart';
import 'package:tunebag_shell/peers/peers_controller.dart';
import 'package:tunebag_shell/peers/peers_page.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<PeersController> makeController({
    required FakeDeviceCoreClient core,
    String deviceName = 'TestBag',
  }) async {
    SharedPreferences.setMockInitialValues({});
    await core.start(deviceName: deviceName);
    final hub = ShellViewHub(core: core);
    await hub.requestRefresh(ShellSection.peers, ApplyStrength.hard);
    return PeersController(
      core: core,
      hub: hub,
      deviceName: deviceName,
      statusPollInterval: const Duration(days: 1),
    );
  }

  test('setMusicDir rejects a non-writable path', () async {
    final core = FakeDeviceCoreClient();
    final before = core.musicDirPath;
    final c = await makeController(core: core);
    addTearDown(c.dispose);

    await c.setMusicDir('/proc/tunebag_no_such_music_root');
    expect(c.error, isNotNull);
    expect(core.musicDirPath, before);
  });

  test('setMusicDir accepts and persists a writable path', () async {
    final root = await Directory.systemTemp.createTemp('tunebag_peers_music_');
    addTearDown(() => root.delete(recursive: true));
    final music = p.join(root.path, 'lib');
    final core = FakeDeviceCoreClient();
    final c = await makeController(core: core);
    addTearDown(c.dispose);

    await c.setMusicDir(music);
    expect(c.error, isNull);
    expect(c.musicDir, music);
    expect(core.musicDirPath, music);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kMusicDirPreferenceKey), music);
  });

  test('clearMusicDirToDefault clears Shell preference', () async {
    final root = await Directory.systemTemp.createTemp('tunebag_peers_clear_');
    addTearDown(() => root.delete(recursive: true));
    final music = p.join(root.path, 'shared');
    final core = FakeDeviceCoreClient();
    final c = await makeController(core: core);
    addTearDown(c.dispose);

    await c.setMusicDir(music);
    expect(c.error, isNull);

    await c.clearMusicDirToDefault();
    expect(c.error, isNull);
    expect(c.musicDir, isNot(equals(music)));
    expect(c.musicDir, endsWith('${Platform.pathSeparator}music'));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kMusicDirPreferenceKey), isNull);
  });

  testWidgets('migrate overlay shows while action is in flight', (tester) async {
    final gate = Completer<void>();
    final migrateDone = Completer<void>();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const Key('start-migrate'),
              onPressed: () {
                runPeersMusicDirMigrate(context, () => gate.future)
                    .then((_) => migrateDone.complete())
                    .catchError(migrateDone.completeError);
              },
              child: const Text('Start'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('start-migrate')));
    await tester.pump();

    expect(find.byKey(const Key('peers-music-migrate-overlay')), findsOneWidget);
    expect(find.text('Moving music…'), findsOneWidget);

    gate.complete();
    await migrateDone.future;
    await tester.pump();

    expect(find.byKey(const Key('peers-music-migrate-overlay')), findsNothing);
  });
}
