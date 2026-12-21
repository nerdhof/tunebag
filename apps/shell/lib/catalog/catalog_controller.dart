import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../playback/shell_playback_controller.dart';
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

/// Companion `artistGroupStats` for one Catalog artist fold.
class CatalogArtistGroupStats {
  const CatalogArtistGroupStats({
    required this.count,
    required this.avgStars,
    required this.ratedPct,
    required this.taggedPct,
    required this.rejectedPct,
    required this.playedPct,
  });

  final int count;
  final double? avgStars;
  final int ratedPct;
  final int taggedPct;
  final int rejectedPct;
  final int playedPct;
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

  /// Rate / tag / reject / played percentages (companion artist-fold stats).
  CatalogArtistGroupStats get stats {
    var rejected = 0;
    var played = 0;
    var rated = 0;
    var tagged = 0;
    var starsSum = 0.0;
    for (final mix in mixes) {
      if (mix.rejected) rejected += 1;
      if (mix.data['played'] == true) played += 1;
      final tags = mix.data['tags'];
      if (tags is List && tags.isNotEmpty) tagged += 1;
      final stars = mix.data['stars'];
      final n = stars is num
          ? stars.toDouble()
          : double.tryParse(stars?.toString() ?? '');
      if (n != null) {
        rated += 1;
        starsSum += n;
      }
    }
    final count = mixes.length;
    if (count <= 0) {
      return const CatalogArtistGroupStats(
        count: 0,
        avgStars: null,
        ratedPct: 0,
        taggedPct: 0,
        rejectedPct: 0,
        playedPct: 0,
      );
    }
    int pct(int n) => ((100 * n) / count).round();
    return CatalogArtistGroupStats(
      count: count,
      avgStars: rated > 0 ? starsSum / rated : null,
      ratedPct: pct(rated),
      taggedPct: pct(tagged),
      rejectedPct: pct(rejected),
      playedPct: pct(played),
    );
  }

  /// First non-empty `artist_url` on a mix (companion artist-fold source link).
  String? get artistUrl {
    for (final mix in mixes) {
      final url = mix.data['artist_url'] as String?;
      if (url != null && url.trim().isNotEmpty) return url;
    }
    return null;
  }

  /// First non-empty `platform` on a mix (pairs with [artistUrl]).
  String? get platform {
    for (final mix in mixes) {
      final value = mix.data['platform'] as String?;
      if (value != null && value.trim().isNotEmpty) return value;
    }
    return null;
  }

  /// Cover for the artist row: a played Release with art, else newest with art.
  ///
  /// `played` on the mixes DTO is a bool (not a count), so "most played" means
  /// prefer any heard Release; ties / no plays fall back to newest
  /// [release_year], then stable id.
  CatalogMixView? get coverMix => pickArtistCoverMix(mixes);
}

/// See [CatalogArtistGroup.coverMix].
CatalogMixView? pickArtistCoverMix(List<CatalogMixView> mixes) {
  CatalogMixView? best;
  for (final row in mixes) {
    if (row.data['has_cover'] != true) continue;
    if (best == null || _coverMixBeats(row, best)) {
      best = row;
    }
  }
  return best;
}

/// Played beats unplayed; then newer [release_year]; dated beats undated; id.
bool _coverMixBeats(CatalogMixView a, CatalogMixView b) {
  final aPlayed = a.data['played'] == true;
  final bPlayed = b.data['played'] == true;
  if (aPlayed != bPlayed) return aPlayed;

  final ya = CatalogController.releaseYear(a.data['release_year']);
  final yb = CatalogController.releaseYear(b.data['release_year']);
  if (ya != null && yb != null) {
    final byYear = ya.compareTo(yb);
    if (byYear != 0) return byYear > 0;
  } else if (ya != null) {
    return true;
  } else if (yb != null) {
    return false;
  }
  return a.id.compareTo(b.id) < 0;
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
    _cacheSub = _hub.subscribe(ShellSection.cache).listen(_onCacheEvent);
    if (_hub.view(ShellSection.mixes).snapshot == null) {
      // Hard: first Catalog open must not be dropped while heavy soft is still
      // deferred, and must win over a soft notice coalesce.
      unawaited(_hub.requestRefresh(ShellSection.mixes, ApplyStrength.hard));
    } else {
      notifyListeners();
    }
    if (_hub.view(ShellSection.cache).snapshot == null) {
      unawaited(_hub.requestRefresh(ShellSection.cache, ApplyStrength.hard));
    }
    unawaited(_loadChrome());
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;
  final DateTime Function() _clock;
  late final AnnotateVerbs _verbs;
  late final StreamSubscription<HubViewEvent> _sub;
  late final StreamSubscription<HubViewEvent> _cacheSub;
  bool _disposed = false;

  // Session UI state (not Catalog snapshots). Companion list filters.
  String _nameFilter = '';
  List<String> _filterTags = const <String>[];
  List<String> _filterPlatforms = const <String>[];
  int? _minStars;
  bool _showRejected = false;
  /// Accordion: at most one artist fold open (session chrome, not hub).
  String? _expandedArtistId;

  List<Map<String, dynamic>> _artists = const <Map<String, dynamic>>[];
  bool _originFetch = true;
  Object? _lastError;
  bool _chromeRunning = false;
  bool _chromeQueued = false;

  /// Title / artist substring filter (companion `catalogNameFilter`).
  String get nameFilter => _nameFilter;
  set nameFilter(String value) {
    if (_nameFilter == value) return;
    _nameFilter = value;
    _repaint();
  }

  List<String> get filterTags => _filterTags;
  set filterTags(List<String> value) {
    _filterTags = List<String>.unmodifiable(value);
    _repaint();
  }

  List<String> get filterPlatforms => _filterPlatforms;
  set filterPlatforms(List<String> value) {
    _filterPlatforms = List<String>.unmodifiable(value);
    _repaint();
  }

  int? get minStars => _minStars;
  set minStars(int? value) {
    if (_minStars == value) return;
    _minStars = value;
    _repaint();
  }

  /// When true, Hard Rejected rows are included (Soft always; non-rejected stay).
  bool get showRejected => _showRejected;
  set showRejected(bool value) {
    if (_showRejected == value) return;
    _showRejected = value;
    _repaint();
  }

  List<Map<String, dynamic>> get artists => _artists;
  bool get originFetch => _originFetch;

  /// Queue front/back via `mixMatchingIntents` + `intentSequenceQueue` (Rust + Python).
  bool get queueAvailable => true;

  /// Mix ids with Cache status `cached` (for artist cover ▶ vs enqueue).
  Set<String> get cachedMixIds {
    final raw = _hub.view(ShellSection.cache).snapshot?['groups'];
    if (raw is! List) {
      return const <String>{};
    }
    final out = <String>{};
    for (final group in raw) {
      if (group is! Map) continue;
      final mixes = group['mixes'];
      if (mixes is! List) continue;
      for (final mix in mixes) {
        if (mix is! Map) continue;
        if (mix['status']?.toString() != 'cached') continue;
        final id = mix['id']?.toString();
        if (id != null && id.isNotEmpty) {
          out.add(id);
        }
      }
    }
    return out;
  }

  /// True when this artist has at least one complete local File.
  bool artistHasLocal(String artistId) {
    final cached = cachedMixIds;
    if (cached.isEmpty) return false;
    for (final row in mixes) {
      if (row.artistId == artistId && cached.contains(row.id)) {
        return true;
      }
    }
    return false;
  }

  /// Last verb / chrome failure (cleared by the next verb or [clearError]).
  Object? get lastError => _lastError;

  void clearError() => _lastError = null;

  bool isArtistExpanded(String artistId) => _expandedArtistId == artistId;

  void setArtistExpanded(String artistId, bool open) {
    final String? next;
    if (open) {
      next = artistId;
    } else if (_expandedArtistId == artistId) {
      next = null;
    } else {
      return;
    }
    if (_expandedArtistId == next) return;
    _expandedArtistId = next;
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

  /// Filtered rows: companion `mixMatchesCatalogFilters` + Soft/Hard visibility.
  List<CatalogMixView> get visibleMixes {
    return [
      for (final row in mixes)
        if (_matchesCatalogFilters(row)) row,
    ];
  }

  bool _matchesCatalogFilters(CatalogMixView row) {
    // Soft always; Hard only when Rejected toggle is on (UI-ACTIONS).
    if (!_showRejected && row.hard) return false;
    final data = row.data;
    if (_filterPlatforms.isNotEmpty) {
      final platform = data['platform']?.toString();
      if (platform == null || !_filterPlatforms.contains(platform)) {
        return false;
      }
    }
    if (_minStars != null) {
      final stars = data['stars'];
      final n = stars is int ? stars : int.tryParse(stars?.toString() ?? '');
      if (n == null || n < _minStars!) return false;
    }
    if (_filterTags.isNotEmpty) {
      final tags = {
        for (final t in (data['tags'] as List? ?? const []))
          if (t != null) t.toString(),
      };
      if (!_filterTags.every(tags.contains)) return false;
    }
    final needle = _nameFilter.trim().toLowerCase();
    if (needle.isNotEmpty) {
      final title = (data['title'] as String? ?? '').toLowerCase();
      final artist = (data['artist'] as String? ?? '').toLowerCase();
      if (!title.contains(needle) && !artist.contains(needle)) {
        return false;
      }
    }
    return true;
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
    final ya = releaseYear(a.data['release_year']);
    final yb = releaseYear(b.data['release_year']);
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

  /// Parse mix `release_year` for sort / cover pick (null = undated).
  static int? releaseYear(Object? raw) {
    if (raw is num) return raw.truncate();
    if (raw == null) return null;
    return num.tryParse(raw.toString().trim())?.truncate();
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

  void _onCacheEvent(HubViewEvent event) {
    if (event.cause == HubViewCause.replaceSoft &&
        event.paint == HubPaintMode.pendingOnly) {
      return;
    }
    _repaint();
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

  /// Matching Intents for Catalog Queue. Returns `null` when the invoke fails
  /// (`lastError` set); empty list when none match.
  Future<List<Map<String, dynamic>>?> matchingIntents(String mixId) async {
    _lastError = null;
    try {
      final snap = await _core.mixMatchingIntents(mixId);
      return _maps(snap['intents']);
    } catch (error) {
      if (_disposed) {
        return null;
      }
      _lastError = error;
      _repaint();
      return null;
    }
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
          if (_expandedArtistId == artistId) {
            _expandedArtistId = null;
          }
        },
      );

  /// Create/replace the adhoc artist Intent and Play intent (start now).
  /// Returns core's not-local message when nothing plays, else null.
  Future<String?> playArtistAdhoc(
    String artistId,
    ShellPlaybackController playback,
  ) async {
    String? message;
    await _guard(() async {
      final created = await _hub.runMutation<Map<String, dynamic>>(
        invoke: () => _core.artistAdhocIntent(artistId),
        hardSections: const [
          ShellSection.intents,
          ShellSection.playlog,
          ShellSection.cache,
        ],
      );
      final intentId = created['intentId']?.toString();
      if (intentId == null || intentId.isEmpty) {
        throw StateError('artistAdhocIntent missing intentId');
      }
      await playback.selectIntent(intentId);
      message = await playback.playIntent(intentId: intentId);
      await _hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
      await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
    });
    return message;
  }

  /// Create/replace adhoc and Focus only while something is playing/paused;
  /// idle mesh falls through to [playArtistAdhoc].
  Future<String?> enqueueArtistAdhoc(
    String artistId,
    ShellPlaybackController playback,
  ) async {
    final player = await _core.playerState();
    final mode = player['listening_mode']?.toString();
    final idle = mode != 'playing' && mode != 'paused';
    if (idle) {
      return playArtistAdhoc(artistId, playback);
    }
    await _guard(() async {
      final created = await _hub.runMutation<Map<String, dynamic>>(
        invoke: () => _core.artistAdhocIntent(artistId),
        hardSections: const [
          ShellSection.intents,
          ShellSection.playlog,
          ShellSection.cache,
        ],
      );
      final intentId = created['intentId']?.toString();
      if (intentId == null || intentId.isEmpty) {
        throw StateError('artistAdhocIntent missing intentId');
      }
      await _core.focusIntent(intentId);
      await playback.selectIntent(intentId);
      await _hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
      await _hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
    });
    return null;
  }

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
    unawaited(_cacheSub.cancel());
    super.dispose();
  }
}
