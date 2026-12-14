import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../device_core/device_core_client.dart';
import '../view_hub/shell_view_hub.dart';
import 'tunebag_online_port.dart';

/// Keeps Android peer-online FGS up on unmetered Wi‑Fi after Shell open.
///
/// Sync/fill only change notification text. Exit (notif) or lose unmetered
/// Wi‑Fi tears the FGS down. Resume after Exit allows restart (ticket 13).
class TunebagOnlineCoordinator with WidgetsBindingObserver {
  TunebagOnlineCoordinator({
    required ShellViewHub hub,
    required DeviceCoreClient core,
    required TunebagOnlinePort port,
    this.pollInterval = const Duration(seconds: 2),
  })  : _hub = hub,
        _core = core,
        _port = port;

  final ShellViewHub _hub;
  final DeviceCoreClient _core;
  final TunebagOnlinePort _port;

  final Duration pollInterval;

  StreamSubscription<HubViewEvent>? _hubSub;
  Timer? _poll;
  bool _disposed = false;
  bool _attached = false;
  bool _userExited = false;
  bool _unmeteredWifi = false;
  bool _syncActive = false;
  bool _hubFill = false;
  bool _coreFill = false;
  bool _fgsUp = false;
  bool _wasWantOnline = false;
  String _reason = 'online';
  Future<void> _chain = Future<void>.value();

  bool get _fillActive => _hubFill || _coreFill;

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
    _hubSub ??= _hub.subscribe(ShellSection.cache).listen((_) {
      unawaited(_onCacheView());
    });
    _poll ??= Timer.periodic(pollInterval, (_) {
      unawaited(_pullFillFromCore());
      unawaited(_refreshUnmeteredWifi());
    });
    unawaited(_refreshUnmeteredWifi());
    unawaited(_onCacheView());
    unawaited(_pullFillFromCore());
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
      await _pullFillFromCore();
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

  Future<void> _onCacheView() async {
    if (_disposed) {
      return;
    }
    final snapshot = _hub.view(ShellSection.cache).snapshot;
    _hubFill = snapshot?['fill_in_progress'] == true;
    _updateReason();
    await _reconcile();
  }

  Future<void> _pullFillFromCore() async {
    if (_disposed) {
      return;
    }
    try {
      final snapshot = await _core.cacheSnapshot();
      if (_disposed) {
        return;
      }
      _coreFill = snapshot['fill_in_progress'] == true;
      _updateReason();
      await _reconcile();
    } catch (_) {}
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

  Future<void> _reconcile() {
    _chain =
        _chain.then((_) => _reconcileOnce()).catchError((Object e, StackTrace st) {
      assert(() {
        // ignore: avoid_print
        print('TunebagOnlineCoordinator: $e\n$st');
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
    if (want && !_fgsUp) {
      await _port.start(reason: _reason);
      _fgsUp = true;
      return;
    }
    if (want && _fgsUp) {
      await _port.setState(reason: _reason);
      return;
    }
    if (!want && _fgsUp) {
      await _port.stop();
      _fgsUp = false;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _port.setEventHandler(null);
    _poll?.cancel();
    _poll = null;
    await _hubSub?.cancel();
    _hubSub = null;
    _attached = false;
    _syncActive = false;
    _hubFill = false;
    _coreFill = false;
    _wasWantOnline = false;
    await _reconcile();
  }
}

/// Optional lookup for Peers (null off Android or when unused).
class TunebagOnlineScope extends InheritedWidget {
  const TunebagOnlineScope({
    super.key,
    required this.coordinator,
    required super.child,
  });

  final TunebagOnlineCoordinator? coordinator;

  static TunebagOnlineCoordinator? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<TunebagOnlineScope>()
        ?.coordinator;
  }

  @override
  bool updateShouldNotify(TunebagOnlineScope oldWidget) =>
      coordinator != oldWidget.coordinator;
}
