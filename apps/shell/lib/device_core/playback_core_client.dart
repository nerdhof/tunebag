/// Playback + playlog verbs on the Device core (bridge ``invoke`` seam).

abstract class PlaybackCoreClient {
  Future<List<IntentSummary>> intents();

  Future<Map<String, dynamic>> playlog(String intentId);

  /// Focus intent (Event log): mesh-wide upcoming Sequence. Never changes
  /// Current, mode, or yields Peers.
  Future<void> focusIntent(String intentId);

  Future<Map<String, dynamic>> playerState({String? intentId});

  /// Play intent (Event log): Focused Intent's head (or [mixId], Playlog row
  /// ▶) becomes Current and plays on this Device; peers yield. Keys: `mixId`,
  /// `playing`, `positionSeconds`, optional `message` (nothing local).
  Future<Map<String, dynamic>> playIntent({String? intentId, String? mixId});

  /// Resume the mesh Current on this Device when Listening mode is `paused`
  /// (refused otherwise); peers yield. Same reply keys as [previousRestore].
  Future<Map<String, dynamic>> resumeListening();

  /// Previous-restore (Event log) on a Playlog past row: un-Played / un-Skipped,
  /// Sequence[0] of the row's source Intent, Focus, Current, play here; peers
  /// yield. Same reply keys as [playIntent] (`intentId`, `mixId`, `playing`,
  /// `positionSeconds`).
  Future<Map<String, dynamic>> previousRestore({required String mixId});

  Future<String> beginTransport({
    required String intentId,
    String? mixId,
  });

  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  });

  Future<double> reportPlayhead(double positionSeconds);

  /// Shell natural end. Outcome drives reload without trusting `playing`.
  ///
  /// Keys: `outcome` (`track_advance`|`release_continue`|`idle`), `mixId`,
  /// `positionSeconds`.
  Future<Map<String, dynamic>> reportReleaseEnd();

  /// Immediate sticky Skip + advance from the Focused Intent. The new Current's
  /// id when this Device now decodes it; `null` when stopped (not local /
  /// nothing left) so Shell loads nothing.
  Future<String?> skip({String? intentId});

  Future<void> pause({double? positionSeconds});

  Future<double> seek(double positionSeconds);

  /// Stop decode transport via core (distinct from [DeviceCoreClient.stop] host teardown).
  Future<void> stopPlayback();

  /// Live playhead from a trusted Peer (`GET /api/player/playhead`, ~1.5s timeout).
  Future<Map<String, dynamic>> peerPlayhead(String deviceId);

  /// Pause decode + mesh mode on a trusted Peer (`POST /api/player/pause`).
  Future<Map<String, dynamic>> peerPause(String deviceId);

  /// Resume / play on a trusted Peer (`POST /api/player/play`).
  Future<Map<String, dynamic>> peerPlay(String deviceId);

  /// Same contract as [skip] for the mesh Current; another [mixId] only marks
  /// that Release Played and returns it.
  Future<String?> markPlayed({String? mixId});

  /// Player Reject of the mesh Current: `MIX_REJECTED` + settle next (no sticky
  /// Skipped). Same return contract as [skip] / [markPlayed] for decode.
  Future<String?> rejectAndContinue({String? intentId});

  Future<String?> coverPath(String mixId);

  /// Local artist image path (`covers/<artistId>`), or null while fetching.
  Future<String?> artistCoverPath(String artistId);
}

class IntentSummary {
  const IntentSummary({required this.id, required this.name});

  final String id;
  final String name;
}

class PlayablePathResult {
  const PlayablePathResult.ready({
    required this.path,
    required this.startSeconds,
    this.timelineBaseSeconds = 0,
  }) : reason = null;

  const PlayablePathResult.notReady(this.reason)
      : path = null,
        startSeconds = null,
        timelineBaseSeconds = null;

  final String? path;
  final double? startSeconds;
  /// Album-timeline seconds at the start of [path] (0 for Mix / track 0).
  final double? timelineBaseSeconds;
  final String? reason;

  bool get isReady => path != null;

  factory PlayablePathResult.fromJson(Map<String, dynamic> json) {
    final ready = json['ready'] == true;
    if (!ready) {
      return PlayablePathResult.notReady(json['reason'] as String? ?? 'unknown');
    }
    return PlayablePathResult.ready(
      path: json['path'] as String,
      startSeconds: (json['startSeconds'] as num).toDouble(),
      timelineBaseSeconds: (json['timelineBaseSeconds'] as num?)?.toDouble() ?? 0,
    );
  }
}