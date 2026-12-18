import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/core_json.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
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

    test('setHours and removeHours hard-refresh intents', () async {
      final core = _RecordingCore()
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')];
      var budget = 172800;
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': [
                  if (budget > 0)
                    {
                      'device_id': 'dev1',
                      'budget_seconds': budget,
                      'expires_at': null,
                    },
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
      await c.setHours(
        intentId: 'i1',
        deviceId: 'dev1',
        budgetSeconds: 7200,
        expiresAt: '2030-01-01T00:00:00Z',
      );
      expect(core.setHoursCalls.single['budgetSeconds'], 7200);
      expect(
        core.snapshotPulls.toSet(),
        containsAll(['intents', 'cache', 'playlog']),
      );
      expect(
        core.setHoursCalls.single['expiresAt'],
        '2030-01-01T00:00:00Z',
      );

      budget = 0;
      core.snapshotPulls.clear();
      await c.removeHours(intentId: 'i1', deviceId: 'dev1');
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
    });

    testWidgets('add hours submit clears editor and allows another add',
        (tester) async {
      final hours = <Map<String, Object?>>[];
      final core = _RecordingCore(deviceIdValue: 'dev1')
        ..intentSummaries = [const IntentSummary(id: 'i1', name: 'Commute')]
        ..onSetHours = (call) {
          hours.add({
            'device_id': call['deviceId'],
            'budget_seconds': call['budgetSeconds'],
            'expires_at': call['expiresAt'],
          });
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
      await tester.tap(find.text('Add hours'));
      await tester.pumpAndSettle();

      // Form is open in intercalated panel: Hours field + submit labeled Add hours.
      expect(find.byKey(const Key('intent-panel-i1')), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Hours'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Hours'), '3');
      await tester.tap(find.widgetWithText(TextButton, 'Add hours'));
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pumpAndSettle();

      expect(core.setHoursCalls, hasLength(1));
      expect(find.widgetWithText(TextField, 'Hours'), findsNothing);
      expect(find.textContaining('laptop: 3:00'), findsWidgets);

      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add hours'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Hours'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'add hours editor survives snapshot assigning selected device',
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
      await tester.tap(find.text('Add hours'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Hours'), findsOneWidget);

      // Simulate a hub apply that lands hours for the selected device while the
      // editor is still open (soft notice race / failed clear).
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
      // Editor must not strand a Dropdown whose value is no longer in items.
      expect(find.widgetWithText(TextField, 'Hours'), findsNothing);
      await tester.tap(find.byKey(const Key('intent-menu-i1')));
      await tester.pumpAndSettle();
      expect(find.text('Add hours'), findsOneWidget);
    });
  });
}

class _RecordingCore extends FakeDeviceCoreClient {
  _RecordingCore({super.deviceIdValue});

  final setHoursCalls = <Map<String, Object?>>[];
  final updateCalls = <Map<String, Object?>>[];
  void Function(Map<String, Object?> call)? onSetHours;

  @override
  Future<CoreJson> intentSetHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
    String? expiresAt,
    bool clearExpiresAt = false,
  }) async {
    final call = {
      'intentId': intentId,
      'deviceId': deviceId,
      'budgetSeconds': budgetSeconds,
      'expiresAt': expiresAt,
      'clearExpiresAt': clearExpiresAt,
    };
    setHoursCalls.add(call);
    onSetHours?.call(call);
    return {'ok': true};
  }

  @override
  Future<CoreJson> intentUpdate(String intentId, CoreJson body) async {
    updateCalls.add({'intentId': intentId, ...body});
    return {'ok': true};
  }
}
