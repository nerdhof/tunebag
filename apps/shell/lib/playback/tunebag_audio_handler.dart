import 'package:audio_service/audio_service.dart';

typedef AudioHandlerCallback = Future<void> Function();

/// ``audio_service`` handler for Linux (MPRIS) and Windows (SMTC).
class TunebagShellAudioHandler extends BaseAudioHandler with SeekHandler {
  AudioHandlerCallback? onPlay;
  AudioHandlerCallback? onPause;
  AudioHandlerCallback? onSkipToNext;
  AudioHandlerCallback? onSkipToPrevious;
  Future<void> Function(Duration position)? onSeek;

  void bindHandlers({
    AudioHandlerCallback? onPlay,
    AudioHandlerCallback? onPause,
    AudioHandlerCallback? onSkipToNext,
    AudioHandlerCallback? onSkipToPrevious,
    Future<void> Function(Duration position)? onSeek,
  }) {
    this.onPlay = onPlay;
    this.onPause = onPause;
    this.onSkipToNext = onSkipToNext;
    this.onSkipToPrevious = onSkipToPrevious;
    this.onSeek = onSeek;
  }

  List<MediaControl> _controls({required bool playing}) => [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
      ];

  @override
  Future<void> play() async {
    await onPlay?.call();
    playbackState.add(
      playbackState.value.copyWith(
        playing: true,
        controls: _controls(playing: true),
      ),
    );
  }

  @override
  Future<void> pause() async {
    await onPause?.call();
    playbackState.add(
      playbackState.value.copyWith(
        playing: false,
        controls: _controls(playing: false),
      ),
    );
  }

  @override
  Future<void> skipToNext() async => onSkipToNext?.call();

  @override
  Future<void> skipToPrevious() async => onSkipToPrevious?.call();

  @override
  Future<void> seek(Duration position) async => onSeek?.call(position);
}

Future<TunebagShellAudioHandler> initTunebagAudioService() async {
  final handler = TunebagShellAudioHandler();
  await AudioService.init(
    builder: () => handler,
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'dev.tunebag.shell',
      androidNotificationChannelName: 'Tunebag',
      androidNotificationOngoing: true,
    ),
  );
  return handler;
}