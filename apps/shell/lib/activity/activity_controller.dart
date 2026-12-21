import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../view_hub/shell_view_hub.dart';

/// Default page size for the Activity catalog Event feed.
const int kEventsPageSize = 64;

/// Activity tab: catalog Events (`eventsPage`) interleaved with operational
/// notes (`activitySnapshot`), newest-first. Soft-merge on `activity` notices.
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

  /// Merged display rows (`kind`: `event` | `note`).
  final List<Map<String, dynamic>> _entries = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> _events = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> _notes = <Map<String, dynamic>>[];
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
      final results = await Future.wait<CoreJson>([
        _core.eventsPage(limit: pageSize),
        _core.activitySnapshot(),
      ]);
      if (_disposed) {
        return;
      }
      _applyFirstPage(results[0]);
      _replaceNotes(results[1]['entries']);
      _rebuildMerged();
    } catch (error) {
      if (_disposed) {
        return;
      }
      _error = error;
      _entries.clear();
      _events.clear();
      _notes.clear();
      _hasMore = false;
      _nextBeforeRowid = null;
    } finally {
      if (!_disposed) {
        _loadingInitial = false;
        _notify();
      }
    }
  }

  /// Prefetch when the Device marks Activity (Events and/or notes).
  Future<void> mergeNewest() async {
    if (_disposed || _merging || _loadingInitial) {
      return;
    }
    _merging = true;
    try {
      final results = await Future.wait<CoreJson>([
        _core.eventsPage(limit: pageSize),
        _core.activitySnapshot(),
      ]);
      if (_disposed) {
        return;
      }
      final page = results[0];
      _replaceNotes(results[1]['entries']);
      final incoming = _tagEvents(_parseMaps(page['entries']));
      if (_events.isEmpty) {
        _applyFirstPage(page);
      } else if (incoming.isNotEmpty) {
        final existingIds = <int>{
          for (final e in _events)
            if (e['rowid'] is int) e['rowid'] as int,
        };
        final fresh = <Map<String, dynamic>>[
          for (final e in incoming)
            if (e['rowid'] is int && !existingIds.contains(e['rowid'] as int)) e,
        ];
        if (fresh.isNotEmpty) {
          _events.insertAll(0, fresh);
        }
      }
      _rebuildMerged();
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
      final incoming = _tagEvents(_parseMaps(page['entries']));
      final existing = <int>{
        for (final e in _events)
          if (e['rowid'] is int) e['rowid'] as int,
      };
      for (final e in incoming) {
        final rowid = e['rowid'];
        if (rowid is int && !existing.contains(rowid)) {
          _events.add(e);
          existing.add(rowid);
        }
      }
      _hasMore = page['has_more'] == true;
      final next = page['next_before_rowid'];
      _nextBeforeRowid = next is int ? next : (next is num ? next.toInt() : null);
      _error = null;
      _rebuildMerged();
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
    _events
      ..clear()
      ..addAll(_tagEvents(_parseMaps(page['entries'])));
    _hasMore = page['has_more'] == true;
    final next = page['next_before_rowid'];
    _nextBeforeRowid = next is int ? next : (next is num ? next.toInt() : null);
    _error = null;
  }

  void _replaceNotes(Object? raw) {
    _notes
      ..clear()
      ..addAll(_tagNotes(_parseMaps(raw)));
  }

  void _rebuildMerged() {
    final merged = <Map<String, dynamic>>[..._events, ..._notes];
    merged.sort((a, b) {
      final at = _sortKey(a);
      final bt = _sortKey(b);
      return bt.compareTo(at);
    });
    _entries
      ..clear()
      ..addAll(merged);
  }

  static String _sortKey(Map<String, dynamic> entry) {
    if (entry['kind'] == 'note') {
      return entry['ts'] as String? ?? '';
    }
    return entry['created_at'] as String? ?? '';
  }

  static List<Map<String, dynamic>> _parseMaps(Object? raw) {
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return [
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }

  static List<Map<String, dynamic>> _tagEvents(List<Map<String, dynamic>> raw) {
    return [
      for (final e in raw) {...e, 'kind': 'event'},
    ];
  }

  static List<Map<String, dynamic>> _tagNotes(List<Map<String, dynamic>> raw) {
    return [
      for (final e in raw) {...e, 'kind': 'note'},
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
