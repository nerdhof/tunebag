import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Notification payload for the peer-online connectedDevice FGS (ticket 13).
///
/// Keys: `reason` (`online`/`sync`/`fill`), `title`, `text`, optional
/// `progress` / `max` (omit = no bar; `max` 0 or `progress` < 0 = indeterminate).
typedef OnlineNotifDetail = Map<String, Object?>;

/// Android MethodChannel for the peer-online connectedDevice FGS (ticket 13).
abstract class TunebagOnlinePort {
  Future<void> start({required OnlineNotifDetail detail});
  Future<void> stop();
  Future<void> setState({required OnlineNotifDetail detail});
  Future<bool> isUnmeteredWifi();

  /// OS active-network metered flag (`ConnectivityManager.isActiveNetworkMetered`).
  Future<bool> isMeteredNetwork();

  /// Native → Dart: notification Exit, unmetered Wi‑Fi, OS metered changes.
  void setEventHandler(Future<void> Function(MethodCall call)? handler);
}

class MethodChannelTunebagOnlinePort implements TunebagOnlinePort {
  MethodChannelTunebagOnlinePort({
    MethodChannel channel = const MethodChannel('dev.tunebag/online_fgs'),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<void> start({required OnlineNotifDetail detail}) async {
    await _channel.invokeMethod<void>('start', detail);
  }

  @override
  Future<void> stop() async {
    await _channel.invokeMethod<void>('stop');
  }

  @override
  Future<void> setState({required OnlineNotifDetail detail}) async {
    await _channel.invokeMethod<void>('setState', detail);
  }

  @override
  Future<bool> isUnmeteredWifi() async {
    final value = await _channel.invokeMethod<bool>('isUnmeteredWifi');
    return value ?? false;
  }

  @override
  Future<bool> isMeteredNetwork() async {
    final value = await _channel.invokeMethod<bool>('isMeteredNetwork');
    return value ?? false;
  }

  @override
  void setEventHandler(Future<void> Function(MethodCall call)? handler) {
    _channel.setMethodCallHandler(handler);
  }
}

class FakeTunebagOnlinePort implements TunebagOnlinePort {
  final List<OnlineNotifDetail> startDetails = <OnlineNotifDetail>[];
  final List<OnlineNotifDetail> stateDetails = <OnlineNotifDetail>[];
  int stops = 0;
  bool unmeteredWifi = true;
  bool meteredNetwork = false;
  Future<void> Function(MethodCall call)? _handler;

  /// Reasons from [startDetails] (legacy assertions).
  List<String> get starts => [
        for (final d in startDetails) d['reason'] as String? ?? 'online',
      ];

  /// Reasons from [stateDetails] (legacy assertions).
  List<String> get states => [
        for (final d in stateDetails) d['reason'] as String? ?? 'online',
      ];

  @override
  Future<void> start({required OnlineNotifDetail detail}) async {
    startDetails.add(Map<String, Object?>.from(detail));
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> setState({required OnlineNotifDetail detail}) async {
    stateDetails.add(Map<String, Object?>.from(detail));
  }

  @override
  Future<bool> isUnmeteredWifi() async => unmeteredWifi;

  @override
  Future<bool> isMeteredNetwork() async => meteredNetwork;

  @override
  void setEventHandler(Future<void> Function(MethodCall call)? handler) {
    _handler = handler;
  }

  Future<void> emitUserExited() async {
    await _handler?.call(const MethodCall('onUserExited'));
  }

  Future<void> emitUnmeteredWifi(bool value) async {
    unmeteredWifi = value;
    await _handler?.call(MethodCall('onUnmeteredWifi', value));
  }

  Future<void> emitMetered(bool value) async {
    meteredNetwork = value;
    await _handler?.call(MethodCall('onMetered', value));
  }
}

TunebagOnlinePort? platformTunebagOnlinePort() {
  if (kIsWeb) {
    return null;
  }
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return MethodChannelTunebagOnlinePort();
    default:
      return null;
  }
}
