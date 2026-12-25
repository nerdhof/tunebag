import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_page.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

Map<String, dynamic> _mix({
  required String id,
  required String artistId,
  bool hasCover = true,
}) =>
    {
      'id': id,
      'artist_id': artistId,
      'artist': 'Alpha',
      'title': 'Track',
      'platform': 'soundcloud',
      'tags': <String>[],
      'has_cover': hasCover,
      'played': true,
      'release_year': 2020,
      'rejected': false,
      'rejected_at': null,
    };

FakeDeviceCoreClient _coreWithMix({
  required bool cached,
  String listeningMode = 'playing',
}) {
  final core = FakeDeviceCoreClient()
    ..originFetch = true
    // Avoid decode start-position Timer in widget tests; we only assert verbs.
    ..playIntentResult = {
      'mixId': 'm1',
      'intentId': 'adhoc-art-1',
      'playing': false,
      'positionSeconds': 0.0,
      'message': 'test-stop',
    }
    ..cacheGroups = cached
        ? [
            {
              'id': 'intent-1',
              'name': 'Warmup',
              'mixes': [
                {'id': 'm1', 'status': 'cached', 'title': 'Track'},
              ],
            },
          ]
        : const <Map<String, dynamic>>[];
  core.snapshotHooks['mixes'] = () async => {
        'mixes': [_mix(id: 'm1', artistId: 'art-1')],
      };
  core.snapshotHooks['player'] = () async => {
        'listening_mode': listeningMode,
        'current_mix_id': 'other',
      };
  return core;
}

void main() {
  testWidgets('artist cover shows ▶ when a release is cached', (tester) async {
    final core = _coreWithMix(cached: true);
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await hub.requestRefresh(ShellSection.cache, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CatalogPage(core: core, playback: playback, hub: hub),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    expect(find.byKey(const Key('catalog-artist-play-art-1')), findsOneWidget);
    expect(find.byKey(const Key('catalog-artist-enqueue-art-1')), findsNothing);

    await tester.tap(find.byKey(const Key('catalog-artist-play-art-1')));
    await tester.runAsync(settle);
    await tester.pump();

    expect(core.artistAdhocIntentCalls, ['art-1']);
    expect(core.playIntentCalls.length, 1);
    expect(core.playIntentCalls.single.intentId, 'adhoc-art-1');
  });

  testWidgets('artist cover enqueues (Focus) while playing without local',
      (tester) async {
    final core = _coreWithMix(cached: false);
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await hub.requestRefresh(ShellSection.cache, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CatalogPage(core: core, playback: playback, hub: hub),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    expect(find.byKey(const Key('catalog-artist-enqueue-art-1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('catalog-artist-enqueue-art-1')));
    await tester.runAsync(settle);
    await tester.pump();

    expect(core.artistAdhocIntentCalls, ['art-1']);
    expect(core.focusIntentIds, ['adhoc-art-1']);
    expect(core.playIntentCalls, isEmpty);
    // Same Focus path as the Playlog select: the hub now pulls the new Intent.
    expect(hub.playbackIntentId, 'adhoc-art-1');
  });

  testWidgets('enqueue while idle uses Play intent', (tester) async {
    final core = _coreWithMix(cached: false, listeningMode: 'stopped');
    final hub = ShellViewHub(core: core);
    addTearDown(hub.dispose);
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await tester.runAsync(() async {
      await hub.attach();
      await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
      await hub.requestRefresh(ShellSection.cache, ApplyStrength.hard);
      await settle();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CatalogPage(core: core, playback: playback, hub: hub),
        ),
      ),
    );
    await tester.runAsync(settle);
    await tester.pump();

    await tester.tap(find.byKey(const Key('catalog-artist-enqueue-art-1')));
    await tester.runAsync(settle);
    await tester.pump();

    expect(core.artistAdhocIntentCalls, ['art-1']);
    expect(core.playIntentCalls.length, 1);
    expect(core.focusIntentIds, isEmpty);
  });
}
