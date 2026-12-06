/// OS Now Playing + media keys (production: ``audio_service``).

class NowPlayingMetadata {
  const NowPlayingMetadata({
    required this.title,
    this.artist,
    this.duration,
    this.artworkPath,
  });

  final String title;
  final String? artist;
  final Duration? duration;
  final String? artworkPath;
}

typedef MediaSkipCallback = Future<void> Function();
typedef MediaSeekCallback = Future<void> Function(Duration position);

abstract class MediaSessionPort {
  Future<void> updateMetadata(NowPlayingMetadata metadata);

  Future<void> setPlaybackState({required bool playing});

  void setHandlers({
    Future<void> Function()? onPlay,
    Future<void> Function()? onPause,
    MediaSkipCallback? onSkipToNext,
    MediaSkipCallback? onSkipToPrevious,
    MediaSeekCallback? onSeek,
  });

  Future<void> dispose();
}

class FakeMediaSessionPort implements MediaSessionPort {
  NowPlayingMetadata? lastMetadata;
  bool? lastPlaying;
  int nextCalls = 0;
  int previousCalls = 0;
  int seekCalls = 0;

  Future<void> Function()? onPlay;
  Future<void> Function()? onPause;
  MediaSkipCallback? onSkipToNext;
  MediaSkipCallback? onSkipToPrevious;
  MediaSeekCallback? onSeek;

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
    this.onPlay = onPlay;
    this.onPause = onPause;
    this.onSkipToNext = onSkipToNext;
    this.onSkipToPrevious = onSkipToPrevious;
    this.onSeek = onSeek;
  }

  @override
  Future<void> setPlaybackState({required bool playing}) async {
    lastPlaying = playing;
  }

  @override
  Future<void> updateMetadata(NowPlayingMetadata metadata) async {
    lastMetadata = metadata;
  }

  Future<void> simulateNext() async {
    nextCalls++;
    await onSkipToNext?.call();
  }

  Future<void> simulatePrevious() async {
    previousCalls++;
    await onSkipToPrevious?.call();
  }

  Future<void> simulateSeek(Duration position) async {
    seekCalls++;
    await onSeek?.call(position);
  }
}