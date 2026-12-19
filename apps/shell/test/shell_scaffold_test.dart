import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/player/player_bar.dart';
import 'package:tunebag_shell/shell_scaffold.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeDeviceCoreClient core;
  late ShellViewHub hub;
  late ShellPlaybackController playback;

  setUp(() {
    core = FakeDeviceCoreClient()
      ..intentSummaries = [
        const IntentSummary(id: 'i1', name: 'Evening Drive'),
      ];
    core.snapshotHooks['player'] = () async => {
          'current_mix_id': 'mix-a',
          'intent_id': 'i1',
          'title': 'Sunrise Session',
          'artist': 'Night Driver',
          'playing': false,
          'position_seconds': 0,
          'duration_seconds': 120,
          'stars': null,
          'rejected': false,
          'tags': <String>[],
        };
    core.snapshotHooks['playlog'] = () async => {
          'intent_id': 'i1',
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

  Future<void> pumpChrome(
    WidgetTester tester, {
    required double width,
    int selected = 0,
    EdgeInsets padding = EdgeInsets.zero,
  }) async {
    await tester.runAsync(() async {
      await hub.attach();
      await settle();
    });
    await tester.pumpWidget(
      ShellViewHubScope(
        hub: hub,
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: Size(width, 800), padding: padding),
            child: ShellScaffold(
              selectedIndex: selected,
              onDestinationSelected: (_) {},
              body: const Align(
                alignment: Alignment.topCenter,
                child: Text('Tab body'),
              ),
              core: core,
              playback: playback,
              hub: hub,
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();
  }

  testWidgets('narrow width: PlayerBar then NavigationBar under the body',
      (tester) async {
    await pumpChrome(tester, width: 390);

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(PlayerBar), findsOneWidget);
    expect(find.text('Tab body'), findsOneWidget);

    final bodyTop = tester.getTopLeft(find.text('Tab body')).dy;
    final navTop = tester.getTopLeft(find.byType(NavigationBar)).dy;
    final playerTop = tester.getTopLeft(find.byType(PlayerBar)).dy;
    expect(bodyTop, lessThan(playerTop));
    expect(playerTop, lessThan(navTop));
  });

  testWidgets('wide width: PlayerBar above NavigationRail + body',
      (tester) async {
    await pumpChrome(tester, width: kShellWideBreakpoint);

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(PlayerBar), findsOneWidget);

    final playerTop = tester.getTopLeft(find.byType(PlayerBar)).dy;
    final railTop = tester.getTopLeft(find.byType(NavigationRail)).dy;
    expect(playerTop, lessThan(railTop));
  });

  testWidgets('narrow: body clears status-bar padding', (tester) async {
    const statusBar = 48.0;
    await pumpChrome(
      tester,
      width: 390,
      padding: const EdgeInsets.only(top: statusBar),
    );

    final bodyTop = tester.getTopLeft(find.text('Tab body')).dy;
    expect(bodyTop, greaterThanOrEqualTo(statusBar));
  });

  testWidgets('wide: PlayerBar clears status-bar padding', (tester) async {
    const statusBar = 48.0;
    await pumpChrome(
      tester,
      width: kShellWideBreakpoint,
      padding: const EdgeInsets.only(top: statusBar),
    );

    final playerTop = tester.getTopLeft(find.byType(PlayerBar)).dy;
    expect(playerTop, greaterThanOrEqualTo(statusBar));
  });
}
