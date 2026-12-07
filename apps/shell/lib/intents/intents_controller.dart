import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../view_hub/shell_view_hub.dart';

/// Intents tab painted from [ShellViewHub] `intents` applies.
///
/// Freshness is Device push → hub pull → apply; there is no pull-to-refresh.
/// An Intent's Sequence is not part of the `intents` section DTO, so the
/// Sequences of **expanded** Intents are re-read from Device core after each
/// `intents` apply (coalesced; never on a timer). Expanded state is session
/// UI state and stays outside the hub.
class IntentsController extends ChangeNotifier {
  IntentsController({required DeviceCoreClient core, required ShellViewHub hub})
      : _core = core,
        _hub = hub {
    _sub = _hub.subscribe(ShellSection.intents).listen((_) {
      notifyListeners();
      unawaited(_loadSequences());
    });
    if (_hub.view(ShellSection.intents).snapshot == null) {
      unawaited(_hub.requestRefresh(ShellSection.intents, ApplyStrength.soft));
    } else {
      // Bootstrap may seed before this controller exists — paint immediately.
      notifyListeners();
    }
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;
  late final StreamSubscription<HubViewEvent> _sub;
  bool _disposed = false;

  final Set<String> _expanded = <String>{};
  final Map<String, List<Map<String, dynamic>>> _sequences =
      <String, List<Map<String, dynamic>>>{};
  Object? _lastError;
  bool _sequencesRunning = false;
  bool _sequencesQueued = false;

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

  bool isExpanded(String intentId) => _expanded.contains(intentId);

  void setExpanded(String intentId, bool open) {
    if (open) {
      _expanded.add(intentId);
      unawaited(_loadSequences());
    } else {
      _expanded.remove(intentId);
    }
  }

  /// Confirmed Sequence entries for an expanded Intent (`null` until read).
  List<Map<String, dynamic>>? sequenceEntries(String intentId) =>
      _sequences[intentId];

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
        },
        const [ShellSection.intents, ShellSection.playlog],
      );

  Future<void> setHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
  }) =>
      _verb(
        () => _core.intentSetHours(
          intentId: intentId,
          deviceId: deviceId,
          budgetSeconds: budgetSeconds,
        ),
        const [ShellSection.intents],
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
        for (final id in _expanded.toList()) {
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

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
    super.dispose();
  }
}
