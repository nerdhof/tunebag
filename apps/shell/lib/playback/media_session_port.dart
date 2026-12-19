/// OS Now Playing + media keys (production: ``audio_service``).

class NowPlayingMetadata {
  const NowPlayingMetadata({
    required this.id,
    required this.title,
    this.artist,
    this.album,
    this.duration,
    this.artworkPath,
    this.trackNumber,
    this.trackCount,
  });

  /// Stable media id (mix id). Must change per track so AVRCP/cars refresh art.
  final String id;
  final String title;
  final String? artist;
  /// Release / album title (METADATA_KEY_ALBUM). Helps picky AVRCP head units.
  final String? album;
  final Duration? duration;
  final String? artworkPath;
  final int? trackNumber;
  final int? trackCount;
}

typedef MediaSkipCallback = Future<void> Function();
typedef MediaSeekCallback = Future<void> Function(Duration position);

abstract class MediaSessionPort {
  Future<void> updateMetadata(NowPlayingMetadata metadata);

  /// [position] is file-relative (same space as [NowPlayingMetadata.duration]).
  /// Omit to leave the last published elapsed time unchanged.
  Future<void> setPlaybackState({required bool playing, Duration? position});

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
  Duration? lastPosition;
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
  Future<void> setPlaybackState({
    required bool playing,
    Duration? position,
  }) async {
    lastPlaying = playing;
    if (position != null) {
      lastPosition = position;
    }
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