import 'dart:async';

import 'device_core_catalog_intents.dart';
import 'device_core_peers_cache.dart';
import 'playback_core_client.dart';

export 'device_core_peers_cache.dart' show CoreJson;

/// Stable Shell ↔ Device core surface (MethodChannel today, FFI later).
abstract class DeviceCoreClient
    implements
        PlaybackCoreClient,
        DevicePeersCacheApi,
        DeviceCatalogIntentsApi {
  Future<void> start({String? deviceName, String? dataDir});

  /// Tear down the in-process Device core host (not playback transport).
  Future<void> stop();

  Future<String> deviceId();

  Future<bool> ping();

  /// Whether this SKU may fetch audio from origin (restricted SKU → false).
  Future<bool> originFetchEnabled();

  /// Coalesced section ids pushed by the Device core host (ids only; pull
  /// snapshots after each). Subscribe **after** [start]; the host ends the
  /// subscription on [stop], so re-subscribe after a restart.
  Stream<String> sectionNotices();
}

class DeviceCoreStartResult {
  const DeviceCoreStartResult({
    required this.deviceId,
    required this.dataDir,
  });

  final String deviceId;
  final String dataDir;
}