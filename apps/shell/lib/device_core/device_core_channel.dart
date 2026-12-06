import 'package:flutter/services.dart';

import 'device_core_client.dart';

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
}