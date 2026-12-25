import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../device_core/playback_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../view_hub/annotate_verbs.dart';
import '../view_hub/shell_view_hub.dart';

/// Player job: now-playing metadata + annotate + transport + Focus intent.
///
/// Paints from the [ShellViewHub] `player` section (metadata, transport flags,
/// annotate state) — no polling. Seekbar ticks are **not** part of this
/// controller's state: they stay Shell-local on
/// [ShellPlaybackController.timelinePositions]. Verbs go through Device core;
/// successful ones request hard intake for the sections they change.
///
/// Keeps Intent summaries / [intentId] in sync for bootstrap and mesh Focus
/// adoption; Playlog owns the Focus select + Play intent chrome.
class PlayerController extends ChangeNotifier {
  PlayerController({
    required DeviceCoreClient core,
    required ShellViewHub hub,
    required ShellPlaybackController playback,
  })  : _core = core,
        _hub = hub,
        _playback = playback {
    _verbs = AnnotateVerbs(
      core: core,
      hub: hub,
      pendingSection: ShellSection.player,
      hardSections: _annotateSections,
    );
    _sub = _hub.subscribe(ShellSection.player).listen(_onEvent);
    _intentsSub = _hub.subscribe(ShellSection.intents).listen((_) {
      unawaited(_reloadIntents());
    });
    _playlogSub = _hub.subscribe(ShellSection.playlog).listen((_) {
      if (_adoptSyncedFocus()) {
        notifyListeners();
      }
    });
    _peersSub = _hub.subscribe(ShellSection.peers).listen((_) {
      if (!_disposed) {
        _syncRemotePlayheadPolling();
        notifyListeners();
      }
    });
    _softSkipChromeListener = () {
      if (!_disposed) {
        notifyListeners();
      }
    };
    _playback.softSkipChrome.addListener(_softSkipChromeListener);
    unawaited(_loadLocalDeviceId());
    unawaited(_reloadIntents(initial: true));
    if (_hub.view(ShellSection.player).snapshot == null) {
      unawaited(_hub.requestRefresh(ShellSection.player, ApplyStrength.soft));
    } else {
      _onApply();
    }
    if (_hub.view(ShellSection.peers).snapshot == null) {
      unawaited(_hub.requestRefresh(ShellSection.peers, ApplyStrength.soft));
    }
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;
  final ShellPlaybackController _playback;
  late final AnnotateVerbs _verbs;
  late final StreamSubscription<HubViewEvent> _sub;
  late final StreamSubscription<HubViewEvent> _intentsSub;
  late final StreamSubscription<HubViewEvent> _playlogSub;
  late final StreamSubscription<HubViewEvent> _peersSub;
  late final VoidCallback _softSkipChromeListener;

  String? _coverMixId;
  String? _coverPath;
  Object? _lastError;
  bool _disposed = false;
  bool _focusing = false;
  /// Optimistic Play/Pause chrome until the next confirmed player apply.
  bool? _playingOverride;
  String? _localDeviceId;
  double? _remotePositionSeconds;
  Timer? _remotePlayheadTimer;
  static const _remotePlayheadInterval = Duration(seconds: 2);

  /// Intent list for the PlayerBar Focus dropdown.
  List<IntentSummary> intents = const <IntentSummary>[];

  /// Focused / browsed Intent (scopes Playlog pulls via [ShellViewHub.playbackIntentId]).
  String? intentId;

  /// Confirmed Player section DTO (`null` until the first apply).
  CoreJson? get state => _hub.view(ShellSection.player).snapshot;

  String? get currentMixId => state?['current_mix_id'] as String?;

  bool get playing => _playingOverride ?? state?['playing'] == true;

  /// Mesh mode is owned by another Device and local decode is idle.
  bool get remoteOwned {
    final s = state;
    if (s == null || playing) {
      return false;
    }
    final mode = s['listening_mode'] as String?;
    if (mode != 'playing' && mode != 'paused') {
      return false;
    }
    final listeningId = s['listening_device_id'] as String?;
    final local = _localDeviceId;
    return listeningId != null && local != null && listeningId != local;
  }

  /// Listening peer is meet-online per the Peers section (`status == online`).
  bool get remotePeerOnline {
    final id = state?['listening_device_id'] as String?;
    if (id == null) {
      return false;
    }
    final peers = _hub.view(ShellSection.peers).snapshot?['peers'];
    if (peers is! List) {
      return false;
    }
    for (final peer in peers) {
      if (peer is Map && peer['id'] == id) {
        return peer['status'] == 'online';
      }
    }
    return false;
  }

  /// Online remote owner: blue Pause/Play + live playhead poll.
  bool get remoteListening => remoteOwned && remotePeerOnline;

  /// Seekbar label-strip status when [remoteOwned].
  String? get remoteStatusLabel {
    if (!remoteOwned) {
      return null;
    }
    final name = state?['listening_device_name'] as String? ?? 'peer';
    if (!remotePeerOnline) {
      return 'played on $name (offline)';
    }
    final mode = state?['listening_mode'] as String?;
    if (mode == 'paused') {
      return 'paused on $name';
    }
    return 'playing on $name';
  }

  /// Blue when controllable; grey when the Listening peer is offline.
  bool get remoteStatusOffline => remoteOwned && !remotePeerOnline;

  /// Live peer playhead when remotely controllable; else null.
  double? get remotePositionSeconds =>
      remoteListening ? _remotePositionSeconds : null;

  /// Release title, or the current Album track title when `album_index` is set.
  String get displayTitle {
    final s = state;
    if (s == null) {
      return 'Now playing';
    }
    final title = displayTitleFromPlayerState(s);
    return title == 'Unknown' ? 'Now playing' : title;
  }

  String? get coverPath => _coverPath;

  /// Last verb failure (cleared by the next verb). Surfaced by the Player bar.
  Object? get lastError => _lastError;

  Stream<double> get timelinePositions => _playback.timelinePositions;

  /// Skip chip: armed `>>` / green bookmark cue.
  SoftSkipChrome get softSkipChrome => _playback.softSkipChrome.value;

  /// Green seekbar bookmark (SoftSkipPolicy merges Shell sticky and hub value).
  double? get bookmarkSeconds => _playback.bookmarkSeconds(
        (state?['bookmark_seconds'] as num?)?.toDouble(),
      );

  /// Annotate-kit view of the now-playing Release: confirmed Player section
  /// fields with the pending overlay (Rate / Reject) merged on top.
  Map<String, dynamic> get annotateMix {
    final mixId = currentMixId;
    final confirmed = <String, dynamic>{
      'rejected': state?['rejected'] == true,
      'stars': state?['stars'],
      'tags': state?['tags'] ?? const <String>[],
    };
    if (mixId == null) {
      return confirmed;
    }
    return AnnotateOverlay.fold(
      confirmed,
      _hub.view(ShellSection.player, entityId: mixId).pending,
      entityId: mixId,
    ).data;
  }

  /// A soft apply held back by a focused Tag draft is not painted; the hub
  /// replays it as one full event when the draft closes.
  void _onEvent(HubViewEvent event) {
    if (event.cause == HubViewCause.replaceSoft &&
        event.paint == HubPaintMode.pendingOnly) {
      return;
    }
    _onApply();
  }

  void _onApply() {
    if (_disposed) {
      return;
    }
    final mixId = currentMixId;
    // Cover follows Release id; Album track advances keep the same cover.
    // coverPath may return null while a background ensure runs — retry when
    // Player soft-notices after ensure marks the section.
    if (mixId != _coverMixId) {
      _coverMixId = mixId;
      _coverPath = null;
      if (mixId != null) {
        unawaited(_loadCover(mixId));
      }
    } else if (mixId != null && _coverPath == null) {
      unawaited(_loadCover(mixId));
    }
    _syncRemotePlayheadPolling();
    if (remoteOwned && _hub.view(ShellSection.peers).snapshot == null) {
      unawaited(_hub.requestRefresh(ShellSection.peers, ApplyStrength.soft));
    }
    unawaited(_syncDecodeToCorePlaying());
    // Always notify: title may change via album_index without mix id change.
    notifyListeners();
  }

  Future<void> _loadLocalDeviceId() async {
    try {
      _localDeviceId = await _core.deviceId();
    } catch (_) {
      // Hub tests may construct before start; remote chrome stays off.
      return;
    }
    if (!_disposed) {
      _syncRemotePlayheadPolling();
      notifyListeners();
    }
  }

  void _syncRemotePlayheadPolling() {
    if (!remoteListening) {
      _remotePlayheadTimer?.cancel();
      _remotePlayheadTimer = null;
      _remotePositionSeconds = null;
      return;
    }
    if (_remotePlayheadTimer != null) {
      return;
    }
    unawaited(_refreshRemotePlayhead());
    _remotePlayheadTimer = Timer.periodic(_remotePlayheadInterval, (_) {
      unawaited(_refreshRemotePlayhead());
    });
  }

  Future<void> _refreshRemotePlayhead() async {
    final deviceId = state?['listening_device_id'] as String?;
    if (!remoteListening || deviceId == null) {
      return;
    }
    try {
      final head = await _core.peerPlayhead(deviceId);
      if (_disposed || !remoteListening) {
        return;
      }
      _remotePositionSeconds =
          (head['position_seconds'] as num?)?.toDouble();
      notifyListeners();
    } catch (_) {
      // Keep last Event / sample; control taps surface their own errors.
    }
  }

  /// Peer yield and remote pause/play: keep decode aligned with core `playing`.
  Future<void> _syncDecodeToCorePlaying() async {
    final corePlaying = state?['playing'] == true;
    final decoding = await _playback.decodeIsPlaying;
    if (_disposed || corePlaying == decoding) {
      return;
    }
    if (!corePlaying) {
      await _playback.pauseDecodeOnly();
      return;
    }
    final listening = state?['listening_device_id'] as String?;
    if (listening != null && listening == _localDeviceId) {
      await _playback.resumeFromCoreArm();
    }
  }

  Future<void> _loadCover(String mixId) async {
    try {
      final path = await _core.coverPath(mixId);
      if (_disposed || _coverMixId != mixId) {
        return;
      }
      _coverPath = path;
      notifyListeners();
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _reloadIntents({bool initial = false}) async {
    try {
      intents = await _core.intents();
    } catch (error) {
      _fail(error);
      return;
    }
    if (_disposed) {
      return;
    }
    final stillThere = intents.any((i) => i.id == intentId);
    if (!stillThere) {
      final next = _preferredIntentId() ??
          (intents.isEmpty ? null : intents.first.id);
      intentId = next;
      _hub.playbackIntentId = next;
      if (initial && next != null && _playback.intentId == null) {
        await _playback.selectIntent(next);
      }
    } else {
      _adoptSyncedFocus();
    }
    notifyListeners();
  }

  String? _preferredIntentId() {
    final fromHub = _hub.playbackIntentId;
    if (fromHub != null && intents.any((i) => i.id == fromHub)) {
      return fromHub;
    }
    final playlog = _hub.view(ShellSection.playlog).snapshot;
    if (playlog != null) {
      for (final key in const ['focused_intent_id', 'intent_id']) {
        final id = playlog[key];
        if (id is String && intents.any((i) => i.id == id)) {
          return id;
        }
      }
    }
    final playerIntent = state?['intent_id'];
    if (playerIntent is String && intents.any((i) => i.id == playerIntent)) {
      return playerIntent;
    }
    return null;
  }

  /// Follow mesh Focus from the Playlog snapshot unless mid-commit.
  /// Returns true when [intentId] changed.
  bool _adoptSyncedFocus() {
    if (_focusing) {
      return false;
    }
    final focused =
        _hub.view(ShellSection.playlog).snapshot?['focused_intent_id'];
    if (focused is String &&
        focused != intentId &&
        intents.any((i) => i.id == focused)) {
      intentId = focused;
      _hub.playbackIntentId = focused;
      return true;
    }
    return false;
  }

  /// Focus intent: commit the dropdown pick to the Event log. Does not start
  /// playback (transport stays on Play / Play intent elsewhere).
  Future<void> selectIntent(String id) async {
    _focusing = true;
    try {
      await _playback.listen.focus(
        id,
        hub: _hub,
        onCommitted: () {
          _focusing = false;
          if (!_disposed) {
            intentId = id;
            notifyListeners();
          }
        },
      );
    } catch (error) {
      _fail(error);
    } finally {
      _focusing = false;
    }
  }

  // --- transport ------------------------------------------------------------

  static const _transportSections = [
    ShellSection.player,
    ShellSection.playlog,
  ];

  Future<void> togglePlay() {
    final s = state;
    if (s == null || s['current_mix_id'] == null) {
      return Future<void>.value();
    }
    final nextPlaying = !playing;
    _playingOverride = nextPlaying;
    notifyListeners();
    return _verb(
      invoke: () async {
        if (!nextPlaying) {
          await _playback.pause();
          return;
        }
        // Cold start: local transport intent is null while chrome still shows
        // mesh Current — use Focused Intent so beginTransport arms the right plan.
        final intent = s['intent_id'] as String? ??
            s['focused_intent_id'] as String?;
        // With no Intent yet, resume picks Explore / the first one.
        await _playback.listen.resume(
          intentId: intent,
          currentMixId: s['current_mix_id'] as String,
        );
      },
      sections: _transportSections,
      awaitRefresh: false,
    ).whenComplete(() {
      if (!_disposed) {
        _playingOverride = null;
        notifyListeners();
      }
    });
  }

  Future<void> skip() => _verb(
        invoke: _playback.skip,
        sections: _transportSections,
        awaitRefresh: false,
      );

  Future<void> stop() => _verb(
        invoke: () async {
          _playingOverride = false;
          notifyListeners();
          await _playback.stop();
        },
        sections: _transportSections,
        awaitRefresh: false,
      ).whenComplete(() {
        if (!_disposed) {
          _playingOverride = null;
          notifyListeners();
        }
      });

  /// Blue Stop-slot: pause or resume the Device that owns mesh Listening mode.
  Future<void> remoteTogglePlay() {
    final deviceId = state?['listening_device_id'] as String?;
    if (!remoteListening || deviceId == null) {
      return Future<void>.value();
    }
    final pauseRemote = state?['listening_mode'] == 'playing';
    return _verb(
      invoke: () async {
        if (pauseRemote) {
          await _core.peerPause(deviceId);
        } else {
          await _core.peerPlay(deviceId);
        }
        await _refreshRemotePlayhead();
      },
      sections: _transportSections,
      awaitRefresh: true,
    );
  }

  /// Mark played = Last heard + Played + next (not Skip). Played changes
  /// Sequence / intents; Mixes lands via soft notice (avoid host-queue stall).
  Future<void> markPlayed() => _verb(
        invoke: _playback.markPlayed,
        sections: const [
          ShellSection.player,
          ShellSection.playlog,
          ShellSection.intents,
        ],
        awaitRefresh: false,
      );

  /// [albumTimelineSeconds] is the Release timeline position (same unit as the
  /// Player section `position_seconds`).
  Future<void> seek(double albumTimelineSeconds) => _verb(
        invoke: () => _playback.seek(albumTimelineSeconds),
        sections: const [ShellSection.player],
      );

  // --- annotate (Rate / Tag / Reject; Player has no Un-reject) -------------------

  /// Notices already soft-mark Mixes on annotate Events; hard mixesSnapshot
  /// starves the host queue behind transport.
  static const _annotateSections = [
    ShellSection.player,
    ShellSection.playlog,
  ];

  Future<void> rate(int stars) =>
      _annotate((mixId) => _verbs.rate(mixId, stars));

  /// Reject the now-playing Release and advance. Decode starts on the next
  /// Release before Catalog / Playlog hard refreshes (those run unawaited so
  /// the bar stays responsive).
  Future<void> reject() {
    final mixId = currentMixId;
    if (mixId == null) {
      return Future<void>.value();
    }
    return _guard(() async {
      _hub.setPending(ShellSection.player, mixId, HubVerb.reject, true);
      try {
        await _playback.rejectAndContinue();
        await _hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
        unawaited(
          _hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard),
        );
        unawaited(
          _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard),
        );
        return null;
      } catch (_) {
        if (!_disposed) {
          _hub.dropPending(ShellSection.player, mixId, HubVerb.reject);
        }
        rethrow;
      }
    });
  }

  Future<void> tag(String tag) => _annotate((mixId) => _verbs.tag(mixId, tag));

  Future<void> untag(String tag) =>
      _annotate((mixId) => _verbs.untag(mixId, tag));

  Future<List<String>> suggestTags({String query = ''}) =>
      _verbs.suggestTags(query: query);

  Future<void> _annotate(Future<void> Function(String mixId) run) {
    final mixId = currentMixId;
    if (mixId == null) {
      return Future<void>.value();
    }
    return _guard(() => run(mixId));
  }

  Future<void> _verb({
    required Future<void> Function() invoke,
    required Iterable<ShellSection> sections,
    bool awaitRefresh = true,
  }) =>
      _guard(
        () => _hub.runMutation<void>(
          invoke: invoke,
          hardSections: sections,
          awaitRefresh: awaitRefresh,
        ),
      );

  Future<void> _guard(Future<Object?> Function() run) async {
    _lastError = null;
    try {
      await run();
    } catch (error) {
      _fail(error);
    }
  }

  void _fail(Object error) {
    if (_disposed) {
      return;
    }
    _lastError = error;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _remotePlayheadTimer?.cancel();
    _remotePlayheadTimer = null;
    _playback.softSkipChrome.removeListener(_softSkipChromeListener);
    unawaited(_sub.cancel());
    unawaited(_intentsSub.cancel());
    unawaited(_playlogSub.cancel());
    unawaited(_peersSub.cancel());
    super.dispose();
  }
}
