import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/intents/intents_controller.dart';
import 'package:tunebag_shell/intents/intents_page.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/shared/cover_image.dart';
import 'package:tunebag_shell/shared/cover_thumb.dart';
import 'package:tunebag_shell/shared/intent_cover_stack.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('Intent cover stack', () {
    test('coverMixIds takes first 3 has_cover entries in sequence order',
        () async {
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
      core.intentSequences['i1'] = [
        {'mix_id': 'm0', 'has_cover': false, 'title': 'No cover'},
        {'mix_id': 'm1', 'has_cover': true, 'title': 'A'},
        {'mix_id': 'm2', 'has_cover': true, 'title': 'B'},
        {'mix_id': 'm3', 'has_cover': true, 'title': 'C'},
        {'mix_id': 'm4', 'has_cover': true, 'title': 'D'},
      ];
      final hub = ShellViewHub(core: core);
      addTearDown(hub.dispose);
      await hub.attach();
      await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
      await settle();

      final c = IntentsController(core: core, hub: hub);
      addTearDown(c.dispose);
      await settle();
      await settle();

      expect(c.coverMixIds('i1'), ['m1', 'm2', 'm3']);
      expect(c.coverMixIds('missing'), isEmpty);
    });

    testWidgets('page shows cover stack for listed Intent with covers',
        (tester) async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Commute',
                'device_hours': <Object>[],
                'coverage': <Object>[],
                // MethodChannel-shaped map (not Map<String, dynamic>).
                'distribution': <Object?, Object?>{
                  'five': 0.3,
                  'four': 0.2,
                  'three': 0.1,
                  'two': 0.1,
                  'one': 0.0,
                  'unrated': 0.3,
                },
              },
            ],
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
            ],
          };
      core.intentSequences['i1'] = [
        {'mix_id': 'm1', 'has_cover': true, 'title': 'A'},
        {'mix_id': 'm2', 'has_cover': true, 'title': 'B'},
        {'mix_id': 'm3', 'has_cover': false, 'title': 'C'},
      ];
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

      expect(find.byKey(const Key('intent-cover-stack-i1')), findsOneWidget);
      expect(find.byType(IntentCoverStack), findsOneWidget);
      // Two has_cover mixes → two CoverThumbs (fake coverPath is null →
      // CoverMissing inside each).
      expect(find.byType(CoverThumb), findsNWidgets(2));
      // Default distribution preview under the cover (5★…1★, unrated).
      expect(find.byKey(const Key('intent-chances-i1')), findsOneWidget);
      expect(find.text('▃▂▁▁ ▃'), findsOneWidget);
    });

    testWidgets('empty sequence shows CoverMissing placeholder',
        (tester) async {
      final core = FakeDeviceCoreClient();
      core.snapshotHooks['intents'] = () async => {
            'intents': [
              {
                'id': 'i1',
                'name': 'Empty',
                'device_hours': <Object>[],
                'coverage': <Object>[],
              },
            ],
            'devices': [
              {'id': 'dev1', 'name': 'laptop'},
            ],
          };
      core.intentSequences['i1'] = [];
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

      expect(find.byKey(const Key('intent-cover-stack-i1')), findsOneWidget);
      expect(find.byType(CoverThumb), findsNothing);
      expect(find.byType(CoverMissing), findsOneWidget);
    });
  });
}
