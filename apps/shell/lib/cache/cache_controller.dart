import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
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
  late final StreamSubscription<HubViewEvent> _sub;
  bool _disposed = false;

  CoreJson? _headline;
  bool _metered = false;
  String? _error;
  bool _chromeRunning = false;
  bool _chromeQueued = false;

  /// Session UI: which intent folds are open (not part of Cache snapshots).
  final Set<String> _expandedGroupIds = <String>{};

  CoreJson? get headline => _headline;
  bool get metered => _metered;
  String? get error => _error;

  CoreJson? get snapshot => _hub.view(ShellSection.cache).snapshot;
  List<CoreJson> get groups => asCoreJsonList(snapshot?['groups']);
  CoreJson? get summary => asCoreJson(snapshot?['cache_summary']);
  bool get filling => snapshot?['fill_in_progress'] == true;
  List<CoreJson> get downloads => asCoreJsonList(snapshot?['downloads']);

  /// Stable fold key: intent id, or `other` when [group] has a null id.
  static String groupKey(CoreJson group) {
    final id = group['id'];
    return id == null ? 'other' : id.toString();
  }

  bool isGroupExpanded(String groupId) => _expandedGroupIds.contains(groupId);

  void setGroupExpanded(String groupId, bool open) {
    if (open) {
      if (!_expandedGroupIds.add(groupId)) {
        return;
      }
    } else if (!_expandedGroupIds.remove(groupId)) {
      return;
    }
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
