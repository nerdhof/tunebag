/// Peers + Cache observations from Device core (MethodChannel / FFI).

export 'core_json.dart';

import 'core_json.dart';

abstract class DevicePeersCacheApi {
  Future<CoreJson> peersSnapshot();

  Future<CoreJson> refreshDiscovery();

  Future<CoreJson> unpair(String deviceId);

  Future<CoreJson> startPairingSession();

  Future<CoreJson> pairingSessionStatus({bool includePin = false});

  Future<CoreJson> joinPairingSession({
    required String pin,
    String? peerUrl,
    String? sessionId,
  });

  Future<CoreJson> confirmPairingSession();

  Future<CoreJson> refreshPairingSessionTrust();

  Future<CoreJson> cancelPairingSession();

  Future<void> syncCatalog();

  Future<CoreJson> cacheSnapshot();

  Future<CoreJson> cacheSupplyHeadline();

  Future<bool> isMetered();

  Future<void> setMetered(bool metered);
}
