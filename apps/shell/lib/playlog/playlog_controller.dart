import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../device_core/playback_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/reject_visibility.dart';
import '../view_hub/shell_view_hub.dart';

/// UI-ACTIONS Soft / Hard Rejected visibility for an in-window Playlog row.
enum PlaylogRejectKind { none, soft, hard }

/// One Playlog row: Device-confirmed fields merged with the hub's pending
/// overlay (Rate / Reject / Un-reject / Drop). Paint only from this.
class PlaylogRowView {
  PlaylogRowView._({
    required this.data,
    required this.rejectKind,
    required this.ratePending,
    required this.rejectPending,
    required this.unrejectPending,
    required this.dropPending,
  });

  /// Merged row map (annotate kit input: `stars`, `rejected`, …).
  final Map<String, dynamic> data;
  final PlaylogRejectKind rejectKind;
  final bool ratePending;
  final bool rejectPending;
  final bool unrejectPending;
  final bool dropPending;

  String get id => data['id']?.toString() ?? '';
  int get offset => data['offset'] as int? ?? 0;
  String get title => data['title'] as String? ?? 'Unknown';
  bool get isPast => offset < 0;
  bool get isCurrent => offset == 0;
  bool get isUpcoming => offset > 0;

  /// Muted chrome: Soft Rejected, or any verb pending on the row.
  bool get muted =>
      rejectKind == PlaylogRejectKind.soft ||
      rejectPending ||
      unrejectPending ||
      ratePending;

  /// Drop is for upcoming rows only — not past, not the live current Release.
  bool get canDrop => isUpcoming && !dropPending;

  bool get playing => data['playing'] == true;

  /// Rejected Releases are never playable (Device also reports this).
  bool get canPlay =>
      data['playable'] == true && rejectKind == PlaylogRejectKind.none;

  /// Size is shown only for Soft Rejected (bytes still on disk).
  bool get showSize => rejectKind == PlaylogRejectKind.soft;

  int? get sizeBytes => (data['size_bytes'] as num?)?.toInt();

  /// Cache column glyph (`✕` replaces Cache glyphs for Rejected rows).
  String get statusGlyph {
    if (rejectKind != PlaylogRejectKind.none) {
      return '✕';
    }
    switch (data['cache_status']) {
      case 'cached':
        return '✓';
      case 'loading':
        return '←';
      case 'pending':
        return '⋮ pending';
      case 'failed':
        return '! failed';
      case 'later':
        return '» later';
      default:
        return '';
    }
  }

  String? get cacheError => data['cache_error'] as String?;
}

/// Playlog surface controller: paints from [ShellViewHub] (live on section
/// notices) and runs the UI-ACTIONS Playlog verbs through the hub's pending /
/// hard-apply path. No manual refresh; no per-page pending sets.
class PlaylogController extends ChangeNotifier {
  PlaylogController({
    required DeviceCoreClient core,
    required ShellPlaybackController playback,
    required ShellViewHub hub,
    DateTime Function()? clock,
  })  : _core = core,
        _playback = playback,
        _hub = hub,
        _clock = clock ?? DateTime.now;

  final DeviceCoreClient _core;
  final ShellPlaybackController _playback;
  final ShellViewHub _hub;
  final DateTime Function() _clock;

  /// Queued Intent the Playlog is browsing (scopes the hub's playlog pulls).
  String? intentId;

  /// Queued Intents for the select.
  List<IntentSummary> intents = const <IntentSummary>[];

  /// Last verb failure message (cleared by [clearError]).
  String? lastError;

  StreamSubscription<HubViewEvent>? _playlogSub;
  StreamSubscription<HubViewEvent>? _intentsSub;
  bool _started = false;
  bool _disposed = false;

  /// Resolve the Queued Intent, subscribe to the hub, and pull the first
  /// Playlog. Call after `ShellViewHub.attach()`.
  Future<void> start() async {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _playlogSub =
        _hub.subscribe(ShellSection.playlog).listen((_) => _repaint());
    _intentsSub = _hub.subscribe(ShellSection.intents).listen(
          (_) => unawaited(_reloadIntents()),
        );
    await _reloadIntents(initial: true);
    final id = intentId;
    if (id != null) {
      await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
    }
  }

  Future<void> _reloadIntents({bool initial = false}) async {
    try {
      intents = await _core.intents();
    } catch (error) {
      lastError = '$error';
      _repaint();
      return;
    }
    if (_disposed) {
      return;
    }
    final stillThere = intents.any((i) => i.id == intentId);
    if (!stillThere) {
      final next = intents.isEmpty ? null : intents.first.id;
      intentId = next;
      _hub.playbackIntentId = next;
      if (initial && next != null && _playback.intentId == null) {
        await _playback.selectIntent(next);
      }
      if (!initial && next != null) {
        await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      }
    }
    _repaint();
  }

  void clearError() {
    if (lastError == null) {
      return;
    }
    lastError = null;
    _repaint();
  }

  // --- paint ---------------------------------------------------------------

  /// Hub-confirmed rows merged with pending, ordered by offset.
  List<PlaylogRowView> get rows {
    final view = _hub.view(ShellSection.playlog);
    final items = view.snapshot?['items'];
    if (items is! List) {
      return const <PlaylogRowView>[];
    }
    final now = _clock();
    final out = <PlaylogRowView>[
      for (final raw in items)
        if (raw is Map)
          _merge(Map<String, dynamic>.from(raw), view.pending, now),
    ];
    out.sort((a, b) => a.offset.compareTo(b.offset));
    return out;
  }

  /// Playlog `playing` for the browsed Intent (drives Play now ↔ Pause).
  bool get playing =>
      _hub.view(ShellSection.playlog).snapshot?['playing'] == true;

  PlaylogRowView _merge(
    Map<String, dynamic> data,
    List<PendingEntry> pending,
    DateTime now,
  ) {
    final id = data['id']?.toString();
    var ratePending = false;
    var rejectPending = false;
    var unrejectPending = false;
    var dropPending = false;
    for (final entry in pending) {
      if (entry.entityId != id) {
        continue;
      }
      switch (entry.verb) {
        case HubVerb.rate:
          ratePending = true;
          final stars = entry.value;
          if (stars is int) {
            data['stars'] = stars;
          }
        case HubVerb.reject:
          rejectPending = true;
          unrejectPending = false;
          data['rejected'] = true;
          data['rejected_at'] = now.toUtc().toIso8601String();
          data['soft_rejected'] = true;
        case HubVerb.unreject:
          unrejectPending = true;
          rejectPending = false;
          data['rejected'] = false;
          data['rejected_at'] = null;
          data['soft_rejected'] = false;
        case HubVerb.drop:
          dropPending = true;
      }
    }
    return PlaylogRowView._(
      data: data,
      rejectKind: _rejectKind(data, now),
      ratePending: ratePending,
      rejectPending: rejectPending,
      unrejectPending: unrejectPending,
      dropPending: dropPending,
    );
  }

  /// Soft inside 5 minutes of the Reject time; Hard from then on. The Device
  /// flag is only a pull-time snapshot (it goes stale without a notice), so
  /// the clock decides whenever the Reject time is known.
  PlaylogRejectKind _rejectKind(Map<String, dynamic> row, DateTime now) {
    if (!RejectVisibility.isRejected(row)) {
      return PlaylogRejectKind.none;
    }
    if (RejectVisibility.rejectedAt(row) == null) {
      return row['soft_rejected'] == true
          ? PlaylogRejectKind.soft
          : PlaylogRejectKind.hard;
    }
    return RejectVisibility.isSoftRejected(row, now)
        ? PlaylogRejectKind.soft
        : PlaylogRejectKind.hard;
  }

  // --- annotate verbs (UI-ACTIONS) -----------------------------------------

  static const _annotateSections = [ShellSection.playlog, ShellSection.mixes];

  Future<void> rate(String mixId, int stars) => _verb(
        () => _hub.runPending<void>(
          section: ShellSection.playlog,
          entityId: mixId,
          verb: HubVerb.rate,
          value: stars,
          invoke: () => _core.mixRate(mixId, stars),
          hardSections: _annotateSections,
        ),
      );

  Future<void> reject(String mixId) => _verb(
        () => _hub.runPending<void>(
          section: ShellSection.playlog,
          entityId: mixId,
          verb: HubVerb.reject,
          invoke: () => _core.mixReject(mixId),
          hardSections: _annotateSections,
        ),
      );

  Future<void> unreject(String mixId) => _verb(
        () => _hub.runPending<void>(
          section: ShellSection.playlog,
          entityId: mixId,
          verb: HubVerb.unreject,
          invoke: () => _core.mixUnreject(mixId),
          hardSections: _annotateSections,
        ),
      );

  /// Tag has no pending overlay in beta (a draft editor owns that chrome).
  Future<void> tag(String mixId, String tag) => _verb(
        () => _hub.runMutation<void>(
          invoke: () => _core.mixTag(mixId, tag),
          hardSections: _annotateSections,
        ),
      );

  /// Drop from sequence: upcoming rows only. Trims the Intent's Sequence, so
  /// Playlog + Intents are hard-refreshed; the row greys until that apply.
  Future<void> dropFromSequence(String mixId) async {
    final intent = intentId;
    if (intent == null) {
      return;
    }
    final target = rows.where((r) => r.id == mixId).firstOrNull;
    if (target == null || !target.canDrop) {
      return;
    }
    await _verb(
      () => _hub.runPending<void>(
        section: ShellSection.playlog,
        entityId: mixId,
        verb: HubVerb.drop,
        invoke: () => _core.intentSequenceDrop(intentId: intent, mixId: mixId),
        hardSections: const [ShellSection.playlog, ShellSection.intents],
      ),
    );
  }

  // --- Queued Intent + transport -------------------------------------------

  /// Browse a Queued Intent's Playlog (does not switch playback — that is
  /// [playNow]).
  Future<void> selectIntent(String id) async {
    intentId = id;
    _hub.playbackIntentId = id;
    _repaint();
    await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
  }

  /// Play now: make the browsed Intent the current one and start/continue its
  /// sequence; when it is already playing, pause (same as Player Pause).
  Future<void> playNow() async {
    final id = intentId;
    if (id == null) {
      return;
    }
    await _verb(() async {
      await _playback.selectIntent(id);
      if (playing) {
        await _playback.pause();
      } else {
        await _playback.resumeOrPlayCurrent();
      }
      await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
    });
  }

  Future<void> playRow(PlaylogRowView row) async {
    final id = row.id;
    final intent = intentId;
    if (id.isEmpty || intent == null) {
      return;
    }
    await _verb(() async {
      if (row.isPast) {
        await _playback.playMix(
          intentId: intent,
          mixId: id,
          timelineSeconds: 0,
        );
      } else {
        await _playback.playMix(intentId: intent, mixId: id);
      }
      await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
    });
  }

  Future<void> pauseCurrent() => _verb(() async {
        await _playback.pause();
        await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      });

  Future<void> _verb(Future<void> Function() run) async {
    try {
      await run();
    } catch (error) {
      lastError = '$error';
      _repaint();
    }
  }

  void _repaint() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    unawaited(_playlogSub?.cancel());
    unawaited(_intentsSub?.cancel());
    super.dispose();
  }
}
