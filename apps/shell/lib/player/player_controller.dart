import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../view_hub/annotate_verbs.dart';
import '../view_hub/shell_view_hub.dart';

/// Player job: now-playing metadata + annotate + transport verbs.
///
/// Paints from the [ShellViewHub] `player` section (metadata, transport flags,
/// annotate state) — no polling. Seekbar ticks are **not** part of this
/// controller's state: they stay Shell-local on
/// [ShellPlaybackController.timelinePositions]. Verbs go through Device core;
/// successful ones request hard intake for the sections they change.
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
    if (_hub.view(ShellSection.player).snapshot == null) {
      unawaited(_hub.requestRefresh(ShellSection.player, ApplyStrength.soft));
    } else {
      _onApply();
    }
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;
  final ShellPlaybackController _playback;
  late final AnnotateVerbs _verbs;
  late final StreamSubscription<HubViewEvent> _sub;

  String? _coverMixId;
  String? _coverPath;
  Object? _lastError;
  bool _disposed = false;

  /// Confirmed Player section DTO (`null` until the first apply).
  CoreJson? get state => _hub.view(ShellSection.player).snapshot;

  String? get currentMixId => state?['current_mix_id'] as String?;

  bool get playing => state?['playing'] == true;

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
    if (mixId != _coverMixId) {
      _coverMixId = mixId;
      _coverPath = null;
      if (mixId != null) {
        unawaited(_loadCover(mixId));
      }
    }
    // Always notify: title may change via album_index without mix id change.
    notifyListeners();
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

  // --- transport ------------------------------------------------------------

  static const _transportSections = [
    ShellSection.player,
    ShellSection.playlog,
  ];

  Future<void> togglePlay() => _verb(
        invoke: () async {
          final s = state;
          if (s == null || s['current_mix_id'] == null) {
            return;
          }
          if (s['playing'] == true) {
            await _playback.pause();
            return;
          }
          final intent = s['intent_id'] as String?;
          if (intent != null) {
            await _playback.playMix(
              intentId: intent,
              mixId: s['current_mix_id'] as String,
            );
          } else {
            // Core often has a current mix with null intent until transport
            // begins — resume picks Explore / last intent.
            await _playback.resumeOrPlayCurrent();
          }
        },
        sections: _transportSections,
      );

  Future<void> skip() =>
      _verb(invoke: _playback.skip, sections: _transportSections);

  Future<void> stop() =>
      _verb(invoke: _playback.stop, sections: _transportSections);

  /// Mark played = Last heard + Played + next (not Skip). Played changes the
  /// Catalog flag and Sequence, so those sections hard-refresh too.
  Future<void> markPlayed() => _verb(
        invoke: _playback.markPlayed,
        sections: const [
          ShellSection.player,
          ShellSection.playlog,
          ShellSection.intents,
          ShellSection.mixes,
        ],
      );

  /// [albumTimelineSeconds] is the Release timeline position (same unit as the
  /// Player section `position_seconds`).
  Future<void> seek(double albumTimelineSeconds) => _verb(
        invoke: () => _playback.seek(albumTimelineSeconds),
        sections: const [ShellSection.player],
      );

  // --- annotate (Rate / Tag / Reject; Player has no Un-reject) -------------------

  static const _annotateSections = [
    ShellSection.player,
    ShellSection.mixes,
    ShellSection.playlog,
  ];

  Future<void> rate(int stars) =>
      _annotate((mixId) => _verbs.rate(mixId, stars));

  Future<void> reject() => _annotate(_verbs.reject);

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
  }) =>
      _guard(
        () => _hub.runMutation<void>(invoke: invoke, hardSections: sections),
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
    unawaited(_sub.cancel());
    super.dispose();
  }
}
