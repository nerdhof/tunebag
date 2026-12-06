import 'package:flutter/services.dart';

import 'device_core_client.dart';
import 'device_core_peers_cache.dart';

const _channel = MethodChannel('dev.tunebag/device_core');

class DeviceCoreChannelClient implements DeviceCoreClient {
  const DeviceCoreChannelClient();

  Future<CoreJson> _invoke(String method, [Map<String, Object?>? args]) async {
    final raw = await _channel.invokeMethod<Object?>(
      'invoke',
      <String, Object?>{
        'method': method,
        if (args != null) 'args': args,
      },
    );
    if (raw == null) {
      return <String, dynamic>{};
    }
    return Map<String, dynamic>.from(raw as Map);
  }

  @override
  Future<void> start({String? deviceName}) async {
    await _channel.invokeMethod<void>('start', <String, Object?>{
      if (deviceName != null) 'deviceName': deviceName,
    });
  }

  @override
  Future<void> stop() async {
    await _channel.invokeMethod<void>('stop');
  }

  @override
  Future<String> deviceId() async {
    final id = await _channel.invokeMethod<String>('deviceId');
    if (id == null || id.isEmpty) {
      throw StateError('device core not started');
    }
    return id;
  }

  @override
  Future<bool> ping() async {
    final alive = await _channel.invokeMethod<bool>('ping');
    return alive ?? false;
  }

  @override
  Future<CoreJson> peersSnapshot() => _invoke('peersSnapshot');

  @override
  Future<CoreJson> refreshDiscovery() => _invoke('refreshDiscovery');

  @override
  Future<CoreJson> unpair(String deviceId) =>
      _invoke('unpair', {'deviceId': deviceId});

  @override
  Future<CoreJson> startPairingSession() => _invoke('pairSessionStart');

  @override
  Future<CoreJson> pairingSessionStatus({bool includePin = false}) =>
      _invoke('pairSessionStatus', {'includePin': includePin});

  @override
  Future<CoreJson> joinPairingSession({
    required String pin,
    String? peerUrl,
    String? sessionId,
  }) =>
      _invoke('pairSessionJoin', {
        'pin': pin,
        if (peerUrl != null) 'peerUrl': peerUrl,
        if (sessionId != null) 'sessionId': sessionId,
      });

  @override
  Future<CoreJson> confirmPairingSession() => _invoke('pairSessionConfirm');

  @override
  Future<CoreJson> refreshPairingSessionTrust() =>
      _invoke('pairSessionRefresh');

  @override
  Future<CoreJson> cancelPairingSession() => _invoke('pairSessionCancel');

  @override
  Future<void> syncCatalog() async {
    await _invoke('syncCatalog');
  }

  @override
  Future<CoreJson> cacheSnapshot() => _invoke('cacheSnapshot');

  @override
  Future<CoreJson> cacheSupplyHeadline() => _invoke('cacheSupplyHeadline');

  @override
  Future<bool> originFetchEnabled() async {
    final caps = await _invoke('capabilities');
    return caps['origin_fetch'] == true;
  }
}