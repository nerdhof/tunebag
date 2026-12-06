import 'package:flutter/services.dart';

import 'device_core_client.dart';
import 'playback_core_client.dart';

const _channel = MethodChannel('dev.tunebag/device_core');

class DeviceCoreChannelClient implements DeviceCoreClient {
  const DeviceCoreChannelClient();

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

  Future<Map<String, dynamic>> _invoke(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    final raw = await _channel.invokeMethod<Object?>('invoke', <String, Object?>{
      'method': method,
      if (arguments != null) 'arguments': arguments,
    });
    if (raw == null) {
      return {};
    }
    return Map<String, dynamic>.from(raw as Map);
  }

  @override
  Future<List<IntentSummary>> intents() async {
    final raw = await _channel.invokeMethod<Object?>('invoke', {
      'method': 'intents',
    });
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
  Future<void> stop() async {
    await _invoke('stop');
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
}