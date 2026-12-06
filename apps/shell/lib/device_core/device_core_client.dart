import 'device_core_catalog_intents.dart';
import 'device_core_peers_cache.dart';
import 'playback_core_client.dart';

/// Stable Shell ↔ Device core surface (MethodChannel today, FFI later).
abstract class DeviceCoreClient
    implements
        PlaybackCoreClient,
        DevicePeersCacheApi,
        DeviceCatalogIntentsApi {
  Future<void> start({String? deviceName, String? dataDir});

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