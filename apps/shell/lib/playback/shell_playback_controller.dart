import 'dart:async';

import '../device_core/playback_core_client.dart';
import 'decode_port.dart';
import 'media_session_port.dart';

/// Decode + media-key policy; durable state lives on Device core.

class ShellPlaybackController {
  ShellPlaybackController({
    required PlaybackCoreClient core,
    required DecodePort decode,
    required MediaSessionPort media,
    this.playheadThrottle = const Duration(seconds: 1),
  })  : _core = core,
        _decode = decode,
        _media = media {
  }

  final PlaybackCoreClient _core;
  final DecodePort _decode;
  final MediaSessionPort _media;
  final Duration playheadThrottle;

  String? _intentId;
  String? _currentMixId;
  DateTime? _lastPlayheadCommit;
  StreamSubscription<Duration>? _positionSub;
  bool _loading = false;
  double _lastPositionSeconds = 0;

  String? get intentId => _intentId;
  String? get currentMixId => _currentMixId;

  Future<void> bindMediaHandlers() async {
    _media.setHandlers(
      onPlay: () => resumeOrPlayCurrent(),
      onPause: () => pause(),
      onSkipToNext: () => mediaSkipNext(),
      onSkipToPrevious: () => mediaSkipPrevious(),
    );
  }

  Future<void> selectIntent(String intentId) async {
    _intentId = intentId;
  }

  Future<void> playMix({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async {
    _intentId = intentId;
    await _core.beginTransport(intentId: intentId, mixId: mixId);
    await _loadAndPlay(
      intentId: intentId,
      mixId: mixId,
      timelineSeconds: timelineSeconds,
    );
  }

  Future<void> resumeOrPlayCurrent() async {
    final intent = _intentId;
    if (intent == null) {
      final intents = await _core.intents();
      if (intents.isEmpty) {
        return;
      }
      _intentId = intents.first.id;
    }
    final resolvedIntent = _intentId!;
    final state = await _core.playerState(intentId: resolvedIntent);
    final mixId = state['current_mix_id'] as String?;
    if (mixId == null) {
      final log = await _core.playlog(resolvedIntent);
      final items = log['items'] as List<dynamic>? ?? [];
      final current = items.cast<Map<String, dynamic>>().firstWhere(
            (row) => row['offset'] == 0,
            orElse: () => <String, dynamic>{},
          );
      final id = current['id']?.toString();
      if (id == null) {
        return;
      }
      await playMix(intentId: resolvedIntent, mixId: id);
      return;
    }
    final pos = (state['position_seconds'] as num?)?.toDouble() ?? 0.0;
    if (_currentMixId == mixId && await _decode.isPlaying) {
      await _decode.play();
      await _media.setPlaybackState(playing: true);
      return;
    }
    await _core.beginTransport(intentId: resolvedIntent, mixId: mixId);
    await _loadAndPlay(
      intentId: resolvedIntent,
      mixId: mixId,
      timelineSeconds: pos,
    );
  }

  Future<void> pause() async {
    await _decode.pause();
    await _core.pause(positionSeconds: _lastPositionSeconds);
    await _media.setPlaybackState(playing: false);
    await _flushPlayhead(_lastPositionSeconds, force: true);
  }

  Future<void> skip() => mediaSkipNext();

  Future<void> stop() async {
    await _decode.stop();
    await _core.stopPlayback();
    await _media.setPlaybackState(playing: false);
  }

  Future<void> seek(double seconds) async {
    await _decode.seek(Duration(milliseconds: (seconds * 1000).round()));
    await _core.seek(seconds);
    await _flushPlayhead(seconds, force: true);
  }

  Future<void> mediaSkipNext() async {
    final intent = _intentId;
    if (intent == null) {
      return;
    }
    await _decode.stop();
    await _core.pause(positionSeconds: _lastPositionSeconds);
    final nextId = await _core.skip(intentId: intent);
    _currentMixId = nextId;
    await _loadAndPlay(intentId: intent, mixId: nextId);
    await _core.commitPendingSkips();
  }

  Future<void> mediaSkipPrevious() async {
    final intent = _intentId;
    if (intent == null) {
      return;
    }
    final log = await _core.playlog(intent);
    final items = log['items'] as List<dynamic>? ?? [];
    String? targetMix;
    for (final raw in items) {
      final row = Map<String, dynamic>.from(raw as Map);
      if (row['offset'] is int && (row['offset'] as int) < 0) {
        if (row['retained_previous'] == true && row['playable'] == true) {
          targetMix = row['id']?.toString();
          break;
        }
      }
    }
    targetMix ??= _currentMixId;
    if (targetMix == null) {
      return;
    }
    await _decode.stop();
    await playMix(intentId: intent, mixId: targetMix, timelineSeconds: 0);
  }

  Future<void> onNaturalEnd() async {
    final duration = await _decode.duration;
    if (duration != null) {
      await _core.reportPlayhead(duration.inMilliseconds / 1000.0);
    }
    await _core.reportReleaseEnd();
    await _decode.stop();
    await _media.setPlaybackState(playing: false);
    final intent = _intentId;
    if (intent == null) {
      return;
    }
    final state = await _core.playerState(intentId: intent);
    if (state['playing'] == true) {
      final mixId = state['current_mix_id'] as String?;
      if (mixId != null) {
        _currentMixId = mixId;
        await _loadAndPlay(intentId: intent, mixId: mixId);
      }
    }
  }

  Future<void> onAppQuit() async {
    await _positionSub?.cancel();
    await _decode.stop();
  }

  Future<void> _loadAndPlay({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async {
    if (_loading) {
      return;
    }
    _loading = true;
    try {
      final playable = await _core.playablePath(
        intentId: intentId,
        mixId: mixId,
        timelineSeconds: timelineSeconds,
      );
      if (!playable.isReady) {
        return;
      }
      _currentMixId = mixId;
      await _decode.load(
        path: playable.path!,
        startSeconds: playable.startSeconds ?? 0,
      );
      final state = await _core.playerState(intentId: intentId);
      final cover = await _core.coverPath(mixId);
      await _media.updateMetadata(
        NowPlayingMetadata(
          title: state['title'] as String? ?? 'Unknown',
          artist: state['artist'] as String?,
          duration: state['duration_seconds'] != null
              ? Duration(seconds: (state['duration_seconds'] as num).round())
              : null,
          artworkPath: cover,
        ),
      );
      await _positionSub?.cancel();
      _positionSub = _decode.positionStream.listen(_onPositionTick);
      await _decode.play();
      await _media.setPlaybackState(playing: true);
    } finally {
      _loading = false;
    }
  }

  void _onPositionTick(Duration position) {
    final seconds = position.inMilliseconds / 1000.0;
    _lastPositionSeconds = seconds;
    unawaited(_flushPlayhead(seconds));
    final duration = _decode;
    unawaited(duration.duration.then((total) {
      if (total != null && position >= total) {
        unawaited(onNaturalEnd());
      }
    }));
  }

  Future<void> _flushPlayhead(double seconds, {bool force = false}) async {
    final now = DateTime.now();
    if (!force &&
        _lastPlayheadCommit != null &&
        now.difference(_lastPlayheadCommit!) < playheadThrottle) {
      return;
    }
    _lastPlayheadCommit = now;
    await _core.reportPlayhead(seconds);
  }

}