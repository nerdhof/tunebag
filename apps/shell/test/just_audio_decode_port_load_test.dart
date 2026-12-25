import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:path/path.dart' as p;
import 'package:tunebag_shell/playback/just_audio_decode_port.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory release;

  setUp(() async {
    JustAudioPlatform.instance = _FakeJustAudio();
    release = await Directory.systemTemp.createTemp('tunebag_decode_load_');
  });

  tearDown(() => release.delete(recursive: true));

  // Seekability is Cache fill's job (ADR-0018): decode only reads the File.
  for (final (label, sidx) in [('progressive', 1), ('fragmented', 2)]) {
    test('load leaves a $label File and its folder untouched', () async {
      final file = File(p.join(release.path, 'mix.m4a'));
      final bytes = _mp4(sidx: sidx);
      await file.writeAsBytes(bytes);
      final port = JustAudioDecodePort();
      addTearDown(port.dispose);

      await port.load(path: file.path, startSeconds: 0);

      final names = [
        for (final entry in release.listSync()) p.basename(entry.path),
      ];
      expect(names, ['mix.m4a']);
      expect(await file.readAsBytes(), bytes);
    });
  }
}

/// `ftyp` followed by [sidx] empty segment-index boxes.
List<int> _mp4({required int sidx}) {
  List<int> box(String fourcc, List<int> payload) => [
        0, 0, 0, 8 + payload.length, //
        ...fourcc.codeUnits,
        ...payload,
      ];
  return [
    ...box('ftyp', 'iso5'.codeUnits),
    for (var i = 0; i < sidx; i++) ...box('sidx', const [0, 0, 0, 0]),
  ];
}

/// Platform boundary of `just_audio`: accepts any source, plays nothing.
class _FakeJustAudio extends JustAudioPlatform {
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      _FakePlayer(request.id);

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async =>
      DisposePlayerResponse();

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async =>
      DisposeAllPlayersResponse();
}

class _FakePlayer extends AudioPlayerPlatform {
  _FakePlayer(super.id);

  static const _duration = Duration(minutes: 1);
  final _events = StreamController<PlaybackEventMessage>.broadcast();

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  /// `just_audio` resolves load/seek only once the platform reports ready.
  void _ready() => _events.add(
        PlaybackEventMessage(
          processingState: ProcessingStateMessage.ready,
          updateTime: DateTime.now(),
          updatePosition: Duration.zero,
          bufferedPosition: Duration.zero,
          duration: _duration,
          icyMetadata: null,
          currentIndex: 0,
          androidAudioSessionId: null,
        ),
      );

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _ready();
    return LoadResponse(duration: _duration);
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _ready();
    return SeekResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async =>
      SetSkipSilenceResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async =>
      SetShuffleModeResponse();

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest request,
  ) async =>
      SetAndroidAudioAttributesResponse();
}
