import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/player/player_bar.dart';
import 'package:tunebag_shell/player/player_controller.dart';
import 'package:tunebag_shell/shared/annotate_kit.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub.dart';
import 'package:tunebag_shell/view_hub/shell_view_hub_scope.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

/// Fake Device core that records Player-job verbs and models the product
/// signal rules (Mark played advances; Stop is core-side idle at 0:00).
class PlayerCore extends FakeDeviceCoreClient {
  PlayerCore() {
    intentSummaries = [const IntentSummary(id: 'i1', name: 'Play')];
    snapshotHooks['player'] = () async => playerSnapshot;
    snapshotHooks['playlog'] = () async => {'items': []};
  }

  /// Calls in order: `markPlayed`, `markPlayed:<id>`, `stop`, `seek:<s>`,
  /// `rate:<mix>:<n>`, `rejectAndContinue`, `reject:<mix>`, `tag:<mix>:<t>`.
  final List<String> playerCalls = <String>[];

  CoreJson playerSnapshot = {
    'current_mix_id': 'mix-a',
    'intent_id': 'i1',
    'title': 'Title A',
    'artist': 'Artist',
    'playing': true,
    'position_seconds': 0,
    'duration_seconds': 120,
    'stars': 2,
    'rejected': false,
    'tags': <String>[],
  };

  /// Mix id Device core resolves Mark played / Reject-continue to (next local).
  String markPlayedResult = 'mix-b';
  String rejectContinueResult = 'mix-b';

  /// Gate / failure injection for annotate invokes.
  Future<void> Function()? rateHook;
  Future<void> Function()? rejectHook;

  int coverCalls = 0;

  /// Album-timeline seconds at the start of the loaded file.
  double timelineBase = 0;

  /// File-relative start for [playablePath] (arms the post-load start gate).
  double startSeconds = 0;
  final List<double> playheads = <double>[];

  @override
  Future<double> reportPlayhead(double positionSeconds) async {
    playheads.add(positionSeconds);
    return positionSeconds;
  }

  @override
  Future<String?> artistCoverPath(String artistId) async => null;

  Future<String?> coverPath(String mixId) async {
    coverCalls++;
    return '/tmp/cover-$mixId.jpg';
  }

  @override
  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async =>
      PlayablePathResult.ready(
        path: '/tmp/a.m4a',
        startSeconds: startSeconds,
        timelineBaseSeconds: timelineBase,
      );

  @override
  Future<AdvanceReply> markPlayed({String? mixId, String? intentId}) async {
    playerCalls.add(mixId == null ? 'markPlayed' : 'markPlayed:$mixId');
    final current = playerSnapshot['current_mix_id'] as String?;
    return AdvanceReply(
      mixId: markPlayedResult,
      // Same id as Current = nothing local left (stopped Current / idle decode).
      playing: mixId == null && markPlayedResult != current,
    );
  }

  @override
  Future<AdvanceReply> rejectAndContinue({String? intentId}) async {
    playerCalls.add('rejectAndContinue');
    await rejectHook?.call();
    playerSnapshot = {
      ...playerSnapshot,
      'current_mix_id': rejectContinueResult,
      'title': 'Title B',
      'playing': true,
      'position_seconds': 0,
      'rejected': false,
      'stars': 0,
      'tags': <String>[],
    };
    return AdvanceReply(mixId: rejectContinueResult, playing: true);
  }

  @override
  Future<void> stopPlayback() async => playerCalls.add('stop');

  @override
  Future<double> seek(double positionSeconds) async {
    playerCalls.add('seek:${positionSeconds.round()}');
    return positionSeconds;
  }

  @override
  Future<CoreJson> mixRate(String mixId, int stars) async {
    playerCalls.add('rate:$mixId:$stars');
    await rateHook?.call();
    return {'ok': true};
  }

  @override
  Future<CoreJson> mixReject(String mixId) async {
    playerCalls.add('reject:$mixId');
    await rejectHook?.call();
    return {'ok': true};
  }

  @override
  Future<CoreJson> mixTag(String mixId, String tag) async {
    playerCalls.add('tag:$mixId:$tag');
    return {'ok': true};
  }

  @override
  Future<AdvanceReply> skip({String? intentId}) async {
    playerCalls.add('skip');
    playerSnapshot = {
      ...playerSnapshot,
      'current_mix_id': 'mix-b',
      'title': 'Title B',
      'playing': true,
      'position_seconds': 0,
    };
    return const AdvanceReply(mixId: 'mix-b', playing: true);
  }

  @override
  Future<void> pause({double? positionSeconds}) async {
    playerCalls.add('pause');
  }

  CoreJson peerPlayheadResult = {
    'mix_id': null,
    'position_seconds': 0.0,
    'playing': false,
    'listening_mode': 'stopped',
  };

  @override
  Future<CoreJson> peerPlayhead(String deviceId) async {
    playerCalls.add('peerPlayhead:$deviceId');
    return peerPlayheadResult;
  }

  @override
  Future<CoreJson> peerPause(String deviceId) async {
    playerCalls.add('peerPause:$deviceId');
    playerSnapshot = {
      ...playerSnapshot,
      'listening_mode': 'paused',
      'playing': false,
    };
    return {'ok': true, 'playing': false, 'listening_mode': 'paused'};
  }

  @override
  Future<CoreJson> peerPlay(String deviceId) async {
    playerCalls.add('peerPlay:$deviceId');
    playerSnapshot = {
      ...playerSnapshot,
      'listening_mode': 'playing',
      'playing': true,
    };
    return {'ok': true, 'playing': true, 'listening_mode': 'playing'};
  }

  @override
  Future<CoreJson> peerMarkPlayed(String deviceId) async {
    playerCalls.add('peerMarkPlayed:$deviceId');
    playerSnapshot = {
      ...playerSnapshot,
      'current_mix_id': markPlayedResult,
      'listening_mode': 'playing',
      'playing': false,
    };
    return {
      'ok': true,
      'mixId': markPlayedResult,
      'retiredMixId': 'mix-a',
      'playing': true,
      'listening_mode': 'playing',
    };
  }

  @override
  Future<CoreJson> peerSkip(String deviceId) async {
    playerCalls.add('peerSkip:$deviceId');
    playerSnapshot = {
      ...playerSnapshot,
      'current_mix_id': markPlayedResult,
      'listening_mode': 'playing',
      'playing': false,
    };
    return {
      'ok': true,
      'mixId': markPlayedResult,
      'retiredMixId': 'mix-a',
      'playing': true,
      'listening_mode': 'playing',
    };
  }
}

class Rig {
  Rig() {
    hub = ShellViewHub(core: core);
    playback = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    player = PlayerController(core: core, hub: hub, playback: playback);
  }

  final PlayerCore core = PlayerCore();
  final FakeDecodePort decode = FakeDecodePort();
  final FakeMediaSessionPort media = FakeMediaSessionPort();
  late final ShellViewHub hub;
  late final ShellPlaybackController playback;
  late final PlayerController player;

  int get playerPulls => core.snapshotPulls.where((s) => s == 'player').length;

  Future<void> dispose() async {
    player.dispose();
    await hub.dispose();
    await decode.dispose();
  }
}

Future<Rig> startedRig() async {
  final r = Rig();
  addTearDown(r.dispose);
  await r.hub.attach();
  await settle();
  return r;
}

void main() {
  group('Player section follows hub applies', () {
    test('metadata + cover refresh from soft section notices', () async {
      final r = await startedRig();
      expect(r.player.state?['title'], 'Title A');
      expect(r.player.coverPath, '/tmp/cover-mix-a.jpg');

      var notified = 0;
      r.player.addListener(() => notified++);
      r.core.playerSnapshot = {
        ...r.core.playerSnapshot,
        'current_mix_id': 'mix-b',
        'title': 'Title B',
        'playing': false,
      };
      r.core.emitSectionNotice('player');
      await settle();
      await settle();

      expect(r.player.state?['title'], 'Title B');
      expect(r.player.state?['playing'], false);
      expect(r.player.coverPath, '/tmp/cover-mix-b.jpg');
      expect(notified, greaterThan(0));
    });

    test('same Release re-apply does not refetch cover', () async {
      final r = await startedRig();
      final before = r.core.coverCalls;

      r.core.emitSectionNotice('player');
      await settle();
      await settle();

      expect(r.core.coverCalls, before);
    });

    test('Play resumes the painted Current on its Intent, not a Play intent',
        () async {
      final r = await startedRig();
      r.core.playerSnapshot = {...r.core.playerSnapshot, 'playing': false};
      r.core.emitSectionNotice('player');
      await settle();

      await r.player.togglePlay();

      expect(r.core.playIntentCalls, isEmpty);
      expect(r.core.beginTransportMixIds, ['mix-a']);
      expect(r.playback.intentId, 'i1');
      expect(r.decode.loadCalls, 1);
    });

    test('no periodic poll: pulls only follow notices', () async {
      final r = await startedRig();
      final initial = r.playerPulls;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(r.playerPulls, initial);

      r.core.emitSectionNotice('player');
      await settle();
      expect(r.playerPulls, initial + 1);
    });

    test('annotate state follows the hub, not a private copy', () async {
      final r = await startedRig();
      r.core.playerSnapshot = {...r.core.playerSnapshot, 'stars': 5};
      r.core.emitSectionNotice('player');
      await settle();

      expect(r.player.annotateMix['stars'], 5);
    });
  });

  group('seekbar stays Shell-local', () {
    test('decode ticks never pull sections or touch Catalog', () async {
      final r = await startedRig();
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      final pullsBefore = List<String>.of(r.core.snapshotPulls);
      final ticks = <double>[];
      final sub = r.playback.timelinePositions.listen(ticks.add);
      addTearDown(sub.cancel);

      for (var s = 1; s <= 20; s++) {
        r.decode.emitPosition(Duration(seconds: s));
      }
      await settle();

      expect(ticks.last, 20);
      expect(r.core.snapshotPulls, pullsBefore);
      expect(r.core.snapshotPulls.where((s) => s == 'mixes'), isEmpty);
    });

    test('ticks are album-timeline seconds (base + decode position)', () async {
      final r = await startedRig();
      r.core.timelineBase = 60;
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      final ticks = <double>[];
      final sub = r.playback.timelinePositions.listen(ticks.add);
      addTearDown(sub.cancel);

      // Clear post-load start gate (expected start is 0:00).
      r.decode.emitPosition(Duration.zero);
      await settle();
      ticks.clear();

      r.decode.emitPosition(const Duration(seconds: 5));
      await settle();

      expect(r.core.playerCalls, isEmpty);
      expect(ticks, [65.0]);
    });

    test('post-load near-zero ticks are not forwarded (no seekbar flicker)',
        () async {
      final r = await startedRig();
      r.core.startSeconds = 42;
      await r.playback.playMix(
        intentId: 'i1',
        mixId: 'mix-a',
        timelineSeconds: 42,
      );
      final ticks = <double>[];
      final sub = r.playback.timelinePositions.listen(ticks.add);
      addTearDown(sub.cancel);

      // Residue after setFilePath before the start seek lands.
      r.decode.emitPosition(Duration.zero);
      await settle();
      expect(ticks, isEmpty);

      r.decode.emitPosition(const Duration(seconds: 42));
      await settle();
      expect(ticks, [42.0]);
    });

    test('near-zero ticks during load are not forwarded (resume flicker)',
        () async {
      final r = await startedRig();
      r.core.startSeconds = 42;
      final loadGate = Completer<void>();
      r.decode.loadGate = loadGate.future;

      final ticks = <double>[];
      // Subscribe before play: the seekbar stays live across reloads.
      final sub = r.playback.timelinePositions.listen(ticks.add);
      addTearDown(sub.cancel);

      final play = r.playback.playMix(
        intentId: 'i1',
        mixId: 'mix-a',
        timelineSeconds: 42,
      );
      await settle();
      // setFilePath residue while decode.load is still in flight.
      r.decode.emitPosition(Duration.zero);
      await settle();
      expect(ticks, isEmpty);

      loadGate.complete();
      await play;
      await settle();
      expect(ticks, isEmpty);

      r.decode.emitPosition(const Duration(seconds: 42));
      await settle();
      expect(ticks, [42.0]);
    });
  });

  group('Mark played / Stop / Seek via Device core', () {
    test('Mark played: no mixId (Device resolves), loads the next Release',
        () async {
      final r = await startedRig();
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      final loadsBefore = r.decode.loadCalls;

      await r.player.markPlayed();

      expect(r.core.playerCalls, ['markPlayed']);
      expect(r.playback.currentMixId, 'mix-b');
      expect(r.decode.loadCalls, loadsBefore + 1);
    });

    test('Mark played with no other local Release idles instead of replaying',
        () async {
      final r = await startedRig();
      r.core.markPlayedResult = 'mix-a';
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      final loadsBefore = r.decode.loadCalls;

      await r.player.markPlayed();

      expect(r.decode.loadCalls, loadsBefore);
      expect(r.decode.playing, isFalse);
      expect(r.media.lastPlaying, isFalse);
    });

    test('Mark played hard-refreshes player, playlog, intents (not mixes)',
        () async {
      final r = await startedRig();
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      r.core.snapshotPulls.clear();

      await r.player.markPlayed();
      await settle();
      await settle();

      expect(
        r.core.snapshotPulls.toSet(),
        containsAll(['player', 'playlog', 'intents']),
      );
      expect(r.core.snapshotPulls.where((s) => s == 'mixes'), isEmpty);
    });

    test('Stop: decode idles, Device core stops, no playhead rewrite',
        () async {
      final r = await startedRig();
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      r.decode.emitPosition(const Duration(seconds: 42));
      await settle();
      r.core.playerCalls.clear();
      r.core.snapshotPulls.clear();
      r.core.playheads.clear();

      await r.player.stop();

      expect(r.core.playerCalls, ['stop']);
      expect(r.core.playheads, isEmpty);
      expect(r.decode.playing, isFalse);
      expect(r.decode.position, Duration.zero);
      expect(r.media.lastPlaying, isFalse);
      expect(r.core.snapshotPulls, containsAll(['player', 'playlog']));
    });

    test('Seek: album-timeline seconds go to Device core, player refetched',
        () async {
      final r = await startedRig();
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      r.core.playerCalls.clear();
      r.core.snapshotPulls.clear();

      await r.player.seek(75);

      expect(r.core.playerCalls, ['seek:75']);
      expect(r.core.snapshotPulls, ['player']);
    });

    test('Seek with nothing loaded is a no-op (no core call)', () async {
      final r = await startedRig();

      await r.player.seek(10);

      expect(r.core.playerCalls, isEmpty);
    });

    test('Skip hard-refreshes player title and cover without pause', () async {
      final r = await startedRig();
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      expect(r.player.state?['title'], 'Title A');
      expect(r.player.coverPath, '/tmp/cover-mix-a.jpg');
      r.core.snapshotPulls.clear();
      r.core.playerCalls.clear();

      await r.player.skip();
      await settle();
      await settle();

      expect(r.core.playerCalls, ['skip']);
      expect(r.core.snapshotPulls.toSet(), containsAll(['player', 'playlog']));
      expect(r.player.state?['title'], 'Title B');
      expect(r.player.state?['current_mix_id'], 'mix-b');
      expect(r.player.coverPath, '/tmp/cover-mix-b.jpg');
      expect(r.playback.currentMixId, 'mix-b');
    });

    test('displayTitle prefers album track when album_index is set', () async {
      final r = await startedRig();
      r.core.playerSnapshot = {
        ...r.core.playerSnapshot,
        'title': 'Album Title',
        'album_index': 1,
        'tracks': [
          {'title': 'Track One', 'duration_seconds': 60},
          {'title': 'Track Two', 'duration_seconds': 90},
        ],
      };
      r.core.emitSectionNotice('player');
      await settle();
      await settle();

      expect(r.player.displayTitle, 'Track Two');
    });

    test('verb failure surfaces an error and keeps state', () async {
      final failing = _ThrowingStopCore();
      final hub = ShellViewHub(core: failing);
      addTearDown(hub.dispose);
      final playback = ShellPlaybackController(
        core: failing,
        decode: FakeDecodePort(),
        media: FakeMediaSessionPort(),
      );
      final player =
          PlayerController(core: failing, hub: hub, playback: playback);
      addTearDown(player.dispose);

      await player.stop();

      expect(player.lastError, isA<StateError>());
    });
  });

  group('annotate on Player (pending overlay)', () {
    test('Rate shows pending stars until the hard apply lands', () async {
      final r = await startedRig();
      final gate = Completer<void>();
      r.core.rateHook = () => gate.future;

      final done = r.player.rate(5);
      await settle();
      expect(r.player.annotateMix['stars'], 5, reason: 'pending echo');
      expect(r.hub.view(ShellSection.player).pending, hasLength(1));

      r.core.playerSnapshot = {...r.core.playerSnapshot, 'stars': 5};
      gate.complete();
      await done;

      expect(r.hub.view(ShellSection.player).pending, isEmpty);
      expect(r.player.annotateMix['stars'], 5);
      expect(r.core.playerCalls, ['rate:mix-a:5']);
    });

    test('failed Rate drops pending and reports the error', () async {
      final r = await startedRig();
      r.core.rateHook = () async => throw StateError('boom');

      await r.player.rate(5);

      expect(r.hub.view(ShellSection.player).pending, isEmpty);
      expect(r.player.annotateMix['stars'], 2);
      expect(r.player.lastError, isA<StateError>());
    });

    test('Reject pends as rejected, advances next, then clears on hard apply',
        () async {
      final r = await startedRig();
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      final gate = Completer<void>();
      r.core.rejectHook = () => gate.future;
      r.core.snapshotPulls.clear();

      final done = r.player.reject();
      await settle();
      expect(r.player.annotateMix['rejected'], true);

      gate.complete();
      await done;

      expect(r.hub.view(ShellSection.player).pending, isEmpty);
      expect(r.core.playerCalls, ['rejectAndContinue']);
      expect(r.core.playerCalls, isNot(contains('skip')));
      expect(r.core.playerCalls, isNot(contains('reject:mix-a')));
      // Player hard-refresh awaited; mixes/playlog kicked without blocking.
      expect(r.core.snapshotPulls, contains('player'));
      expect(r.playback.currentMixId, 'mix-b');
    });

    test('Reject loads next before playlog hard refresh finishes', () async {
      final r = await startedRig();
      await r.playback.playMix(intentId: 'i1', mixId: 'mix-a');
      final playlogGate = Completer<CoreJson>();
      r.core.snapshotHooks['playlog'] = () => playlogGate.future;
      r.core.snapshotPulls.clear();

      final done = r.player.reject();
      await settle();
      // Next Release already loaded while the unawaited playlog pull is gated.
      expect(r.playback.currentMixId, 'mix-b');
      expect(r.core.playerCalls, ['rejectAndContinue']);
      expect(done, completes);

      playlogGate.complete({'intent_id': 'i1', 'items': <CoreJson>[]});
      await done;
    });

    test('Tag goes to Device core and hard-refreshes player + playlog',
        () async {
      final r = await startedRig();
      r.core.snapshotPulls.clear();

      await r.player.tag('chill');
      await settle();
      await settle();

      expect(r.core.playerCalls, ['tag:mix-a:chill']);
      expect(r.core.snapshotPulls.toSet(), containsAll(['player', 'playlog']));
      expect(r.core.snapshotPulls.where((s) => s == 'mixes'), isEmpty);
    });

    test('Untag hard-refreshes player + playlog', () async {
      final r = await startedRig();
      r.core.snapshotPulls.clear();

      await r.player.untag('chill');
      await settle();
      await settle();

      expect(r.core.mutationCalls, ['untag:mix-a:chill']);
      expect(r.core.snapshotPulls.toSet(), containsAll(['player', 'playlog']));
      expect(r.core.snapshotPulls.where((s) => s == 'mixes'), isEmpty);
    });
  });

  barTests();

  group('annotate kit gaps on Player (UI-ACTIONS matrix)', () {
    Widget kit({required Future<void> Function()? onUnreject}) => MaterialApp(
          home: Scaffold(
            body: AnnotateKit(
              mix: const {'rejected': true, 'stars': 3, 'tags': <String>[]},
              onRate: (_) async {},
              onTag: (_) async {},
              onReject: () async {},
              onUnreject: onUnreject,
            ),
          ),
        );

    testWidgets('Player: Reject only, no Un-reject without a callback',
        (tester) async {
      await tester.pumpWidget(kit(onUnreject: null));
      expect(find.text('Un-reject'), findsNothing);
    });

    testWidgets('Playlog / Catalog pass onUnreject and keep Un-reject',
        (tester) async {
      await tester.pumpWidget(kit(onUnreject: () async {}));
      expect(find.text('Un-reject'), findsOneWidget);
    });
  });
}

void barTests() {
  group('PlayerBar via ShellViewHubScope', () {
    testWidgets('paints title from the scoped hub and follows notices',
        (tester) async {
      final r = Rig();
      addTearDown(r.dispose);
      await tester.runAsync(() async {
        await r.hub.attach();
        await settle();
      });
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: r.hub,
          child: MaterialApp(
            home: Scaffold(
              body: PlayerBar(core: r.core, playback: r.playback),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.pump();

      expect(find.text('Title A'), findsOneWidget);
      // Playing: Mark played (not Stop); Pause (not Play).
      expect(find.byTooltip('Mark played'), findsOneWidget);
      expect(find.byTooltip('Stop'), findsNothing);
      expect(find.byTooltip('Pause'), findsOneWidget);

      r.core.playerSnapshot = {...r.core.playerSnapshot, 'title': 'Title B'};
      await tester.runAsync(() async {
        r.core.emitSectionNotice('player');
        await settle();
        await settle();
      });
      await tester.pump();

      expect(find.text('Title B'), findsOneWidget);
    });

    testWidgets('remote listening paints status and blue peer Pause',
        (tester) async {
      final r = Rig();
      addTearDown(r.dispose);
      r.core.playerSnapshot = {
        ...r.core.playerSnapshot,
        'playing': false,
        'listening_mode': 'playing',
        'listening_device_id': 'mac-device',
        'listening_device_name': 'Mac',
        'position_seconds': 30,
      };
      r.core.peers = [
        {
          'id': 'mac-device',
          'name': 'Mac',
          'locator': 'https://127.0.0.1:1',
          'status': 'online',
        },
      ];
      await tester.runAsync(() async {
        await r.core.start();
        await r.hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
        await r.hub.requestRefresh(ShellSection.peers, ApplyStrength.hard);
      });
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: r.hub,
          child: MaterialApp(
            home: Scaffold(
              body: PlayerBar(core: r.core, playback: r.playback),
            ),
          ),
        ),
      );
      // PlayerBar builds its own controller; wait for deviceId + hub apply.
      await tester.runAsync(settle);
      await tester.pump();
      await tester.runAsync(() async {
        r.core.emitSectionNotice('player');
        r.core.emitSectionNotice('peers');
        await settle();
        await settle();
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('remote-listening-status')), findsOneWidget);
      expect(find.text('playing on Mac'), findsOneWidget);
      expect(find.byTooltip('Pause on peer'), findsOneWidget);
      expect(find.byTooltip('Play here'), findsOneWidget);
      expect(find.byTooltip('Mark played on peer'), findsOneWidget);
      expect(find.byTooltip('Skip on peer'), findsOneWidget);
      expect(find.byTooltip('Stop'), findsNothing);
      expect(find.byTooltip('Mark played'), findsNothing);
      expect(
        r.core.playerCalls.where((c) => c.startsWith('peerPlayhead:')),
        isEmpty,
      );

      await tester.pump(const Duration(seconds: 3));
      expect(
        r.core.playerCalls.where((c) => c.startsWith('peerPlayhead:')),
        isEmpty,
        reason: 'no live peerPlayhead poll while remote listening',
      );

      await tester.tap(find.byTooltip('Pause on peer'));
      await tester.runAsync(settle);
      await tester.pump();
      expect(r.core.playerCalls, contains('peerPause:mac-device'));
      expect(
        r.core.playerCalls.where((c) => c.startsWith('peerPlayhead:')),
        isEmpty,
      );

      await tester.tap(find.byTooltip('Mark played on peer'));
      await tester.runAsync(settle);
      await tester.pump();
      expect(r.core.playerCalls, contains('peerMarkPlayed:mac-device'));
      expect(r.core.playerCalls, isNot(contains('markPlayed')));

      await tester.tap(find.byTooltip('Skip on peer'));
      await tester.runAsync(settle);
      await tester.pump();
      expect(r.core.playerCalls, contains('peerSkip:mac-device'));
    });

    testWidgets('offline remote peer shows grey played-on and Stop',
        (tester) async {
      final r = Rig();
      addTearDown(r.dispose);
      r.core.playerSnapshot = {
        ...r.core.playerSnapshot,
        'playing': false,
        'listening_mode': 'playing',
        'listening_device_id': 'droid-device',
        'listening_device_name': 'Droid',
        'position_seconds': 30,
      };
      r.core.peers = [
        {
          'id': 'droid-device',
          'name': 'Droid',
          'locator': 'https://127.0.0.1:1',
          'status': 'offline',
        },
      ];
      await tester.runAsync(() async {
        await r.core.start();
        await r.hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
        await r.hub.requestRefresh(ShellSection.peers, ApplyStrength.hard);
      });
      await tester.pumpWidget(
        ShellViewHubScope(
          hub: r.hub,
          child: MaterialApp(
            home: Scaffold(
              body: PlayerBar(core: r.core, playback: r.playback),
            ),
          ),
        ),
      );
      await tester.runAsync(settle);
      await tester.pump();
      await tester.runAsync(() async {
        r.core.emitSectionNotice('player');
        r.core.emitSectionNotice('peers');
        await settle();
        await settle();
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('played on Droid (offline)'), findsOneWidget);
      expect(find.byTooltip('Stop'), findsOneWidget);
      expect(find.byTooltip('Pause on peer'), findsNothing);
    });
  });
}

class _ThrowingStopCore extends PlayerCore {
  @override
  Future<void> stopPlayback() async => throw StateError('stop failed');
}
