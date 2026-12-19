import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';

import 'media_session_art.dart';
import 'media_session_port.dart';

/// Foreground [AudioService] → MediaSession / Now Playing / Bluetooth AVRCP
/// (Android ticket 07; iOS/macOS Darwin remote commands).
class TunebagAudioHandler extends BaseAudioHandler with SeekHandler {
  TunebagAudioHandler() {
    playbackState.add(_baseControls(playing: false));
  }

  Future<void> Function()? _onPlay;
  Future<void> Function()? _onPause;
  MediaSkipCallback? _onSkipToNext;
  MediaSkipCallback? _onSkipToPrevious;
  MediaSeekCallback? _onSeek;

  void bindCallbacks({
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

  PlaybackState _baseControls({required bool playing}) => PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        androidCompactActionIndices: const [0, 1, 2],
        processingState: AudioProcessingState.ready,
        playing: playing,
        speed: playing ? 1.0 : 0.0,
      );

  @override
  Future<void> play() async => _onPlay?.call();

  @override
  Future<void> pause() async => _onPause?.call();

  @override
  Future<void> skipToNext() async => _onSkipToNext?.call();

  @override
  Future<void> skipToPrevious() async => _onSkipToPrevious?.call();

  @override
  Future<void> seek(Duration position) async => _onSeek?.call(position);
}

/// Builds the Now Playing [MediaItem] (shared by Android queue + mediaItem).
MediaItem buildSessionMediaItem(NowPlayingMetadata metadata, String artPath) {
  final extras = <String, dynamic>{};
  final trackNumber = metadata.trackNumber;
  final trackCount = metadata.trackCount;
  if (trackNumber != null) {
    extras['android.media.metadata.TRACK_NUMBER'] = trackNumber;
  }
  if (trackCount != null) {
    extras['android.media.metadata.NUM_TRACKS'] = trackCount;
  }
  return MediaItem(
    id: metadata.id,
    title: metadata.title,
    album: metadata.album,
    artist: metadata.artist,
    duration: metadata.duration,
    displayTitle: metadata.title,
    displaySubtitle: metadata.artist,
    displayDescription: metadata.album,
    artUri: Uri.file(artPath),
    extras: extras.isEmpty ? null : extras,
  );
}

class AudioServiceMediaSessionPort implements MediaSessionPort {
  AudioServiceMediaSessionPort._(this._handler);

  final TunebagAudioHandler _handler;

  static Future<AudioServiceMediaSessionPort> create() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    final handler = await AudioService.init(
      builder: () => TunebagAudioHandler(),
      // Keep the media FGS while paused (screen-off / lock controls).
      // Ongoing+stopForegroundOnPause:false is rejected by audio_service.
      // Art size is normalized in Dart (prepareMediaSessionArt); plugin
      // power-of-two sampling alone is not a hard pixel ceiling.
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.tunebag.playback',
        androidNotificationChannelName: 'Tunebag playback',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: false,
      ),
    );
    return AudioServiceMediaSessionPort._(handler);
  }

  @override
  Future<void> dispose() async {
    await AudioService.stop();
  }

  @override
  void setHandlers({
    Future<void> Function()? onPlay,
    Future<void> Function()? onPause,
    MediaSkipCallback? onSkipToNext,
    MediaSkipCallback? onSkipToPrevious,
    MediaSeekCallback? onSeek,
  }) {
    _handler.bindCallbacks(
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
    final current = _handler.playbackState.value;
    _handler.playbackState.add(
      current.copyWith(
        playing: playing,
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        androidCompactActionIndices: const [0, 1, 2],
        processingState: AudioProcessingState.ready,
        // Explicit rate: macOS Control Center keys off PlaybackRate for the
        // play/pause glyph; a stale 0 keeps showing Play while audio runs.
        speed: playing ? 1.0 : 0.0,
        // File-relative elapsed; omit keeps prior updatePosition so a
        // play/pause-only publish does not re-anchor at 0:00.
        updatePosition: position ?? current.updatePosition,
      ),
    );
  }

  @override
  Future<void> updateMetadata(NowPlayingMetadata metadata) async {
    final artKey = metadata.id.split('#').first;
    String? artPath;
    final source = metadata.artworkPath;
    if (source != null) {
      artPath = await prepareMediaSessionArt(
        sourcePath: source,
        artKey: artKey,
      );
    }
    artPath ??= await mediaSessionPlaceholderArt();
    final item = buildSessionMediaItem(metadata, artPath);

    // One-item queue + queueIndex 0 → AVRCP TRACK_CHANGED UID 1 (spec-valid
    // when browsing is advertised). Android only; Darwin ignores queue.
    if (Platform.isAndroid) {
      _handler.queue.add([item]);
      _handler.playbackState.add(
        _handler.playbackState.value.copyWith(queueIndex: 0),
      );
    }
    _handler.mediaItem.add(item);
  }
}
