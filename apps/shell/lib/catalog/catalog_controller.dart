import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../shared/reject_visibility.dart';
import '../view_hub/annotate_verbs.dart';
import '../view_hub/shell_view_hub.dart';

/// One Catalog row: Device-confirmed mix fields with the hub's pending overlay
/// (Rate / Reject / Un-reject) folded in. Soft / Hard is classified from the
/// **confirmed** row; a pending Reject paints as Soft chrome (muted) and a
/// pending Un-reject as not rejected, never by inventing `rejected_at`.
class CatalogMixView {
  CatalogMixView._({
    required this.data,
    required this.soft,
    required this.hard,
    required this.rejected,
    required this.pending,
  });

  /// Annotate-kit input (`stars` / `rejected` overlaid).
  final Map<String, dynamic> data;
  final bool soft;
  final bool hard;

  /// Rejected for the "Rejected" filter and the kit (Soft or Hard).
  final bool rejected;

  /// Some annotate verb on this Release is awaiting its hard apply.
  final bool pending;

  String get id => data['id']?.toString() ?? '';

  String get artistId => data['artist_id']?.toString() ?? '';

  String get artistName => data['artist']?.toString() ?? 'Unknown';
}

/// Filtered Catalog mixes for one artist (companion-style fold group).
class CatalogArtistGroup {
  CatalogArtistGroup({
    required this.artistId,
    required this.artistName,
    required this.mixes,
  });

  final String artistId;
  final String artistName;
  final List<CatalogMixView> mixes;

  int get mixCount => mixes.length;
}

/// Catalog tab painted from [ShellViewHub] `mixes` applies.
///
/// Freshness is Device push → hub pull → apply; there is no pull-to-refresh.
/// The artists list and `origin_fetch` are not part of the `mixes` section
/// DTO, so they are re-read from Device core after each `mixes` apply
/// (coalesced; never on a timer). Session UI state (name filter, Rejected
/// filter, expanded artist folds) lives here, outside the hub.
class CatalogController extends ChangeNotifier {
  CatalogController({
    required DeviceCoreClient core,
    required ShellViewHub hub,
    DateTime Function()? clock,
  })  : _core = core,
        _hub = hub,
        _clock = clock ?? DateTime.now {
    _verbs = AnnotateVerbs(
      core: core,
      hub: hub,
      pendingSection: ShellSection.mixes,
      hardSections: const [
        ShellSection.mixes,
        ShellSection.playlog,
        ShellSection.player,
      ],
    );
    _sub = _hub.subscribe(ShellSection.mixes).listen(_onEvent);
    if (_hub.view(ShellSection.mixes).snapshot == null) {
      // Hard: first Catalog open must not be dropped while heavy soft is still
      // deferred, and must win over a soft notice coalesce.
      unawaited(_hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard));
    } else {
      notifyListeners();
    }
    unawaited(_loadChrome());
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;
  final DateTime Function() _clock;
  late final AnnotateVerbs _verbs;
  late final StreamSubscription<HubViewEvent> _sub;
  bool _disposed = false;

  // Session UI state (not Catalog snapshots).
  String _filter = '';
  bool _showRejectedOnly = false;
  final Set<String> _expandedArtistIds = <String>{};

  List<Map<String, dynamic>> _artists = const <Map<String, dynamic>>[];
  bool _originFetch = true;
  Object? _lastError;
  bool _chromeRunning = false;
  bool _chromeQueued = false;

  String get filter => _filter;
  set filter(String value) {
    _filter = value;
    _repaint();
  }

  bool get showRejectedOnly => _showRejectedOnly;
  set showRejectedOnly(bool value) {
    _showRejectedOnly = value;
    _repaint();
  }

  List<Map<String, dynamic>> get artists => _artists;
  bool get originFetch => _originFetch;

  /// Queue front/back via `mixMatchingIntents` + `intentSequenceQueue` (Rust + Python).
  bool get queueAvailable => true;

  /// Last verb / chrome failure (cleared by the next verb or [clearError]).
  Object? get lastError => _lastError;

  void clearError() => _lastError = null;

  bool isArtistExpanded(String artistId) =>
      _expandedArtistIds.contains(artistId);

  void setArtistExpanded(String artistId, bool open) {
    if (open) {
      if (!_expandedArtistIds.add(artistId)) {
        return;
      }
    } else if (!_expandedArtistIds.remove(artistId)) {
      return;
    }
    _repaint();
  }

  /// Every confirmed Catalog row with its pending overlay, unfiltered.
  List<CatalogMixView> get mixes {
    final view = _hub.view(ShellSection.mixes);
    final raw = view.snapshot?['mixes'];
    if (raw is! List) {
      return const <CatalogMixView>[];
    }
    final now = _clock();
    return [
      for (final item in raw)
        if (item is Map)
          _row(Map<String, dynamic>.from(item), view.pending, now),
    ];
  }

  /// Filtered rows: title / artist / tag filter, then Soft shown muted and
  /// Hard gated by the Rejected filter (UI-ACTIONS; companion name filter).
  List<CatalogMixView> get visibleMixes {
    final needle = _filter.toLowerCase();
    return [
      for (final row in mixes)
        if (_matches(row.data, needle) &&
            (_showRejectedOnly ? row.rejected : !row.hard))
          row,
    ];
  }

  /// [visibleMixes] grouped by artist (name-sorted; year then title inside).
  List<CatalogArtistGroup> get visibleArtistGroups {
    final rowsByArtist = <String, List<CatalogMixView>>{};
    final names = <String, String>{};
    for (final row in visibleMixes) {
      final artistId = row.artistId.isEmpty ? 'unknown' : row.artistId;
      (rowsByArtist[artistId] ??= <CatalogMixView>[]).add(row);
      names.putIfAbsent(
        artistId,
        () => row.artistName.isEmpty ? 'Unknown' : row.artistName,
      );
    }
    final groups = [
      for (final entry in rowsByArtist.entries)
        CatalogArtistGroup(
          artistId: entry.key,
          artistName: names[entry.key]!,
          mixes: entry.value..sort(_compareMixesByReleaseThenTitle),
        ),
    ]..sort(
        (a, b) => a.artistName.toLowerCase().compareTo(
              b.artistName.toLowerCase(),
            ),
      );
    return groups;
  }

  /// Oldest dated first; undated last; title tiebreak (case-insensitive).
  static int _compareMixesByReleaseThenTitle(
    CatalogMixView a,
    CatalogMixView b,
  ) {
    final ya = _releaseYear(a.data['release_year']);
    final yb = _releaseYear(b.data['release_year']);
    if (ya != null && yb != null) {
      final byYear = ya.compareTo(yb);
      if (byYear != 0) return byYear;
    } else if (ya != null) {
      return -1;
    } else if (yb != null) {
      return 1;
    }
    return (a.data['title'] as String? ?? '').toLowerCase().compareTo(
          (b.data['title'] as String? ?? '').toLowerCase(),
        );
  }

  static int? _releaseYear(Object? raw) {
    if (raw is num) return raw.truncate();
    if (raw == null) return null;
    return num.tryParse(raw.toString().trim())?.truncate();
  }

  bool _matches(Map<String, dynamic> mix, String needle) {
    if (needle.isEmpty) {
      return true;
    }
    final title = (mix['title'] as String? ?? '').toLowerCase();
    final artist = (mix['artist'] as String? ?? '').toLowerCase();
    final tags = (mix['tags'] as List?)?.join(' ').toLowerCase() ?? '';
    return title.contains(needle) ||
        artist.contains(needle) ||
        tags.contains(needle);
  }

  CatalogMixView _row(
    Map<String, dynamic> confirmed,
    List<PendingEntry> pending,
    DateTime now,
  ) {
    final overlay = AnnotateOverlay.fold(
      confirmed,
      pending,
      entityId: confirmed['id']?.toString(),
    );
    final bool soft;
    final bool hard;
    if (overlay.unrejectPending) {
      soft = hard = false;
    } else if (RejectVisibility.isRejected(confirmed)) {
      soft = RejectVisibility.isSoftRejected(confirmed, now);
      hard = !soft;
    } else {
      soft = overlay.rejectPending;
      hard = false;
    }
    return CatalogMixView._(
      data: overlay.data,
      soft: soft,
      hard: hard,
      rejected: soft || hard,
      pending: overlay.annotatePending,
    );
  }

  // --- hub intake -------------------------------------------------------------

  /// A soft apply held back by a focused Tag draft is not painted; the hub
  /// replays it as one full event when the draft closes.
  void _onEvent(HubViewEvent event) {
    if (event.cause == HubViewCause.replaceSoft &&
        event.paint == HubPaintMode.pendingOnly) {
      return;
    }
    _repaint();
    if (event.cause != HubViewCause.pending) {
      unawaited(_loadChrome());
    }
  }

  /// Coalesced: overlapping `mixes` applies share one trailing chrome read.
  Future<void> _loadChrome() async {
    if (_chromeRunning) {
      _chromeQueued = true;
      return;
    }
    _chromeRunning = true;
    try {
      do {
        _chromeQueued = false;
        try {
          final origin = await _core.originFetchEnabled();
          final artistSnap = await _core.artistsSnapshot();
          if (_disposed) {
            return;
          }
          _originFetch = origin;
          _artists = _maps(artistSnap['artists']);
          _repaint();
        } catch (error) {
          if (_disposed) {
            return;
          }
          _lastError = error;
          _repaint();
        }
      } while (_chromeQueued && !_disposed);
    } finally {
      _chromeRunning = false;
    }
  }

  // --- verbs ------------------------------------------------------------------

  Future<void> rate(String mixId, int stars) =>
      _guard(() => _verbs.rate(mixId, stars));

  Future<void> reject(String mixId) => _guard(() => _verbs.reject(mixId));

  Future<void> unreject(String mixId) => _guard(() => _verbs.unreject(mixId));

  Future<void> tag(String mixId, String tag) =>
      _guard(() => _verbs.tag(mixId, tag));

  Future<void> untag(String mixId, String tag) =>
      _guard(() => _verbs.untag(mixId, tag));

  Future<List<String>> suggestTags({String query = ''}) =>
      _verbs.suggestTags(query: query);

  Future<List<Map<String, dynamic>>> matchingIntents(String mixId) async {
    final snap = await _core.mixMatchingIntents(mixId);
    return _maps(snap['intents']);
  }

  /// Queue changes the Intent's Sequence (and so the Playlog).
  Future<void> queue({
    required String mixId,
    required String intentId,
    required String position,
  }) =>
      _guard(
        () => _hub.runMutation<void>(
          invoke: () => _core.intentSequenceQueue(
            intentId: intentId,
            mixId: mixId,
            position: position,
          ),
          hardSections: const [ShellSection.intents, ShellSection.playlog],
        ),
      );

  Future<void> addArtists(List<String> urls) => _guard(
        () => _hub.runMutation<void>(
          invoke: () => _core.artistsAdd(urls),
          hardSections: const [ShellSection.mixes],
        ),
      );

  Future<void> refreshArtists({List<String>? artistIds}) => _guard(
        () => _hub.runMutation<void>(
          invoke: () => _core.artistsRefresh(artistIds: artistIds),
          hardSections: const [ShellSection.mixes],
        ),
      );

  Future<void> deleteArtist(String artistId) => _guard(
        () async {
          await _hub.runMutation<void>(
            invoke: () => _core.artistDelete(artistId),
            hardSections: const [ShellSection.mixes, ShellSection.intents],
          );
          _expandedArtistIds.remove(artistId);
        },
      );

  Future<void> _guard(Future<Object?> Function() run) async {
    _lastError = null;
    try {
      await run();
    } catch (error) {
      if (_disposed) {
        return;
      }
      _lastError = error;
      _repaint();
    }
  }

  List<Map<String, dynamic>> _maps(Object? raw) {
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }

  void _repaint() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
    super.dispose();
  }
}
