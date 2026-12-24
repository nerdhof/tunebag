import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../device_core/playback_core_client.dart';
import '../playback/shell_playback_controller.dart';
import '../shared/reject_visibility.dart';
import '../shared/release_label.dart';
import '../view_hub/annotate_verbs.dart';
import '../view_hub/shell_view_hub.dart';

/// UI-ACTIONS Soft / Hard Rejected visibility for an in-window Playlog row.
enum PlaylogRejectKind { none, soft, hard }

/// One Playlog row: Device-confirmed fields merged with the hub's pending
/// overlay (Rate / Reject / Un-reject / Drop) and the hub's Cache section
/// (download progress). Paint only from this.
class PlaylogRowView {
  PlaylogRowView._({
    required this.data,
    required this.rejectKind,
    required this.ratePending,
    required this.rejectPending,
    required this.unrejectPending,
    required this.dropPending,
    this.download,
  });

  /// Merged row map (annotate kit input: `stars`, `rejected`, …).
  final Map<String, dynamic> data;
  final PlaylogRejectKind rejectKind;
  final bool ratePending;
  final bool rejectPending;
  final bool unrejectPending;
  final bool dropPending;

  /// This Release's entry in the hub Cache section's `downloads` (in-flight
  /// origin download), if any.
  final CoreJson? download;

  String get id => data['id']?.toString() ?? '';
  int get offset => data['offset'] as int? ?? 0;
  String get title => data['title'] as String? ?? 'Unknown';

  /// Companion Playlog line: artist, optional year, release title.
  String get releaseLabel => formatReleaseLabelFromMap(data);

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

  /// Past row matches the browsed Intent's filter (core `matches_intent_filter`).
  /// Absent on older snapshots → treat as matching so Queue/Previous still work.
  bool get matchesIntentFilter =>
      !isPast || data['matches_intent_filter'] != false;

  /// Focus target when [matchesIntentFilter] is false (core `switch_intent_id`).
  String? get switchIntentId {
    final id = data['switch_intent_id'];
    if (id is String && id.isNotEmpty) {
      return id;
    }
    return null;
  }

  /// Past row that fails the browsed filter: cover shows ⇄ Focus only.
  bool get canSwitchIntent =>
      isPast &&
      rejectKind == PlaylogRejectKind.none &&
      !matchesIntentFilter &&
      switchIntentId != null;

  /// Past + local File + matching filter: Previous-restore on the browsed Intent.
  bool get canPrevious => isPast && canPlay && matchesIntentFilter;

  /// Past row with no local File: Queue at front so fill can re-fetch while
  /// Current keeps playing (companion Catalog ↪ / ADR-0012). Requires the
  /// browsed Intent filter to take the Release (else ⇄ Focus first).
  bool get canQueueNext =>
      isPast &&
      !canPlay &&
      matchesIntentFilter &&
      rejectKind == PlaylogRejectKind.none &&
      !isDownloading;

  /// Size is shown for Soft Rejected (bytes still on disk) and for cached rows.
  bool get showSize =>
      rejectKind == PlaylogRejectKind.soft ||
      (rejectKind == PlaylogRejectKind.none &&
          data['cache_status'] == 'cached' &&
          sizeBytes != null);

  int? get sizeBytes {
    final fromDownload = download?['size_bytes'];
    if (fromDownload is num) {
      return fromDownload.toInt();
    }
    return (data['size_bytes'] as num?)?.toInt();
  }

  /// In-flight origin fill: Cache `downloads` overlay or playlog `loading` row.
  bool get isDownloading =>
      rejectKind == PlaylogRejectKind.none &&
      (download != null || data['cache_status'] == 'loading');

  /// Bytes received so far (Cache download overlay preferred).
  int? get downloadedBytes {
    final fromDownload = download?['downloaded_bytes'];
    if (fromDownload is num) {
      return fromDownload.toInt();
    }
    if (data['cache_status'] == 'loading') {
      return (data['downloaded_bytes'] as num?)?.toInt();
    }
    return null;
  }

  /// Expected total bytes when known (`null` → indeterminate chrome).
  int? get totalBytes {
    final fromDownload = download?['total_bytes'];
    if (fromDownload is num) {
      return fromDownload.toInt();
    }
    if (data['cache_status'] == 'loading') {
      return (data['total_bytes'] as num?)?.toInt();
    }
    return null;
  }

  /// Cache column glyph (`✕` replaces Cache glyphs for Rejected rows).
  /// Downloading rows use [progressLabel] + a bar in the Playlog UI; the glyph
  /// stays a compact `←` / `← N%` for tests and tooltips.
  String get statusGlyph {
    if (rejectKind != PlaylogRejectKind.none) {
      return '✕';
    }
    if (isDownloading) {
      final progress = downloadPercent;
      return progress == null ? '←' : '← $progress%';
    }
    switch (data['cache_status']) {
      case 'cached':
        return '✓';
      case 'pending':
        return '⋮ pending';
      case 'failed':
        return '! failed';
      case 'later':
        return '» later';
      default:
        return isPast ? '−' : '';
    }
  }

  /// Companion-style download label: `← 12.3 MB` or `← …` when total unknown.
  String get progressLabel {
    final total = totalBytes;
    if (total != null && total > 0) {
      return '← ${formatCacheBytes(total)}';
    }
    return '← …';
  }

  /// Whole-percent progress of the in-flight download (`null` when unknown).
  int? get downloadPercent {
    final done = downloadedBytes;
    final total = totalBytes;
    if (done == null || total == null || total <= 0) {
      return null;
    }
    return (100 * done / total).clamp(0, 100).round();
  }

  String? get cacheError => data['cache_error'] as String?;
}

/// Compact size for Playlog / Cache chrome — whole MB (or KB under 1 MB).
String formatCacheBytes(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).round()} MB';
  }
  return '${(bytes / 1024).round()} KB';
}

/// Companion-style duration for Cache overview / rows (`h:mm`).
String formatCacheDuration(num seconds) {
  final total = seconds < 0 ? 0 : seconds.floor();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  return '$h:${m.toString().padLeft(2, '0')}';
}

/// Playlog offset-gutter duration (`H:MM:SS`).
String formatPlaylogDuration(num seconds) {
  final total = seconds < 0 ? 0 : seconds.floor();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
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
        _clock = clock ?? DateTime.now {
    _verbs = AnnotateVerbs(
      core: core,
      hub: hub,
      pendingSection: ShellSection.playlog,
      hardSections: _annotateSections,
    );
  }

  final DeviceCoreClient _core;
  final ShellPlaybackController _playback;
  final ShellViewHub _hub;
  final DateTime Function() _clock;
  late final AnnotateVerbs _verbs;

  /// Intent the Playlog is browsing (scopes the hub's playlog pulls).
  String? intentId;

  /// Intent id on the last-applied Playlog snapshot (lags [intentId] while a
  /// hard refresh is in flight after [selectIntent]).
  String? get snapshotIntentId {
    final id = _hub.view(ShellSection.playlog).snapshot?['intent_id'];
    return id is String ? id : null;
  }

  /// Intents for the select.
  List<IntentSummary> intents = const <IntentSummary>[];

  /// Last verb failure message (cleared by [clearError]).
  String? lastError;

  StreamSubscription<HubViewEvent>? _playlogSub;
  StreamSubscription<HubViewEvent>? _intentsSub;
  StreamSubscription<HubViewEvent>? _cacheSub;
  bool _started = false;
  bool _disposed = false;
  bool _focusing = false;

  /// Resolve the Intent, subscribe to the hub, and pull the first
  /// Playlog. Safe before or after `ShellViewHub.attach()` — paints from an
  /// already-seeded hub snapshot when bootstrap filled chrome pre-`runApp`.
  Future<void> start() async {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _playlogSub = _hub.subscribe(ShellSection.playlog).listen(_onPlaylogEvent);
    // Download progress rides Cache applies + patches (story 17 / 18).
    _cacheSub = _hub.subscribe(ShellSection.cache).listen((_) => _repaint());
    _intentsSub = _hub.subscribe(ShellSection.intents).listen(
          (_) => unawaited(_reloadIntents()),
        );
    await _reloadIntents(initial: true);
    if (_disposed) {
      return;
    }
    // Tab switch remounts this surface; prefer mesh Focus over list-first.
    _adoptSyncedFocus();
    final id = intentId;
    final snap = _hub.view(ShellSection.playlog).snapshot;
    if (snap != null) {
      if (id != null && snap['intent_id'] != id) {
        await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      } else {
        _repaint();
      }
    } else if (id != null) {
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
      final next = _preferredIntentId() ??
          (intents.isEmpty ? null : intents.first.id);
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

  /// Mesh Focus when the hub already has a Playlog snapshot; else snapshot
  /// `intent_id`. Used when the local dropdown pick is missing/stale (boot,
  /// remount on tab switch, Intent deleted).
  String? _preferredIntentId() {
    final snap = _hub.view(ShellSection.playlog).snapshot;
    if (snap == null) {
      return null;
    }
    for (final key in const ['focused_intent_id', 'intent_id']) {
      final id = snap[key];
      if (id is String && intents.any((i) => i.id == id)) {
        return id;
      }
    }
    return null;
  }

  /// A soft apply held back by a focused editor repaints pending chrome only;
  /// the hub replays the deferred paint when the editor closes.
  void _onPlaylogEvent(HubViewEvent event) {
    if (event.cause == HubViewCause.replaceSoft &&
        event.paint == HubPaintMode.pendingOnly) {
      return;
    }
    _adoptSyncedFocus();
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

  /// Hub-confirmed rows merged with pending + Cache downloads, by offset.
  List<PlaylogRowView> get rows {
    final view = _hub.view(ShellSection.playlog);
    final items = view.snapshot?['items'];
    if (items is! List) {
      return const <PlaylogRowView>[];
    }
    final now = _clock();
    final downloads = _downloadsByMix();
    final out = <PlaylogRowView>[
      for (final raw in items)
        if (raw is Map)
          _merge(Map<String, dynamic>.from(raw), view.pending, downloads, now),
    ];
    out.sort((a, b) => a.offset.compareTo(b.offset));
    return out;
  }

  /// Playlog `playing` for the browsed Intent (drives Play intent ↔ Pause).
  bool get playing =>
      _hub.view(ShellSection.playlog).snapshot?['playing'] == true;

  /// Core cut the upcoming window; paint a more-line when true.
  bool get upcomingTruncated =>
      _hub.view(ShellSection.playlog).snapshot?['upcoming_truncated'] == true;

  /// Releases beyond the upcoming window (for the more-line copy).
  int get upcomingRemaining {
    final raw =
        _hub.view(ShellSection.playlog).snapshot?['upcoming_remaining'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return 0;
  }

  Map<String, CoreJson> _downloadsByMix() {
    final raw = _hub.view(ShellSection.cache).snapshot?['downloads'];
    if (raw is! List) {
      return const <String, CoreJson>{};
    }
    return {
      for (final item in raw)
        if (item is Map && item['mix_id'] != null)
          item['mix_id'].toString(): Map<String, dynamic>.from(item),
    };
  }

  PlaylogRowView _merge(
    Map<String, dynamic> confirmed,
    List<PendingEntry> pending,
    Map<String, CoreJson> downloads,
    DateTime now,
  ) {
    final id = confirmed['id']?.toString();
    final overlay = AnnotateOverlay.fold(confirmed, pending, entityId: id);
    return PlaylogRowView._(
      data: overlay.data,
      rejectKind: _rejectKind(confirmed, overlay, now),
      ratePending: overlay.ratePending,
      rejectPending: overlay.rejectPending,
      unrejectPending: overlay.unrejectPending,
      dropPending: overlay.dropPending,
      download: id == null ? null : downloads[id],
    );
  }

  /// Soft inside 5 minutes of the Reject time; Hard from then on. The Device
  /// flag is only a pull-time snapshot (it goes stale without a notice), so
  /// the clock decides whenever the Reject time is known. Classified from the
  /// **confirmed** row; a pending Reject shows as Soft chrome and a pending
  /// Un-reject as none, without touching `rejected_at`.
  PlaylogRejectKind _rejectKind(
    Map<String, dynamic> confirmed,
    AnnotateOverlay overlay,
    DateTime now,
  ) {
    if (overlay.unrejectPending) {
      return PlaylogRejectKind.none;
    }
    if (!RejectVisibility.isRejected(confirmed)) {
      return overlay.rejectPending
          ? PlaylogRejectKind.soft
          : PlaylogRejectKind.none;
    }
    if (RejectVisibility.rejectedAt(confirmed) == null) {
      return confirmed['soft_rejected'] == true
          ? PlaylogRejectKind.soft
          : PlaylogRejectKind.hard;
    }
    return RejectVisibility.isSoftRejected(confirmed, now)
        ? PlaylogRejectKind.soft
        : PlaylogRejectKind.hard;
  }

  // --- annotate verbs (UI-ACTIONS) -----------------------------------------

  /// Companion `refreshAfterAnnotateMutation`: core notices omit `player`.
  /// Mixes soft-refreshes from annotate notices — skip hard mixesSnapshot here.
  static const _annotateSections = [
    ShellSection.playlog,
    ShellSection.player,
  ];

  Future<void> rate(String mixId, int stars) =>
      _verb(() => _verbs.rate(mixId, stars));

  Future<void> reject(String mixId) => _verb(() => _verbs.reject(mixId));

  /// Reject the live Current and advance (same settle as Player Reject).
  Future<void> rejectCurrentAndContinue() => _verb(() async {
        await _playback.rejectAndContinue();
        await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
        await _hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
      });

  Future<void> unreject(String mixId) => _verb(() => _verbs.unreject(mixId));

  Future<void> tag(String mixId, String tag) =>
      _verb(() => _verbs.tag(mixId, tag));

  Future<void> untag(String mixId, String tag) =>
      _verb(() => _verbs.untag(mixId, tag));

  Future<List<String>> suggestTags({String query = ''}) =>
      _verbs.suggestTags(query: query);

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

  /// Queue a past, uncached Release at the front of the browsed Intent
  /// (after Current when live). Triggers Sequence fillup / request_fill so the
  /// File can land while playback continues. Same verb as Catalog Queue front.
  Future<void> queueNext(String mixId) async {
    final target = rows.where((r) => r.id == mixId).firstOrNull;
    if (target == null || !target.canQueueNext) {
      return;
    }
    await queueOnBrowsedIntent(mixId: mixId, position: 'front');
  }

  /// Place [mixId] on the browsed Intent's Sequence (front or back).
  ///
  /// Used by cover long-press menus (past + later upcoming). Core refuses
  /// Rejected and the live Current. Past rows that fail the browsed filter
  /// no-op (cover shows ⇄ Focus instead).
  Future<void> queueOnBrowsedIntent({
    required String mixId,
    required String position,
  }) async {
    final intent = intentId;
    if (intent == null) {
      return;
    }
    final target = rows.where((r) => r.id == mixId).firstOrNull;
    if (target != null && target.isPast && !target.matchesIntentFilter) {
      return;
    }
    await _verb(
      () => _hub.runMutation<void>(
        invoke: () => _core.intentSequenceQueue(
          intentId: intent,
          mixId: mixId,
          position: position,
        ),
        hardSections: const [ShellSection.playlog, ShellSection.intents],
      ),
    );
  }

  /// Past-row ⇄: Focus the Release's switch Intent (source / matching other).
  /// Does not start playback — same as the Playlog Intent dropdown.
  Future<void> focusSwitchIntent(PlaylogRowView row) async {
    final target = row.switchIntentId;
    if (!row.canSwitchIntent || target == null) {
      return;
    }
    await selectIntent(target);
  }

  /// Play intent on a Release (menu "Play now") — not Previous-restore.
  Future<void> playNow(PlaylogRowView row) async {
    final id = row.id;
    final intent = intentId;
    if (id.isEmpty || intent == null || !row.canPlay) {
      return;
    }
    await _verb(() async {
      await _playback.playIntent(
        intentId: intent,
        mixId: _rowMixForPlayIntent(intent, id),
      );
      await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
    });
  }

  Future<void> skipCurrent() => _verb(() async {
        await _playback.skip();
        await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      });

  Future<void> stopCurrent() => _verb(() async {
        await _playback.stop();
        await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      });

  Future<void> markPlayedCurrent() => _verb(() async {
        await _playback.markPlayed();
        await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      });

  Future<void> resumeCurrent() => _verb(() async {
        final intent = intentId;
        if (intent != null) {
          await _playback.selectIntent(intent);
        }
        await _playback.resumeOrPlayCurrent();
        await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      });

  // --- Focus intent + transport ---------------------------------------------

  /// Focus intent: commit the dropdown pick to the Event log so every Device
  /// shows that Intent's Sequence as upcoming. Does not touch Current, mode or
  /// playback (that is [playIntentOrPause]); a refused Focus keeps the previous pick.
  Future<void> selectIntent(String id) async {
    _focusing = true;
    try {
      try {
        await _core.focusIntent(id);
      } catch (error) {
        lastError = '$error';
        _repaint();
        return;
      }
      intentId = id;
      _hub.playbackIntentId = id;
      // Drop the previous Intent's Sequence from paint so Skip to / Play now
      // cannot pair the new Focus with a stale row mix (filter refuse →
      // INVOKE_FAILED). Hard refresh replaces this with the new Sequence.
      _hub.applySection(
        ShellSection.playlog,
        <String, dynamic>{
          'intent_id': id,
          'focused_intent_id': id,
          'items': <dynamic>[],
          'playing': false,
        },
        strength: ApplyStrength.hard,
      );
      await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
    } finally {
      _focusing = false;
    }
  }

  /// Row ▶ mix only when the hub snapshot still belongs to [intent]. After
  /// Focus, paint can lag: sending another Intent's mix is refused by core.
  String? _rowMixForPlayIntent(String intent, String mixId) {
    final snap = snapshotIntentId;
    if (snap != null && snap != intent) {
      return null;
    }
    return mixId;
  }

  /// Follow a Focused Intent synced from another Device (snapshot
  /// `focused_intent_id`) unless this Device is mid-commit.
  void _adoptSyncedFocus() {
    if (_focusing) {
      return;
    }
    final focused = _hub.view(ShellSection.playlog).snapshot?['focused_intent_id'];
    if (focused is String &&
        focused != intentId &&
        intents.any((i) => i.id == focused)) {
      intentId = focused;
      _hub.playbackIntentId = focused;
    }
  }

  /// Mesh Listening mode on the last Playlog snapshot.
  String? get listeningMode =>
      _hub.view(ShellSection.playlog).snapshot?['listening_mode'] as String?;

  String? get _listeningMode => listeningMode;

  /// Toolbar ▶/⏸. While the browsed Intent is playing this is Pause (same as
  /// Player Pause). Otherwise: **resume** when the mesh is paused on a Current
  /// that is the Focused Sequence head (story 14), else **Play intent**: the
  /// Focused head becomes Current and plays here (peers yield).
  Future<void> playIntentOrPause() async {
    final id = intentId;
    if (id == null) {
      return;
    }
    await _verb(() async {
      await _playback.selectIntent(id);
      final snapshot = _hub.view(ShellSection.playlog).snapshot;
      if (playing) {
        await _playback.pause();
      } else if (_listeningMode == 'paused' &&
          snapshot?['current_is_focused_head'] == true &&
          snapshot?['current_mix_id'] is String) {
        await _playback.resumeOrPlayCurrent();
      } else {
        final message = await _playback.playIntent(intentId: id);
        if (message != null) {
          lastError = message;
          _repaint();
        }
      }
      await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
    });
  }

  /// Row ▶ / ◀. Past rows: Previous-restore. The paused mesh Current: resume.
  /// Any other row: Play intent on that Release (moves to Focused Sequence[0]).
  Future<void> playRow(PlaylogRowView row) async {
    final id = row.id;
    final intent = intentId;
    if (id.isEmpty || intent == null) {
      return;
    }
    await _verb(() async {
      if (row.isPast) {
        if (row.canSwitchIntent) {
          await focusSwitchIntent(row);
          return;
        }
        if (!row.canPrevious) {
          return;
        }
        // Previous: un-Play / un-Skip, Sequence[0] of the browsed Intent
        // (core prefers Focused when the filter matches), Current, play + yield.
        final message = await _playback.previousRestore(mixId: id);
        if (message != null) {
          lastError = message;
          _repaint();
        }
      } else if (row.isCurrent && _listeningMode == 'paused') {
        // Paused on this very Release: continue the playhead, not a restart.
        await _playback.selectIntent(intent);
        await _playback.resumeOrPlayCurrent();
      } else {
        // Row ▶ / Skip to: Release moves to Focused Sequence[0], Current, play.
        // If the hub still shows the previous Intent's Sequence, omit mixId
        // (same as toolbar Play intent) instead of a filter refuse.
        await _playback.playIntent(
          intentId: intent,
          mixId: _rowMixForPlayIntent(intent, id),
        );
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
    unawaited(_cacheSub?.cancel());
    super.dispose();
  }
}
