/// Peers + Cache observations from Device core (MethodChannel / FFI).

export 'core_json.dart';

import 'core_json.dart';

abstract class DevicePeersCacheApi {
  Future<CoreJson> peersSnapshot();

  Future<CoreJson> refreshDiscovery();

  Future<CoreJson> unpair(String deviceId);

  /// Self-rename display name; keeps device id and crypto. Returns `localDevice`.
  Future<CoreJson> renameDevice(String name);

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

  Future<CoreJson> syncCatalog();

  /// Dogfood: refresh a paired Peer's Locator when pairing stored a stale port.
  Future<CoreJson> rememberPeerLocator({
    required String deviceId,
    required String url,
  });

  Future<CoreJson> cacheSnapshot();

  Future<CoreJson> cacheSupplyHeadline();

  /// Light Cache fill status: `fill_in_progress` and `downloads` (`mix_id`,
  /// `title`, `downloaded_bytes`, `total_bytes`). No groups, no size walk.
  Future<CoreJson> fillStatus();

  Future<bool> isMetered();

  Future<void> setMetered(bool metered);

  /// Absolute path of the audio root (`musicDirSettings`).
  Future<String> musicDir();

  /// Relocate indexed Files to [path] and persist the music root in the bag.
  Future<CoreJson> setMusicDir(String path);

  /// Effective cookie settings (`originCookiesSettings`).
  Future<CoreJson> originCookiesSettings();

  /// Session cookie override: pass one of [cookiefile] / [cookiesFromBrowser],
  /// or neither to clear the override (env remains fallback).
  Future<CoreJson> setOriginCookies({
    String? cookiefile,
    String? cookiesFromBrowser,
  });
}
