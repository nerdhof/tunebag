import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_controller.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/player/player_controller.dart';
import 'package:tunebag_shell/playlog/playlog_controller.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

/// Cross-surface: Catalog / Playlog annotate must land on the Player bar.
///
/// Device core only notices `mixes` + `playlog` for Rate/Tag (not `player`),
/// so the Shell mutation path must hard-refresh `player` — matching companion
/// `refreshAfterAnnotateMutation`.
void main() {
  group('Catalog annotate lands on Player', () {
    test('Rate updates Player stars for the now-playing mix', () async {
      final r = CrossRig();
      await r.boot();

      expect(r.player.annotateMix['stars'], 1);

      r.playerSnapshot = {...r.playerSnapshot, 'stars': 5};
      r.mixes = [
        {...r.mixes.single, 'stars': 5},
      ];
      r.playlogItems = [
        {...r.playlogItems.single, 'stars': 5},
      ];

      await r.catalog.rate('mix-a', 5);
      await settle();

      expect(r.player.annotateMix['stars'], 5);
      expect(r.playlog.rows.single.data['stars'], 5);
      expect(r.core.snapshotPulls.where((s) => s == 'player'), isNotEmpty);
    });

    test('Tag updates Player tags for the now-playing mix', () async {
      final r = CrossRig();
      await r.boot();

      expect(r.player.annotateMix['tags'], isEmpty);

      r.playerSnapshot = {
        ...r.playerSnapshot,
        'tags': <String>['chill'],
      };
      r.mixes = [
        {...r.mixes.single, 'tags': <String>['chill']},
      ];
      r.playlogItems = [
        {...r.playlogItems.single, 'tags': <String>['chill']},
      ];

      await r.catalog.tag('mix-a', 'chill');
      await settle();

      expect(r.player.annotateMix['tags'], ['chill']);
      expect(r.playlog.rows.single.data['tags'], ['chill']);
    });
  });

  group('Playlog annotate lands on Player', () {
    test('Rate updates Player stars for the now-playing mix', () async {
      final r = CrossRig();
      await r.boot();

      expect(r.player.annotateMix['stars'], 1);

      r.playerSnapshot = {...r.playerSnapshot, 'stars': 4};
      r.playlogItems = [
        {...r.playlogItems.single, 'stars': 4},
      ];

      await r.playlog.rate('mix-a', 4);
      await settle();

      expect(r.player.annotateMix['stars'], 4,
          reason: 'Playlog Rate must hard-refresh player '
              '(companion refreshAfterAnnotateMutation)');
    });

    test('Tag updates Player tags for the now-playing mix', () async {
      final r = CrossRig();
      await r.boot();

      r.playerSnapshot = {
        ...r.playerSnapshot,
        'tags': <String>['deep'],
      };
      r.playlogItems = [
        {...r.playlogItems.single, 'tags': <String>['deep']},
      ];

      await r.playlog.tag('mix-a', 'deep');
      await settle();

      expect(r.player.annotateMix['tags'], ['deep'],
          reason: 'Playlog Tag must hard-refresh player');
    });
  });
}

class CrossRig {
  CrossRig() {
    core = FakeDeviceCoreClient()
      ..intentSummaries = [const IntentSummary(id: 'i1', name: 'One')];
    hub = ShellViewHub(core: core);
    playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );
    catalog = CatalogController(core: core, hub: hub);
    playlog = PlaylogController(
      core: core,
      playback: playback,
      hub: hub,
    );
    player = PlayerController(core: core, hub: hub, playback: playback);
    addTearDown(() async {
      catalog.dispose();
      playlog.dispose();
      player.dispose();
      await hub.dispose();
    });
  }

  late final FakeDeviceCoreClient core;
  late final ShellViewHub hub;
  late final ShellPlaybackController playback;
  late final CatalogController catalog;
  late final PlaylogController playlog;
  late final PlayerController player;

  List<Map<String, dynamic>> mixes = [
    {
      'id': 'mix-a',
      'artist_id': 'art-a',
      'artist': 'Artist',
      'title': 'Title A',
      'tags': <String>[],
      'stars': 1,
      'rejected': false,
      'rejected_at': null,
    },
  ];

  List<Map<String, dynamic>> playlogItems = [
    {
      'offset': 0,
      'id': 'mix-a',
      'title': 'Title A',
      'stars': 1,
      'tags': <String>[],
      'rejected': false,
      'cache_status': 'cached',
      'playable': true,
      'size_bytes': 2048,
    },
  ];

  Map<String, dynamic> playerSnapshot = {
    'current_mix_id': 'mix-a',
    'intent_id': 'i1',
    'title': 'Title A',
    'artist': 'Artist',
    'playing': true,
    'position_seconds': 0,
    'duration_seconds': 120,
    'stars': 1,
    'rejected': false,
    'tags': <String>[],
  };

  Future<void> boot() async {
    core.snapshotHooks['mixes'] = () async => {'mixes': mixes};
    core.snapshotHooks['playlog'] = () async => {
          'intent_id': 'i1',
          'playing': true,
          'items': playlogItems,
        };
    core.snapshotHooks['player'] = () async => playerSnapshot;
    await hub.attach();
    await hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard);
    await hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
    await playlog.start();
    await settle();
  }
}
