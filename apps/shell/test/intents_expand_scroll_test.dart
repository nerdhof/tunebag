import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/intents/intents_page.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

ScrollController intentsScroll(WidgetTester tester) {
  final view = tester.widget<ListView>(find.byKey(const Key('intents-grid')));
  return view.controller!;
}

Finder listScrollable() => find.descendant(
      of: find.byKey(const Key('intents-grid')),
      matching: find.byType(Scrollable),
    );

void main() {
  testWidgets('expanding a low Intent scrolls so card + panel stay in view',
      (tester) async {
    const ids = ['i1', 'i2', 'i3', 'i4', 'i5', 'i6', 'i7', 'i8'];
    final core = FakeDeviceCoreClient()
      ..intentSummaries = [
        for (final id in ids) IntentSummary(id: id, name: id.toUpperCase()),
      ];
    core.snapshotHooks['intents'] = () async => {
          'intents': [
            for (final id in ids)
              {
                'id': id,
                'name': id.toUpperCase(),
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
          ],
          'devices': <Object>[],
        };
    for (final id in ids) {
      core.intentSequences[id] = [
        for (var n = 1; n <= 6; n++)
          {
            'mix_id': '${id}_m$n',
            'has_cover': false,
            'title': 'Track $n',
            'artist': 'Artist',
          },
      ];
    }
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(core.start);
    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          // Single column + short pane so expand near the bottom overflows.
          data: const MediaQueryData(size: Size(400, 420)),
          child: Scaffold(
            body: IntentsPage(core: core, playback: playback, hub: hub),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.runAsync(settle);
    await tester.pump();

    final list = find.byKey(const Key('intents-grid'));
    final scroll = intentsScroll(tester);
    expect(scroll.position.maxScrollExtent, greaterThan(0));

    final fold = find.byKey(const Key('intent-sequence-toggle-i8'));
    await tester.scrollUntilVisible(fold, 120, scrollable: listScrollable());
    await tester.pumpAndSettle();
    final before = scroll.offset;

    await tester.tap(fold);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('intent-panel-i8')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey('i8'))).top,
      greaterThanOrEqualTo(tester.getRect(list).top - 1),
      reason: 'Intent card line must stay in the scrollport after unfold',
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('i8'))).top,
      lessThan(tester.getRect(list).bottom),
    );
    expect(
      tester.getRect(find.byKey(const Key('intent-panel-i8'))).top,
      lessThan(tester.getRect(list).bottom),
      reason: 'Sequence panel top must enter the scrollport',
    );
    expect(scroll.offset, greaterThanOrEqualTo(before - 1));
  });

  testWidgets('accordion switch re-reveals the newly opened Intent',
      (tester) async {
    const ids = ['i1', 'i2', 'i3', 'i4', 'i5', 'i6'];
    final core = FakeDeviceCoreClient()
      ..intentSummaries = [
        for (final id in ids) IntentSummary(id: id, name: id.toUpperCase()),
      ];
    core.snapshotHooks['intents'] = () async => {
          'intents': [
            for (final id in ids)
              {
                'id': id,
                'name': id.toUpperCase(),
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
          ],
          'devices': <Object>[],
        };
    for (final id in ids) {
      core.intentSequences[id] = [
        for (var n = 1; n <= 8; n++)
          {
            'mix_id': '${id}_m$n',
            'has_cover': false,
            'title': 'Track $n',
            'artist': 'Artist',
          },
      ];
    }
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(core.start);
    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 420)),
          child: Scaffold(
            body: IntentsPage(core: core, playback: playback, hub: hub),
          ),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.runAsync(settle);
    await tester.pump();

    final list = find.byKey(const Key('intents-grid'));

    await tester.tap(find.byKey(const Key('intent-sequence-toggle-i1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('intent-panel-i1')), findsOneWidget);

    final next = find.byKey(const Key('intent-sequence-toggle-i5'));
    await tester.scrollUntilVisible(next, 120, scrollable: listScrollable());
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('intent-panel-i1')), findsNothing);
    expect(find.byKey(const Key('intent-panel-i5')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey('i5'))).top,
      greaterThanOrEqualTo(tester.getRect(list).top - 1),
      reason: 'After accordion, newly opened card must not sit above the pane',
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('i5'))).top,
      lessThan(tester.getRect(list).bottom),
      reason: 'Newly opened card must remain in the scrollport',
    );
  });
}
