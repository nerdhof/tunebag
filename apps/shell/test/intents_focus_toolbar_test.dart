import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/intents/intents_page.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/shared/focus_toolbar.dart';
import 'package:tunebag_shell/shell_scaffold.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('Intents Focus toolbar', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;
    late ShellPlaybackController playback;

    setUp(() {
      core = FakeDeviceCoreClient()
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'One',
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
            ],
            'devices': <Object>[],
          };
      hub = ShellViewHub(core: core);
      playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
    });

    tearDown(() async {
      await hub.dispose();
    });

    Future<void> pumpIntents(WidgetTester tester, {required double width}) async {
      await tester.runAsync(core.start);
      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 800)),
            child: Scaffold(
              body: IntentsPage(
                core: core,
                playback: playback,
                hub: hub,
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
    }

    testWidgets('wide: toolbar above the list', (tester) async {
      await pumpIntents(tester, width: kShellWideBreakpoint);

      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(toolbarTop, lessThan(listTop));
    });

    testWidgets('narrow: toolbar below the list', (tester) async {
      await pumpIntents(tester, width: 390);

      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      expect(listTop, lessThan(toolbarTop));
    });
  });
}
