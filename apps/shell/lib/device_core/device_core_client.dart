import 'device_core_peers_cache.dart';

/// Stable Shell ↔ Device core surface (MethodChannel today, FFI later).
abstract class DeviceCoreClient implements DevicePeersCacheApi {
  Future<void> start({String? deviceName});

  Future<void> stop();

  Future<String> deviceId();

  Future<bool> ping();
}

class DeviceCoreStartResult {
  const DeviceCoreStartResult({
    required this.deviceId,
    required this.dataDir,
  });

  final String deviceId;
  final String dataDir;
}