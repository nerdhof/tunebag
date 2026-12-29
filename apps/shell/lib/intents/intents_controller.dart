import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../view_hub/mutation_sections.dart';
import '../view_hub/shell_view_hub.dart';

/// Intents tab painted from [ShellViewHub] `intents` applies.
///
/// Freshness is Device push → hub pull → apply; there is no pull-to-refresh.
/// An Intent's Sequence is not part of the `intents` section DTO, so the
/// Sequences of **listed** Intents are re-read from Device core after each
/// `intents` apply (coalesced; never on a timer) — cover stacks need that
/// without expand. Expanded state and the hours editor are session UI state
/// and stay outside the hub.
class IntentsController extends ChangeNotifier {
  IntentsController({required DeviceCoreClient core, required ShellViewHub hub})
      : _core = core,
        _hub = hub {
    _subs = [
      _hub.subscribe(ShellSection.intents).listen((_) {
        notifyListeners();
        unawaited(_loadSequences());
        unawaited(_loadArtists());
      }),
      // Player section still drives other Intent chrome (e.g. live assignment).
      _hub.subscribe(ShellSection.player).listen((_) => notifyListeners()),
    ];
    if (_hub.view(ShellSection.intents).snapshot == null) {
      unawaited(_hub.requestRefresh(ShellSection.intents, ApplyStrength.soft));
    } else {
      // Bootstrap may seed before this controller exists — paint immediately
      // and load Sequences so cover stacks are ready without expand.
      notifyListeners();
      unawaited(_loadSequences());
      unawaited(_loadArtists());
    }
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;
  late final List<StreamSubscription<HubViewEvent>> _subs;
  bool _disposed = false;

  final Set<String> _expanded = <String>{};
  final Map<String, List<Map<String, dynamic>>> _sequences =
      <String, List<Map<String, dynamic>>>{};
  Map<String, String> _artistNames = const <String, String>{};
  Object? _lastError;
  bool _sequencesRunning = false;
  bool _sequencesQueued = false;
  bool _artistsRunning = false;
  bool _artistsQueued = false;

  /// Session-local hours editor open for these Intent ids.
  final Set<String> hoursEditors = {};

  /// Session-local Intent meta editor open for these Intent ids.
  final Set<String> metaEditors = {};

  // List filters (companion intentMatchesListFilters); session UI only.
  String _nameFilter = '';
  List<String> _listFilterTags = const <String>[];
  List<String> _listFilterArtistIds = const <String>[];
  List<String> _listFilterPlatforms = const <String>[];

  /// Last verb failure (cleared by the next verb or [clearError]).
  Object? get lastError => _lastError;

  void clearError() => _lastError = null;

  String get nameFilter => _nameFilter;
  set nameFilter(String value) {
    if (_nameFilter == value) return;
    _nameFilter = value;
    notifyListeners();
  }

  List<String> get listFilterTags => _listFilterTags;
  set listFilterTags(List<String> value) {
    _listFilterTags = List<String>.unmodifiable(value);
    notifyListeners();
  }

  List<String> get listFilterArtistIds => _listFilterArtistIds;
  set listFilterArtistIds(List<String> value) {
    _listFilterArtistIds = List<String>.unmodifiable(value);
    notifyListeners();
  }

  List<String> get listFilterPlatforms => _listFilterPlatforms;
  set listFilterPlatforms(List<String> value) {
    _listFilterPlatforms = List<String>.unmodifiable(value);
    notifyListeners();
  }

  List<Map<String, dynamic>> get intents {
    final raw = _hub.view(ShellSection.intents).snapshot?['intents'];
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }

  /// [intents] after companion list filters; meta/hours editors stay visible.
  List<Map<String, dynamic>> get visibleIntents {
    return [
      for (final intent in intents)
        if (_matchesListFilters(intent)) intent,
    ];
  }

  bool _matchesListFilters(Map<String, dynamic> intent) {
    final id = intent['id'] as String?;
    if (id != null && (metaEditors.contains(id) || hoursEditors.contains(id))) {
      return true;
    }
    if (_listFilterTags.isNotEmpty) {
      final tags = {
        for (final t in (intent['tags'] as List? ?? const []))
          if (t != null) t.toString(),
      };
      if (!_listFilterTags.every(tags.contains)) return false;
    }
    if (_listFilterArtistIds.isNotEmpty) {
      final ids = {
        for (final a in (intent['artist_ids'] as List? ?? const []))
          if (a != null) a.toString(),
      };
      if (!_listFilterArtistIds.any(ids.contains)) return false;
    }
    if (_listFilterPlatforms.isNotEmpty) {
      final platforms = {
        for (final p in (intent['platforms'] as List? ?? const []))
          if (p != null) p.toString(),
      };
      if (!_listFilterPlatforms.any(platforms.contains)) return false;
    }
    final needle = _nameFilter.trim().toLowerCase();
    if (needle.isNotEmpty) {
      final name = (intent['name'] as String? ?? '').toLowerCase();
      if (!name.contains(needle)) return false;
    }
    return true;
  }

  /// Catalog devices from the snapshot (local + paired), for the hours picker.
  List<Map<String, dynamic>> get devices {
    final raw = _hub.view(ShellSection.intents).snapshot?['devices'];
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }

  String deviceName(String deviceId) {
    for (final d in devices) {
      if (d['id'] == deviceId) {
        final name = d['name'] as String?;
        if (name != null && name.isNotEmpty) return name;
      }
    }
    if (deviceId.length >= 8) return deviceId.substring(0, 8);
    return deviceId;
  }

  /// Catalog artist display name for Intent filter chips; unknown → `(deleted)`.
  String artistName(String artistId) {
    final name = _artistNames[artistId];
    if (name != null && name.isNotEmpty) return name;
    return '(deleted)';
  }

  /// Known catalog artists (`id` / `name`) for the Intent artist filter picker.
  List<Map<String, String>> get artists {
    final entries = _artistNames.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return [
      for (final e in entries) {'id': e.key, 'name': e.value},
    ];
  }

  /// Catalog tag suggestions for the Intent tag picker (hub available-tags cache).
  Future<List<String>> suggestTags({String query = ''}) async {
    final all = await _hub.ensureAvailableTags();
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) {
      return all;
    }
    return all.where((tag) => tag.startsWith(needle)).take(6).toList();
  }

  /// Coverage row for one device on an Intent (`mix_count` / `assigned_seconds`).
  Map<String, dynamic>? coverageFor(Map<String, dynamic> intent, String deviceId) {
    final raw = intent['coverage'];
    if (raw is! List) return null;
    for (final e in raw) {
      if (e is Map && e['device_id'] == deviceId) {
        return Map<String, dynamic>.from(e);
      }
    }
    return null;
  }

  bool isExpanded(String intentId) => _expanded.contains(intentId);

  /// Accordion Sequence panel open, if any.
  String? get expandedSequenceId =>
      _expanded.isEmpty ? null : _expanded.first;

  void setExpanded(String intentId, bool open) {
    if (open) {
      // Accordion: only one Sequence panel at a time.
      _expanded
        ..clear()
        ..add(intentId);
      unawaited(_loadSequences());
    } else {
      _expanded.remove(intentId);
    }
    notifyListeners();
  }

  /// Confirmed Sequence entries for a listed Intent (`null` until first read).
  List<Map<String, dynamic>>? sequenceEntries(String intentId) =>
      _sequences[intentId];

  /// First [limit] sequence mix ids with cover art (Web `intentCoverMixIds`).
  List<String> coverMixIds(String intentId, {int limit = 3}) {
    final entries = _sequences[intentId];
    if (entries == null || entries.isEmpty) {
      return const <String>[];
    }
    final ids = <String>[];
    for (final e in entries) {
      if (e['has_cover'] != true) continue;
      final mixId = e['mix_id'];
      if (mixId is! String || mixId.isEmpty) continue;
      ids.add(mixId);
      if (ids.length >= limit) break;
    }
    return ids;
  }

  void openEditHours(String intentId) {
    final closedMeta = metaEditors.remove(intentId);
    final opened = hoursEditors.add(intentId);
    if (closedMeta || opened) notifyListeners();
  }

  void cancelHoursEditor(String intentId) {
    if (hoursEditors.remove(intentId)) notifyListeners();
  }

  void openEditIntent(String intentId) {
    final closedHours = hoursEditors.remove(intentId);
    final opened = metaEditors.add(intentId);
    if (closedHours || opened) notifyListeners();
  }

  void cancelIntentEditor(String intentId) {
    if (metaEditors.remove(intentId)) notifyListeners();
  }

  Future<void> create(String name, {required String deviceId}) => _verb(
        () => _core.intentCreate({
          'name': name,
          'deviceHours': [
            {'deviceId': deviceId, 'budgetSeconds': 3600},
          ],
        }),
        const [ShellSection.intents],
      );

  Future<void> updateName(String intentId, String name) => _verb(
        () => _core.intentUpdate(intentId, {'name': name}),
        const [ShellSection.intents],
      );

  Future<void> delete(String intentId) => _verb(
        () async {
          await _core.intentDelete(intentId);
          _expanded.remove(intentId);
          _sequences.remove(intentId);
          hoursEditors.remove(intentId);
          metaEditors.remove(intentId);
        },
        const [ShellSection.intents, ShellSection.playlog],
      );

  /// Clear `adhoc` so the Intent survives Focus / Play intent switches.
  Future<void> keepIntent(String intentId) => _verb(
        () => _core.intentUpdate(intentId, {'adhoc': false}),
        const [ShellSection.intents],
      );

  /// Persist Intent name + filters via `intentUpdate`.
  ///
  /// Closes the meta editor before the write. Filter changes rebuild Sequence,
  /// so Intents and Playlog hard-refresh.
  Future<void> saveIntentMeta({
    required String intentId,
    required String name,
    required List<String> tags,
    required List<String> artistIds,
    required List<String> platforms,
    required Map<String, double> distribution,
  }) async {
    if (metaEditors.remove(intentId)) {
      notifyListeners();
    }
    await _verb(
      () => _core.intentUpdate(intentId, {
        'name': name,
        'tags': tags,
        'artistIds': artistIds,
        'platforms': platforms,
        'distribution': distribution,
      }),
      const [ShellSection.intents, ShellSection.playlog],
    );
  }

  /// Persist the full hours assignment via `deviceHours` replace.
  ///
  /// Closes the editor before the write so a soft intents notice cannot rebuild
  /// a draft Dropdown against a stale assignment set. On failure the snackbar
  /// still fires; the user opens Edit hours again.
  Future<void> saveHoursAssignment({
    required String intentId,
    required List<Map<String, dynamic>> rows,
  }) async {
    if (hoursEditors.remove(intentId)) {
      notifyListeners();
    }
    final deviceHours = <Map<String, dynamic>>[
      for (final row in rows)
        {
          'deviceId': row['deviceId'],
          'budgetSeconds': row['budgetSeconds'],
          if (row['expiresAt'] != null) 'expiresAt': row['expiresAt'],
        },
    ];
    await _verb(
      () => _core.intentUpdate(intentId, {'deviceHours': deviceHours}),
      const [
        ShellSection.intents,
        ShellSection.cache,
        ShellSection.playlog,
      ],
    );
  }

  Future<void> regenerateSequence(String intentId) => _verb(
        () => _core.intentRefreshSequence(intentId),
        MutationSections.sequenceEdit,
      );

  /// True while a Drop for [mixId] is pending on the intents section.
  bool isDropPending(String mixId) => _hub
      .view(ShellSection.intents, entityId: mixId)
      .pending
      .any((e) => e.verb == HubVerb.drop);

  /// Drop trims the Sequence, so Intents (and its expanded Sequences) and
  /// Playlog are hard-refreshed. Pending greys the row until that apply.
  Future<void> dropFromSequence({
    required String intentId,
    required String mixId,
  }) async {
    _lastError = null;
    try {
      await _hub.runPending<void>(
        section: ShellSection.intents,
        entityId: mixId,
        verb: HubVerb.drop,
        invoke: () =>
            _core.intentSequenceDrop(intentId: intentId, mixId: mixId),
        hardSections: MutationSections.sequenceEdit,
      );
    } catch (error) {
      if (_disposed) {
        return;
      }
      _lastError = error;
      notifyListeners();
    }
  }

  /// True when [mixId] is the mesh Current Release on [intentId] (Queue refuse).
  bool isLiveCurrentOnIntent(String intentId, String mixId) {
    final player = _hub.view(ShellSection.player).snapshot;
    if (player == null) return false;
    return player['intent_id']?.toString() == intentId &&
        player['current_mix_id']?.toString() == mixId;
  }

  /// Queue at front on this Intent (Bring to front). Moves if already present;
  /// inserts after Current when [intentId] holds the live Current.
  Future<void> bringToFront({
    required String intentId,
    required String mixId,
  }) {
    if (isLiveCurrentOnIntent(intentId, mixId)) {
      return Future<void>.value();
    }
    return _verbPending(
      mixId: mixId,
      verb: HubVerb.queue,
      invoke: () => _core.intentSequenceQueue(
        intentId: intentId,
        mixId: mixId,
        position: 'front',
      ),
      hardSections: MutationSections.sequenceEdit,
    );
  }

  Future<void> fillNow(String intentId) => _verb(
        () => _core.requestFill(overrideIntentId: intentId),
        const [ShellSection.cache],
      );

  Future<void> fillAll() => _verb(
        () => _core.requestFill(overrideAllIntents: true),
        const [ShellSection.cache],
      );

  Future<void> _verb(
    Future<void> Function() invoke,
    List<ShellSection> hardSections,
  ) async {
    _lastError = null;
    try {
      await _hub.runMutation<void>(
        invoke: invoke,
        hardSections: hardSections,
        awaitRefresh: false,
      );
    } catch (error) {
      if (_disposed) {
        return;
      }
      _lastError = error;
      notifyListeners();
    }
  }

  Future<void> _verbPending({
    required String mixId,
    required HubVerb verb,
    required Future<void> Function() invoke,
    required List<ShellSection> hardSections,
  }) async {
    _lastError = null;
    try {
      await _hub.runPending<void>(
        section: ShellSection.intents,
        entityId: mixId,
        verb: verb,
        invoke: invoke,
        hardSections: hardSections,
      );
    } catch (error) {
      if (_disposed) {
        return;
      }
      _lastError = error;
      notifyListeners();
    }
  }

  /// Coalesced: overlapping `intents` applies share one trailing read.
  Future<void> _loadSequences() async {
    if (_sequencesRunning) {
      _sequencesQueued = true;
      return;
    }
    _sequencesRunning = true;
    try {
      do {
        _sequencesQueued = false;
        final ids = [
          for (final intent in intents)
            if (intent['id'] is String) intent['id'] as String,
        ];
        final keep = ids.toSet();
        _sequences.removeWhere((id, _) => !keep.contains(id));
        for (final id in ids) {
          try {
            final snap = await _core.intentSequence(id);
            if (_disposed) {
              return;
            }
            final raw = snap['entries'];
            _sequences[id] = [
              if (raw is List)
                for (final e in raw)
                  if (e is Map) Map<String, dynamic>.from(e),
            ];
          } catch (_) {
            if (_disposed) {
              return;
            }
            // A fresh Explore Intent often has no Sequence until fill /
            // regenerate: show it empty, not as an error.
            _sequences[id] = const <Map<String, dynamic>>[];
          }
        }
        notifyListeners();
      } while (_sequencesQueued && !_disposed);
    } finally {
      _sequencesRunning = false;
    }
  }

  /// Coalesced artist id→name map for Intent filter criteria (companion
  /// `artistNameById`).
  Future<void> _loadArtists() async {
    if (_artistsRunning) {
      _artistsQueued = true;
      return;
    }
    _artistsRunning = true;
    try {
      do {
        _artistsQueued = false;
        try {
          final snap = await _core.artistsSnapshot();
          if (_disposed) {
            return;
          }
          final next = <String, String>{};
          final raw = snap['artists'];
          if (raw is List) {
            for (final e in raw) {
              if (e is! Map) continue;
              final id = e['id']?.toString();
              final name = e['name']?.toString();
              if (id == null || id.isEmpty) continue;
              if (name == null || name.isEmpty) continue;
              next[id] = name;
            }
          }
          _artistNames = next;
          notifyListeners();
        } catch (_) {
          if (_disposed) {
            return;
          }
          // Keep last good map; filter chips still show `(deleted)` for misses.
        }
      } while (_artistsQueued && !_disposed);
    } finally {
      _artistsRunning = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }
}

