import '../device_core/device_core_catalog_intents.dart';

class IntentsController {
  IntentsController({required DeviceCatalogIntentsApi core}) : _core = core;

  final DeviceCatalogIntentsApi _core;

  List<Map<String, dynamic>> intents = [];
  final Set<String> expanded = {};

  Future<void> refresh() async {
    final snap = await _core.intentsSnapshot();
    intents = _asMaps(snap['intents']);
  }

  Future<void> create(String name, {required String deviceId}) async {
    await _core.intentCreate({
      'name': name,
      'deviceHours': [
        {'deviceId': deviceId, 'budgetSeconds': 3600},
      ],
    });
    await refresh();
  }

  Future<void> updateName(String intentId, String name) async {
    await _core.intentUpdate(intentId, {'name': name});
    await refresh();
  }

  Future<void> delete(String intentId) async {
    await _core.intentDelete(intentId);
    expanded.remove(intentId);
    await refresh();
  }

  Future<void> setHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
  }) async {
    await _core.intentSetHours(
      intentId: intentId,
      deviceId: deviceId,
      budgetSeconds: budgetSeconds,
    );
    await refresh();
  }

  Future<void> regenerateSequence(String intentId) async {
    await _core.intentRefreshSequence(intentId);
    await refresh();
  }

  Future<Map<String, dynamic>> sequence(String intentId) async {
    try {
      return Map<String, dynamic>.from(
        await _core.intentSequence(intentId) as Map,
      );
    } catch (_) {
      // Fresh Explore intent often has no sequence until fill/regenerate.
      return {'intent_id': intentId, 'entries': <Object>[]};
    }
  }

  Future<void> dropFromSequence({
    required String intentId,
    required String mixId,
  }) async {
    await _core.intentSequenceDrop(intentId: intentId, mixId: mixId);
  }

  Future<void> fillNow(String intentId) async {
    await _core.requestFill(overrideIntentId: intentId);
  }

  Future<void> fillAll() async {
    await _core.requestFill(overrideAllIntents: true);
  }

  List<Map<String, dynamic>> _asMaps(Object? raw) {
    if (raw is! List) return [];
    return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }
}