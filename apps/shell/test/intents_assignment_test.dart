import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/core_json.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/intents/intent_filter_display.dart';
import 'package:tunebag_shell/intents/intents_controller.dart';
import 'package:tunebag_shell/intents/intents_page.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('Intents assignment coverage + hours', () {
    test('controller exposes devices and coverage', () async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': [
                  {
                    'device_id': 'dev1',
                    'budget_seconds': 172800,
                    'expires_at': null,
                  },
                ],
                'coverage': [
                  {
                    'device_id': 'dev1',
                    'mix_count': 30,
                    'assigned_seconds': 17700,
                  },
                ],
              },
            ],
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
              {'id': 'dev2', 'name': 'phone'},
            ],
          };
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();

      final c = IntentsController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();

      expect(c.deviceName('dev1'), 'laptop');
      expect(c.coverageFor(c.intents.single, 'dev1')!['mix_count'], 30);
      expect(c.devices.map((d) => d['id']), ['dev1', 'dev2']);
    });

    test('saveHoursAssignment hard-refresh intents', () async {
      final core = _RecordingCore()
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')];
      var hours = <Map<String, Object?>>[
        {
          'device_id': 'dev1',
          'budget_seconds': 172800,
          'expires_at': null,
        },
      ];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': [
                  for (final h in hours) Map<String, Object?>.from(h),
                ],
                'coverage': <Object>[],
              },
            ],
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
            ],
          };
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();

      final c = IntentsController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();

      core.snapshotPulls.clear();
      core.onUpdate = (body) {
        final raw = body['deviceHours'];
        hours = [
          if (raw is List)
            for (final e in raw)
              if (e is Map)
                {
                  'device_id': e['deviceId'],
                  'budget_seconds': e['budgetSeconds'],
                  'expires_at': e['expiresAt'],
                },
        ];
      };
      await c.saveHoursAssignment(
        intentId: 'i1',
        rows: [
          {
            'deviceId': 'dev1',
            'budgetSeconds': 7200,
            'expiresAt': '2030-01-01T00:00:00Z',
          },
        ],
      );
      expect(core.updateCalls, hasLength(1));
      expect(core.updateCalls.single['deviceHours'], [
        {
          'deviceId': 'dev1',
          'budgetSeconds': 7200,
          'expiresAt': '2030-01-01T00:00:00Z',
        },
      ]);
      expect(
        core.snapshotPulls.toSet(),
        containsAll(['intents', 'cache', 'playlog']),
      );

      core.snapshotPulls.clear();
      core.updateCalls.clear();
      await c.saveHoursAssignment(intentId: 'i1', rows: const []);
      expect(core.updateCalls.single['deviceHours'], isEmpty);
      expect(
        core.snapshotPulls.toSet(),
        containsAll(['intents', 'cache', 'playlog']),
      );
    });

    testWidgets('page paints assignment coverage label', (tester) async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': [
                  {
                    'device_id': 'dev1',
                    'budget_seconds': 172800,
                    'expires_at': null,
                  },
                ],
                'coverage': [
                  {
                    'device_id': 'dev1',
                    'mix_count': 30,
                    'assigned_seconds': 17700,
                  },
                ],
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
      expect(find.textContaining('laptop: 48:00'), findsWidgets);
      expect(find.textContaining('30→4:55'), findsWidgets);
    });

    testWidgets('Play intent plays the Intent even while another is playing',
        (tester) async {
      final core = _RecordingCore(deviceIdValue: 'dev1')
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')];
      core.snapshotHooks['player'] = () async => {'playing': true};
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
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

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('intent-cover-play-i1')));
        await settle();
      });

      expect(core.playIntentCalls, [(intentId: 'i1', mixId: null)]);
      expect(core.pauseCalls, 0);
      expect(core.skipCalls, 0);
    });

    testWidgets('cover Play intent while this Intent is live-playing',
        (tester) async {
      final core = _RecordingCore(deviceIdValue: 'dev1')
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')];
      core.snapshotHooks['player'] = () async => {
            'playing': true,
            'intent_id': 'i1',
            'focused_intent_id': 'i1',
            'current_mix_id': 'mix-a',
          };
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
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
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.player, ApplyStrength.hard),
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

      expect(find.byKey(const Key('intent-cover-play-i1')), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('intent-cover-play-i1')));
        await settle();
      });

      expect(core.playIntentCalls, [(intentId: 'i1', mixId: null)]);
      expect(core.pauseCalls, 0);
      expect(core.skipCalls, 0);
    });

    testWidgets('cover Play intent when Current Intent is not playing',
        (tester) async {
      final core = _RecordingCore(deviceIdValue: 'dev1')
        ..intentSummaries = [
          const IntentSummary(id: 'i1', name: 'Commute'),
          const IntentSummary(id: 'i2', name: 'Focus'),
        ];
      core.snapshotHooks['player'] = () async => {
            'playing': false,
            'intent_id': 'i1',
            'focused_intent_id': 'i1',
            'current_mix_id': 'mix-a',
          };
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
              {
                'id': 'i2',
                'name': 'Focus',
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
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.player, ApplyStrength.hard),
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

      expect(find.byKey(const Key('intent-cover-play-i1')), findsOneWidget);
      expect(find.byKey(const Key('intent-cover-play-i2')), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('intent-cover-play-i1')));
        await settle();
      });

      expect(core.playIntentCalls, [(intentId: 'i1', mixId: null)]);
      expect(core.skipCalls, 0);
      expect(core.pauseCalls, 0);
    });

    testWidgets('cover Play intent on Focused-only Intent', (tester) async {
      final core = _RecordingCore(deviceIdValue: 'dev1')
        ..intentSummaries = [
          const IntentSummary(id: 'i1', name: 'Commute'),
          const IntentSummary(id: 'i2', name: 'Focus'),
        ];
      core.snapshotHooks['player'] = () async => {
            'playing': true,
            'intent_id': 'i1',
            'focused_intent_id': 'i2',
            'current_mix_id': 'mix-a',
          };
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
              {
                'id': 'i2',
                'name': 'Focus',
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
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.player, ApplyStrength.hard),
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

      expect(find.byKey(const Key('intent-cover-play-i1')), findsOneWidget);
      expect(find.byKey(const Key('intent-cover-play-i2')), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('intent-cover-play-i2')));
        await settle();
      });

      expect(core.playIntentCalls, [(intentId: 'i2', mixId: null)]);
      expect(core.skipCalls, 0);
      expect(core.pauseCalls, 0);
    });

    testWidgets('edit hours save clears editor and can reopen',
        (tester) async {
      final hours = <Map<String, Object?>>[];
      final core = _RecordingCore(deviceIdValue: 'dev1')
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')]
        ..onUpdate = (body) {
          final raw = body['deviceHours'];
          hours
            ..clear()
            ..addAll([
              if (raw is List)
                for (final e in raw)
                  if (e is Map)
                    {
                      'device_id': e['deviceId'],
                      'budget_seconds': e['budgetSeconds'],
                      'expires_at': e['expiresAt'],
                    },
            ]);
        };
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': [
                  for (final h in hours) Map<String, Object?>.from(h),
                ],
                'coverage': <Object>[],
              },
            ],
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
              {'id': 'dev2', 'name': 'phone'},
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

      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit hours'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('intent-panel-i1')), findsOneWidget);
      await tester.tap(find.byKey(const Key('intent-hours-add-i1')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'HH'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'HH'), '3');
      await tester.tap(find.byKey(const Key('intent-hours-save-i1')));
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pumpAndSettle();

      expect(core.updateCalls, hasLength(1));
      expect(
        (core.updateCalls.single['deviceHours'] as List).single,
        containsPair('budgetSeconds', 10800),
      );
      expect(find.widgetWithText(TextField, 'HH'), findsNothing);
      expect(find.textContaining('laptop: 3:00'), findsWidgets);

      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit hours'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'HH'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'edit hours draft survives snapshot assigning devices',
        (tester) async {
      final hours = <Map<String, Object?>>[];
      final core = FakeDeviceCoreClient(deviceIdValue: 'dev1');
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': [
                  for (final h in hours) Map<String, Object?>.from(h),
                ],
                'coverage': <Object>[],
              },
            ],
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
              {'id': 'dev2', 'name': 'phone'},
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

      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit hours'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('intent-hours-add-i1')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'HH'), findsOneWidget);

      // Soft/hard apply lands hours while the draft editor is still open.
      // Draft is local — stay open and do not strand Dropdown items.
      hours.add({
        'device_id': 'dev1',
        'budget_seconds': 28800,
        'expires_at': null,
      });
      await tester.runAsync(
        () => hub.requestRefresh(ShellSection.intents, ApplyStrength.hard),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.widgetWithText(TextField, 'HH'), findsOneWidget);
      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      expect(find.text('Edit hours'), findsOneWidget);
    });

    test('saveIntentMeta hard-refresh intents and playlog', () async {
      final core = _RecordingCore()
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')];
      var name = 'Commute';
      var tags = <String>['house'];
      var platforms = <String>['soundcloud', 'bandcamp'];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': name,
                'tags': tags,
                'artist_ids': <Object>[],
                'platforms': platforms,
                'distribution': {
                  'five': 0.3,
                  'four': 0.2,
                  'three': 0.1,
                  'two': 0.1,
                  'one': 0.0,
                  'unrated': 0.3,
                },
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
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();

      final c = IntentsController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();

      core.snapshotPulls.clear();
      core.onUpdate = (body) {
        name = body['name'] as String? ?? name;
        final rawTags = body['tags'];
        if (rawTags is List) {
          tags = [for (final t in rawTags) t.toString()];
        }
        final rawPlatforms = body['platforms'];
        if (rawPlatforms is List) {
          platforms = [for (final p in rawPlatforms) p.toString()];
        }
      };
      c.openEditIntent('i1');
      expect(c.metaEditors.contains('i1'), isTrue);
      await c.saveIntentMeta(
        intentId: 'i1',
        name: 'Night Drive',
        tags: const ['techno'],
        artistIds: const [],
        platforms: const ['youtube'],
        distribution: const {
          'five': 0.4,
          'four': 0.2,
          'three': 0.1,
          'two': 0.0,
          'one': 0.0,
          'unrated': 0.3,
        },
      );
      expect(c.metaEditors.contains('i1'), isFalse);
      expect(core.updateCalls, hasLength(1));
      expect(core.updateCalls.single['name'], 'Night Drive');
      expect(core.updateCalls.single['tags'], ['techno']);
      expect(core.updateCalls.single['platforms'], ['youtube']);
      expect(
        core.snapshotPulls.toSet(),
        containsAll(['intents', 'playlog']),
      );
    });

    test('openEditIntent and openEditHours are mutually exclusive', () async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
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
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();

      final c = IntentsController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();

      c.openEditIntent('i1');
      expect(c.metaEditors, {'i1'});
      expect(c.hoursEditors, isEmpty);
      c.openEditHours('i1');
      expect(c.hoursEditors, {'i1'});
      expect(c.metaEditors, isEmpty);
      c.openEditIntent('i1');
      expect(c.metaEditors, {'i1'});
      expect(c.hoursEditors, isEmpty);
    });

    testWidgets('edit intent save updates name and closes panel',
        (tester) async {
      var name = 'Commute';
      var tags = <String>['house'];
      final core = _RecordingCore(deviceIdValue: 'dev1')
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')]
        ..onUpdate = (body) {
          name = body['name'] as String? ?? name;
          final rawTags = body['tags'];
          if (rawTags is List) {
            tags = [for (final t in rawTags) t.toString()];
          }
        };
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': name,
                'tags': tags,
                'artist_ids': <Object>[],
                'platforms': const ['soundcloud', 'youtube'],
                'distribution': {
                  'five': 0.3,
                  'four': 0.2,
                  'three': 0.1,
                  'two': 0.1,
                  'one': 0.0,
                  'unrated': 0.3,
                },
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

      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit intent'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('intent-meta-name-i1')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('intent-meta-name-i1')),
        'Night Drive',
      );
      await tester.tap(find.byKey(const Key('intent-meta-save-i1')));
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pumpAndSettle();

      expect(core.updateCalls, hasLength(1));
      expect(core.updateCalls.single['name'], 'Night Drive');
      expect(find.byKey(const Key('intent-meta-name-i1')), findsNothing);
      expect(find.text('Night Drive'), findsOneWidget);
    });

    testWidgets('edit intent cancel discards draft name', (tester) async {
      final core = FakeDeviceCoreClient(deviceIdValue: 'dev1')
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'tags': <Object>[],
                'artist_ids': <Object>[],
                'platforms': defaultIntentPlatforms,
                'distribution': {
                  'five': 0.3,
                  'four': 0.2,
                  'three': 0.1,
                  'two': 0.1,
                  'one': 0.0,
                  'unrated': 0.3,
                },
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

      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit intent'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('intent-meta-name-i1')),
        'Should Not Stick',
      );
      await tester.tap(find.byKey(const Key('intent-meta-cancel-i1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('intent-meta-name-i1')), findsNothing);
      expect(find.text('Commute'), findsOneWidget);
      expect(find.text('Should Not Stick'), findsNothing);
    });
  });

  group('Bring to front live-Current guard', () {
    test('isLiveCurrentOnIntent reads current_mix_id from player snapshot',
        () async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['player'] = () async => {
            'intent_id': 'i1',
            'current_mix_id': 'mix-a',
            'playing': true,
          };
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
            ],
            'devices': <Object>[],
          };
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await hub.attach();
      await hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();

      final c = IntentsController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();

      expect(c.isLiveCurrentOnIntent('i1', 'mix-a'), isTrue);
      expect(c.isLiveCurrentOnIntent('i1', 'mix-b'), isFalse);
      expect(c.isLiveCurrentOnIntent('i2', 'mix-a'), isFalse);

      await c.bringToFront(intentId: 'i1', mixId: 'mix-a');
      expect(core.mutationCalls, isEmpty);

      await c.bringToFront(intentId: 'i1', mixId: 'mix-b');
      expect(core.mutationCalls, ['queue:i1:mix-b:front']);
    });
  });

  group('Intents Drop pending', () {
    test('dropFromSequence sets HubVerb.drop pending until hard apply',
        () async {
      final core = FakeDeviceCoreClient();
      var entries = <Map<String, Object?>>[
        {'mix_id': 'm1', 'has_cover': false, 'title': 'A'},
        {'mix_id': 'm2', 'has_cover': false, 'title': 'B'},
      ];
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
            ],
            'devices': <Object>[],
          };
      core.intentSequences['i1'] = entries;
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();

      final c = IntentsController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();

      final gate = Completer<void>();
      core.mutationHooks['drop'] = () => gate.future;
      final done = c.dropFromSequence(intentId: 'i1', mixId: 'm1');
      await settle();
      expect(c.isDropPending('m1'), isTrue);

      entries = [
        {'mix_id': 'm2', 'has_cover': false, 'title': 'B'},
      ];
      core.intentSequences['i1'] = entries;
      gate.complete();
      await done;
      expect(c.isDropPending('m1'), isFalse);
      expect(core.mutationCalls, ['drop:i1:m1']);
    });
  });
}

class _RecordingCore extends FakeDeviceCoreClient {
  _RecordingCore({super.deviceIdValue});

  final updateCalls = <Map<String, Object?>>[];
  void Function(Map<String, Object?> body)? onUpdate;

  @override
  Future<CoreJson> intentUpdate(String intentId, CoreJson body) async {
    updateCalls.add({'intentId': intentId, ...body});
    onUpdate?.call(body);
    return {'ok': true};
  }
}
