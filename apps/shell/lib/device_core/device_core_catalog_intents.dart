import 'device_core_peers_cache.dart';

/// Catalog, intents, and activity verbs (ticket 09).
abstract class DeviceCatalogIntentsApi {
  Future<CoreJson> mixesSnapshot();

  Future<CoreJson> artistsSnapshot();

  Future<CoreJson> artistsAdd(List<String> urls);

  Future<CoreJson> artistsRefresh({List<String>? artistIds});

  Future<CoreJson> artistDelete(String artistId);

  Future<CoreJson> mixMatchingIntents(String mixId);

  Future<CoreJson> mixRate(String mixId, int stars);

  Future<CoreJson> mixReject(String mixId);

  Future<CoreJson> mixUnreject(String mixId);

  Future<CoreJson> mixTag(String mixId, String tag);

  Future<CoreJson> mixUntag(String mixId, String tag);

  Future<CoreJson> tagsSuggest({String query = ''});

  Future<CoreJson> intentsSnapshot();

  Future<CoreJson> intentCreate(CoreJson body);

  Future<CoreJson> intentUpdate(String intentId, CoreJson body);

  Future<CoreJson> intentDelete(String intentId);

  Future<CoreJson> intentSetHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
  });

  Future<CoreJson> intentRefreshSequence(String intentId);

  Future<CoreJson> intentSequence(String intentId);

  Future<CoreJson> intentSequenceDrop({
    required String intentId,
    required String mixId,
  });

  Future<CoreJson> intentSequenceQueue({
    required String intentId,
    required String mixId,
    required String position,
  });

  Future<CoreJson> activitySnapshot();

  Future<void> setMetered(bool metered);

  Future<bool> isMetered();

  Future<CoreJson> requestFill({
    String? overrideIntentId,
    bool overrideAllIntents = false,
  });
}