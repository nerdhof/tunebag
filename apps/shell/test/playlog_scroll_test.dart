import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/player/player_bar.dart';
import 'package:tunebag_shell/playlog/playlog_screen.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

Map<String, dynamic> playlogRow(
  String id,
  int offset, {
  bool matchesIntentFilter = true,
  String? switchIntentId,
  bool playable = true,
}) {
  final map = <String, dynamic>{
    'offset': offset,
    'id': id,
    'title': 'Title $id',
    'stars': null,
    'rejected': false,
    'cache_status': 'cached',
    'playable': playable,
    'size_bytes': 2048,
    'has_cover': false,
  };
  if (offset < 0) {
    map['matches_intent_filter'] = matchesIntentFilter;
    map['switch_intent_id'] = switchIntentId;
  }
  return map;
}

Future<void> pumpPlaylog(
  WidgetTester tester, {
  required FakeDeviceCoreClient core,
  required ShellViewHub hub,
  required ShellPlaybackController playback,
  bool withPlayerBar = false,
  double width = 900,
}) async {
  await tester.pumpWidget(
    ShellViewHubScope(
      hub: hub,
      child: MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: Size(width, 800)),
          child: Scaffold(
            body: Column(
              children: [
                if (withPlayerBar)
                  PlayerBar(core: core, playback: playback, hub: hub),
                Expanded(
                  child: SizedBox(
                    height: 400,
                    child: PlaylogScreen(core: core, playback: playback),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.runAsync(settle);
  await tester.runAsync(settle);
  await tester.pump();
  for (var i = 0; i < 10; i++) {
    await tester.pump();
  }
}

ScrollController scrollOf(WidgetTester tester) {
  final view = tester.widget<SingleChildScrollView>(
    find.byType(SingleChildScrollView),
  );
  return view.controller!;
}

void main() {
  testWidgets('Playlog lands scroll so offset −2 is under the list top',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..intentSummaries = [
        const IntentSummary(id: 'i1', name: 'One'),
      ];
    core.snapshotHooks['playlog'] = () async => {
          'intent_id': 'i1',
          'playing': false,
          'items': [
            for (var o = -8; o <= 2; o++) playlogRow('m$o', o),
          ],
        };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(hub.attach);
    await pumpPlaylog(tester, core: core, hub: hub, playback: playback);

    final scroll = scrollOf(tester);
    expect(scroll.hasClients, isTrue);
    expect(
      scroll.offset,
      greaterThan(0),
      reason: '−2 home scrolls past older past rows (−8…−3)',
    );

    final listTop = tester.getTopLeft(find.byType(SingleChildScrollView)).dy;
    expect(
      tester.getBottomLeft(find.textContaining('Title m-8')).dy,
      lessThan(listTop + 1),
    );
    expect(find.textContaining('Title m-2'), findsOneWidget);
  });

  testWidgets('same-intent paint keeps scroll; Intent change re-lands −2',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..intentSummaries = [
        const IntentSummary(id: 'i1', name: 'One'),
        const IntentSummary(id: 'i2', name: 'Two'),
      ];
    var snapIntent = 'i1';
    core.snapshotHooks['playlog'] = () async => {
          'intent_id': snapIntent,
          'playing': false,
          'items': [
            // Enough past rows that −2 home must scroll (compact title+status
            // trailing fits fewer rows above the fold than the old stack).
            for (var o = -10; o <= 1; o++) playlogRow('${snapIntent}_$o', o),
          ],
        };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(hub.attach);
    await pumpPlaylog(
      tester,
      core: core,
      hub: hub,
      playback: playback,
      withPlayerBar: true,
    );

    final scroll = scrollOf(tester);
    final homeOffset = scroll.offset;
    expect(homeOffset, greaterThan(0));

    scroll.jumpTo(homeOffset + 120);
    await tester.pump();
    final away = scroll.offset;

    core.emitSectionNotice('playlog');
    await tester.runAsync(settle);
    await tester.pump();
    await tester.pump();
    expect(
      scroll.offset,
      closeTo(away, 1),
      reason: 'live same-intent paint must not yank to −2 home',
    );

    // Wide pumpPlaylog puts Focus select at the top (room for the menu overlay).
    snapIntent = 'i2';
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Two').last);
    await tester.runAsync(settle);
    await tester.runAsync(settle);
    for (var i = 0; i < 10; i++) {
      await tester.pump();
    }

    expect(find.textContaining('Title i2_-2'), findsWidgets);
    expect(
      scrollOf(tester).offset,
      greaterThan(0),
      reason: 'new Intent snapshot re-lands −2 home',
    );
    final listTop = tester.getTopLeft(find.byType(SingleChildScrollView)).dy;
    expect(
      tester.getBottomLeft(find.textContaining('Title i2_-10')).dy,
      lessThan(listTop + 1),
    );
  });

  testWidgets('⇄ Focus from past keeps scroll; dropdown still re-lands −2',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..intentSummaries = [
        const IntentSummary(id: 'i1', name: 'One'),
        const IntentSummary(id: 'i2', name: 'Two'),
      ];
    var snapIntent = 'i1';
    core.snapshotHooks['playlog'] = () async {
      final items = <Map<String, dynamic>>[
        for (var o = -10; o <= -2; o++)
          playlogRow('${snapIntent}_$o', o),
        // Shared past Release: non-matching on i1 → ⇄ to i2; matching on i2.
        playlogRow(
          'shared-past',
          -1,
          matchesIntentFilter: snapIntent == 'i2',
          switchIntentId: snapIntent == 'i1' ? 'i2' : null,
          playable: true,
        ),
        playlogRow('${snapIntent}_0', 0),
        for (var o = 1; o <= (snapIntent == 'i1' ? 2 : 40); o++)
          playlogRow('${snapIntent}_$o', o),
      ];
      return {
        'intent_id': snapIntent,
        'focused_intent_id': snapIntent,
        'playing': false,
        'items': items,
      };
    };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(hub.attach);
    await pumpPlaylog(tester, core: core, hub: hub, playback: playback);

    final scroll = scrollOf(tester);
    final homeOffset = scroll.offset;
    expect(homeOffset, greaterThan(0));
    scroll.jumpTo(homeOffset + 80);
    await tester.pump();
    final away = scroll.offset;

    snapIntent = 'i2';
    await tester.tap(find.byKey(const Key('playlog-cover-action-shared-past')));
    await tester.runAsync(settle);
    await tester.runAsync(settle);
    for (var i = 0; i < 12; i++) {
      await tester.pump();
    }

    expect(core.focusIntentIds, ['i2']);
    expect(
      scrollOf(tester).offset,
      closeTo(away, 1),
      reason: '⇄ Focus must keep pane scroll so the clicked past row stays put',
    );
    expect(find.textContaining('Title shared-past'), findsOneWidget);
  });

  testWidgets('upcoming truncated paints more-line after +99 window',
      (tester) async {
    final core = FakeDeviceCoreClient()
      ..intentSummaries = [
        const IntentSummary(id: 'i1', name: 'One'),
      ];
    core.snapshotHooks['playlog'] = () async => {
          'intent_id': 'i1',
          'playing': false,
          'upcoming_truncated': true,
          'upcoming_remaining': 1,
          'items': [
            for (var o = 1; o <= 99; o++) playlogRow('m$o', o),
          ],
        };
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(hub.attach);
    await pumpPlaylog(tester, core: core, hub: hub, playback: playback);

    expect(find.text('Unknown · Title m1'), findsOneWidget);
    expect(find.text('Unknown · Title m99'), findsOneWidget);
    expect(find.text('Unknown · Title m100'), findsNothing);
    expect(
      find.byKey(const Key('playlog-upcoming-overflow')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('playlog-upcoming-overflow')),
        matching: find.text('…'),
      ),
      findsOneWidget,
    );
    expect(find.text('1 more release'), findsOneWidget);
  });
}
