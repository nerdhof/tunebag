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
  /// Sequence[0] of the Focused Intent when the filter matches (else source /
  /// any matching), Current, play here; peers yield. Same reply keys as
  /// [playIntent] (`intentId`, `mixId`, `playing`, `positionSeconds`).
  Future<Map<String, dynamic>> previousRestore({required String mixId});

  /// Arm Shell-hosted decode (mesh Current + `playing`, peers yield). Same
  /// reply keys as [playIntent]; decode starts at `positionSeconds`.
  ///
  /// [positionSeconds] is an explicit start (seek / restart) and wins over
  /// everything; otherwise core picks: the listening Peer's Playhead on
  /// takeover, else the Event log. [holdPlayhead] resumes an unstopped
  /// Release at its stored Playhead whatever its age.
  Future<Map<String, dynamic>> beginTransport({
    required String intentId,
    String? mixId,
    double? positionSeconds,
    bool holdPlayhead = false,
  });

  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  });

  /// Non-durable live Playhead for Peer playhead / yield (no Event).
  Future<double> tickPlayhead(double positionSeconds);

  Future<double> reportPlayhead(double positionSeconds);

  /// Shell natural end. Outcome drives reload without trusting `playing`.
  ///
  /// Keys: `outcome` (`track_advance`|`release_continue`|`idle`), `mixId`,
  /// `positionSeconds`.
  Future<Map<String, dynamic>> reportReleaseEnd();

  /// Immediate sticky Skip + advance from the Focused Intent.
  /// Reply: new Current (`mixId`, may be set while `playing` is false when not
  /// local), `retiredMixId`, optional `message`.
  Future<AdvanceReply> skip({String? intentId});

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

  /// Mark played + settle next on a trusted Peer (`POST /api/player/mark_played`).
  Future<Map<String, dynamic>> peerMarkPlayed(String deviceId);

  /// Hard skip + settle next on a trusted Peer (`POST /api/player/skip`).
  Future<Map<String, dynamic>> peerSkip(String deviceId);

  /// Mesh Current: Last heard + Played + settle (same reply as [skip]). Another
  /// [mixId] only marks that Release Played (`playing` false, no settle).
  /// Optional [intentId] is the Focus fallback hint (same as [skip]).
  Future<AdvanceReply> markPlayed({String? mixId, String? intentId});

  /// Player Reject of the mesh Current: `MIX_REJECTED` + settle next (no sticky
  /// Skipped). Same reply as [skip].
  Future<AdvanceReply> rejectAndContinue({String? intentId});

  Future<String?> coverPath(String mixId);

  /// Local artist image path (`covers/<artistId>`), or null while fetching.
  Future<String?> artistCoverPath(String artistId);
}

class IntentSummary {
  const IntentSummary({required this.id, required this.name});

  final String id;
  final String name;
}

/// Skip / Mark played / Reject-and-continue settle reply (`Advanced::reply`).
class AdvanceReply {
  const AdvanceReply({
    this.mixId,
    required this.playing,
    this.message,
    this.retiredMixId,
  });

  /// New mesh Current (`null` when the Focused Sequence had nothing left).
  final String? mixId;

  /// True when this Device now decodes [mixId].
  final bool playing;

  final String? message;
  final String? retiredMixId;

  factory AdvanceReply.fromJson(Map<String, dynamic> json) => AdvanceReply(
        mixId: json['mixId'] as String?,
        playing: json['playing'] == true,
        message: json['message'] as String?,
        retiredMixId: json['retiredMixId'] as String?,
      );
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