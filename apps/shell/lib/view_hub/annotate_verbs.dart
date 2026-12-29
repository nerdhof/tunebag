import '../device_core/device_core_catalog_intents.dart';
import 'shell_view_hub.dart';

/// Confirmed annotate fields with a Release's pending overlay folded on top.
///
/// Shared by every surface that shows the annotate kit (Playlog, Player,
/// Catalog) so the fold exists once. The overlay only adjusts what the kit
/// needs (`stars`, `rejected`); it never invents `rejected_at` /
/// `soft_rejected`, so Soft vs Hard classification of the **confirmed** row is
/// untouched by a pending verb (callers use the flags for pending chrome).
class AnnotateOverlay {
  AnnotateOverlay._({
    required this.data,
    required this.ratePending,
    required this.rejectPending,
    required this.unrejectPending,
    required this.dropPending,
  });

  /// Copy of the confirmed fields with `stars` / `rejected` overlaid.
  final Map<String, dynamic> data;
  final bool ratePending;
  final bool rejectPending;
  final bool unrejectPending;
  final bool dropPending;

  bool get annotatePending => ratePending || rejectPending || unrejectPending;

  /// Fold [pending] entries for [entityId] over a copy of [confirmed].
  factory AnnotateOverlay.fold(
    Map<String, dynamic> confirmed,
    Iterable<PendingEntry> pending, {
    required String? entityId,
  }) {
    final data = Map<String, dynamic>.of(confirmed);
    var ratePending = false;
    var rejectPending = false;
    var unrejectPending = false;
    var dropPending = false;
    for (final entry in pending) {
      if (entry.entityId != entityId) {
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
        case HubVerb.unreject:
          unrejectPending = true;
          rejectPending = false;
          data['rejected'] = false;
        case HubVerb.drop:
          dropPending = true;
        case HubVerb.queue:
          break;
      }
    }
    return AnnotateOverlay._(
      data: data,
      ratePending: ratePending,
      rejectPending: rejectPending,
      unrejectPending: unrejectPending,
      dropPending: dropPending,
    );
  }
}

/// Rate / Reject / Un-reject (pending overlay) and Tag (no overlay) through
/// the hub's mutation path, for one surface. [pendingSection] owns the
/// pending entries; [hardSections] are refreshed after a successful write.
///
/// Errors rethrow; each controller decides how to surface them.
class AnnotateVerbs {
  AnnotateVerbs({
    required DeviceCatalogIntentsApi core,
    required ShellViewHub hub,
    required this.pendingSection,
    required this.hardSections,
  })  : _core = core,
        _hub = hub;

  final DeviceCatalogIntentsApi _core;
  final ShellViewHub _hub;
  final ShellSection pendingSection;
  final List<ShellSection> hardSections;

  Future<void> rate(String mixId, int stars) => _pending(
        mixId,
        HubVerb.rate,
        () => _core.mixRate(mixId, stars),
        value: stars,
      );

  Future<void> reject(String mixId) =>
      _pending(mixId, HubVerb.reject, () => _core.mixReject(mixId));

  Future<void> unreject(String mixId) =>
      _pending(mixId, HubVerb.unreject, () => _core.mixUnreject(mixId));

  /// Tag has no pending overlay in beta (a draft editor owns that chrome).
  /// Hard refreshes run in the background so TagEditor `_saving` unlocks after
  /// the invoke (not after a heavy mixesSnapshot).
  Future<void> tag(String mixId, String tag) async {
    await _hub.runMutation<void>(
      invoke: () => _core.mixTag(mixId, tag),
      hardSections: hardSections,
      awaitRefresh: false,
    );
    _hub.noteTagAdded(tag);
  }

  Future<void> untag(String mixId, String tag) => _hub.runMutation<void>(
        invoke: () => _core.mixUntag(mixId, tag),
        hardSections: hardSections,
        awaitRefresh: false,
      );

  /// Catalog tag suggestions for the picker. Empty query returns the hub's
  /// cached full list (fetched once via `tagsSuggest`); prefix filters locally.
  Future<List<String>> suggestTags({String query = ''}) async {
    final all = await _hub.ensureAvailableTags();
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) {
      return all;
    }
    return all.where((tag) => tag.startsWith(needle)).take(6).toList();
  }

  Future<void> _pending(
    String mixId,
    HubVerb verb,
    Future<Object?> Function() invoke, {
    Object? value,
  }) =>
      _hub.runPending<Object?>(
        section: pendingSection,
        entityId: mixId,
        verb: verb,
        value: value,
        invoke: invoke,
        hardSections: hardSections,
      );
}
