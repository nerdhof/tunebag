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
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.tunebag.playback',
        androidNotificationChannelName: 'Tunebag playback',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: false,
        // Secondary cap; Dart prepareMediaSessionArt already hard-caps to 256.
        // audio_service inSampleSize alone does not guarantee a binder-safe size.
        artDownscaleWidth: kMediaSessionArtMaxEdge,
        artDownscaleHeight: kMediaSessionArtMaxEdge,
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
  Future<void> setPlaybackState({required bool playing}) async {
    _handler.playbackState.add(
      _handler.playbackState.value.copyWith(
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
      ),
    );
  }

  @override
  Future<void> updateMetadata(NowPlayingMetadata metadata) async {
    String? artPath = metadata.artworkPath;
    if (artPath != null) {
      artPath = await prepareMediaSessionArt(
        sourcePath: artPath,
        mediaId: metadata.id,
      );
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
    _handler.mediaItem.add(
      MediaItem(
        id: metadata.id,
        title: metadata.title,
        album: metadata.album,
        artist: metadata.artist,
        duration: metadata.duration,
        artUri: artPath != null ? Uri.file(artPath) : null,
        extras: extras.isEmpty ? null : extras,
      ),
    );
  }
}