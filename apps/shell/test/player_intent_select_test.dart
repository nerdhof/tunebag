import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/player/player_bar.dart';
import 'package:tunebag_shell/player/player_controller.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('PlayerBar intent Focus select', () {
    late FakeDeviceCoreClient core;
    late ShellViewHub hub;
    late ShellPlaybackController playback;

    setUp(() {
      core = FakeDeviceCoreClient()
        ..intentSummaries = [
          const IntentSummary(id: 'i1', name: 'One'),
          const IntentSummary(id: 'i2', name: 'Two'),
        ];
      core.snapshotHooks['player'] = () async => {
            'current_mix_id': 'mix-a',
            'intent_id': 'i1',
            'title': 'Title A',
            'artist': 'Artist',
            'playing': false,
            'position_seconds': 0,
            'duration_seconds': 60,
            'stars': null,
            'rejected': false,
            'tags': <String>[],
          };
      core.snapshotHooks['playlog'] = () async => {
            'intent_id': hub.playbackIntentId ?? 'i1',
            'focused_intent_id': hub.playbackIntentId ?? 'i1',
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

    testWidgets('shows Intent dropdown and Focuses on select', (tester) async {
      await tester.runAsync(() async {
        await hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: hub,
          child: MaterialApp(
            home: Scaffold(
              body: PlayerBar(core: core, playback: playback, hub: hub),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.text('Title A'), findsOneWidget);
      expect(find.byType(DropdownButton<String>), findsOneWidget);

      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Two').last);
      await tester.runAsync(settle);
      await tester.runAsync(settle);
      await tester.pump();

      expect(core.focusIntentIds, ['i2']);
      expect(hub.playbackIntentId, 'i2');
    });

    test('PlayerController.selectIntent Focuses and scopes hub', () async {
      await hub.attach();
      await settle();
      final c = PlayerController(core: core, hub: hub, playback: playback);
      addTearDown(c.dispose);
      await settle();
      await settle();

      expect(c.intents.map((i) => i.id), ['i1', 'i2']);
      await c.selectIntent('i2');
      expect(core.focusIntentIds, ['i2']);
      expect(c.intentId, 'i2');
      expect(hub.playbackIntentId, 'i2');
    });

    test('refused Focus keeps previous Intent and reports error', () async {
      await hub.attach();
      await settle();
      final c = PlayerController(core: core, hub: hub, playback: playback);
      addTearDown(c.dispose);
      await settle();
      await settle();

      core.focusIntentError = StateError('unknown intent i2');
      await c.selectIntent('i2');
      expect(c.intentId, 'i1');
      expect(hub.playbackIntentId, 'i1');
      expect(c.lastError, isNotNull);
    });
  });
}
