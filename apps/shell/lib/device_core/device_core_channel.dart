import 'package:flutter/services.dart';

import 'device_core_client.dart';
import 'device_core_peers_cache.dart';
import 'playback_core_client.dart';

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
  Future<void> start({String? deviceName, String? dataDir}) async {
    await _channel.invokeMethod<void>('start', <String, Object?>{
      if (deviceName != null) 'deviceName': deviceName,
      if (dataDir != null) 'dataDir': dataDir,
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
  Future<List<IntentSummary>> intents() async {
    final raw = await _channel.invokeMethod<Object?>(
      'invoke',
      <String, Object?>{'method': 'intents'},
    );
    if (raw is! List) {
      return [];
    }
    return raw
        .map(
          (e) => IntentSummary(
            id: (e as Map)['id'] as String,
            name: e['name'] as String? ?? '',
          ),
        )
        .toList();
  }

  @override
  Future<Map<String, dynamic>> playlog(String intentId) =>
      _invoke('playlog', {'intentId': intentId});

  @override
  Future<Map<String, dynamic>> playerState({String? intentId}) =>
      _invoke('playerState', {
        if (intentId != null) 'intentId': intentId,
      });

  @override
  Future<String> beginTransport({
    required String intentId,
    String? mixId,
  }) async {
    final result = await _invoke('beginTransport', {
      'intentId': intentId,
      if (mixId != null) 'mixId': mixId,
    });
    return result['mixId'] as String;
  }

  @override
  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async {
    final result = await _invoke('playablePath', {
      'intentId': intentId,
      'mixId': mixId,
      if (timelineSeconds != null) 'timelineSeconds': timelineSeconds,
    });
    return PlayablePathResult.fromJson(result);
  }

  @override
  Future<double> reportPlayhead(double positionSeconds) async {
    final result = await _invoke('reportPlayhead', {
      'positionSeconds': positionSeconds,
    });
    return (result['positionSeconds'] as num).toDouble();
  }

  @override
  Future<void> reportReleaseEnd() async {
    await _invoke('reportReleaseEnd');
  }

  @override
  Future<String> skip({String? intentId}) async {
    final result = await _invoke('skip', {
      if (intentId != null) 'intentId': intentId,
    });
    return result['mixId'] as String;
  }

  @override
  Future<void> pause({double? positionSeconds}) async {
    await _invoke('pause', {
      if (positionSeconds != null) 'positionSeconds': positionSeconds,
    });
  }

  @override
  Future<double> seek(double positionSeconds) async {
    final result = await _invoke('seek', {
      'positionSeconds': positionSeconds,
    });
    return (result['positionSeconds'] as num).toDouble();
  }

  @override
  Future<List<String>> commitPendingSkips() async {
    final result = await _invoke('commitPendingSkips');
    final ids = result['mixIds'] as List<dynamic>? ?? [];
    return ids.map((e) => e.toString()).toList();
  }

  @override
  Future<String?> coverPath(String mixId) async {
    final result = await _invoke('coverPath', {'mixId': mixId});
    return result['path'] as String?;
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