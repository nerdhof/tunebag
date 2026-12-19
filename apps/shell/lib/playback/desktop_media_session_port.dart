import 'media_session_port.dart';

/// Test/smoke Now Playing shim (production macOS uses [AudioServiceMediaSessionPort]).
///
/// Keeps playback policy in [ShellPlaybackController]; surfaces metadata for debugging.
class DesktopMediaSessionPort implements MediaSessionPort {
  NowPlayingMetadata? lastMetadata;
  bool lastPlaying = false;
  Duration? lastPosition;

  Future<void> Function()? _onPlay;
  Future<void> Function()? _onPause;
  MediaSkipCallback? _onSkipToNext;
  MediaSkipCallback? _onSkipToPrevious;
  MediaSeekCallback? _onSeek;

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
    _onPlay = onPlay;
    _onPause = onPause;
    _onSkipToNext = onSkipToNext;
    _onSkipToPrevious = onSkipToPrevious;
    _onSeek = onSeek;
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

  /// Test/smoke hooks (no OS surface yet).
  Future<void> simulatePlay() async => _onPlay?.call();
  Future<void> simulatePause() async => _onPause?.call();
  Future<void> simulateNext() async => _onSkipToNext?.call();
  Future<void> simulatePrevious() async => _onSkipToPrevious?.call();
  Future<void> simulateSeek(Duration position) async => _onSeek?.call(position);
}