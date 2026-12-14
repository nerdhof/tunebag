import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android MethodChannel for the peer-online connectedDevice FGS (ticket 13).
abstract class TunebagOnlinePort {
  Future<void> start({required String reason});
  Future<void> stop();
  Future<void> setState({required String reason});
  Future<bool> isUnmeteredWifi();

  /// Native → Dart: notification Exit, unmetered Wi‑Fi changes.
  void setEventHandler(Future<void> Function(MethodCall call)? handler);
}

class MethodChannelTunebagOnlinePort implements TunebagOnlinePort {
  MethodChannelTunebagOnlinePort({
    MethodChannel channel = const MethodChannel('dev.tunebag/online_fgs'),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<void> start({required String reason}) async {
    await _channel.invokeMethod<void>('start', {'reason': reason});
  }

  @override
  Future<void> stop() async {
    await _channel.invokeMethod<void>('stop');
  }

  @override
  Future<void> setState({required String reason}) async {
    await _channel.invokeMethod<void>('setState', {'reason': reason});
  }

  @override
  Future<bool> isUnmeteredWifi() async {
    final value = await _channel.invokeMethod<bool>('isUnmeteredWifi');
    return value ?? false;
  }

  @override
  void setEventHandler(Future<void> Function(MethodCall call)? handler) {
    _channel.setMethodCallHandler(handler);
  }
}

class FakeTunebagOnlinePort implements TunebagOnlinePort {
  final List<String> starts = <String>[];
  final List<String> states = <String>[];
  int stops = 0;
  bool unmeteredWifi = true;
  Future<void> Function(MethodCall call)? _handler;

  @override
  Future<void> start({required String reason}) async {
    starts.add(reason);
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> setState({required String reason}) async {
    states.add(reason);
  }

  @override
  Future<bool> isUnmeteredWifi() async => unmeteredWifi;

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
