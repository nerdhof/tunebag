import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../device_core/core_json.dart';
import '../device_core/device_core_client.dart';
import '../playlog/playlog_controller.dart' show formatCacheBytes;
import '../view_hub/shell_view_hub.dart';
import 'peer_online_port.dart';

/// **Peer-online** (CONTEXT glossary), Shell half: the one owner of the
/// peer-online FGS keep/drop gate and the OS Metered push. [PeerOnlinePort]
/// adapts the OS (network state, notification Exit, the FGS); it decides
/// nothing. Device core owns which Peers are live.
///
/// Gate: keep the FGS while attached, not user-exited and on unmetered Wi‑Fi.
/// Sync / fill only change notification text. Resume after Exit allows restart
/// (shell-dogfood ticket 13).
///
/// Live Peers are what Device core last met, read through the hub `peers`
/// section. Fill progress is [ShellViewHub.fillStatuses]. Nothing here pulls the
/// full [DeviceCoreClient.cacheSnapshot] (groups + size walk).
class PeerOnline with WidgetsBindingObserver {
  PeerOnline({
    required ShellViewHub hub,
    required DeviceCoreClient core,
    required PeerOnlinePort port,
    this.pollInterval = const Duration(seconds: 30),
  })  : _hub = hub,
        _core = core,
        _port = port;

  final ShellViewHub _hub;
  final DeviceCoreClient _core;
  final PeerOnlinePort _port;

  final Duration pollInterval;

  StreamSubscription<CoreJson>? _fillSub;
  StreamSubscription<HubViewEvent>? _peersSub;
  Timer? _poll;
  bool _disposed = false;
  bool _attached = false;
  bool _userExited = false;
  bool _unmeteredWifi = false;
  /// Last OS metered value pushed to Device-core (`null` = not yet synced).
  bool? _lastOsMetered;
  bool _syncActive = false;
  bool _fillActive = false;
  bool _fgsUp = false;
  bool _wasWantOnline = false;
  String _reason = 'online';
  int _peerOnline = 0;
  int _peerTotal = 0;
  List<String> _onlineNames = const <String>[];
  String? _fillTitle;
  String? _fillText;
  int? _fillProgress;
  int? _fillMax;
  OnlineNotifDetail? _lastPushed;
  Future<void> _chain = Future<void>.value();

  bool get _wantOnline =>
      !_disposed && _attached && !_userExited && _unmeteredWifi;

  void attach() {
    if (_attached) {
      return;
    }
    _attached = true;
    _userExited = false;
    WidgetsBinding.instance.addObserver(this);
    _port.setEventHandler(_onNativeEvent);
    _fillSub ??= _hub.fillStatuses.listen((status) {
      unawaited(_onFillStatus(status));
    });
    _peersSub ??= _hub.subscribe(ShellSection.peers).listen((_) {
      unawaited(_onPeersView());
    });
    _poll ??= Timer.periodic(pollInterval, (_) {
      _refreshFromCore();
      unawaited(_refreshUnmeteredWifi());
      unawaited(_refreshOsMetered());
    });
    unawaited(_refreshUnmeteredWifi());
    unawaited(_refreshOsMetered());
    unawaited(_onPeersView());
    _refreshFromCore();
  }

  /// Live Peers and fill status, both cheap: no Peer HTTP, no Cache walk.
  void _refreshFromCore() {
    unawaited(_hub.requestRefresh(ShellSection.peers, ApplyStrength.soft));
    unawaited(_hub.refreshFillStatus());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _userExited) {
      // Next open after Exit: allow peer-online again.
      _userExited = false;
      unawaited(_refreshUnmeteredWifi());
      unawaited(_reconcile());
    }
  }

  Future<T> runWhileSyncing<T>(Future<T> Function() body) async {
    _hub.allowHeavySoftRefresh();
    await _setSync(true);
    try {
      return await body();
    } finally {
      await _hub.refreshFillStatus();
      await _setSync(false);
    }
  }

  Future<void> _onNativeEvent(MethodCall call) async {
    if (call.method == 'onUserExited') {
      _userExited = true;
      await _reconcile();
      return;
    }
    if (call.method == 'onUnmeteredWifi') {
      _unmeteredWifi = call.arguments == true;
      await _reconcile();
      return;
    }
    if (call.method == 'onMetered') {
      await _applyOsMetered(call.arguments == true);
    }
  }

  Future<void> _refreshUnmeteredWifi() async {
    if (_disposed) {
      return;
    }
    try {
      _unmeteredWifi = await _port.isUnmeteredWifi();
      await _reconcile();
    } catch (_) {}
  }

  Future<void> _refreshOsMetered() async {
    if (_disposed) {
      return;
    }
    try {
      final metered = await _port.isMeteredNetwork();
      await _applyOsMetered(metered);
    } catch (_) {}
  }

  /// Re-assert OS metered into Device-core when it changes (user flips stick until next edge).
  /// Serialized on [_chain] so poll and `onMetered` cannot interleave stale values.
  Future<void> _applyOsMetered(bool metered) {
    _chain = _chain.then((_) => _applyOsMeteredOnce(metered)).catchError((
      Object e,
      StackTrace st,
    ) {
      assert(() {
        // ignore: avoid_print
        print('PeerOnline metered: $e\n$st');
        return true;
      }());
    });
    return _chain;
  }

  Future<void> _applyOsMeteredOnce(bool metered) async {
    if (_disposed) {
      return;
    }
    if (_lastOsMetered == metered) {
      return;
    }
    // Commit [_lastOsMetered] only after core accepts — a failed invoke must retry on the next poll.
    try {
      await _core.setMetered(metered);
      _lastOsMetered = metered;
    } catch (_) {}
  }

  Future<void> _onFillStatus(CoreJson status) async {
    if (_disposed) {
      return;
    }
    _fillActive = status['fill_in_progress'] == true;
    _applyFillDetail(status);
    _updateReason();
    await _reconcile();
  }

  Future<void> _onPeersView() async {
    if (_disposed) {
      return;
    }
    _applyPeers(_hub.view(ShellSection.peers).snapshot);
    _updateReason();
    await _reconcile();
  }

  void _applyPeers(CoreJson? snapshot) {
    if (snapshot == null) {
      return;
    }
    final peers = asCoreJsonList(snapshot['peers']);
    _peerTotal = peers.length;
    final names = <String>[];
    for (final p in peers) {
      if (p['status'] != 'online') {
        continue;
      }
      final raw = (p['name'] as String?)?.trim();
      names.add(raw != null && raw.isNotEmpty ? raw : 'Peer');
    }
    _onlineNames = names;
    _peerOnline = names.length;
  }

  void _applyFillDetail(CoreJson status) {
    final downloads = asCoreJsonList(status['downloads']);
    if (downloads.isEmpty) {
      _fillTitle = null;
      _fillText = null;
      _fillProgress = null;
      _fillMax = null;
      return;
    }
    final d = downloads.first;
    final done = (d['downloaded_bytes'] as num?)?.toInt();
    final total = (d['total_bytes'] as num?)?.toInt();
    final title = (d['title'] as String?)?.trim();
    _fillTitle = title == null || title.isEmpty ? null : title;
    if (done != null && total != null && total > 0) {
      final pct = ((100 * done) / total).clamp(0, 100).round();
      _fillText = '$pct%';
      _fillProgress = pct;
      _fillMax = 100;
    } else if (done != null) {
      _fillText = formatCacheBytes(done);
      _fillProgress = -1;
      _fillMax = 0;
    } else {
      _fillText = null;
      _fillProgress = -1;
      _fillMax = 0;
    }
  }

  Future<void> _setSync(bool active) {
    _syncActive = active;
    _updateReason();
    return _reconcile();
  }

  void _updateReason() {
    if (_syncActive) {
      _reason = 'sync';
    } else if (_fillActive) {
      _reason = 'fill';
    } else {
      _reason = 'online';
    }
  }

  OnlineNotifDetail _buildDetail() {
    switch (_reason) {
      case 'sync':
        final names =
            _onlineNames.isEmpty ? 'Peer' : _onlineNames.join(', ');
        return <String, Object?>{
          'reason': 'sync',
          'title': 'Tunebag',
          'text': 'Syncing catalog with $names',
        };
      case 'fill':
        final detail = <String, Object?>{
          'reason': 'fill',
          'title': _fillTitle ?? 'Filling cache',
          'text': _fillText ?? 'Downloading',
        };
        if (_fillMax != null) {
          detail['progress'] = _fillProgress ?? -1;
          detail['max'] = _fillMax;
        } else {
          detail['progress'] = -1;
          detail['max'] = 0;
        }
        return detail;
      default:
        final text = _peerTotal == 0
            ? 'No peers paired'
            : '$_peerOnline/$_peerTotal peers online';
        return <String, Object?>{
          'reason': 'online',
          'title': 'Tunebag',
          'text': text,
        };
    }
  }

  static bool _sameDetail(OnlineNotifDetail? a, OnlineNotifDetail b) {
    if (a == null || a.length != b.length) {
      return false;
    }
    for (final entry in b.entries) {
      if (a[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  Future<void> _reconcile() {
    _chain =
        _chain.then((_) => _reconcileOnce()).catchError((Object e, StackTrace st) {
      assert(() {
        // ignore: avoid_print
        print('PeerOnline: $e\n$st');
        return true;
      }());
    });
    return _chain;
  }

  Future<void> _reconcileOnce() async {
    final want = _wantOnline;
    final becameOnline = want && !_wasWantOnline;
    _wasWantOnline = want;
    if (becameOnline) {
      // Peer supply / locators may already be actionable; FGS only keeps the
      // listener alive — kick fill when download opportunity opens.
      unawaited(_core.requestFill());
    }
    final detail = _buildDetail();
    if (want && !_fgsUp) {
      await _port.start(detail: detail);
      _lastPushed = detail;
      _fgsUp = true;
      return;
    }
    if (want && _fgsUp) {
      if (_sameDetail(_lastPushed, detail)) {
        return;
      }
      await _port.setState(detail: detail);
      _lastPushed = detail;
      return;
    }
    if (!want && _fgsUp) {
      await _port.stop();
      _fgsUp = false;
      _lastPushed = null;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _port.setEventHandler(null);
    _poll?.cancel();
    _poll = null;
    await _fillSub?.cancel();
    _fillSub = null;
    await _peersSub?.cancel();
    _peersSub = null;
    _attached = false;
    _syncActive = false;
    _fillActive = false;
    _wasWantOnline = false;
    await _reconcile();
  }
}

/// Optional lookup for Peers (null off Android or when unused).
class PeerOnlineScope extends InheritedWidget {
  const PeerOnlineScope({
    super.key,
    required this.peerOnline,
    required super.child,
  });

  final PeerOnline? peerOnline;

  static PeerOnline? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<PeerOnlineScope>()
        ?.peerOnline;
  }

  @override
  bool updateShouldNotify(PeerOnlineScope oldWidget) =>
      peerOnline != oldWidget.peerOnline;
}
