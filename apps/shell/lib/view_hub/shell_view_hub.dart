/// ShellViewHub — Shell in-process subscribe/apply hub on the Device core API
/// (CONTEXT glossary; ADR-0013). Semantics mirror the companion
/// ViewSnapshotStore (not shared code). Not an Event log, Catalog projection,
/// UI listener, or SSE consumer.
///
/// Flow: Device core pushes coalesced **section ids** (ViewNoticeBus spine) →
/// the hub pulls that section's Device-owned snapshot DTO → applies it
/// (`soft` from notices, `hard` from successful Shell mutations) → surfaces
/// paint from [view] / [subscribe].
library;

import 'dart:async';

import '../device_core/device_core_client.dart';
import '../device_core/section_notice.dart' show ShellSection;

export '../device_core/core_json.dart' show CoreJson;
export '../device_core/section_notice.dart' show ShellSection;

/// Required on every confirmed apply (no default, as in the companion).
enum ApplyStrength {
  /// Bus-driven notice path.
  soft,

  /// Successful user mutation path.
  hard,
}

/// Why a view event was published (companion `ViewCause`).
enum HubViewCause { pending, replaceSoft, replaceHard, patch }

/// What a surface should do with the event (companion `full` / `pendingOnly`).
enum HubPaintMode { full, pendingOnly }

/// Pending-overlay verbs: Rate, Reject, Un-reject, Drop, Queue.
enum HubVerb { rate, reject, unreject, drop, queue }

class PendingEntry {
  const PendingEntry({
    required this.entityId,
    required this.verb,
    required this.value,
  });

  final String entityId;
  final HubVerb verb;
  final Object? value;
}

/// Confirmed section DTO (`null` until first apply) plus its pending overlay.
class HubSectionView {
  const HubSectionView({required this.snapshot, required this.pending});

  final CoreJson? snapshot;
  final List<PendingEntry> pending;
}

class HubViewEvent {
  const HubViewEvent({
    required this.section,
    required this.cause,
    required this.paint,
    required this.view,
    this.entityId,
  });

  final ShellSection section;
  final HubViewCause cause;
  final HubPaintMode paint;
  final HubSectionView view;

  /// Set for entity-scoped pending events; `null` for section-wide events.
  final String? entityId;
}

typedef _PendingKey = ({ShellSection section, String entityId, HubVerb verb});

class _FetchState {
  bool running = false;
  ApplyStrength? queuedStrength;
  Completer<void>? queuedDone;
}

class ShellViewHub {
  /// Editors register focus through [beginEditing] (the Tag draft does, via
  /// `AnnotateKit`), so a plain `ShellViewHub(core:)` already keeps soft
  /// applies `pendingOnly` while one is open. [isEditorFocused] is an extra
  /// source (tests, or a surface with its own focus tracking); either wins.
  ShellViewHub({
    required DeviceCoreClient core,
    bool Function(ShellSection section)? isEditorFocused,
  })  : _core = core,
        _externalEditorFocus = isEditorFocused ?? ((_) => false);

  final DeviceCoreClient _core;

  /// Device core used for section pulls (Activity also calls [DeviceCoreClient.eventsPage] directly).
  DeviceCoreClient get core => _core;

  final bool Function(ShellSection) _externalEditorFocus;

  /// Open editors per section (see [beginEditing]).
  final Map<ShellSection, int> _editing = <ShellSection, int>{};

  /// Sections whose confirmed paint was deferred by a focused editor.
  final Set<ShellSection> _deferredPaint = <ShellSection>{};

  bool _isEditorFocused(ShellSection section) =>
      (_editing[section] ?? 0) > 0 || _externalEditorFocus(section);

  /// Mark an editor (e.g. Tag draft) open in [section]'s surface; soft applies
  /// stay `pendingOnly` until it closes. Call the returned function once when
  /// the editor closes — it replays any deferred paint as one `full` event.
  void Function() beginEditing(ShellSection section) {
    _editing[section] = (_editing[section] ?? 0) + 1;
    var released = false;
    return () {
      if (released) {
        return;
      }
      released = true;
      final left = (_editing[section] ?? 1) - 1;
      if (left <= 0) {
        _editing.remove(section);
        if (_deferredPaint.remove(section) && !_disposed) {
          _publish(section, HubViewCause.replaceSoft, HubPaintMode.full);
        }
      } else {
        _editing[section] = left;
      }
    };
  }

  /// Intent that scopes the `playlog` / `player` pulls. When `null`, playlog
  /// resolves to the first Intent and player lets Device core pick its default.
  String? playbackIntentId;

  final Map<ShellSection, CoreJson> _confirmed = <ShellSection, CoreJson>{};
  final Map<_PendingKey, PendingEntry> _pending = <_PendingKey, PendingEntry>{};
  final Map<ShellSection, _FetchState> _fetch = <ShellSection, _FetchState>{
    for (final s in ShellSection.values) s: _FetchState(),
  };

  final StreamController<HubViewEvent> _views =
      StreamController<HubViewEvent>.broadcast(sync: true);
  final StreamController<Object> _errors =
      StreamController<Object>.broadcast(sync: true);
  final StreamController<CoreJson> _fillStatuses =
      StreamController<CoreJson>.broadcast(sync: true);

  Future<void>? _fillStatusPull;
  bool _fillStatusStale = false;

  StreamSubscription<String>? _notices;
  bool _disposed = false;

  /// Soft pulls of Catalog/Cache are expensive (full mixesSnapshot on a
  /// populated bag is tens of seconds). [deferHeavySoftRefresh] ignores those
  /// soft notices until [allowHeavySoftRefresh] so Playlog / Player / Intents
  /// are not starved on the Device-core host queue / GIL. Default: allowed
  /// (tests); production bootstrap defers until Catalog/Cache tabs open.
  bool _heavySoftAllowed = true;

  /// Floor between soft Cache pulls (download progress notices are ~1Hz; each
  /// pull still walks intent folders and can starve play/skip MethodChannels).
  static const Duration _softCacheMinInterval = Duration(milliseconds: 1500);
  DateTime? _lastSoftCachePullAt;

  /// Popularity-sorted Catalog tags for the Tag picker (`tagsSuggest` /
  /// mixesSnapshot `available_tags`). Shared across AnnotateVerbs instances.
  List<String>? _availableTags;
  Future<List<String>>? _availableTagsLoad;

  /// Warm available-tag list, or `null` until first fetch / harvest / seed.
  List<String>? get availableTags =>
      _availableTags == null ? null : List<String>.unmodifiable(_availableTags!);

  /// Non-fatal faults: failed pulls and malformed host pushes. Confirmed state
  /// is left untouched on failure.
  Stream<Object> get errors => _errors.stream;

  /// Light Cache fill status (`fillStatus`: no groups, no size walk). Pushed on
  /// `cache` notices while listened to, also while heavy Cache pulls are
  /// deferred or throttled.
  Stream<CoreJson> get fillStatuses => _fillStatuses.stream;

  /// Pull the fill status once. Overlapping requests coalesce into one
  /// follow-up pull. Never throws: failures go to [errors].
  Future<void> refreshFillStatus() {
    if (_disposed) {
      return Future<void>.value();
    }
    final running = _fillStatusPull;
    if (running != null) {
      _fillStatusStale = true;
      return running;
    }
    return _fillStatusPull =
        _pullFillStatus().whenComplete(() => _fillStatusPull = null);
  }

  Future<void> _pullFillStatus() async {
    do {
      _fillStatusStale = false;
      try {
        final status = await _core.fillStatus();
        if (_disposed) {
          return;
        }
        _fillStatuses.add(status);
      } catch (error) {
        _reportError(error);
      }
    } while (_fillStatusStale && !_disposed);
  }

  /// Ignore soft `mixes` / `cache` intake until [allowHeavySoftRefresh].
  void deferHeavySoftRefresh() {
    _heavySoftAllowed = false;
  }

  /// Re-enable soft `mixes` / `cache` intake (after the first chrome seed).
  void allowHeavySoftRefresh() {
    _heavySoftAllowed = true;
  }

  /// Replace the available-tags cache (bootstrap seed / mixes harvest).
  void seedAvailableTags(Iterable<String> tags) {
    _checkLive();
    _availableTags = _normalizeTagList(tags);
  }

  /// Optimistic insert after a successful Tag add (picker create / existing).
  void noteTagAdded(String tag) {
    _checkLive();
    final cleaned = tag.trim().toLowerCase();
    if (cleaned.isEmpty) {
      return;
    }
    final current = _availableTags;
    if (current == null) {
      _availableTags = <String>[cleaned];
      return;
    }
    if (current.contains(cleaned)) {
      return;
    }
    _availableTags = <String>[...current, cleaned];
  }

  /// Return the full available-tag list, fetching once via `tagsSuggest` when cold.
  /// Concurrent callers share one in-flight load.
  Future<List<String>> ensureAvailableTags() async {
    _checkLive();
    final warm = _availableTags;
    if (warm != null) {
      return List<String>.of(warm);
    }
    final inflight = _availableTagsLoad;
    if (inflight != null) {
      return inflight;
    }
    final future = _loadAvailableTags();
    _availableTagsLoad = future;
    try {
      return await future;
    } finally {
      if (identical(_availableTagsLoad, future)) {
        _availableTagsLoad = null;
      }
    }
  }

  /// Warm [availableTags] without blocking bootstrap (Tag picker still spins if cold).
  Future<void> prefetchAvailableTags() async {
    try {
      await ensureAvailableTags();
    } catch (error) {
      _reportError(error);
    }
  }

  Future<List<String>> _loadAvailableTags() async {
    final snap = await _core.tagsSuggest(query: '');
    final tags = _normalizeTagList(
      snap['tags'] is List ? snap['tags'] as List : const [],
    );
    _availableTags = tags;
    return List<String>.of(tags);
  }

  void _harvestAvailableTags(CoreJson snapshot) {
    final raw = snapshot['available_tags'];
    if (raw is! List) {
      return;
    }
    _availableTags = _normalizeTagList(raw);
  }

  static List<String> _normalizeTagList(Iterable<dynamic> raw) {
    final out = <String>[];
    final seen = <String>{};
    for (final item in raw) {
      final cleaned = item.toString().trim().toLowerCase();
      if (cleaned.isEmpty || !seen.add(cleaned)) {
        continue;
      }
      out.add(cleaned);
    }
    return out;
  }

  /// Subscribe to Device section-id pushes. Call after the core has started;
  /// call again after a core restart (the host ends the subscription on stop).
  Future<void> attach() async {
    _checkLive();
    await _notices?.cancel();
    _notices = _core.sectionNotices().listen(
          _onNotice,
          onError: (Object error, StackTrace stack) => _reportError(error),
        );
  }

  Future<void> detach() async {
    final sub = _notices;
    _notices = null;
    await sub?.cancel();
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await detach();
    await _views.close();
    await _fillStatuses.close();
    await _errors.close();
  }

  void _onNotice(String id) {
    final section = ShellSection.fromId(id);
    if (section == null) {
      return; // Newer host section than this Shell knows: ignore.
    }
    if (section == ShellSection.cache && _fillStatuses.hasListener) {
      unawaited(refreshFillStatus());
    }
    // Throttle idle Cache *notice* storms only. In-flight pulls still coalesce
    // follow-ups; explicit requestRefresh is never gated by this floor.
    if (section == ShellSection.cache && !_fetch[section]!.running) {
      final last = _lastSoftCachePullAt;
      if (last != null &&
          DateTime.now().difference(last) < _softCacheMinInterval) {
        return;
      }
      _lastSoftCachePullAt = DateTime.now();
    }
    unawaited(requestRefresh(section, ApplyStrength.soft));
  }

  // --- reads -------------------------------------------------------------

  /// Confirmed + pending for [section] (pending filtered by [entityId]).
  HubSectionView view(ShellSection section, {String? entityId}) {
    return HubSectionView(
      snapshot: _confirmed[section],
      pending: [
        for (final entry in _pending.entries)
          if (entry.key.section == section &&
              (entityId == null || entry.key.entityId == entityId))
            entry.value,
      ],
    );
  }

  /// Per-section view events. With [entityId], entity-scoped events are
  /// filtered but section-wide events (no entity) still arrive.
  Stream<HubViewEvent> subscribe(ShellSection section, {String? entityId}) {
    return _views.stream.where(
      (event) =>
          event.section == section &&
          (entityId == null ||
              event.entityId == null ||
              event.entityId == entityId),
    );
  }

  // --- refresh intake (fetch + apply only; never paints) -------------------

  /// Pull [section] from Device core and apply it. Overlapping requests for a
  /// section coalesce into at most one follow-up pull (hard wins over soft; a
  /// follow-up is always issued so a mutation never lands on a stale pull).
  /// Never throws: failures go to [errors].
  Future<void> requestRefresh(ShellSection section, ApplyStrength strength) {
    if (_disposed) {
      return Future<void>.value();
    }
    if (!_heavySoftAllowed &&
        strength == ApplyStrength.soft &&
        (section == ShellSection.mixes || section == ShellSection.cache)) {
      return Future<void>.value();
    }
    final state = _fetch[section]!;
    if (state.running) {
      state.queuedStrength = _stronger(state.queuedStrength, strength);
      return (state.queuedDone ??= Completer<void>()).future;
    }
    state.running = true;
    final done = Completer<void>();
    unawaited(_refreshLoop(section, strength, done));
    return done.future;
  }

  Future<void> _refreshLoop(
    ShellSection section,
    ApplyStrength first,
    Completer<void> firstDone,
  ) async {
    final state = _fetch[section]!;
    var strength = first;
    var done = firstDone;
    while (true) {
      await _pullAndApply(section, strength);
      done.complete();
      final next = state.queuedDone;
      if (next == null) {
        state.running = false;
        return;
      }
      strength = state.queuedStrength!;
      done = next;
      state.queuedDone = null;
      state.queuedStrength = null;
      if (_disposed) {
        done.complete();
        state.running = false;
        return;
      }
    }
  }

  ApplyStrength _stronger(ApplyStrength? a, ApplyStrength b) =>
      a == ApplyStrength.hard || b == ApplyStrength.hard
          ? ApplyStrength.hard
          : ApplyStrength.soft;

  Future<void> _pullAndApply(
      ShellSection section, ApplyStrength strength) async {
    try {
      final snapshot = await _pull(section);
      if (_disposed) {
        return;
      }
      if (strength == ApplyStrength.soft &&
          _isCacheProgress(section, snapshot)) {
        patchSection(section, snapshot);
      } else {
        applySection(section, snapshot, strength: strength);
      }
    } catch (error) {
      _reportError(error);
    }
  }

  Future<CoreJson> _pull(ShellSection section) async {
    switch (section) {
      case ShellSection.mixes:
        return _core.mixesSnapshot();
      case ShellSection.intents:
        return _core.intentsSnapshot();
      case ShellSection.peers:
        return _core.peersSnapshot();
      case ShellSection.cache:
        return _core.cacheSnapshot();
      case ShellSection.activity:
        // Catalog Event feed (first page). ActivityController owns pagination
        // and merges newer pages on this section's notices.
        return _core.eventsPage();
      case ShellSection.pairingSession:
        // Own-device Peers chrome shows the PIN / QR; the DTO stays in the
        // Shell process (never pushed, never logged).
        return _core.pairingSessionStatus(includePin: true);
      case ShellSection.player:
        return _core.playerState(intentId: playbackIntentId);
      case ShellSection.playlog:
        final intentId =
            playbackIntentId ?? (await _core.intents()).firstOrNull?.id;
        if (intentId == null) {
          return <String, dynamic>{};
        }
        return _core.playlog(intentId);
    }
  }

  /// Soft Cache pull while a download is in flight on both sides with the same
  /// set of downloading Releases = throttled origin progress. A download
  /// starting or ending (set changes, or idle) is structural → full replace.
  bool _isCacheProgress(ShellSection section, CoreJson incoming) {
    if (section != ShellSection.cache) {
      return false;
    }
    final current = _confirmed[section];
    if (current == null) {
      return false;
    }
    final before = _downloadingIds(current);
    final after = _downloadingIds(incoming);
    return after.isNotEmpty &&
        before.length == after.length &&
        before.containsAll(after);
  }

  Set<String> _downloadingIds(CoreJson cache) {
    final raw = cache['downloads'];
    if (raw is! List) {
      return const <String>{};
    }
    return {
      for (final item in raw)
        if (item is Map && item['mix_id'] != null) item['mix_id'].toString(),
    };
  }

  // --- confirmed state ----------------------------------------------------

  /// Replace [section]'s confirmed snapshot. Hard apply clears **that section's**
  /// pending (mutation caught up). Soft apply leaves pending so a peer notice
  /// cannot wipe an in-flight Rate / Reject / Drop / Queue overlay on another
  /// row. Soft + focused editor paints `pendingOnly`; hard always paints `full`.
  void applySection(
    ShellSection section,
    CoreJson snapshot, {
    required ApplyStrength strength,
  }) {
    _checkLive();
    _confirmed[section] = snapshot;
    if (section == ShellSection.mixes) {
      _harvestAvailableTags(snapshot);
    }
    final hard = strength == ApplyStrength.hard;
    if (hard) {
      _pending.removeWhere((key, _) => key.section == section);
    } else {
      _clearPendingForSnapshotEntities(section, snapshot);
    }
    final deferred = !hard && _isEditorFocused(section);
    if (deferred) {
      _deferredPaint.add(section);
    } else {
      _deferredPaint.remove(section);
    }
    _publish(
      section,
      hard ? HubViewCause.replaceHard : HubViewCause.replaceSoft,
      deferred ? HubPaintMode.pendingOnly : HubPaintMode.full,
    );
  }

  /// Soft apply: keep Rate / Reject / Un-reject overlays (a peer soft pull must
  /// not wipe an in-flight annotate). Clear Drop / Queue pending only when that
  /// entity left the section snapshot (row already gone). Sections without an
  /// entity id shape (Cache / Activity / …) clear all pending on soft replace.
  void _clearPendingForSnapshotEntities(ShellSection section, CoreJson snapshot) {
    final ids = _entityIdsIn(section, snapshot);
    if (ids == null) {
      _pending.removeWhere((key, _) => key.section == section);
      return;
    }
    _pending.removeWhere((key, _) {
      if (key.section != section) {
        return false;
      }
      if (key.verb != HubVerb.drop && key.verb != HubVerb.queue) {
        return false;
      }
      return !ids.contains(key.entityId);
    });
  }

  /// Entity ids for entity-scoped soft pending clear. `null` = unknown shape;
  /// soft apply leaves pending untouched.
  Set<String>? _entityIdsIn(ShellSection section, CoreJson snapshot) {
    switch (section) {
      case ShellSection.mixes:
        return _idsFromList(snapshot['mixes']);
      case ShellSection.playlog:
        return {
          ...?_idsFromList(snapshot['past']),
          ...?_idsFromList(snapshot['upcoming']),
          ...?_idsFromList(snapshot['current'] is List
              ? snapshot['current']
              : snapshot['current'] != null
                  ? [snapshot['current']]
                  : null),
        };
      case ShellSection.intents:
        return _idsFromList(snapshot['intents']);
      case ShellSection.player:
        final mix = snapshot['current_mix_id']?.toString();
        return mix == null || mix.isEmpty ? const <String>{} : {mix};
      case ShellSection.peers:
      case ShellSection.cache:
      case ShellSection.activity:
      case ShellSection.pairingSession:
        return null;
    }
  }

  Set<String>? _idsFromList(Object? raw) {
    if (raw is! List) {
      return null;
    }
    final out = <String>{};
    for (final item in raw) {
      if (item is Map && item['id'] != null) {
        out.add(item['id'].toString());
      } else if (item is Map && item['mix_id'] != null) {
        out.add(item['mix_id'].toString());
      }
    }
    return out;
  }

  /// Shallow-merge top-level fields into confirmed [section]; does **not**
  /// clear pending (Cache progress rule).
  void patchSection(ShellSection section, CoreJson patch) {
    _checkLive();
    _confirmed[section] = <String, dynamic>{
      ...?_confirmed[section],
      ...patch,
    };
    _publish(section, HubViewCause.patch, HubPaintMode.full);
  }

  // --- pending overlay ----------------------------------------------------

  void setPending(
    ShellSection section,
    String entityId,
    HubVerb verb,
    Object? value,
  ) {
    _checkLive();
    _pending[(section: section, entityId: entityId, verb: verb)] =
        PendingEntry(entityId: entityId, verb: verb, value: value);
    _publish(
      section,
      HubViewCause.pending,
      HubPaintMode.pendingOnly,
      entityId: entityId,
    );
  }

  /// Drop one entry (write failure). Confirmed state is not rolled back.
  void dropPending(ShellSection section, String entityId, HubVerb verb) {
    _checkLive();
    _pending.remove((section: section, entityId: entityId, verb: verb));
    _publish(
      section,
      HubViewCause.pending,
      HubPaintMode.pendingOnly,
      entityId: entityId,
    );
  }

  // --- mutation helpers -----------------------------------------------------

  /// Run a Shell mutation; on success hard-refresh [hardSections] (not waiting
  /// on a soft bus echo). Invoke failures rethrow untouched.
  ///
  /// When [awaitRefresh] is false, returns as soon as the invoke succeeds and
  /// kicks hard refreshes in the background (Tag / transport unlock paths).
  Future<T> runMutation<T>({
    required Future<T> Function() invoke,
    required Iterable<ShellSection> hardSections,
    bool awaitRefresh = true,
  }) async {
    final result = await invoke();
    final refreshes = Future.wait([
      for (final section in hardSections.toSet())
        requestRefresh(section, ApplyStrength.hard),
    ]);
    if (awaitRefresh) {
      await refreshes;
    } else {
      unawaited(refreshes);
    }
    return result;
  }

  /// [runMutation] with a pending entry for (Rate / Reject / Un-reject / Drop /
  /// Queue). Success: pending is cleared by the section's hard apply (if that
  /// pull itself fails the pending entry stays until the next apply — the write
  /// did commit). Failure: this entry is dropped, then the error rethrows for
  /// the caller to surface.
  ///
  /// Defaults [awaitRefresh] to false so annotate / sequence edits unlock
  /// before a heavy `mixesSnapshot` / playlog pull.
  Future<T> runPending<T>({
    required ShellSection section,
    required String entityId,
    required HubVerb verb,
    Object? value,
    required Future<T> Function() invoke,
    Iterable<ShellSection>? hardSections,
    bool awaitRefresh = false,
  }) async {
    setPending(section, entityId, verb, value ?? true);
    try {
      return await runMutation<T>(
        invoke: invoke,
        hardSections: hardSections ?? [section],
        awaitRefresh: awaitRefresh,
      );
    } catch (_) {
      if (_pending.containsKey(
            (section: section, entityId: entityId, verb: verb),
          ) &&
          !_disposed) {
        dropPending(section, entityId, verb);
      }
      rethrow;
    }
  }

  // --- internals ------------------------------------------------------------

  void _publish(
    ShellSection section,
    HubViewCause cause,
    HubPaintMode paint, {
    String? entityId,
  }) {
    if (_views.isClosed) {
      return;
    }
    _views.add(
      HubViewEvent(
        section: section,
        cause: cause,
        paint: paint,
        view: view(section, entityId: entityId),
        entityId: entityId,
      ),
    );
  }

  void _reportError(Object error) {
    if (!_errors.isClosed) {
      _errors.add(error);
    }
  }

  void _checkLive() {
    if (_disposed) {
      throw StateError('ShellViewHub disposed');
    }
  }
}

extension _FirstOrNull<E> on List<E> {
  E? get firstOrNull => isEmpty ? null : first;
}
