import 'media_session_port.dart';

/// Desktop Now Playing / media-key shim until ``audio_service`` handler is wired for macOS.
///
/// Keeps playback policy in [ShellPlaybackController]; surfaces metadata for debugging smoke.
class DesktopMediaSessionPort implements MediaSessionPort {
  NowPlayingMetadata? lastMetadata;
  bool lastPlaying = false;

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
  Future<void> setPlaybackState({required bool playing}) async {
    lastPlaying = playing;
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