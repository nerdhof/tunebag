import '../device_core/playback_core_client.dart';
import '../view_hub/shell_view_hub.dart';
import 'shell_playback_controller.dart';

/// The one mapping from listener gestures onto Device core verbs (ADR-0017,
/// UI-ACTIONS). Reached as `ShellPlaybackController.listen`. Core decides and
/// refuses; this only picks the verb. Skip is not here: it stays soft-first on
/// the playback controller (SoftSkipPolicy, then hard `skip`).
class ListenAction {
  ListenAction({
    required PlaybackCoreClient core,
    required ShellPlaybackController playback,
  })  : _core = core,
        _playback = playback;

  final PlaybackCoreClient _core;
  final ShellPlaybackController _playback;

  /// Whether a Playlog snapshot's Intent-scoped facts (rows, `playing`,
  /// head) still describe [intentId]. They lag a Focus until the refresh lands.
  static bool paints(Map<String, dynamic>? playlog, String? intentId) {
    final painted = playlog?['intent_id'];
    return painted is! String || painted == intentId;
  }

  /// Focus intent: commit to the Event log, then re-scope and hard-refresh the
  /// Playlog. Current, mode and audio are untouched. Rows stay painted until
  /// the refresh lands. A refused Focus throws and changes nothing.
  /// [onCommitted] runs after core accepts, before the refresh.
  Future<void> focus(
    String intentId, {
    required ShellViewHub hub,
    void Function()? onCommitted,
  }) async {
    await _core.focusIntent(intentId);
    hub.playbackIntentId = intentId;
    onCommitted?.call();
    await hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
  }

  /// Play intent: the Focused head (or [mixId]) becomes Current and plays here.
  /// Returns core's not-local message, else null.
  Future<String?> playIntent(String intentId, {String? mixId}) =>
      _playback.playIntent(intentId: intentId, mixId: mixId);

  /// Skip-to (row ▶ / Play now): Play intent on [mixId]. While [playlog] still
  /// paints another Intent the mix is dropped, since core would refuse it
  /// against the new Intent's filter.
  Future<String?> skipTo({
    required String intentId,
    required String mixId,
    required Map<String, dynamic>? playlog,
  }) =>
      playIntent(intentId, mixId: paints(playlog, intentId) ? mixId : null);

  /// Resume the mesh Current on this Device; never picks a new one while there
  /// is one. Paused mode is core's `resumeListening`. Otherwise surfaces pass
  /// the Intent that scopes Shell transport, OS ▶ passes none, and Player ▶
  /// also names the painted Current, which is reloaded as is.
  Future<void> resume({String? intentId, String? currentMixId}) async {
    // Authoritative paused check. Callers that read a painted Playlog only
    // route the gesture here; its `listening_mode` may lag the core.
    final state = await _core.playerState(intentId: intentId);
    if (state['listening_mode'] == 'paused') {
      await _playback.resumeListening(
        mixId: state['current_mix_id'] as String?,
      );
      return;
    }
    if (intentId != null && currentMixId != null) {
      await _playback.playMix(intentId: intentId, mixId: currentMixId);
      return;
    }
    if (intentId != null) {
      await _playback.selectIntent(intentId);
    }
    await _playback.resumeOrPlayCurrent();
  }

  /// Playlog toolbar ▶/⏸ for the browsed Intent: Pause while it plays, resume a
  /// paused Current that is its Sequence head (story 14), else Play intent.
  Future<String?> toolbarPlay(
    String intentId, {
    required Map<String, dynamic>? playlog,
  }) async {
    final painted = paints(playlog, intentId) ? playlog : null;
    if (painted?['playing'] == true) {
      await _playback.pause();
      return null;
    }
    if (painted?['listening_mode'] == 'paused' &&
        painted?['current_is_focused_head'] == true &&
        painted?['current_mix_id'] is String) {
      await resume(intentId: intentId);
      return null;
    }
    return playIntent(intentId);
  }

  /// Playlog ▶ on the Current or an upcoming row: resume when the mesh is
  /// paused on that very Release (mode and Current are mesh-wide), else Skip-to.
  Future<String?> rowPlay({
    required String intentId,
    required String mixId,
    required bool isCurrent,
    required Map<String, dynamic>? playlog,
  }) async {
    if (isCurrent && playlog?['listening_mode'] == 'paused') {
      await resume(intentId: intentId);
      return null;
    }
    return skipTo(intentId: intentId, mixId: mixId, playlog: playlog);
  }

  /// Previous. A past row ◀ names its Release; OS ◀ passes none and takes
  /// core's `retained_previous` cushion from `playerState`. Either way the verb
  /// is `previousRestore`. OS ◀ with no playable cushion restarts the Release
  /// in play.
  Future<String?> previous({String? mixId}) async {
    if (mixId != null) {
      return _playback.previousRestore(mixId: mixId);
    }
    final intent = _playback.intentId;
    if (intent == null) {
      return null;
    }
    final state = await _core.playerState(intentId: intent);
    final cushion = state['retained_previous'] as Map?;
    await _playback.stopDecode();
    if (cushion != null && cushion['playable'] == true) {
      return _playback.previousRestore(mixId: cushion['mix_id'] as String);
    }
    final current = _playback.currentMixId;
    if (current != null) {
      await _playback.playMix(
        intentId: intent,
        mixId: current,
        timelineSeconds: 0,
      );
    }
    return null;
  }
}
