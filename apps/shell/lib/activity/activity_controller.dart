import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../view_hub/shell_view_hub.dart';

/// Default page size for the Activity catalog Event feed.
const int kEventsPageSize = 64;

/// Catalog Event feed for the Activity tab: newest-first pages via
/// [DeviceCoreClient.eventsPage], with soft merge when the hub gets an
/// `activity` section notice.
class ActivityController extends ChangeNotifier {
  ActivityController({
    required DeviceCoreClient core,
    required ShellViewHub hub,
    this.pageSize = kEventsPageSize,
  }) : _core = core {
    _sub = hub.subscribe(ShellSection.activity).listen((_) {
      unawaited(mergeNewest());
    });
    unawaited(_loadInitial());
  }

  final DeviceCoreClient _core;
  final int pageSize;
  late final StreamSubscription<HubViewEvent> _sub;

  final List<Map<String, dynamic>> _entries = <Map<String, dynamic>>[];
  bool _hasMore = false;
  int? _nextBeforeRowid;
  bool _loadingInitial = true;
  bool _loadingMore = false;
  bool _merging = false;
  bool _disposed = false;
  Object? _error;

  List<Map<String, dynamic>> get entries =>
      List<Map<String, dynamic>>.unmodifiable(_entries);

  bool get hasMore => _hasMore;

  bool get loadingInitial => _loadingInitial;

  bool get loadingMore => _loadingMore;

  Object? get error => _error;

  Future<void> _loadInitial() async {
    _loadingInitial = true;
    _error = null;
    _notify();
    try {
      final page = await _core.eventsPage(limit: pageSize);
      if (_disposed) {
        return;
      }
      _applyFirstPage(page);
    } catch (error) {
      if (_disposed) {
        return;
      }
      _error = error;
      _entries.clear();
      _hasMore = false;
      _nextBeforeRowid = null;
    } finally {
      if (!_disposed) {
        _loadingInitial = false;
        _notify();
      }
    }
  }

  /// Prefetch / soft-reset when the Device marks Activity (non-playhead Events).
  Future<void> mergeNewest() async {
    if (_disposed || _merging || _loadingInitial) {
      return;
    }
    _merging = true;
    try {
      final page = await _core.eventsPage(limit: pageSize);
      if (_disposed) {
        return;
      }
      final incoming = _parseEntries(page['entries']);
      if (incoming.isEmpty) {
        return;
      }
      final existingIds = <int>{
        for (final e in _entries)
          if (e['rowid'] is int) e['rowid'] as int,
      };
      final fresh = <Map<String, dynamic>>[
        for (final e in incoming)
          if (e['rowid'] is int && !existingIds.contains(e['rowid'] as int)) e,
      ];
      if (fresh.isEmpty && _entries.isNotEmpty) {
        // Still refresh first-page summaries / order if the list was empty of
        // overlap but we have no new rowids — keep scrolled history.
        return;
      }
      if (_entries.isEmpty) {
        _applyFirstPage(page);
      } else if (fresh.isNotEmpty) {
        _entries.insertAll(0, fresh);
      }
      _notify();
    } catch (error) {
      if (_disposed) {
        return;
      }
      _error = error;
      _notify();
    } finally {
      _merging = false;
    }
  }

  Future<void> loadMore() async {
    if (_disposed ||
        !_hasMore ||
        _loadingMore ||
        _loadingInitial ||
        _nextBeforeRowid == null) {
      return;
    }
    _loadingMore = true;
    _notify();
    try {
      final page = await _core.eventsPage(
        limit: pageSize,
        beforeRowid: _nextBeforeRowid,
      );
      if (_disposed) {
        return;
      }
      final incoming = _parseEntries(page['entries']);
      final existing = <int>{
        for (final e in _entries)
          if (e['rowid'] is int) e['rowid'] as int,
      };
      for (final e in incoming) {
        final rowid = e['rowid'];
        if (rowid is int && !existing.contains(rowid)) {
          _entries.add(e);
          existing.add(rowid);
        }
      }
      _hasMore = page['has_more'] == true;
      final next = page['next_before_rowid'];
      _nextBeforeRowid = next is int ? next : (next is num ? next.toInt() : null);
      _error = null;
    } catch (error) {
      if (_disposed) {
        return;
      }
      _error = error;
    } finally {
      if (!_disposed) {
        _loadingMore = false;
        _notify();
      }
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _applyFirstPage(CoreJson page) {
    _entries
      ..clear()
      ..addAll(_parseEntries(page['entries']));
    _hasMore = page['has_more'] == true;
    final next = page['next_before_rowid'];
    _nextBeforeRowid = next is int ? next : (next is num ? next.toInt() : null);
    _error = null;
  }

  List<Map<String, dynamic>> _parseEntries(Object? raw) {
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    unawaited(_sub.cancel());
    super.dispose();
  }
}
