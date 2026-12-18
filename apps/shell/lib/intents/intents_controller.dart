import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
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
    _sub = _hub.subscribe(ShellSection.intents).listen((_) {
      notifyListeners();
      unawaited(_loadSequences());
      unawaited(_loadArtists());
    });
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
  late final StreamSubscription<HubViewEvent> _sub;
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

  /// Session-local hours editor: intentId → mode/device.
  final Map<String, HoursEditorState> hoursEditors = {};

  /// Last verb failure (cleared by the next verb or [clearError]).
  Object? get lastError => _lastError;

  void clearError() => _lastError = null;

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

  void openAddHours(String intentId) {
    hoursEditors[intentId] = HoursEditorState.add();
    notifyListeners();
  }

  void openEditHours(String intentId, String deviceId) {
    hoursEditors[intentId] = HoursEditorState.edit(deviceId);
    notifyListeners();
  }

  void cancelHoursEditor(String intentId) {
    hoursEditors.remove(intentId);
    notifyListeners();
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
        },
        const [ShellSection.intents, ShellSection.playlog],
      );

  Future<void> setHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
    String? expiresAt,
    bool clearExpiresAt = false,
  }) async {
    // Close the editor before the write so a soft intents notice (or hard
    // refresh) cannot rebuild the add-hours Dropdown with a value that is
    // already assigned — that assertion strands the Intent card. On failure
    // the snackbar still fires; the user taps Add hours again.
    if (hoursEditors.remove(intentId) != null) {
      notifyListeners();
    }
    await _verb(
      () => _core.intentSetHours(
        intentId: intentId,
        deviceId: deviceId,
        budgetSeconds: budgetSeconds,
        expiresAt: expiresAt,
        clearExpiresAt: clearExpiresAt,
      ),
      const [
        ShellSection.intents,
        ShellSection.cache,
        ShellSection.playlog,
      ],
    );
  }

  /// Remove one device's hours via full `deviceHours` replace.
  Future<void> removeHours({
    required String intentId,
    required String deviceId,
  }) =>
      _verb(
        () async {
          Map<String, dynamic>? intent;
          for (final i in intents) {
            if (i['id'] == intentId) {
              intent = i;
              break;
            }
          }
          if (intent == null) {
            throw StateError('unknown intent $intentId');
          }
          final remaining = <Map<String, dynamic>>[];
          final raw = intent['device_hours'];
          if (raw is List) {
            for (final e in raw) {
              if (e is! Map) continue;
              final id = e['device_id']?.toString();
              if (id == null || id == deviceId) continue;
              remaining.add({
                'deviceId': id,
                'budgetSeconds': e['budget_seconds'],
                if (e['expires_at'] != null) 'expiresAt': e['expires_at'],
              });
            }
          }
          await _core.intentUpdate(intentId, {'deviceHours': remaining});
          hoursEditors.remove(intentId);
        },
        const [
          ShellSection.intents,
          ShellSection.cache,
          ShellSection.playlog,
        ],
      );

  Future<void> regenerateSequence(String intentId) => _verb(
        () => _core.intentRefreshSequence(intentId),
        const [ShellSection.intents, ShellSection.playlog],
      );

  /// Drop trims the Sequence, so Intents (and its expanded Sequences) and
  /// Playlog are hard-refreshed.
  Future<void> dropFromSequence({
    required String intentId,
    required String mixId,
  }) =>
      _verb(
        () => _core.intentSequenceDrop(intentId: intentId, mixId: mixId),
        const [ShellSection.intents, ShellSection.playlog],
      );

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
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// Session-local hours editor for one Intent.
class HoursEditorState {
  HoursEditorState._({required this.mode, this.deviceId});

  factory HoursEditorState.add() => HoursEditorState._(mode: HoursEditorMode.add);

  factory HoursEditorState.edit(String deviceId) =>
      HoursEditorState._(mode: HoursEditorMode.edit, deviceId: deviceId);

  final HoursEditorMode mode;
  final String? deviceId;
}

enum HoursEditorMode { add, edit }
