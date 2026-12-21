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

    testWidgets('action buttons match focus toolbar control height',
        (tester) async {
      await pumpIntents(tester, width: kShellWideBreakpoint);

      expect(
        tester.getSize(find.byKey(const Key('intents-create'))).height,
        kFocusToolbarControlHeight,
      );
      expect(
        tester.getSize(find.byKey(const Key('intents-fill-all'))).height,
        kFocusToolbarControlHeight,
      );
      expect(find.text('Create intent'), findsNothing);
      expect(find.text('Fill all'), findsNothing);
      expect(find.text('✚'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
    });

    testWidgets('companion list filters are present', (tester) async {
      await pumpIntents(tester, width: kShellWideBreakpoint);

      expect(find.byKey(const Key('intent-name-filter')), findsOneWidget);
      expect(find.byKey(const Key('intent-tag-filters')), findsOneWidget);
      expect(find.byKey(const Key('intent-artist-filters')), findsOneWidget);
      expect(find.byKey(const Key('intent-source-filters')), findsOneWidget);
    });
  });

  group('Intents grid + overflow menus', () {
    test('column count scales 1–5 with width', () {
      expect(intentsGridColumnCount(390), 1);
      expect(intentsGridColumnCount(600), 2);
      expect(intentsGridColumnCount(1000), 3);
      expect(intentsGridColumnCount(1400), 4);
      expect(intentsGridColumnCount(1800), 5);
    });

    testWidgets('name menu exposes Fill / Regenerate / Delete', (tester) async {
      final core = FakeDeviceCoreClient()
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
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
            ],
          };
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      final playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      await tester.runAsync(core.start);
      await tester.runAsync(hub.attach);
      await tester.runAsync(settle);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(800, 800)),
            child: Scaffold(
              body: IntentsPage(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();

      expect(find.text('Play intent'), findsOneWidget);
      expect(find.text('Fill now'), findsOneWidget);
      expect(find.text('Regenerate sequence'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
      expect(find.text('Edit intent'), findsOneWidget);
      expect(find.text('Edit hours'), findsOneWidget);
    });

    testWidgets('Sequence expand inserts separate full-width block under the row',
        (tester) async {
      final core = FakeDeviceCoreClient()
        ..intentSummaries = [
          const IntentSummary(id: 'i1', name: 'One'),
          const IntentSummary(id: 'i2', name: 'Two'),
          const IntentSummary(id: 'i3', name: 'Three'),
        ];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              for (final id in ['i1', 'i2', 'i3'])
                {
                  'id': id,
                  'name': id.toUpperCase(),
                  'device_hours': <Object>[],
                  'coverage': <Object>[],
                },
            ],
            'devices': <Object>[],
          };
      core.intentSequences['i2'] = [
        {'mix_id': 'm1', 'has_cover': true, 'title': 'Track A', 'artist': 'X'},
      ];
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      final playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      await tester.runAsync(core.start);
      await tester.runAsync(hub.attach);
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.intents, ApplyStrength.hard),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            // 3 columns so i1–i3 share one grid row (≥900, <1300).
            data: const MediaQueryData(size: Size(1000, 800)),
            child: Scaffold(
              body: IntentsPage(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.byKey(const Key('intent-panel-i2')), findsNothing);

      // Whole-card tap unfolds Sequence (same as catalog artist row).
      await tester.tap(find.byKey(const Key('intent-card-fold-i2')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('intent-panel-i2')), findsOneWidget);
      expect(find.text('X · Track A'), findsOneWidget);

      // Same-row cards stay above a separate full-width sequence block.
      final card1Top = tester.getTopLeft(find.byKey(const ValueKey('i1'))).dy;
      final card2Top = tester.getTopLeft(find.byKey(const ValueKey('i2'))).dy;
      final panelBox =
          tester.getRect(find.byKey(const Key('intent-panel-i2')));
      expect(card1Top, lessThan(panelBox.top));
      expect(card2Top, lessThan(panelBox.top));
      expect(
        panelBox.width,
        greaterThan(tester.getSize(find.byKey(const ValueKey('i2'))).width),
      );

      // Fold chevron under … opens another Sequence.
      expect(
        tester
            .widget<Icon>(find.byKey(const Key('intent-sequence-toggle-i2')))
            .icon,
        Icons.chevron_left,
      );
      await tester.tap(find.byKey(const Key('intent-sequence-toggle-i1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('intent-panel-i2')), findsNothing);
      expect(find.byKey(const Key('intent-panel-i1')), findsOneWidget);
      expect(
        tester
            .widget<Icon>(find.byKey(const Key('intent-sequence-toggle-i1')))
            .icon,
        Icons.chevron_left,
      );

      // Bottom fold control collapses without using the under-… chevron.
      expect(
        find.byKey(const Key('intent-sequence-collapse-i1')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('intent-sequence-collapse-i1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('intent-panel-i1')), findsNothing);
    });

    testWidgets('sequence list caps at 99 with overflow row', (tester) async {
      final core = FakeDeviceCoreClient()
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
      core.intentSequences['i1'] = [
        for (var i = 1; i <= 100; i++)
          {
            'mix_id': 'm$i',
            'has_cover': false,
            'title': 'Track $i',
            'artist': 'Artist',
          },
      ];
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      final playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      await tester.runAsync(core.start);
      await tester.runAsync(hub.attach);
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.intents, ApplyStrength.hard),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(800, 800)),
            child: Scaffold(
              body: IntentsPage(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      await tester.tap(find.byKey(const Key('intent-sequence-toggle-i1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('intent-panel-i1')), findsOneWidget);
      expect(find.text('Artist · Track 1'), findsOneWidget);
      expect(find.text('Artist · Track 99'), findsOneWidget);
      expect(find.text('Artist · Track 100'), findsNothing);
      expect(
        find.byKey(const Key('intent-sequence-overflow-i1')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('intent-sequence-overflow-i1')),
          matching: find.text('…'),
        ),
        findsOneWidget,
      );
      expect(find.text('1 more release'), findsOneWidget);
    });

    testWidgets('tiny width uses 1 column of cards', (tester) async {
      final core = FakeDeviceCoreClient()
        ..intentSummaries = [
          for (var i = 1; i <= 3; i++)
            IntentSummary(id: 'i$i', name: 'N$i'),
        ];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              for (var i = 1; i <= 3; i++)
                {
                  'id': 'i$i',
                  'name': 'N$i',
                  'device_hours': <Object>[],
                  'coverage': <Object>[],
                },
            ],
            'devices': <Object>[],
          };
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      final playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      await tester.runAsync(core.start);
      await tester.runAsync(hub.attach);
      await tester.runAsync(settle);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(390, 800)),
            child: Scaffold(
              body: IntentsPage(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      final c1 = tester.getTopLeft(find.byKey(const ValueKey('i1')));
      final c2 = tester.getTopLeft(find.byKey(const ValueKey('i2')));
      // Single column: stacked vertically.
      expect(c2.dy, greaterThan(c1.dy + 20));
      expect(c1.dx, closeTo(c2.dx, 1));
    });
  });
}
