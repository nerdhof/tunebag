import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';

void main() {
  test('play path arms transport and loads decode', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    // Metadata refreshes after decode.play (host-queue friendly).
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(core.beginTransportCalls, 1);
    expect(decode.loadCalls, 1);
    expect(media.lastMetadata?.id, 'mix-a');
    expect(media.lastMetadata?.title, 'Test Mix');
    expect(media.lastMetadata?.album, 'Test Mix');
    expect(media.lastMetadata?.artworkPath, '/tmp/covers/mix-a');
    expect(media.lastPlaying, isTrue);
  });

  test('an armed load starts decode where core armed, not where Shell guessed',
      () async {
    final core = FakePlaybackCoreClient()
      ..lastReportedPlayhead = 12.0
      // Core took over from a live Peer.
      ..armedPositionSeconds = 97.5;
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );

    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

    expect(decode.loadCalls, 1);
    expect(decode.loadedStart, 97.5);
    expect(core.peerPlayheadCalls, isEmpty);
    expect(core.reportPlayheadCalls, 0);
  });

  test('paused ▶ is resumeListening, decoding the position core returned',
      () async {
    final core = FakePlaybackCoreClient()
      ..listeningMode = 'paused'
      ..listeningDeviceId = 'mac-device'
      ..lastReportedPlayhead = 97.5;
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );

    // OS ▶ and Player ▶ both land here.
    await controller.listen.resume();

    expect(core.resumeListeningCalls, 1);
    expect(core.beginTransportCalls, 0);
    expect(decode.loadedStart, 97.5);
    expect(core.peerPlayheadCalls, isEmpty);
    expect(core.reportPlayheadCalls, 0);
  });

  test('only an explicit start is sent to core as positionSeconds', () async {
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final controller = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    await controller.seek(70); // other track file → reload

    expect(core.beginTransportStarts, [
      (positionSeconds: null, holdPlayhead: false),
      (positionSeconds: 70.0, holdPlayhead: false),
    ]);
  });

  test('OS ▶ on an unpaused Current asks core to hold the Playhead', () async {
    final core = FakePlaybackCoreClient()
      ..listeningMode = 'playing'
      ..lastReportedPlayhead = 42.0;
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );

    await controller.resumeOrPlayCurrent();

    expect(core.beginTransportStarts, [
      (positionSeconds: null, holdPlayhead: true),
    ]);
    expect(decode.loadedStart, 42.0);
  });

  test('the outgoing source cannot report a playhead while core arms',
      () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero); // clear post-load start gate
    await Future<void>.delayed(Duration.zero);

    final gate = Completer<void>();
    core.beginTransportGate = gate.future;
    final switching = controller.playMix(intentId: 'intent-1', mixId: 'mix-b');
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final before = core.reportPlayheadCalls;
    decode.emitPosition(const Duration(seconds: 33)); // still mix-a audio
    await Future<void>.delayed(Duration.zero);

    expect(core.reportPlayheadCalls, before);
    gate.complete();
    await switching;
  });

  test('OS ▶ soft-returns when core refuses the paused-resume', () async {
    final core = FakePlaybackCoreClient()
      ..listeningMode = 'paused'
      ..throwOnResumeListening = PlatformException(
        code: 'INVOKE_FAILED',
        message: 'mix has no local file',
      );
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );
    await controller.bindMediaHandlers();

    await media.onPlay!();

    expect(core.resumeListeningCalls, 1);
    expect(decode.loadCalls, 0);
    expect(media.lastPlaying, isFalse);
  });

  test('paused ▶ still throws when the Device core is not started', () async {
    final core = FakePlaybackCoreClient()
      ..listeningMode = 'paused'
      ..throwOnResumeListening = PlatformException(code: 'NOT_STARTED');
    final controller = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );

    await expectLater(
      controller.listen.resume(),
      throwsA(isA<PlatformException>()),
    );
  });

  test('rapid playMix loads the latest wanted mix', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final gate = Completer<void>();
    core.playablePathGate = gate.future;
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    final first = controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    await Future<void>.delayed(Duration.zero);
    final second = controller.playMix(intentId: 'intent-1', mixId: 'mix-b');
    gate.complete();
    await Future.wait([first, second]);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(controller.currentMixId, 'mix-b');
    expect(decode.loadCalls, greaterThanOrEqualTo(1));
    expect(core.lastPlayMixId, 'mix-b');
  });

  test('playIntent loads what core chose without arming transport twice',
      () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    final message = await controller.playIntent(intentId: 'intent-1');

    expect(message, isNull);
    expect(core.playIntentCalls, [(intentId: 'intent-1', mixId: null)]);
    expect(core.beginTransportCalls, 0);
    expect(decode.loadCalls, 1);
    expect(controller.currentMixId, 'mix-a');
    expect(media.lastPlaying, isTrue);
  });

  test('playIntent with nothing local stays stopped and returns the message',
      () async {
    final core = FakePlaybackCoreClient()
      ..playIntentResult = {
        'mixId': 'head',
        'intentId': 'intent-1',
        'playing': false,
        'positionSeconds': 0.0,
        'message': 'Release not local on this Device yet',
      };
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    final message = await controller.playIntent(intentId: 'intent-1');

    expect(message, contains('not local'));
    expect(decode.loadCalls, 0);
    expect(media.lastPlaying, isFalse);
  });

  test('playMix sets Now Playing before decode.play completes', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final playGate = Completer<void>();
    decode.playGate = playGate.future;
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    final playFuture = controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    // Still blocked on decode.play, but Now Playing must already say playing.
    expect(media.lastPlaying, isTrue);
    expect(decode.playing, isTrue);
    expect(playGate.isCompleted, isFalse);

    playGate.complete();
    await playFuture;
  });

  test('throttled position ticks report playhead', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(const Duration(seconds: 1));
    decode.emitPosition(const Duration(seconds: 2));
    await Future<void>.delayed(Duration.zero);

    expect(core.reportPlayheadCalls, greaterThanOrEqualTo(2));
  });

  test('default throttle skips mid-play durable commits within 15m', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
      playheadTickThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    final afterPlay = core.reportPlayheadCalls;
    // First tick always durable-commits (no prior flush timestamp).
    decode.emitPosition(const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);
    expect(core.reportPlayheadCalls, afterPlay + 1);
    final afterFirst = core.reportPlayheadCalls;
    final ticksBefore = core.tickPlayheadCalls;
    // Further ticks inside the 15m window tick live, not the Event log.
    decode.emitPosition(const Duration(seconds: 2));
    decode.emitPosition(const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);
    expect(core.reportPlayheadCalls, afterFirst);
    expect(core.tickPlayheadCalls, greaterThan(ticksBefore));
    expect(core.lastTickedPlayhead, 3.0);
  });

  test('pause force-flushes playhead despite throttle', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);
    final beforePause = core.reportPlayheadCalls;
    await controller.pause();
    expect(core.reportPlayheadCalls, greaterThan(beforePause));
  });

  test('media next hard-Skips when soft seek would pass the end', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );
    await controller.bindMediaHandlers();
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

    await media.simulateNext();

    // Mix is 120s; +5 min exceeds the end → hard Skip.
    expect(core.skipCalls, 1);
    expect(core.pauseCalls, 0);
    expect(decode.loadCalls, 2);
    expect(core.lastSkipIntentId, 'intent-1');
  });

  test('media next soft-seeks to next album track', () async {
    final core = FakePlaybackCoreClient()
      ..softSkipTargetSeconds = 60
      ..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );
    await controller.bindMediaHandlers();
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    decode.emitPosition(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    await media.simulateNext();

    expect(core.skipCalls, 0);
    expect(core.lastSeekSeconds, 60);
  });

  test('second media next within arm window hard-Skips', () async {
    final core = FakePlaybackCoreClient()
      ..softSkipTargetSeconds = 60
      ..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );
    await controller.bindMediaHandlers();
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    decode.emitPosition(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    await media.simulateNext();
    expect(core.skipCalls, 0);
    expect(core.lastSeekSeconds, 60);

    await media.simulateNext();
    expect(core.skipCalls, 1);
    expect(core.lastSkipIntentId, 'intent-1');
  });

  test('Skip hands core the live playhead, then seeks where core says',
      () async {
    final core = FakePlaybackCoreClient()..softSkipTargetSeconds = 77;
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
      // No mid-play tick of its own: only Skip can bring core up to 42s.
      playheadTickThrottle: const Duration(hours: 1),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(seconds: 42));
    await Future<void>.delayed(Duration.zero);
    expect(core.tickPlayheadCalls, 0);

    await controller.skip();

    expect(core.playheadWhenAskedForTarget, 42);
    expect(core.lastSeekSeconds, 77);
    expect(core.skipCalls, 0);
    expect(controller.softSkipChrome.value.isArmed, isTrue);
  });

  test('Skip with nothing loaded does not tick a playhead core has not armed',
      () async {
    final core = FakePlaybackCoreClient();
    final controller = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );
    await controller.selectIntent('intent-1');

    await controller.skip();

    expect(core.tickPlayheadCalls, 0);
    expect(core.skipCalls, 1);
  });

  test('Skip after an advance that stopped decode does not tick', () async {
    final core = FakePlaybackCoreClient()
      ..advanceReply = const AdvanceReply(mixId: null, playing: false);
    final controller = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    await controller.markPlayed();
    core.tickPlayheadCalls = 0;

    await controller.skip();

    expect(core.tickPlayheadCalls, 0);
  });

  test('skip in first 10s seeks to stale bookmark despite early ticks', () async {
    final core = FakePlaybackCoreClient()
      ..bookmarkSeconds = 42.5
      ..softSkipTargetSeconds = 42.5
      ..mixDurationSeconds = 600
      ..playableResult = const PlayablePathResult.ready(
        path: '/tmp/mix.m4a',
        startSeconds: 0,
      );
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      // Would otherwise flush every tick and wipe bookmark_seconds in the fake.
      playheadThrottle: Duration.zero,
    );
    await controller.bindMediaHandlers();
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);

    // Early ticks must not have overwritten the stale bookmark in core.
    expect(core.bookmarkSeconds, 42.5);
    expect(core.reportPlayheadCalls, 0);
    expect(controller.softSkipBookmarkSeconds, 42.5);
    expect(controller.softSkipChrome.value.bookmarkCue, isTrue);
    expect(controller.softSkipChrome.value.isArmed, isFalse);

    await media.simulateNext();

    expect(core.skipCalls, 0);
    expect(core.lastSeekSeconds, 42.5);
    expect(controller.softSkipBookmarkSeconds, isNull);
    expect(controller.softSkipChrome.value.isArmed, isTrue);
    expect(controller.softSkipChrome.value.bookmarkCue, isFalse);
  });

  test('soft Skip arms chrome then clears after arm window', () async {
    final core = FakePlaybackCoreClient()
      ..softSkipTargetSeconds = 315
      ..playableResult = const PlayablePathResult.ready(
        path: '/tmp/mix.m4a',
        startSeconds: 0,
      );
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.bindMediaHandlers();
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(seconds: 15));
    await Future<void>.delayed(Duration.zero);

    await media.simulateNext();
    expect(core.lastSeekSeconds, 315);
    expect(core.skipCalls, 0);
    expect(controller.softSkipChrome.value.isArmed, isTrue);

    await Future<void>.delayed(softSkipArmWindow + const Duration(milliseconds: 50));
    expect(controller.softSkipChrome.value.isArmed, isFalse);
  });

  test('force flush near 0 does not wipe sticky bookmark', () async {
    final core = FakePlaybackCoreClient()
      ..bookmarkSeconds = 42.5
      ..mixDurationSeconds = 600
      ..playableResult = const PlayablePathResult.ready(
        path: '/tmp/mix.m4a',
        startSeconds: 0,
      );
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.bindMediaHandlers();
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    await controller.pause();

    expect(controller.softSkipBookmarkSeconds, 42.5);
    expect(core.bookmarkSeconds, 42.5);
    expect(core.reportPlayheadCalls, 0);
  });

  test('a sub-second core value is no bookmark: early ticks still commit',
      () async {
    final core = FakePlaybackCoreClient()
      ..bookmarkSeconds = 0.5
      ..mixDurationSeconds = 600
      ..playableResult = const PlayablePathResult.ready(
        path: '/tmp/mix.m4a',
        startSeconds: 0,
      );
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(controller.softSkipBookmarkSeconds, isNull);
    expect(core.reportPlayheadCalls, 1);
  });

  test('markPlayed uses mesh Current when local decode id is unset', () async {
    final core = FakePlaybackCoreClient()
      ..lastPlayMixId = 'mix-a'
      ..advanceReply = const AdvanceReply(mixId: 'mix-b', playing: true);
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    // Cold: Intent known, no local load — mesh still has a Current.
    await controller.selectIntent('intent-1');
    expect(controller.currentMixId, isNull);

    await controller.markPlayed();

    expect(controller.currentMixId, 'mix-b');
    expect(decode.loadCalls, 1);
    expect(core.lastMarkPlayedIntentId, 'intent-1');
  });

  // The Playlog's skipCurrent reaches the Skip verb through this method.
  test('skip() is soft-first, then hard Skip inside the arm window', () async {
    final core = FakePlaybackCoreClient()..softSkipTargetSeconds = 300;
    final controller = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

    await controller.skip();
    expect(core.lastSeekSeconds, 300);
    expect(core.skipCalls, 0);

    await controller.skip();
    expect(core.skipCalls, 1);
  });

  test('natural end onto a Current this Device cannot decode stops and keeps it',
      () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    core.releaseEndResult = {
      'outcome': 'idle',
      'mixId': 'mix-not-local',
      'positionSeconds': 0.0,
    };

    await controller.onNaturalEnd();

    expect(decode.playing, isFalse);
    expect(decode.loadCalls, 1);
    expect(media.lastPlaying, isFalse);
    expect(controller.currentMixId, 'mix-not-local');
  });

  // Every advance reply reaches decode through the one transport path.
  for (final (verb, advance)
      in <(String, Future<void> Function(ShellPlaybackController))>[
    ('Mark played', (c) => c.markPlayed()),
    ('Reject', (c) => c.rejectAndContinue()),
    ('hard Skip', (c) => c.skip()), // 120s Mix: no room to soft-seek
  ]) {
    test('$verb decodes what core armed without arming again', () async {
      final core = FakePlaybackCoreClient()
        ..advanceReply = const AdvanceReply(mixId: 'mix-b', playing: true);
      final decode = FakeDecodePort();
      final media = FakeMediaSessionPort();
      final controller = ShellPlaybackController(
        core: core,
        decode: decode,
        media: media,
      );
      await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

      await advance(controller);

      expect(core.beginTransportCalls, 1); // only the initial playMix
      expect(decode.loadCalls, 2);
      expect(controller.currentMixId, 'mix-b');
      expect(media.lastPlaying, isTrue);
    });

    for (final head in <String?>['mix-not-local', null]) {
      test('$verb stops on a reply that is not playing (Current: $head)',
          () async {
        final core = FakePlaybackCoreClient()
          ..advanceReply = AdvanceReply(mixId: head, playing: false);
        final decode = FakeDecodePort();
        final media = FakeMediaSessionPort();
        final controller = ShellPlaybackController(
          core: core,
          decode: decode,
          media: media,
        );
        await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

        await advance(controller);

        expect(decode.loadCalls, 1);
        expect(decode.playing, isFalse);
        expect(media.lastPlaying, isFalse);
        expect(controller.currentMixId, head);
      });
    }
  }

  test('natural end decodes the next Release core armed', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    core.releaseEndResult = {
      'outcome': 'release_continue',
      'mixId': 'mix-b',
      'positionSeconds': 0.0,
    };

    await controller.onNaturalEnd();

    expect(core.beginTransportCalls, 1);
    expect(decode.loadCalls, 2);
    expect(controller.currentMixId, 'mix-b');
  });

  test('pause after a stopped natural end does not end the Release twice',
      () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero); // clear post-load start gate
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(milliseconds: 119900));
    await Future<void>.delayed(Duration.zero);
    core.releaseEndResult = {
      'outcome': 'idle',
      'mixId': null,
      'positionSeconds': 0.0,
    };
    await controller.onNaturalEnd();

    await controller.pause();

    expect(core.reportReleaseEndCalls, 1);
  });

  test('inbound remote play decodes where core armed', () async {
    final core = FakePlaybackCoreClient()
      ..lastPlayMixId = 'mix-b'
      ..lastReportedPlayhead = 30.0;
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    await controller.selectIntent('intent-1');

    await controller.resumeFromCoreArm();

    expect(core.beginTransportCalls, 0);
    expect(decode.loadedStart, 30.0);
    expect(controller.currentMixId, 'mix-b');
  });

  test('inbound remote play seeks when the same mix is already loaded', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    // Yield-style silence: core stays playing (inbound peerPlay already armed).
    await controller.pauseDecodeOnly();
    core.lastReportedPlayhead = 97.5;
    expect(controller.currentMixId, 'mix-a');

    await controller.resumeFromCoreArm();

    expect(core.beginTransportCalls, 1); // loadArmed does not re-arm
    expect(decode.loadedStart, 97.5);
    expect(controller.currentMixId, 'mix-a');
  });

  test('a not-playing playIntent reply stops what was decoding', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    core.playIntentResult = {
      'mixId': 'head',
      'intentId': 'intent-1',
      'playing': false,
      'positionSeconds': 0.0,
      'message': 'Release not local on this Device yet',
    };

    await controller.playIntent(intentId: 'intent-1');

    expect(decode.playing, isFalse);
    expect(decode.loadCalls, 1);
    expect(controller.currentMixId, 'head');
  });

  test('decode completedStream advances via natural end', () async {
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    expect(decode.loadCalls, 1);

    decode.emitPosition(Duration.zero); // clear post-load start gate
    await Future<void>.delayed(Duration.zero);
    decode.emitCompleted();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(core.reportReleaseEndCalls, 1);
    expect(decode.loadCalls, 2);
    expect(media.lastPlaying, isTrue);
    expect(media.lastMetadata?.id, 'album-a#2');
    expect(media.lastMetadata?.title, 'Track 2');
    expect(media.lastMetadata?.album, 'Test Mix');
    expect(media.lastMetadata?.trackNumber, 2);
    expect(media.lastMetadata?.trackCount, 3);
    expect(media.lastMetadata?.artworkPath, '/tmp/covers/album-a');
  });

  test('natural end advances even when core playing is false', () async {
    final core = FakePlaybackCoreClient()
      ..albumAdvanceMode = true
      ..forcePlayingFalseAfterEnd = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');

    await controller.onNaturalEnd();

    expect(core.reportReleaseEndCalls, 1);
    expect(decode.loadCalls, 2);
    expect(core.lastPlayableTimelineBase, 60);
    expect(media.lastPlaying, isTrue);
  });

  test('pause during natural end is ignored', () async {
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    // Hold reportReleaseEnd so pause can race while _ending is true.
    final gate = Completer<void>();
    core.reportReleaseEndGate = gate.future;
    final ending = controller.onNaturalEnd();
    await Future<void>.delayed(Duration.zero);
    await controller.pause();
    expect(core.pauseCalls, 0);
    gate.complete();
    await ending;
    expect(decode.loadCalls, 2);
  });

  test('pause near decode end advances album via natural end', () async {
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    decode.setDuration(const Duration(seconds: 60));
    decode.emitPosition(Duration.zero); // clear post-load start gate
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(milliseconds: 59800));
    await Future<void>.delayed(Duration.zero);

    await controller.pause();

    expect(core.reportReleaseEndCalls, 1);
    expect(core.pauseCalls, 0);
    expect(decode.loadCalls, 2);
    expect(media.lastPlaying, isTrue);
  });

  test('completed during load still advances after load finishes', () async {
    // macOS dogfood: resume/reload near track end → completed fires while
    // _loading=true, is ignored, and processingState never re-emits completed.
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    expect(decode.loadCalls, 1);

    final loadGate = Completer<void>();
    decode
      ..loadGate = loadGate.future
      ..emitCompletedWhileLoadGated = true
      ..setDuration(const Duration(seconds: 60));

    // Reload same track near end (resume / seek shape) while gated.
    final reload = controller.playMix(
      intentId: 'intent-1',
      mixId: 'album-a',
      timelineSeconds: 59.8,
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    loadGate.complete();
    await reload;
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(core.reportReleaseEndCalls, 1);
    expect(decode.loadCalls, greaterThanOrEqualTo(2));
    expect(media.lastPlaying, isTrue);
    expect(media.lastMetadata?.title, 'Track 2');
  });

  test('previousRestore loads what core restored without arming twice',
      () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    final message = await controller.previousRestore(mixId: 'mix-old');

    expect(message, isNull);
    expect(core.previousRestoreCalls, ['mix-old']);
    expect(core.beginTransportCalls, 0);
    expect(decode.loadCalls, 1);
    expect(controller.currentMixId, 'mix-old');
    expect(controller.intentId, 'intent-1');
    expect(media.lastPlaying, isTrue);
  });

  test('media previous restores the retained previous from playerState',
      () async {
    final core = FakePlaybackCoreClient()
      ..retainedPrevious = {'mix_id': 'mix-prev', 'playable': true};
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );
    await controller.bindMediaHandlers();
    await controller.selectIntent('intent-1');
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

    await media.simulatePrevious();

    expect(core.previousRestoreCalls, ['mix-prev']);
    expect(core.playlogCalls, 0);
    expect(core.beginTransportCalls, 1); // only the initial playMix
    expect(decode.loadedPath, isNotNull);
    expect(controller.currentMixId, 'mix-prev');
  });

  for (final (name, cushion) in <(String, Map<String, dynamic>?)>[
    ('there is no cushion', null),
    ('the cushion is not playable', {'mix_id': 'mix-prev', 'playable': false}),
  ]) {
    test('media previous restarts the current Release at 0 when $name',
        () async {
      final core = FakePlaybackCoreClient()..retainedPrevious = cushion;
      final decode = FakeDecodePort();
      final media = FakeMediaSessionPort();
      final controller = ShellPlaybackController(
        core: core,
        decode: decode,
        media: media,
      );
      await controller.bindMediaHandlers();
      await controller.playMix(
        intentId: 'intent-1',
        mixId: 'mix-a',
        timelineSeconds: 42,
      );

      await media.simulatePrevious();

      expect(core.previousRestoreCalls, isEmpty);
      expect(core.playlogCalls, 0);
      expect(core.beginTransportCalls, 2);
      expect(decode.position, Duration.zero);
      expect(controller.currentMixId, 'mix-a');
    });
  }

  test('decode load failure leaves player idle', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort()
      ..throwOnLoad = Exception('(-11828) Cannot Open');
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

    expect(decode.loadCalls, 1);
    expect(core.beginTransportCalls, 1);
    expect(core.pauseCalls, 1);
    expect(decode.playing, isFalse);
    expect(media.lastPlaying, isFalse);
    expect(media.lastMetadata, isNull);
  });

  test('album track missing leaves idle without skip or beginTransport', () async {
    final core = FakePlaybackCoreClient()
      ..playableResult =
          const PlayablePathResult.notReady('album track missing: /tmp/t.bin');
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');

    expect(core.playablePathCalls, 1);
    expect(core.beginTransportCalls, 0);
    expect(core.skipCalls, 0);
    expect(decode.loadCalls, 0);
    expect(media.lastPlaying, isFalse);
  });

  test('missing local file leaves player idle without beginTransport', () async {
    final core = FakePlaybackCoreClient()
      ..playableResult = const PlayablePathResult.notReady('mix has no local file');
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

    // A cache miss never skips (Skip is an immediate sticky Skipped now).
    expect(core.playablePathCalls, 1);
    expect(core.skipCalls, 0);
    expect(core.beginTransportCalls, 0);
    expect(decode.loadCalls, 0);
    expect(decode.playing, isFalse);
    expect(media.lastPlaying, isFalse);
  });

  test('beginTransport failure leaves player idle', () async {
    final core = FakePlaybackCoreClient()
      ..throwOnBeginTransport = Exception('mix has no local file');
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

    expect(decode.loadCalls, 0);
    expect(core.beginTransportCalls, 1);
    expect(media.lastPlaying, isFalse);
  });

  test('onAppQuit stops decode without skip', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');

    await controller.onAppQuit();

    expect(decode.playing, isFalse);
    expect(core.skipCalls, 0);
  });

  test('album natural end advances track without marking release played', () async {
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    expect(decode.loadCalls, 1);

    decode.emitPosition(Duration.zero); // clear post-load start gate
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(seconds: 60));
    await Future<void>.delayed(Duration.zero);
    expect(core.lastReportedPlayhead, 60);

    await controller.onNaturalEnd();

    expect(core.reportReleaseEndCalls, 1);
    expect(decode.loadCalls, 2);
    expect(core.lastPlayableTimelineBase, 60);
    expect(media.lastPlaying, isTrue);
  });

  test('playhead reports album timeline base plus decode position', () async {
    final core = FakePlaybackCoreClient()
      ..playableResult = const PlayablePathResult.ready(
        path: '/tmp/album/t2.bin',
        startSeconds: 10,
        timelineBaseSeconds: 60,
      );
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(
      intentId: 'intent-1',
      mixId: 'album-a',
      timelineSeconds: 70,
    );
    // Fake playablePath maps timelineSeconds → startSeconds (70 here).
    decode.emitPosition(const Duration(seconds: 70)); // clear post-load start gate
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(seconds: 15));
    await Future<void>.delayed(Duration.zero);

    expect(core.lastReportedPlayhead, 75);
  });

  test('media seek maps file scrub to album timeline seek', () async {
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );
    await controller.bindMediaHandlers();
    // Track 2: base 60, file start 10.
    await controller.playMix(
      intentId: 'intent-1',
      mixId: 'album-a',
      timelineSeconds: 70,
    );
    expect(media.lastPosition, const Duration(seconds: 10));

    // OS scrubber is file-relative; 10s into track 2 → album 70.
    await media.simulateSeek(const Duration(seconds: 10));

    expect(media.seekCalls, 1);
    expect(core.lastSeekSeconds, 70);
  });

  test('mid-track load publishes file-relative OS position', () async {
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );

    // Track 2 at album 70 → file start 10, base 60.
    await controller.playMix(
      intentId: 'intent-1',
      mixId: 'album-a',
      timelineSeconds: 70,
    );

    expect(media.lastPlaying, isTrue);
    // File offset 10 — not album timeline 70.
    expect(media.lastPosition, const Duration(seconds: 10));
  });

  test('pause publishes current file position to OS', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(seconds: 42));
    await Future<void>.delayed(Duration.zero);

    await controller.pause();

    expect(media.lastPlaying, isFalse);
    expect(media.lastPosition, const Duration(seconds: 42));
  });

  test('seek across album track reloads decode', () async {
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    expect(decode.loadCalls, 1);

    await controller.seek(70);

    expect(decode.loadCalls, 2);
    expect(core.lastSeekSeconds, 70);
    expect(core.lastPlayableTimelineBase, 60);
  });

  test('same-file seek while playing pause-seek-plays decode', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero); // clear post-load start gate
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(seconds: 10));
    await Future<void>.delayed(Duration.zero);
    final corePausesBefore = core.pauseCalls;
    final loadCallsBefore = decode.loadCalls;

    await controller.seek(45);

    expect(core.lastSeekSeconds, 45);
    expect(decode.seekCalls, 1);
    expect(decode.position, const Duration(seconds: 45));
    expect(decode.playing, isTrue);
    expect(media.lastPlaying, isTrue);
    expect(media.lastPosition, const Duration(seconds: 45));
    expect(core.lastReportedPlayhead, 45);
    expect(decode.loadCalls, loadCallsBefore);
    expect(core.pauseCalls, corePausesBefore);
    expect(decode.pauseCalls, greaterThanOrEqualTo(1));
  });

  test('same-file seek while paused stays paused', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final media = FakeMediaSessionPort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: media,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    await decode.pause();
    expect(decode.playing, isFalse);

    await controller.seek(30);

    expect(decode.seekCalls, 1);
    expect(decode.position, const Duration(seconds: 30));
    expect(decode.playing, isFalse);
    expect(decode.loadCalls, 1);
  });

  test('stale high position after load does not skip album tracks', () async {
    // BT disconnect / route change: prior playhead still emits (e.g. 30min into
    // a mix) after the next shorter file loads → looked "near end" and raced
    // the whole album.
    final core = FakePlaybackCoreClient()..albumAdvanceMode = true;
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'album-a');
    decode.setDuration(const Duration(seconds: 60));

    decode.emitPosition(const Duration(seconds: 1800));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(core.reportReleaseEndCalls, 0);
    expect(decode.loadCalls, 1);

    decode.emitCompleted();
    await Future<void>.delayed(Duration.zero);
    expect(core.reportReleaseEndCalls, 0);

    decode.emitPosition(const Duration(seconds: 1));
    await Future<void>.delayed(Duration.zero);
    expect(core.reportReleaseEndCalls, 0);
    expect(core.lastReportedPlayhead, 1);
  });

  test('stale position ticks during seek do not clobber playhead', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final controller = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
      playheadThrottle: Duration.zero,
    );
    await controller.playMix(intentId: 'intent-1', mixId: 'mix-a');
    decode.emitPosition(Duration.zero); // clear post-load start gate
    await Future<void>.delayed(Duration.zero);
    decode.emitPosition(const Duration(seconds: 10));
    await Future<void>.delayed(Duration.zero);

    final seekGate = Completer<void>();
    decode.seekGate = seekGate.future;
    final seekFuture = controller.seek(45);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    decode.emitPosition(const Duration(seconds: 12));
    await Future<void>.delayed(Duration.zero);

    expect(core.lastReportedPlayhead, isNot(12));

    seekGate.complete();
    await seekFuture;
    await Future<void>.delayed(Duration.zero);

    expect(core.lastReportedPlayhead, 45);
    expect(decode.playing, isTrue);
  });
}

class FakePlaybackCoreClient implements PlaybackCoreClient {
  int beginTransportCalls = 0;
  int playablePathCalls = 0;
  int tickPlayheadCalls = 0;
  int reportPlayheadCalls = 0;
  int reportReleaseEndCalls = 0;
  int skipCalls = 0;
  int pauseCalls = 0;
  String? lastSkipIntentId;
  String? lastPlayMixId;
  double? lastTickedPlayhead;
  double? lastReportedPlayhead;
  double? lastSeekSeconds;
  double? lastPlayableTimelineBase;
  double? lastPlayableTimelineSeconds;
  /// Mesh Listening mode / Device for remote-takeover tests.
  String listeningMode = 'stopped';
  String? listeningDeviceId;
  Map<String, dynamic>? peerPlayheadResult;
  final List<String> peerPlayheadCalls = <String>[];
  Object? throwOnBeginTransport;
  bool albumAdvanceMode = false;
  /// When true, reportReleaseEnd clears playing (pause-race) but still advances.
  bool forcePlayingFalseAfterEnd = false;
  Future<void>? reportReleaseEndGate;
  Map<String, dynamic>? releaseEndResult;
  bool _playing = true;
  int _albumIndex = 0;
  PlayablePathResult playableResult = const PlayablePathResult.ready(
    path: '/tmp/mix.m4a',
    startSeconds: 0,
  );

  Map<String, dynamic> playlogSnapshot = {
    'items': [
      {'offset': 0, 'id': 'mix-a', 'playable': true, 'title': 'A'},
    ],
  };

  int resumeListeningCalls = 0;
  Object? throwOnResumeListening;

  @override
  Future<Map<String, dynamic>> resumeListening() async {
    resumeListeningCalls++;
    final fail = throwOnResumeListening;
    if (fail != null) {
      throw fail;
    }
    _playing = true;
    listeningMode = 'playing';
    listeningDeviceId = 'this-device';
    return {
      'mixId': lastPlayMixId ?? 'mix-a',
      'intentId': 'intent-1',
      'playing': true,
      'positionSeconds': lastReportedPlayhead ?? 0.0,
    };
  }

  /// Where core armed, when not the explicit / last reported position.
  double? armedPositionSeconds;
  Future<void>? beginTransportGate;
  final List<({double? positionSeconds, bool holdPlayhead})>
      beginTransportStarts = [];

  @override
  Future<Map<String, dynamic>> beginTransport({
    required String intentId,
    String? mixId,
    double? positionSeconds,
    bool holdPlayhead = false,
  }) async {
    beginTransportCalls++;
    beginTransportStarts.add(
        (positionSeconds: positionSeconds, holdPlayhead: holdPlayhead));
    await beginTransportGate;
    final fail = throwOnBeginTransport;
    if (fail != null) {
      throw fail;
    }
    lastPlayMixId = mixId;
    _playing = true;
    return {
      'mixId': mixId ?? 'mix-a',
      'intentId': intentId,
      'playing': true,
      'positionSeconds':
          armedPositionSeconds ?? positionSeconds ?? lastReportedPlayhead ?? 0.0,
    };
  }

  @override
  Future<void> focusIntent(String intentId) async {}

  final List<({String? intentId, String? mixId})> playIntentCalls = [];
  Map<String, dynamic>? playIntentResult;

  @override
  Future<Map<String, dynamic>> playIntent(
      {String? intentId, String? mixId}) async {
    playIntentCalls.add((intentId: intentId, mixId: mixId));
    return playIntentResult ??
        {
          'mixId': mixId ?? 'mix-a',
          'intentId': intentId ?? 'intent-1',
          'playing': true,
          'positionSeconds': 0.0,
        };
  }

  final List<String> previousRestoreCalls = [];
  Map<String, dynamic>? previousRestoreResult;

  @override
  Future<Map<String, dynamic>> previousRestore({required String mixId}) async {
    previousRestoreCalls.add(mixId);
    return previousRestoreResult ??
        {
          'mixId': mixId,
          'intentId': 'intent-1',
          'playing': true,
          'positionSeconds': 0.0,
        };
  }

  @override
  Future<String?> coverPath(String mixId) async => '/tmp/covers/$mixId';

  @override
  Future<String?> artistCoverPath(String artistId) async =>
      '/tmp/artist-covers/$artistId';

  @override
  Future<List<IntentSummary>> intents() async => [
        const IntentSummary(id: 'intent-1', name: 'Play'),
      ];

  @override
  Future<void> pause({double? positionSeconds}) async {
    pauseCalls++;
    _playing = false;
  }

  /// When set, the next [playablePath] waits on this Future (load-race tests).
  Future<void>? playablePathGate;

  @override
  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async {
    final gate = playablePathGate;
    if (gate != null) {
      playablePathGate = null;
      await gate;
    }
    playablePathCalls++;
    lastPlayMixId = mixId;
    lastPlayableTimelineSeconds = timelineSeconds;
    if (albumAdvanceMode) {
      final timeline = timelineSeconds ?? (_albumIndex * 60.0);
      if (timeline < 60) {
        playableResult = const PlayablePathResult.ready(
          path: '/tmp/album/t1.bin',
          startSeconds: 0,
          timelineBaseSeconds: 0,
        );
      } else if (timeline < 150) {
        playableResult = PlayablePathResult.ready(
          path: '/tmp/album/t2.bin',
          startSeconds: timeline - 60,
          timelineBaseSeconds: 60,
        );
      } else {
        playableResult = PlayablePathResult.ready(
          path: '/tmp/album/t3.bin',
          startSeconds: timeline - 150,
          timelineBaseSeconds: 150,
        );
      }
    } else if (timelineSeconds != null && playableResult.isReady) {
      // Mix: within-file offset is the album-timeline position.
      playableResult = PlayablePathResult.ready(
        path: playableResult.path!,
        startSeconds: timelineSeconds,
        timelineBaseSeconds: playableResult.timelineBaseSeconds ?? 0,
      );
    }
    lastPlayableTimelineBase = playableResult.timelineBaseSeconds;
    return playableResult;
  }

  double? bookmarkSeconds;
  /// `playerState.soft_skip_target_seconds`: core's choice, null for hard Skip.
  double? softSkipTargetSeconds;
  double? playheadWhenAskedForTarget;
  /// Overrides Mix duration in [playerState] (default 120; album mode 180).
  double? mixDurationSeconds;

  /// `playerState.retained_previous` (the ◀ cushion).
  Map<String, dynamic>? retainedPrevious;
  int playlogCalls = 0;

  @override
  Future<Map<String, dynamic>> playerState({String? intentId}) async {
    playheadWhenAskedForTarget = lastTickedPlayhead;
    return {
        'soft_skip_target_seconds': softSkipTargetSeconds,
        'retained_previous': retainedPrevious,
        'title': 'Test Mix',
        'artist': 'Artist',
        'duration_seconds': albumAdvanceMode
            ? 180
            : (mixDurationSeconds ?? 120),
        'current_mix_id': lastPlayMixId ?? 'mix-a',
        'playing': _playing,
        'listening_mode': listeningMode,
        'listening_device_id': listeningDeviceId,
        'position_seconds': lastReportedPlayhead ?? 0,
        'bookmark_seconds': bookmarkSeconds,
        'album_index': albumAdvanceMode ? _albumIndex : null,
        'tracks': albumAdvanceMode
            ? [
                {'title': 'Track 1', 'duration_seconds': 60},
                {'title': 'Track 2', 'duration_seconds': 90},
                {'title': 'Track 3', 'duration_seconds': 30},
              ]
            : const <Map<String, Object>>[],
    };
  }

  @override
  Future<Map<String, dynamic>> playlog(String intentId) async {
    playlogCalls++;
    return playlogSnapshot;
  }

  @override
  Future<double> tickPlayhead(double positionSeconds) async {
    tickPlayheadCalls++;
    lastTickedPlayhead = positionSeconds;
    lastReportedPlayhead = positionSeconds;
    return positionSeconds;
  }

  @override
  Future<double> reportPlayhead(double positionSeconds) async {
    reportPlayheadCalls++;
    lastReportedPlayhead = positionSeconds;
    // Real core overwrites the Catalog playhead; a near-zero tick would drop
    // a stale bookmark — tests assert Shell suppresses that in the soft window.
    if (positionSeconds < 1.0) {
      bookmarkSeconds = null;
    } else if (bookmarkSeconds != null &&
        positionSeconds != bookmarkSeconds) {
      bookmarkSeconds = null;
    }
    return positionSeconds;
  }

  @override
  Future<Map<String, dynamic>> reportReleaseEnd() async {
    reportReleaseEndCalls++;
    final gate = reportReleaseEndGate;
    if (gate != null) {
      await gate;
    }
    if (releaseEndResult != null) {
      return releaseEndResult!;
    }
    if (albumAdvanceMode && _albumIndex < 2) {
      _albumIndex++;
      lastReportedPlayhead = _albumIndex * 60.0;
      // Simulate pause race: core playing may be false after OS pause.
      _playing = forcePlayingFalseAfterEnd ? false : true;
      return {
        'outcome': 'track_advance',
        'mixId': lastPlayMixId ?? 'album-a',
        'positionSeconds': lastReportedPlayhead,
      };
    }
    _playing = false;
    return {
      'outcome': 'idle',
      'mixId': lastPlayMixId,
      'positionSeconds': lastReportedPlayhead ?? 0.0,
    };
  }

  @override
  Future<double> seek(double positionSeconds) async {
    lastSeekSeconds = positionSeconds;
    lastReportedPlayhead = positionSeconds;
    if (albumAdvanceMode) {
      if (positionSeconds < 60) {
        _albumIndex = 0;
      } else if (positionSeconds < 150) {
        _albumIndex = 1;
      } else {
        _albumIndex = 2;
      }
    }
    return positionSeconds;
  }

  @override
  Future<AdvanceReply> skip({String? intentId}) async {
    skipCalls++;
    lastSkipIntentId = intentId;
    lastPlayMixId = 'mix-b';
    return advanceReply ?? const AdvanceReply(mixId: 'mix-b', playing: true);
  }

  @override
  Future<void> stopPlayback() async {}

  @override
  Future<Map<String, dynamic>> peerPlayhead(String deviceId) async {
    peerPlayheadCalls.add(deviceId);
    return peerPlayheadResult ??
        {
          'mix_id': null,
          'position_seconds': 0.0,
          'playing': false,
          'listening_mode': 'stopped',
        };
  }

  @override
  Future<Map<String, dynamic>> peerPause(String deviceId) async => {
        'ok': true,
        'playing': false,
        'listening_mode': 'paused',
      };

  @override
  Future<Map<String, dynamic>> peerPlay(String deviceId) async => {
        'ok': true,
        'playing': true,
        'listening_mode': 'playing',
      };

  @override
  Future<Map<String, dynamic>> peerMarkPlayed(String deviceId) async => {
        'ok': true,
        'mixId': null,
        'retiredMixId': 'mix-a',
        'playing': false,
        'listening_mode': 'stopped',
      };

  @override
  Future<Map<String, dynamic>> peerSkip(String deviceId) async => {
        'ok': true,
        'mixId': null,
        'retiredMixId': 'mix-a',
        'playing': false,
        'listening_mode': 'stopped',
      };

  /// Overrides the Mark played / Skip / Reject reply.
  AdvanceReply? advanceReply;
  String? lastMarkPlayedIntentId;

  @override
  Future<AdvanceReply> markPlayed({String? mixId, String? intentId}) async {
    lastMarkPlayedIntentId = intentId;
    if (advanceReply != null) {
      return advanceReply!;
    }
    return AdvanceReply(mixId: mixId ?? 'mix-a', playing: mixId == null);
  }

  @override
  Future<AdvanceReply> rejectAndContinue({String? intentId}) async =>
      advanceReply ?? const AdvanceReply(mixId: 'mix-b', playing: true);
}