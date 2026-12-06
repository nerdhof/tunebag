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

    expect(core.beginTransportCalls, 1);
    expect(core.playablePathCalls, 1);
    expect(decode.loadCalls, 1);
    expect(media.lastMetadata?.title, 'Test Mix');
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

  test('media next maps to skip', () async {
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

    expect(core.skipCalls, 1);
    expect(decode.loadCalls, 2);
    expect(core.lastSkipIntentId, 'intent-1');
  });

  test('media previous uses retained_previous playlog row', () async {
    final core = FakePlaybackCoreClient();
    core.playlogSnapshot = {
      'items': [
        {
          'offset': -1,
          'id': 'mix-prev',
          'retained_previous': true,
          'playable': true,
        },
        {'offset': 0, 'id': 'mix-a', 'playable': true},
      ],
    };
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

    expect(core.beginTransportCalls, greaterThanOrEqualTo(2));
    expect(decode.loadedPath, isNotNull);
    expect(core.lastPlayMixId, 'mix-prev');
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
}

class FakePlaybackCoreClient implements PlaybackCoreClient {
  int beginTransportCalls = 0;
  int playablePathCalls = 0;
  int reportPlayheadCalls = 0;
  int skipCalls = 0;
  String? lastSkipIntentId;
  String? lastPlayMixId;

  Map<String, dynamic> playlogSnapshot = {
    'items': [
      {'offset': 0, 'id': 'mix-a', 'playable': true, 'title': 'A'},
    ],
  };

  @override
  Future<String> beginTransport({
    required String intentId,
    String? mixId,
  }) async {
    beginTransportCalls++;
    lastPlayMixId = mixId;
    return mixId ?? 'mix-a';
  }

  @override
  Future<List<String>> commitPendingSkips() async => [];

  @override
  Future<String?> coverPath(String mixId) async => null;

  @override
  Future<List<IntentSummary>> intents() async => [
        const IntentSummary(id: 'intent-1', name: 'Play'),
      ];

  @override
  Future<void> pause({double? positionSeconds}) async {}

  @override
  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async {
    playablePathCalls++;
    lastPlayMixId = mixId;
    return const PlayablePathResult.ready(
      path: '/tmp/mix.m4a',
      startSeconds: 0,
    );
  }

  @override
  Future<Map<String, dynamic>> playerState({String? intentId}) async => {
        'title': 'Test Mix',
        'artist': 'Artist',
        'duration_seconds': 120,
        'current_mix_id': lastPlayMixId,
        'playing': true,
        'position_seconds': 0,
      };

  @override
  Future<Map<String, dynamic>> playlog(String intentId) async =>
      playlogSnapshot;

  @override
  Future<double> reportPlayhead(double positionSeconds) async {
    reportPlayheadCalls++;
    return positionSeconds;
  }

  @override
  Future<void> reportReleaseEnd() async {}

  @override
  Future<double> seek(double positionSeconds) async => positionSeconds;

  @override
  Future<String> skip({String? intentId}) async {
    skipCalls++;
    lastSkipIntentId = intentId;
    lastPlayMixId = 'mix-b';
    return 'mix-b';
  }

  @override
  Future<void> stopPlayback() async {}

  @override
  Future<String> markPlayed({String? mixId}) async => mixId ?? 'mix-a';
}