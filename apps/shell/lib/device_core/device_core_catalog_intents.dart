import 'device_core_peers_cache.dart';

/// Catalog, intents, and activity verbs (ticket 09).
abstract class DeviceCatalogIntentsApi {
  Future<CoreJson> mixesSnapshot();

  Future<CoreJson> artistsSnapshot();

  Future<CoreJson> artistsAdd(List<String> urls);

  /// Platform artist name search (`query`, optional `platforms` / `limit`).
  Future<CoreJson> artistsSearch({
    required String query,
    List<String>? platforms,
    int? limit,
  });

  /// Read-only upload preview for Discover expand (`url`, optional `limit`).
  Future<CoreJson> artistsListUploads({
    required String url,
    int? limit,
  });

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

  /// Temporary artist Intent (`adhoc`): replaces any existing adhoc.
  /// Reply: `{ ok, intentId, hasLocal }`.
  Future<CoreJson> artistAdhocIntent(String artistId);

  Future<CoreJson> intentUpdate(String intentId, CoreJson body);

  Future<CoreJson> intentDelete(String intentId);

  Future<CoreJson> intentSetHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
    /// ISO-8601 expiry; omit to keep the existing expiry; pass null to clear.
    String? expiresAt,
    bool clearExpiresAt = false,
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

  /// Newest-first catalog Event page for the Activity tab.
  ///
  /// [beforeRowid] is exclusive (older page cursor). Default exclude is
  /// `playhead` on the Device side when [excludeTypes] is null.
  Future<CoreJson> eventsPage({
    int limit = 64,
    int? beforeRowid,
    List<String>? excludeTypes,
  });

  Future<void> setMetered(bool metered);

  Future<bool> isMetered();

  Future<CoreJson> requestFill({
    String? overrideIntentId,
    bool overrideAllIntents = false,
  });
}