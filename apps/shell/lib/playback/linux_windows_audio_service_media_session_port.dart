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
  Future<void> setPlaybackState({
    required bool playing,
    Duration? position,
  }) async {
    final handler = _handler;
    if (handler == null) {
      return;
    }
    final current = handler.playbackState.value;
    final controls = [
      MediaControl.skipToPrevious,
      if (playing) MediaControl.pause else MediaControl.play,
      MediaControl.skipToNext,
    ];
    handler.playbackState.add(
      current.copyWith(
        playing: playing,
        controls: controls,
        updatePosition: position ?? current.updatePosition,
      ),
    );
  }

  @override
  Future<void> updateMetadata(NowPlayingMetadata metadata) async {
    final handler = _handler;
    if (handler == null) {
      return;
    }
    final extras = <String, dynamic>{};
    final trackNumber = metadata.trackNumber;
    final trackCount = metadata.trackCount;
    if (trackNumber != null) {
      extras['android.media.metadata.TRACK_NUMBER'] = trackNumber;
    }
    if (trackCount != null) {
      extras['android.media.metadata.NUM_TRACKS'] = trackCount;
    }
    handler.mediaItem.add(
      MediaItem(
        id: metadata.id,
        title: metadata.title,
        album: metadata.album,
        artist: metadata.artist ?? '',
        duration: metadata.duration,
        artUri: metadata.artworkPath != null
            ? Uri.file(metadata.artworkPath!)
            : null,
        extras: extras.isEmpty ? null : extras,
      ),
    );
  }
}