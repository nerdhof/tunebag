import 'package:audio_service/audio_service.dart';

import 'media_session_port.dart';
import 'tunebag_audio_handler.dart';

/// Production OS media session for Linux and Windows via ``audio_service`` (ticket 11).
class LinuxWindowsAudioServiceMediaSessionPort implements MediaSessionPort {
  LinuxWindowsAudioServiceMediaSessionPort({TunebagShellAudioHandler? handler})
      : _handler = handler ?? _sharedHandler;

  static TunebagShellAudioHandler? _sharedHandler;

  static void registerHandler(TunebagShellAudioHandler handler) {
    _sharedHandler = handler;
  }

  final TunebagShellAudioHandler? _handler;

  @override
  Future<void> dispose() async {}

  @override
  void setHandlers({
    Future<void> Function()? onPlay,
    Future<void> Function()? onPause,
    MediaSkipCallback? onSkipToNext,
    MediaSkipCallback? onSkipToPrevious,
    MediaSeekCallback? onSeek,
  }) {
    _handler?.bindHandlers(
      onPlay: onPlay,
      onPause: onPause,
      onSkipToNext: onSkipToNext,
      onSkipToPrevious: onSkipToPrevious,
      onSeek: onSeek,
    );
  }

  @override
  Future<void> setPlaybackState({required bool playing}) async {
    final handler = _handler;
    if (handler == null) {
      return;
    }
    final controls = [
      MediaControl.skipToPrevious,
      if (playing) MediaControl.pause else MediaControl.play,
      MediaControl.skipToNext,
    ];
    handler.playbackState.add(
      handler.playbackState.value.copyWith(
        playing: playing,
        controls: controls,
      ),
    );
  }

  @override
  Future<void> updateMetadata(NowPlayingMetadata metadata) async {
    final handler = _handler;
    if (handler == null) {
      return;
    }
    handler.mediaItem.add(
      MediaItem(
        id: metadata.title,
        title: metadata.title,
        artist: metadata.artist ?? '',
        duration: metadata.duration,
        artUri: metadata.artworkPath != null
            ? Uri.file(metadata.artworkPath!)
            : null,
      ),
    );
  }
}