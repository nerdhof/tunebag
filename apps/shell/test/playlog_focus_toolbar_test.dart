import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/playlog/playlog_screen.dart';
import 'package:tunebag_shell/shared/focus_toolbar.dart';
import 'package:tunebag_shell/shell_scaffold.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('Playlog Focus toolbar', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;
    late ShellPlaybackController playback;

    setUp(() {
      core = FakeDeviceCoreClient()
        ..intentSummaries = [
          const IntentSummary(id: 'i1', name: 'One'),
          const IntentSummary(id: 'i2', name: 'Two'),
        ];
      core.snapshotHooks['player'] = () async => <String, dynamic>{};
      core.snapshotHooks['playlog'] = () async => {
            'intent_id': hub.playbackIntentId ?? 'i1',
            'focused_intent_id': hub.playbackIntentId ?? 'i1',
            'playing': false,
            'items': <Map<String, dynamic>>[],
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

    Future<void> pumpPlaylog(WidgetTester tester, {required double width}) async {
      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: hub,
          child: MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(size: Size(width, 800)),
              child: Scaffold(
                body: PlaylogScreen(
                  core: core,
                  playback: playback,
                  hub: hub,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();
    }

    testWidgets('shows Intent select + Play intent and Focuses on select',
        (tester) async {
      await pumpPlaylog(tester, width: kShellWideBreakpoint);

      expect(find.byType(FocusToolbar), findsOneWidget);
      expect(find.byType(DropdownButton<String>), findsOneWidget);
      expect(find.byTooltip('Play intent'), findsOneWidget);

      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Two').last);
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(core.focusIntentIds, ['i2']);
      expect(hub.playbackIntentId, 'i2');
    });

    testWidgets('intent pill matches focus toolbar control height',
        (tester) async {
      await pumpPlaylog(tester, width: kShellWideBreakpoint);

      final pill = find.byKey(const Key('playlog-intent-pill'));
      expect(tester.getSize(pill).height, kFocusToolbarControlHeight);
    });

    testWidgets('wide: toolbar above the list scroll', (tester) async {
      await pumpPlaylog(tester, width: kShellWideBreakpoint);

      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final scrollTop =
          tester.getTopLeft(find.byType(SingleChildScrollView)).dy;
      expect(toolbarTop, lessThan(scrollTop));
    });

    testWidgets('narrow: toolbar below the list scroll', (tester) async {
      await pumpPlaylog(tester, width: 390);

      final toolbarTop = tester.getTopLeft(find.byType(FocusToolbar)).dy;
      final scrollTop =
          tester.getTopLeft(find.byType(SingleChildScrollView)).dy;
      expect(scrollTop, lessThan(toolbarTop));
    });
  });
}
