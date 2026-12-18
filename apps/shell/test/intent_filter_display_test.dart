import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/intents/intent_filter_display.dart';
import 'package:tunebag_shell/intents/intents_controller.dart';
import 'package:tunebag_shell/intents/intents_page.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/shared/platform_source_link.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('intentFilterPlatforms', () {
    test('empty or all defaults → hide platforms', () {
      expect(intentFilterPlatforms(null), isEmpty);
      expect(intentFilterPlatforms([]), isEmpty);
      expect(
        intentFilterPlatforms(defaultIntentPlatforms),
        isEmpty,
      );
    });

    test('subset returns ordered active platforms', () {
      expect(
        intentFilterPlatforms(['youtube', 'soundcloud']),
        ['soundcloud', 'youtube'],
      );
    });
  });

  group('IntentFilterCriteria', () {
    testWidgets('empty filters show dash', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentFilterCriteria(
              intent: const {
                'tags': <String>[],
                'artist_ids': <String>[],
                'platforms': defaultIntentPlatforms,
              },
              artistName: (id) => id,
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('intent-filter-empty')), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
    });

    testWidgets('adhoc bolt is first filter chip', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentFilterCriteria(
              intent: const {
                'adhoc': true,
                'tags': <String>['deep'],
                'artist_ids': <String>['a1'],
                'platforms': defaultIntentPlatforms,
              },
              artistName: (id) => id == 'a1' ? 'Alpha' : id,
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('intent-filter-adhoc')), findsOneWidget);
      expect(find.byIcon(Icons.bolt), findsOneWidget);
      expect(find.byKey(const Key('intent-filter-empty')), findsNothing);
      final criteria = tester.widget<Wrap>(
        find.byKey(const Key('intent-filter-criteria')),
      );
      expect(criteria.children.first.key, const Key('intent-filter-adhoc'));
    });

    testWidgets('adhoc alone does not show dash', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentFilterCriteria(
              intent: const {
                'adhoc': true,
                'tags': <String>[],
                'artist_ids': <String>[],
                'platforms': defaultIntentPlatforms,
              },
              artistName: (id) => id,
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('intent-filter-adhoc')), findsOneWidget);
      expect(find.byKey(const Key('intent-filter-empty')), findsNothing);
    });

    testWidgets('tags artists and subset platforms paint', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentFilterCriteria(
              intent: const {
                'tags': ['deep', 'house'],
                'artist_ids': ['a1', 'missing'],
                'platforms': ['youtube'],
              },
              artistName: (id) => id == 'a1' ? 'Alpha' : '(deleted)',
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('intent-filter-tags')), findsOneWidget);
      expect(find.text('deep'), findsOneWidget);
      expect(find.text('house'), findsOneWidget);
      expect(find.byKey(const Key('intent-filter-artists')), findsOneWidget);
      expect(find.text('Alpha, (deleted)'), findsOneWidget);
      expect(find.byKey(const Key('intent-filter-platforms')), findsOneWidget);
      expect(
        find.byKey(const Key('intent-filter-platform-youtube')),
        findsOneWidget,
      );
      expect(find.byType(PlatformSymbol), findsOneWidget);
    });

    testWidgets('untagged sentinel chip', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentFilterCriteria(
              intent: const {
                'tags': [untaggedTag],
                'artist_ids': <String>[],
                'platforms': defaultIntentPlatforms,
              },
              artistName: (_) => '(deleted)',
            ),
          ),
        ),
      );
      expect(find.text(untaggedTag), findsOneWidget);
      expect(find.byKey(const Key('intent-filter-empty')), findsNothing);
    });
  });

  group('IntentsController artistName', () {
    test('resolves artistsSnapshot names', () async {
      final core = FakeDeviceCoreClient()
        ..artists = [
          {'id': 'a1', 'name': 'Alpha'},
        ];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'tags': ['deep'],
                'artist_ids': ['a1', 'gone'],
                'platforms': defaultIntentPlatforms,
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
            ],
            'devices': <Object>[],
          };
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();

      final c = IntentsController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();
      await settle();

      expect(c.artistName('a1'), 'Alpha');
      expect(c.artistName('gone'), '(deleted)');
    });
  });

  group('IntentsPage filter criteria', () {
    testWidgets('paints tags under name', (tester) async {
      final core = FakeDeviceCoreClient()
        ..artists = [
          {'id': 'a1', 'name': 'Alpha'},
        ];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'tags': ['progressive'],
                'artist_ids': ['a1'],
                'platforms': ['bandcamp'],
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

      await tester.runAsync(core.start);
      await tester.runAsync(hub.attach);
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.intents, ApplyStrength.hard),
      );
      final playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentsPage(core: core, playback: playback, hub: hub),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.text('Commute'), findsOneWidget);
      expect(find.text('progressive'), findsOneWidget);
      expect(find.text('Alpha'), findsOneWidget);
      expect(
        find.byKey(const Key('intent-filter-platform-bandcamp')),
        findsOneWidget,
      );
    });

    testWidgets('adhoc card shows bolt and Keep intent menu', (tester) async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'DJ One',
                'adhoc': true,
                'tags': <String>[],
                'artist_ids': ['a1'],
                'platforms': defaultIntentPlatforms,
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

      await tester.runAsync(core.start);
      await tester.runAsync(hub.attach);
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.intents, ApplyStrength.hard),
      );
      final playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentsPage(core: core, playback: playback, hub: hub),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.byKey(const Key('intent-filter-adhoc')), findsOneWidget);

      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      expect(find.text('Keep intent'), findsOneWidget);
      await tester.tap(find.text('Keep intent'));
      await tester.runAsync(settle);
      await tester.pump();

      expect(core.intentUpdateCalls, hasLength(1));
      expect(core.intentUpdateCalls.single['adhoc'], false);
    });

    testWidgets('same-row cards match height; other rows stay compact',
        (tester) async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Short',
                'tags': <String>[],
                'artist_ids': <String>[],
                'platforms': defaultIntentPlatforms,
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
              {
                'id': 'i2',
                'name': 'Tall',
                'tags': [
                  'progressive',
                  'easy',
                  'break',
                  'noise',
                  'jungle',
                  'drum-n-base',
                ],
                'artist_ids': <String>[],
                'platforms': defaultIntentPlatforms,
                'device_hours': [
                  {
                    'device_id': 'dev1',
                    'budget_seconds': 3600,
                    'expires_at': null,
                  },
                  {
                    'device_id': 'dev2',
                    'budget_seconds': 7200,
                    'expires_at': null,
                  },
                ],
                'coverage': <Object>[],
              },
              {
                'id': 'i3',
                'name': 'Alone',
                'tags': <String>[],
                'artist_ids': <String>[],
                'platforms': defaultIntentPlatforms,
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
            ],
            'devices': [
              {'id': 'dev1', 'name': 'Mac'},
              {'id': 'dev2', 'name': 'Droid'},
            ],
          };
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);

      await tester.runAsync(core.start);
      await tester.runAsync(hub.attach);
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.intents, ApplyStrength.hard),
      );
      final playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      // Width → 2 columns: i1+i2 share a row; i3 is alone on the next row.
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(800, 900)),
            child: Scaffold(
              body: IntentsPage(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      final short = tester.getSize(find.byKey(const ValueKey('i1')));
      final tall = tester.getSize(find.byKey(const ValueKey('i2')));
      final alone = tester.getSize(find.byKey(const ValueKey('i3')));
      expect(short.height, tall.height);
      expect(alone.height, lessThan(tall.height));
    });

    testWidgets('open filters show dash under name', (tester) async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Open',
                'tags': <String>[],
                'artist_ids': <String>[],
                'platforms': defaultIntentPlatforms,
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
            ],
            'devices': <Object>[],
          };
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);

      await tester.runAsync(core.start);
      await tester.runAsync(hub.attach);
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.intents, ApplyStrength.hard),
      );
      final playback = ShellPlaybackController(
        core: core,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IntentsPage(core: core, playback: playback, hub: hub),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.byKey(const Key('intent-filter-empty')), findsOneWidget);
      // Card criteria empty (toolbar source toggles still paint PlatformSymbols).
      expect(find.byKey(const Key('intent-filter-tags')), findsNothing);
      expect(
        find.byKey(const Key('intent-filter-platform-youtube')),
        findsNothing,
      );
    });
  });
}
