import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;

import '../device_core/playback_core_client.dart';
import '../shared/release_label.dart';
import 'decode_port.dart';
import 'listen_action.dart';
import 'media_session_port.dart';
import 'soft_skip_policy.dart';
import 'transport.dart';

export 'soft_skip_policy.dart' show SoftSkipChrome, softSkipArmWindow;

/// Decode + media-key policy; durable state lives on Device core.

class ShellPlaybackController {
  ShellPlaybackController({
    required PlaybackCoreClient core,
    required DecodePort decode,
    required MediaSessionPort media,
    /// Mid-play durable commits; verbs / seek / natural end use `force: true`.
    this.playheadThrottle = const Duration(minutes: 15),
    /// Non-durable live ticks for Peer playhead / takeover (ADR-0019).
    this.playheadTickThrottle = const Duration(seconds: 1),
  })  : _core = core,
        _decode = decode,
        _media = media;

  final PlaybackCoreClient _core;
  final DecodePort _decode;
  final MediaSessionPort _media;
  final Duration playheadThrottle;
  final Duration playheadTickThrottle;

  /// Gesture → core verb mapping shared by every surface and the media keys.
  late final ListenAction listen = ListenAction(core: _core, playback: this);

  String? _intentId;
  String? _currentMixId;
  DateTime? _lastPlayheadCommit;
  DateTime? _lastPlayheadTick;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<void>? _completedSub;
  bool _loading = false;
  /// When a load is in flight, a newer Skip/Mark request lands here and the
  /// in-flight load drains it after finishing (no silent drop / Current desync).
  Transport? _wantedLoad;
  double _lastPositionSeconds = 0;
  /// Album-timeline offset of the currently loaded file start (0 for Mix).
  double _timelineBaseSeconds = 0;
  String? _loadedPath;
  bool _ending = false;
  /// completed/near-end arrived while `_loading`; flush after load finishes.
  bool _pendingNaturalEnd = false;
  /// True while [seek] is moving decode; ignore live ticks so they cannot
  /// overwrite the sought playhead.
  bool _seeking = false;
  /// After [DecodePort.load], ignore position/completed until a tick lands near
  /// the seek target. BT route changes leave a stale high playhead that would
  /// otherwise look "near end" of the next (shorter) file and skip the album.
  bool _awaitingStartPosition = false;
  double _expectedStartSeconds = 0;
  Timer? _awaitingStartTimer;
  late final SoftSkipPolicy _softSkip = SoftSkipPolicy(
    timelineSeconds: () => _albumTimelineSeconds(_lastPositionSeconds),
  );

  /// Skip chip chrome, owned by [SoftSkipPolicy].
  ValueNotifier<SoftSkipChrome> get softSkipChrome => _softSkip.chrome;

  String? get intentId => _intentId;
  String? get currentMixId => _currentMixId;

  /// Stale playhead for seekbar cyan marker + Skip-in-10s (survives near-0 ticks).
  double? get softSkipBookmarkSeconds => _softSkip.stickyBookmarkSeconds;

  /// Bookmark to paint: sticky first, else the hub's `bookmark_seconds`.
  double? bookmarkSeconds(double? coreBookmarkSeconds) =>
      _softSkip.bookmarkSeconds(coreBookmarkSeconds);

  void dispose() {
    _softSkip.dispose();
  }

  Future<void> bindMediaHandlers() async {
    _media.setHandlers(
      onPlay: () => listen.resume(),
      onPause: () => pause(),
      onSkipToNext: () => mediaSkipNext(),
      onSkipToPrevious: () => listen.previous(),
      // OS scrubber is file-relative (MediaItem.duration); core seek is album timeline.
      onSeek: (position) => seek(
            _timelineBaseSeconds + position.inMilliseconds / 1000.0,
          ),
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
    await _applyTransport(
      Transport.loadUnarmed(
        intentId: intentId,
        mixId: mixId,
        positionSeconds: timelineSeconds,
      ),
    );
  }

  /// Play intent / Playlog row ▶: Device core makes the Focused Intent's head
  /// (or [mixId]) the mesh Current and arms transport; Shell then decodes what
  /// core chose. Returns core's not-local message (Current is the head,
  /// stopped), else null.
  Future<String?> playIntent({String? intentId, String? mixId}) async {
    final result = await _core.playIntent(intentId: intentId, mixId: mixId);
    return _applyTransport(
      Transport.fromReply(result, intentId: intentId ?? _intentId),
    );
  }

  /// Paused-resume: Device core arms the mesh Current, then Shell decodes it.
  /// A core refusal (e.g. no local File) is soft, like a not-ready load: OS ▶
  /// has nobody to catch it.
  Future<String?> resumeListening() async {
    final Map<String, dynamic> result;
    try {
      result = await _core.resumeListening();
    } on PlatformException catch (exc, stack) {
      // Every host reports a failed invoke with this code, refusals included.
      if (exc.code != 'INVOKE_FAILED') {
        rethrow;
      }
      debugPrint('resumeListening failed: $exc\n$stack');
      await _media.setPlaybackState(
        playing: false,
        position: Duration.zero,
      );
      return null;
    }
    return _applyTransport(Transport.fromReply(result, intentId: _intentId));
  }

  /// Previous on a Playlog past row: Device core clears sticky Played / Skipped,
  /// puts the Release at Sequence[0] of its source Intent, Focuses it and makes
  /// it Current (playing here, peers yield); Shell decodes from 0:00. Never a
  /// cushion-only replay at the old playhead.
  Future<String?> previousRestore({required String mixId}) async {
    final result = await _core.previousRestore(mixId: mixId);
    return _applyTransport(Transport.fromReply(result, intentId: _intentId));
  }

  /// The one way a transport choice reaches decode. Returns core's message when
  /// there is nothing to decode.
  Future<String?> _applyTransport(Transport transport) async {
    _intentId = transport.intentId ?? _intentId;
    switch (transport.apply) {
      case TransportApply.stop:
        await _decode.stop();
        _lastPositionSeconds = 0;
        _loadedPath = null;
        _currentMixId = transport.mixId;
        await _media.setPlaybackState(
          playing: false,
          position: Duration.zero,
        );
        return transport.message;
      case TransportApply.loadArmed || TransportApply.loadUnarmed:
        if (transport.outgoingSilent) {
          _currentMixId = transport.mixId;
        }
        await _loadAndPlay(transport);
        return null;
    }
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
      // Idle Playlog has no offset 0; Play intent starts at anchor / first upcoming (+1).
      final anchor = log['anchor_mix_id']?.toString();
      if (anchor != null && anchor.isNotEmpty) {
        await playMix(intentId: resolvedIntent, mixId: anchor);
        return;
      }
      final items = log['items'] as List<dynamic>? ?? [];
      final upcoming = items.cast<Map<String, dynamic>>().firstWhere(
            (row) => row['offset'] == 1,
            orElse: () => <String, dynamic>{},
          );
      final id = upcoming['id']?.toString();
      if (id == null) {
        return;
      }
      await playMix(intentId: resolvedIntent, mixId: id);
      return;
    }
    if (_currentMixId == mixId && await _decode.isPlaying) {
      // Advertise playing before decode.play: just_audio's Future can hang
      // until pause on Darwin, which left Control Center stuck on Play.
      await _media.setPlaybackState(
        playing: true,
        position: _filePositionOf(_lastPositionSeconds),
      );
      await _decode.play();
      return;
    }
    await _applyTransport(
      Transport.loadUnarmed(
        intentId: resolvedIntent,
        mixId: mixId,
        holdPlayhead: true,
      ),
    );
  }

  Future<void> pause() async {
    // Natural-end races OS/MediaSession pause; ignore so core can still advance.
    if (_ending) {
      return;
    }
    // On macOS, AVFoundation / Now Playing often sends Pause at file end
    // *before* ProcessingState.completed (or instead of a final position tick).
    // Treat near-end pause as natural end so album track advance still runs.
    if (await _isNearDecodeEnd()) {
      debugPrint(
        'pause near decode end → natural end '
        '(pos=${_lastPositionSeconds.toStringAsFixed(2)}s)',
      );
      await onNaturalEnd();
      return;
    }
    await _decode.pause();
    await _core.pause(positionSeconds: _albumTimelineSeconds(_lastPositionSeconds));
    await _media.setPlaybackState(
      playing: false,
      position: _filePositionOf(_lastPositionSeconds),
    );
    await _flushPlayhead(_lastPositionSeconds, force: true);
  }

  Future<void> skip() => mediaSkipNext();

  /// Stop = idle at 0:00. Device core owns the rewind (playhead 0, no Played);
  /// decode is stopped first so no further tick can rewrite the playhead.
  Future<void> stop() async {
    await _decode.stop();
    _lastPositionSeconds = 0;
    _softSkip.reset();
    await _core.stopPlayback();
    await _media.setPlaybackState(
      playing: false,
      position: Duration.zero,
    );
  }

  /// Mark played = Last heard + Played + settle (**not** Skip). Core retires the
  /// mesh Current; Shell applies the reply. Uses mesh Current when
  /// this Device has not loaded decode yet (cold start / peer-owned).
  Future<void> markPlayed() async {
    final scope = await _ensureMeshTransportScope();
    final intent = scope.intentId;
    if (intent == null || scope.mixId == null) {
      return;
    }
    await _decode.stop();
    _lastPositionSeconds = 0;
    final advanced = await _core.markPlayed(intentId: intent);
    await _applyTransport(Transport.fromAdvance(advanced, intentId: intent));
  }

  /// Player Reject = `MIX_REJECTED` + settle (not Skip). Soft Reject keeps File
  /// bytes. Mesh Current, not only local decode id.
  Future<void> rejectAndContinue() async {
    final scope = await _ensureMeshTransportScope();
    final intent = scope.intentId;
    if (intent == null || scope.mixId == null) {
      return;
    }
    await _decode.stop();
    await _flushPlayhead(_lastPositionSeconds, force: true);
    final advanced = await _core.rejectAndContinue(intentId: intent);
    await _applyTransport(Transport.fromAdvance(advanced, intentId: intent));
  }

  /// Seekbar ticks: album-timeline seconds from decode position. Shell-local —
  /// never goes through Device core or ShellViewHub.
  ///
  /// Same admit rules as [_onPositionTick], plus [_loading]: the seekbar keeps
  /// listening across reloads, so it must ignore setFilePath's transient 0:00
  /// (gate is armed before load; [_loading] covers the whole reload).
  Stream<double> get timelinePositions => _decode.positionStream
      .where((position) {
        if (_seeking || _loading) {
          return false;
        }
        final seconds = position.inMilliseconds / 1000.0;
        if (_awaitingStartPosition && !_positionNearExpectedStart(seconds)) {
          return false;
        }
        return true;
      })
      .map(
        (position) => _albumTimelineSeconds(position.inMilliseconds / 1000.0),
      );

  Future<void> seek(double albumTimelineSeconds) async {
    final intent = _intentId;
    final mixId = _currentMixId;
    if (intent == null || mixId == null) {
      return;
    }
    _seeking = true;
    try {
      await _core.seek(albumTimelineSeconds);
      final playable = await _core.playablePath(
        intentId: intent,
        mixId: mixId,
        timelineSeconds: albumTimelineSeconds,
      );
      if (!playable.isReady) {
        debugPrint('seek not ready for $mixId: ${playable.reason}');
        return;
      }
      final sameFile = playable.path == _loadedPath &&
          playable.timelineBaseSeconds == _timelineBaseSeconds;
      if (sameFile) {
        final startSeconds = playable.startSeconds ?? 0;
        final wasPlaying = await _decode.isPlaying;
        // macOS AVFoundation / just_audio: in-place seek while playing is
        // unreliable; pause → seek → play matches the working user path.
        // Decode-only pause — do not call pause() (clears core playing).
        if (wasPlaying) {
          await _decode.pause();
        }
        await _decode.seek(
          Duration(milliseconds: (startSeconds * 1000).round()),
        );
        _lastPositionSeconds = startSeconds;
        await _media.setPlaybackState(
          playing: wasPlaying,
          position: _filePositionOf(startSeconds),
        );
        if (wasPlaying) {
          await _decode.play();
        }
        await _flushPlayhead(_lastPositionSeconds, force: true);
        return;
      }
      await _applyTransport(
        Transport.loadUnarmed(
          intentId: intent,
          mixId: mixId,
          positionSeconds: albumTimelineSeconds,
        ),
      );
    } finally {
      _seeking = false;
    }
  }

  Future<void> mediaSkipNext() async {
    final scope = await _ensureMeshTransportScope();
    final intent = scope.intentId;
    if (intent == null) {
      return;
    }
    if (_softSkip.isArmed) {
      await _hardSkip(intent);
      return;
    }
    final target = await _softSkipTarget(intent);
    // Soft seek needs a locally loaded Current; otherwise hard-skip (e.g. peer).
    if (target != null && _currentMixId != null) {
      await seek(target);
      _softSkip.arm();
      return;
    }
    await _hardSkip(intent);
  }

  /// Where Device core says the first Skip seeks (ADR-0020), or null for hard
  /// Skip.
  Future<double?> _softSkipTarget(String intent) async {
    // Core chooses from its own playhead, which trails decode by up to a tick
    // and stands still while a bookmark holds ticks back: hand it ours first.
    // A tick writes no Event, so the bookmark survives it.
    if (_loadedPath != null && !_loading && !_seeking && !_ending) {
      await _core.tickPlayhead(_albumTimelineSeconds(_lastPositionSeconds));
    }
    final state = await _core.playerState(intentId: intent);
    return (state['soft_skip_target_seconds'] as num?)?.toDouble();
  }

  /// Sticky Skipped + advance (ADR-0017). Clears any soft-Skip arm.
  Future<void> _hardSkip(String intent) async {
    _softSkip.reset();
    await _decode.stop();
    // Commit timeline without pause(): pause clears album_index / playing and
    // races Soft player notices against the post-skip hub hard refresh.
    await _flushPlayhead(_lastPositionSeconds, force: true);
    final advanced = await _core.skip(intentId: intent);
    await _applyTransport(Transport.fromAdvance(advanced, intentId: intent));
  }

  /// Prefer local decode scope; fill Intent / Current from mesh `playerState`
  /// when this Device has not loaded audio yet.
  Future<({String? intentId, String? mixId})> _ensureMeshTransportScope() async {
    var intent = _intentId;
    var mix = _currentMixId;
    if (intent != null && mix != null) {
      return (intentId: intent, mixId: mix);
    }
    final state = await _core.playerState(intentId: intent);
    intent ??= state['intent_id'] as String? ??
        state['focused_intent_id'] as String?;
    mix ??= state['current_mix_id'] as String?;
    if (intent != null) {
      _intentId = intent;
    }
    if (mix != null) {
      _currentMixId = mix;
    }
    return (intentId: intent, mixId: mix);
  }

  /// Silence decode ahead of a verb that replaces what is loaded.
  Future<void> stopDecode() => _decode.stop();

  /// Whether the local AudioPlayer is currently decoding.
  Future<bool> get decodeIsPlaying => _decode.isPlaying;

  /// Peer yield / remote pause: stop decode without rewriting mesh mode.
  Future<void> pauseDecodeOnly() async {
    if (_ending) {
      return;
    }
    await _decode.pause();
    await _media.setPlaybackState(
      playing: false,
      position: _filePositionOf(_lastPositionSeconds),
    );
  }

  /// Inbound remote play (or yield takeover): core already armed transport.
  Future<void> resumeFromCoreArm() async {
    final state = await _core.playerState(intentId: _intentId);
    if (state['playing'] != true) {
      return;
    }
    final mixId = state['current_mix_id'] as String?;
    final intent = state['intent_id'] as String? ??
        state['focused_intent_id'] as String? ??
        _intentId;
    if (mixId == null || intent == null) {
      return;
    }
    final corePosition = (state['position_seconds'] as num?)?.toDouble();
    // Already decoding at (or near) the armed position — nothing to do.
    if (_currentMixId == mixId &&
        await _decode.isPlaying &&
        (corePosition == null ||
            (corePosition - _lastPositionSeconds).abs() <= 1.0)) {
      return;
    }
    await _applyTransport(
      Transport.loadArmed(
        intentId: intent,
        mixId: mixId,
        positionSeconds: corePosition,
      ),
    );
  }

  Future<void> onNaturalEnd() async {
    if (_ending) {
      return;
    }
    if (_loading) {
      // macOS: completed often fires during reload near track end; the state
      // stays completed and never re-emits after `_loading` clears.
      _pendingNaturalEnd = true;
      debugPrint('natural end deferred (loading)');
      return;
    }
    _ending = true;
    _pendingNaturalEnd = false;
    try {
      final duration = await _decode.duration;
      if (duration != null) {
        await _core.reportPlayhead(
          _albumTimelineSeconds(duration.inMilliseconds / 1000.0),
        );
      }
      final end = await _core.reportReleaseEnd();
      debugPrint(
        'natural end outcome=${end['outcome']} mixId=${end['mixId']} '
        'pos=${end['positionSeconds']}',
      );
      // Loading must not stop() first — macOS just_audio hang after completed
      // (stop+reload+play); setFilePath replaces the source. The reply carries
      // the timeline: do not require playerState.playing (pause race).
      await _applyTransport(
        Transport.fromReleaseEnd(end, intentId: _intentId),
      );
    } finally {
      _ending = false;
    }
  }

  void _requestNaturalEnd(String reason) {
    debugPrint(
      '$reason mix=$_currentMixId ending=$_ending loading=$_loading '
      'pending=$_pendingNaturalEnd',
    );
    unawaited(onNaturalEnd());
  }

  void _flushPendingNaturalEnd() {
    if (!_pendingNaturalEnd || _ending || _loading) {
      return;
    }
    _pendingNaturalEnd = false;
    debugPrint('flush pending natural end');
    unawaited(onNaturalEnd());
  }

  /// True when decode position is within ~250ms of duration (end-of-file).
  Future<bool> _isNearDecodeEnd() async {
    final total = await _decode.duration;
    if (total == null) {
      return false;
    }
    final totalMs = total.inMilliseconds;
    if (totalMs <= 0) {
      return false;
    }
    final posMs = (_lastPositionSeconds * 1000).round();
    return posMs + 250 >= totalMs;
  }

  Future<void> onAppQuit() async {
    _clearStartPositionGate();
    await _positionSub?.cancel();
    await _completedSub?.cancel();
    await _decode.stop();
  }

  void _armStartPositionGate(double startSeconds) {
    _awaitingStartTimer?.cancel();
    _awaitingStartPosition = true;
    _expectedStartSeconds = startSeconds;
    _awaitingStartTimer = Timer(const Duration(seconds: 2), () {
      _awaitingStartPosition = false;
      _awaitingStartTimer = null;
    });
  }

  void _clearStartPositionGate() {
    _awaitingStartTimer?.cancel();
    _awaitingStartTimer = null;
    _awaitingStartPosition = false;
  }

  bool _positionNearExpectedStart(double seconds) =>
      (seconds - _expectedStartSeconds).abs() <= 1.0;

  Future<void> _loadAndPlay(Transport load) async {
    _wantedLoad = load;
    if (_loading) {
      return;
    }
    _loading = true;
    try {
      while (_wantedLoad != null) {
        final wanted = _wantedLoad!;
        _wantedLoad = null;
        await _loadWanted(wanted);
      }
    } finally {
      _loading = false;
    }
    _flushPendingNaturalEnd();
  }

  Future<void> _loadWanted(Transport wanted) async {
    final intentId = wanted.intentId!;
    final mixId = wanted.mixId!;
    var playable = await _core.playablePath(
      intentId: intentId,
      mixId: mixId,
      timelineSeconds: wanted.positionSeconds,
    );
    // A newer Skip/Mark may have queued while playablePath ran — abandon this
    // load so we do not start audio for a retired Current.
    if (_wantedLoad != null) {
      return;
    }
    if (!playable.isReady) {
      // Soft not-ready (still fetching / no local file); do not crash play.
      // "album track missing" stays idle — do not chain into Release skip.
      debugPrint('play not ready for $mixId: ${playable.reason}');
      // Never skip on a cache miss: Skip is an immediate sticky Skipped, so a
      // Release that is merely not downloaded yet must stay in the Sequence.
      await _media.setPlaybackState(
        playing: false,
        position: Duration.zero,
      );
      return;
    }
    if (wanted.apply == TransportApply.loadUnarmed) {
      // Arm before loading: core owns the start position (e.g. a Peer's live
      // Playhead on takeover). The check above keeps unplayable Releases from
      // being armed at all.
      final armed = await _armCore(wanted);
      if (armed == null || _wantedLoad != null) {
        return;
      }
      playable = await _core.playablePath(
        intentId: intentId,
        mixId: mixId,
        timelineSeconds: armed,
      );
      if (_wantedLoad != null) {
        return;
      }
      if (!playable.isReady) {
        debugPrint('armed play not ready for $mixId: ${playable.reason}');
        await _decode.stop();
        await _pauseUnloadable(armed);
        return;
      }
    }
    _timelineBaseSeconds = playable.timelineBaseSeconds ?? 0;
    final startSeconds = playable.startSeconds ?? 0;
    // Capture stale bookmark before play ticks can reportPlayhead(≈0) and wipe it.
    double? bookmark;
    final albumStart = _timelineBaseSeconds + startSeconds;
    if (albumStart < softSkipMinBookmarkSeconds) {
      try {
        final state = await _core.playerState(intentId: intentId);
        bookmark = (state['bookmark_seconds'] as num?)?.toDouble();
      } catch (exc, stack) {
        debugPrint('soft-skip bookmark capture failed: $exc\n$stack');
      }
    }
    _softSkip.captureBookmark(bookmark);
    _lastPositionSeconds = startSeconds;
    _softSkip.disarm();
    // Arm before load: just_audio emits 0:00 on setFilePath before seek, and
    // the seekbar is still subscribed (unlike [_onPositionTick], which is off
    // until after load).
    _armStartPositionGate(startSeconds);
    debugPrint(
      'album load mix=$mixId path=${playable.path} '
      'base=$_timelineBaseSeconds start=$startSeconds '
      'bookmark=${_softSkip.stickyBookmarkSeconds}',
    );
    try {
      await _decode.load(
        path: playable.path!,
        startSeconds: startSeconds,
      );
    } catch (exc, stack) {
      // Unsupported formats (e.g. legacy WebM album blobs) must not crash.
      debugPrint('decode load failed for $mixId: $exc\n$stack');
      // Core is armed: do not leave it `playing` with no audio.
      await _pauseUnloadable(_albumTimelineSeconds(startSeconds));
      return;
    }
    if (_wantedLoad != null) {
      return;
    }
    _currentMixId = mixId;
    _loadedPath = playable.path;
    _lastPositionSeconds = startSeconds;
    await _positionSub?.cancel();
    await _completedSub?.cancel();
    _positionSub = _decode.positionStream.listen(_onPositionTick);
    // Primary end signal: ProcessingState.completed (position>=duration is
    // unreliable on just_audio / AVFoundation).
    _completedSub = _decode.completedStream.listen((_) {
      // While `_loading`, still call through so onNaturalEnd can defer
      // `_pendingNaturalEnd` (macOS completed-during-reload). After load,
      // ignore stale completed left by a BT route change until playhead
      // settles near the seek target.
      if (_awaitingStartPosition && !_loading) {
        debugPrint('completedStream ignored (awaiting start)');
        return;
      }
      _requestNaturalEnd('completedStream');
    });
    // Start audio before cover / playerState — those compete on the host queue.
    await _media.setPlaybackState(
      playing: true,
      position: _filePositionOf(startSeconds),
    );
    await _decode.play();
    unawaited(_refreshNowPlayingMetadata(intentId: intentId, mixId: mixId));
    // Reload near EOF can complete during load (subscription still old) or
    // leave the player already completed with no further emission.
    if (!_ending && await _isNearDecodeEnd()) {
      _pendingNaturalEnd = true;
      // Seek target is already EOF — do not wait for a "start" tick.
      _clearStartPositionGate();
    }
  }

  /// Arm transport for [wanted]; returns where core says decode starts, or
  /// null when core refused.
  Future<double?> _armCore(Transport wanted) async {
    // The outgoing source may still be audible; its ticks must not be reported
    // against the Release core is about to make Current. (The completed stream
    // stays: an end during the reload is deferred, not lost.)
    await _positionSub?.cancel();
    try {
      final armed = await _core.beginTransport(
        intentId: wanted.intentId!,
        mixId: wanted.mixId,
        positionSeconds: wanted.positionSeconds,
        holdPlayhead: wanted.holdPlayhead,
      );
      // Let the first tick commit, so the stored Playhead is fresh again.
      _lastPlayheadCommit = null;
      return (armed['positionSeconds'] as num).toDouble();
    } catch (exc, stack) {
      debugPrint('beginTransport failed for ${wanted.mixId}: $exc\n$stack');
      _loadedPath = null;
      await _decode.stop();
      await _media.setPlaybackState(
        playing: false,
        position: Duration.zero,
      );
      return null;
    }
  }

  /// Nothing to decode for what core holds: pause it at [timelineSeconds].
  Future<void> _pauseUnloadable(double timelineSeconds) async {
    _loadedPath = null;
    // Bypass pause() _ending guard — natural-end reload can fail here.
    try {
      await _core.pause(positionSeconds: timelineSeconds);
    } catch (exc, stack) {
      debugPrint('pause after failed load failed: $exc\n$stack');
    }
    await _media.setPlaybackState(
      playing: false,
      position: Duration.zero,
    );
  }

  Future<void> _refreshNowPlayingMetadata({
    required String intentId,
    required String mixId,
  }) async {
    try {
      final state = await _core.playerState(intentId: intentId);
      final cover = await _core.coverPath(mixId);
      if (_currentMixId != mixId) {
        return;
      }
      await _media.updateMetadata(
        NowPlayingMetadata(
          id: _nowPlayingMediaId(mixId, state),
          title: displayTitleFromPlayerState(state),
          artist: state['artist'] as String?,
          album: _nowPlayingAlbum(state),
          duration: _nowPlayingDuration(state),
          artworkPath: cover,
          trackNumber: _nowPlayingTrackNumber(state),
          trackCount: _nowPlayingTrackCount(state),
        ),
      );
    } catch (exc, stack) {
      debugPrint('now-playing metadata refresh failed: $exc\n$stack');
    }
  }

  void _onPositionTick(Duration position) {
    if (_seeking) {
      return;
    }
    final seconds = position.inMilliseconds / 1000.0;
    if (_awaitingStartPosition) {
      if (!_positionNearExpectedStart(seconds)) {
        // Prior source / route-change residue — not the new file's playhead.
        return;
      }
      _clearStartPositionGate();
    }
    _lastPositionSeconds = seconds;
    _softSkip.publish();
    unawaited(_flushPlayhead(seconds));
    // Backup end detection when a platform emits a final position tick.
    unawaited(_decode.duration.then((total) {
      if (total == null ||
          _ending ||
          _seeking ||
          _loading ||
          _awaitingStartPosition) {
        return;
      }
      final totalMs = total.inMilliseconds;
      if (totalMs > 0 && position.inMilliseconds + 25 >= totalMs) {
        _requestNaturalEnd('position near end');
      }
    }));
  }

  Future<void> _flushPlayhead(double decodeSeconds, {bool force = false}) async {
    // Natural-end owns the final playhead + reportReleaseEnd; ignore ticks.
    // Seek owns the playhead until decode lands; ignore stale ticks.
    if ((_ending || _seeking) && !force) {
      return;
    }
    final timeline = _albumTimelineSeconds(decodeSeconds);
    if (!_softSkip.admitPlayhead(timeline, force: force)) {
      return;
    }
    final now = DateTime.now();
    final shouldReport = force ||
        _lastPlayheadCommit == null ||
        now.difference(_lastPlayheadCommit!) >= playheadThrottle;
    if (shouldReport) {
      _lastPlayheadCommit = now;
      _lastPlayheadTick = now;
      await _core.reportPlayhead(timeline);
      return;
    }
    // Live tick so Peer playhead / yield see the audible offset (no Event).
    if (_lastPlayheadTick == null ||
        now.difference(_lastPlayheadTick!) >= playheadTickThrottle) {
      _lastPlayheadTick = now;
      await _core.tickPlayhead(timeline);
    }
  }

  double _albumTimelineSeconds(double decodeSeconds) =>
      _timelineBaseSeconds + decodeSeconds;

  /// File-relative elapsed for OS Now Playing (not album timeline).
  Duration _filePositionOf(double seconds) =>
      Duration(milliseconds: (seconds * 1000).round());
}

/// Player chrome / Now Playing title: track title when `album_index` is set.
String displayTitleFromPlayerState(Map<String, dynamic> state) {
  final artist = state['artist'] as String?;
  final releaseYear = state['release_year'];
  final index = state['album_index'];
  final tracks = state['tracks'];
  if (index is int && tracks is List && index >= 0 && index < tracks.length) {
    final track = tracks[index];
    if (track is Map && track['title'] is String) {
      final title = track['title'] as String;
      if (title.isNotEmpty) {
        final cleaned = displayTitleCleanup(
          title,
          artist: artist,
          releaseYear: releaseYear,
        );
        return cleaned.isEmpty ? title : cleaned;
      }
    }
  }
  final releaseTitle = state['title'] as String?;
  if (releaseTitle == null || releaseTitle.isEmpty) {
    return 'Unknown';
  }
  final cleaned = displayTitleCleanup(
    releaseTitle,
    artist: artist,
    releaseYear: releaseYear,
  );
  return cleaned.isEmpty ? releaseTitle : cleaned;
}

/// MediaSession id: mix id, plus track index for albums so AVRCP refreshes art.
String _nowPlayingMediaId(String mixId, Map<String, dynamic> state) {
  final trackNumber = _nowPlayingTrackNumber(state);
  if (trackNumber != null) {
    return '$mixId#$trackNumber';
  }
  return mixId;
}

/// Release title for METADATA_KEY_ALBUM (AVRCP / car displays).
String? _nowPlayingAlbum(Map<String, dynamic> state) {
  final title = state['title'];
  if (title is String && title.isNotEmpty) {
    return title;
  }
  return null;
}

int? _nowPlayingTrackNumber(Map<String, dynamic> state) {
  final index = state['album_index'];
  if (index is int && index >= 0) {
    return index + 1;
  }
  return null;
}

int? _nowPlayingTrackCount(Map<String, dynamic> state) {
  final tracks = state['tracks'];
  if (tracks is List && tracks.isNotEmpty) {
    return tracks.length;
  }
  return null;
}

Duration? _nowPlayingDuration(Map<String, dynamic> state) {
  final index = state['album_index'];
  final tracks = state['tracks'];
  if (index is int && tracks is List && index >= 0 && index < tracks.length) {
    final track = tracks[index];
    if (track is Map && track['duration_seconds'] is num) {
      return Duration(seconds: (track['duration_seconds'] as num).round());
    }
  }
  if (state['duration_seconds'] is num) {
    return Duration(seconds: (state['duration_seconds'] as num).round());
  }
  return null;
}
