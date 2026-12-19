import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../view_hub/annotate_verbs.dart';
import '../view_hub/shell_view_hub.dart';

/// Cache tab painted from [ShellViewHub] `cache` replace + patch applies.
///
/// The supply headline and Metered switch are not part of the Cache section
/// DTO, so they are re-read from Device core after each Cache apply
/// (coalesced; never on a timer).
class CacheController extends ChangeNotifier {
  CacheController({required DeviceCoreClient core, required ShellViewHub hub})
      : _core = core,
        _hub = hub {
    _verbs = AnnotateVerbs(
      core: core,
      hub: hub,
      pendingSection: ShellSection.cache,
      hardSections: _rejectSections,
    );
    _sub = _hub.subscribe(ShellSection.cache).listen((_) {
      notifyListeners();
      unawaited(_loadChrome());
    });
    if (_hub.view(ShellSection.cache).snapshot == null) {
      // Hard so the first Cache open is not dropped while heavy soft is deferred.
      unawaited(_hub.requestRefresh(ShellSection.cache, ApplyStrength.hard));
    } else {
      unawaited(_loadChrome());
    }
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;
  late final AnnotateVerbs _verbs;
  late final StreamSubscription<HubViewEvent> _sub;
  bool _disposed = false;

  /// Reject from Cache: lists + Player + Activity (fillup + Event feed).
  static const _rejectSections = [
    ShellSection.cache,
    ShellSection.mixes,
    ShellSection.playlog,
    ShellSection.player,
    ShellSection.intents,
    ShellSection.activity,
  ];

  CoreJson? _headline;
  bool _metered = false;
  String? _error;
  bool _chromeRunning = false;
  bool _chromeQueued = false;

  /// Accordion: at most one intent fold open (session chrome, not hub).
  String? _expandedGroupId;

  // List filters (companion fileMatchesCacheFilters + name); session only.
  String _nameFilter = '';
  List<String> _filterStatuses = const <String>[];
  List<String> _filterPlatforms = const <String>[];

  CoreJson? get headline => _headline;
  bool get metered => _metered;
  String? get error => _error;

  String get nameFilter => _nameFilter;
  set nameFilter(String value) {
    if (_nameFilter == value) return;
    _nameFilter = value;
    _repaint();
  }

  List<String> get filterStatuses => _filterStatuses;
  set filterStatuses(List<String> value) {
    _filterStatuses = List<String>.unmodifiable(value);
    _repaint();
  }

  List<String> get filterPlatforms => _filterPlatforms;
  set filterPlatforms(List<String> value) {
    _filterPlatforms = List<String>.unmodifiable(value);
    _repaint();
  }

  CoreJson? get snapshot => _hub.view(ShellSection.cache).snapshot;
  List<CoreJson> get groups => asCoreJsonList(snapshot?['groups']);

  /// Groups with mixes filtered by name / status / platform (empty groups dropped).
  List<CoreJson> get visibleGroups {
    final out = <CoreJson>[];
    for (final group in groups) {
      final mixes = _visibleMixes(group);
      if (mixes.isEmpty) continue;
      out.add(<String, dynamic>{...group, 'mixes': mixes});
    }
    return out;
  }

  List<CoreJson> _visibleMixes(CoreJson group) {
    return [
      for (final mix in asCoreJsonList(group['mixes']))
        if (_matchesCacheFilters(mix) && !isRejected(mix)) mix,
    ];
  }

  /// Confirmed or pending Reject — Soft bytes may linger; Cache does not list them.
  bool isRejected(CoreJson mix) => annotateMix(mix)['rejected'] == true;

  bool _matchesCacheFilters(CoreJson mix) {
    if (_filterStatuses.isNotEmpty) {
      final status = mix['status']?.toString() ?? 'pending';
      if (!_filterStatuses.contains(status)) return false;
    }
    if (_filterPlatforms.isNotEmpty) {
      final platform = mix['platform']?.toString();
      if (platform == null || !_filterPlatforms.contains(platform)) {
        return false;
      }
    }
    final needle = _nameFilter.trim().toLowerCase();
    if (needle.isNotEmpty) {
      final title = (mix['title'] as String? ?? '').toLowerCase();
      final artist = (mix['artist'] as String? ?? '').toLowerCase();
      if (!title.contains(needle) && !artist.contains(needle)) {
        return false;
      }
    }
    return true;
  }

  void _repaint() {
    if (!_disposed) notifyListeners();
  }

  CoreJson? get summary => asCoreJson(snapshot?['cache_summary']);
  bool get filling => snapshot?['fill_in_progress'] == true;
  List<CoreJson> get downloads => asCoreJsonList(snapshot?['downloads']);

  /// Stable fold key: intent id, or `other` when [group] has a null id.
  static String groupKey(CoreJson group) {
    final id = group['id'];
    return id == null ? 'other' : id.toString();
  }

  bool isGroupExpanded(String groupId) => _expandedGroupId == groupId;

  void setGroupExpanded(String groupId, bool open) {
    final String? next;
    if (open) {
      next = groupId;
    } else if (_expandedGroupId == groupId) {
      next = null;
    } else {
      return;
    }
    if (_expandedGroupId == next) return;
    _expandedGroupId = next;
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> setMetered(bool value) => _guard(
        () => _hub.runMutation<void>(
          invoke: () async {
            await _core.setMetered(value);
            // Before the hard apply, so its chrome read agrees.
            _metered = value;
          },
          hardSections: const [ShellSection.cache],
        ),
      );

  Future<void> fillAll() => _guard(
        () => _hub.runMutation<void>(
          invoke: () => _core.requestFill(overrideAllIntents: true),
          hardSections: const [ShellSection.cache],
        ),
      );

  /// Confirm-click Reject on an expanded Cache mix row.
  Future<void> reject(String mixId) => _guard(() => _verbs.reject(mixId));

  /// Confirmed + pending Reject folded for one Cache mix (kit input).
  Map<String, dynamic> annotateMix(CoreJson mix) {
    final mixId = mix['id']?.toString();
    return AnnotateOverlay.fold(
      mix,
      _hub.view(ShellSection.cache, entityId: mixId).pending,
      entityId: mixId,
    ).data;
  }

  Future<void> _guard(Future<void> Function() action) async {
    _error = null;
    try {
      await action();
    } catch (e) {
      _error = e.toString();
    }
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Coalesced: overlapping Cache applies share one trailing chrome read.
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
          final headline = await _core.cacheSupplyHeadline();
          final metered = await _core.isMetered();
          if (_disposed) {
            return;
          }
          _headline = headline;
          _metered = metered;
          _error = null;
          notifyListeners();
        } catch (e) {
          if (_disposed) {
            return;
          }
          _error = e.toString();
          notifyListeners();
        }
      } while (_chromeQueued && !_disposed);
    } finally {
      _chromeRunning = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
    super.dispose();
  }
}
