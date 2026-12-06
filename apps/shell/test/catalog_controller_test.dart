import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/catalog/catalog_controller.dart';
import 'package:tunebag_shell/device_core/device_core_client.dart';
import 'package:tunebag_shell/device_core/device_core_peers_cache.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/shared/reject_visibility.dart';

void main() {
  test('visibleMixes hides hard-rejected by default', () async {
    final core = FakeCatalogCore();
    final controller = CatalogController(core: core);
    final now = DateTime(2024, 1, 1, 12, 10, 0);
    controller.mixes = [
      {
        'id': 'a',
        'title': 'Soft',
        'tags': [],
        'rejected': true,
        'rejected_at': now.subtract(const Duration(minutes: 2)).toIso8601String(),
      },
      {
        'id': 'b',
        'title': 'Hard',
        'tags': [],
        'rejected': true,
        'rejected_at': now.subtract(const Duration(minutes: 10)).toIso8601String(),
      },
      {'id': 'c', 'title': 'Ok', 'tags': [], 'rejected': false},
    ];

    final visible = controller.visibleMixes
        .where((m) => RejectVisibility.visibleInCatalogDefault(m, now))
        .map((m) => m['id'])
        .toList();

    expect(visible, contains('a'));
    expect(visible, contains('c'));
    expect(visible, isNot(contains('b')));
  });

  test('refresh loads mixes from core', () async {
    final core = FakeCatalogCore();
    final controller = CatalogController(core: core);
    await controller.refresh();
    expect(controller.mixes.length, 1);
    expect(controller.mixes.first['title'], 'Demo');
  });
}

class FakeCatalogCore implements DeviceCoreClient {
  @override
  Future<void> start({String? deviceName, String? dataDir}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<String> deviceId() async => 'device-1';

  @override
  Future<bool> ping() async => true;

  @override
  Future<CoreJson> peersSnapshot() async => {'peers': [], 'candidates': []};

  @override
  Future<CoreJson> refreshDiscovery() async => peersSnapshot();

  @override
  Future<CoreJson> unpair(String deviceId) async => peersSnapshot();

  @override
  Future<CoreJson> startPairingSession() async => {'active': true};

  @override
  Future<CoreJson> pairingSessionStatus({bool includePin = false}) async =>
      {'active': false};

  @override
  Future<CoreJson> joinPairingSession({
    required String pin,
    String? peerUrl,
    String? sessionId,
  }) async =>
      {'state': 'pending_confirm'};

  @override
  Future<CoreJson> confirmPairingSession() async => {'complete': true};

  @override
  Future<CoreJson> refreshPairingSessionTrust() async =>
      confirmPairingSession();

  @override
  Future<CoreJson> cancelPairingSession() async => {'active': false};

  @override
  Future<void> syncCatalog() async {}

  @override
  Future<CoreJson> cacheSnapshot() async => {'groups': []};

  @override
  Future<CoreJson> cacheSupplyHeadline() async => {'kind': 'empty'};
  @override
  Future<CoreJson> mixesSnapshot() async => {
        'mixes': [
          {'id': '1', 'title': 'Demo', 'tags': [], 'rejected': false},
        ],
      };

  @override
  Future<CoreJson> artistsSnapshot() async => {'artists': []};

  @override
  Future<bool> originFetchEnabled() async => true;

  @override
  Future<CoreJson> artistsAdd(List<String> urls) async => {'ok': true};

  @override
  Future<CoreJson> artistsRefresh({List<String>? artistIds}) async =>
      {'ok': true};

  @override
  Future<CoreJson> artistDelete(String artistId) async => {'ok': true};

  @override
  Future<CoreJson> mixMatchingIntents(String mixId) async => {'intents': []};

  @override
  Future<CoreJson> mixRate(String mixId, int stars) async => {'ok': true};

  @override
  Future<CoreJson> mixReject(String mixId) async => {'ok': true};

  @override
  Future<CoreJson> mixUnreject(String mixId) async => {'ok': true};

  @override
  Future<CoreJson> mixTag(String mixId, String tag) async => {'ok': true};

  @override
  Future<CoreJson> mixUntag(String mixId, String tag) async => {'ok': true};

  @override
  Future<CoreJson> tagsSuggest({String query = ''}) async => {'tags': []};

  @override
  Future<CoreJson> intentsSnapshot() async => {'intents': []};

  @override
  Future<CoreJson> intentCreate(CoreJson body) async => {'ok': true};

  @override
  Future<CoreJson> intentUpdate(String intentId, CoreJson body) async =>
      {'ok': true};

  @override
  Future<CoreJson> intentDelete(String intentId) async => {'ok': true};

  @override
  Future<CoreJson> intentSetHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
  }) async =>
      {'ok': true};

  @override
  Future<CoreJson> intentRefreshSequence(String intentId) async =>
      {'ok': true};

  @override
  Future<CoreJson> intentSequence(String intentId) async =>
      {'entries': []};

  @override
  Future<CoreJson> intentSequenceDrop({
    required String intentId,
    required String mixId,
  }) async =>
      {'ok': true};

  @override
  Future<CoreJson> intentSequenceQueue({
    required String intentId,
    required String mixId,
    required String position,
  }) async =>
      {'ok': true};

  @override
  Future<CoreJson> activitySnapshot() async => {'entries': []};

  @override
  Future<void> setMetered(bool metered) async {}

  @override
  Future<bool> isMetered() async => false;

  @override
  Future<CoreJson> requestFill({
    String? overrideIntentId,
    bool overrideAllIntents = false,
  }) async =>
      {'ok': true};

  @override
  Future<String> beginTransport({required String intentId, String? mixId}) async =>
      'mix';

  @override
  Future<List<String>> commitPendingSkips() async => [];

  @override
  Future<String?> coverPath(String mixId) async => null;

  @override
  Future<List<IntentSummary>> intents() async => [];

  @override
  Future<void> pause({double? positionSeconds}) async {}

  @override
  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async =>
      const PlayablePathResult.notReady('test');

  @override
  Future<Map<String, dynamic>> playerState({String? intentId}) async => {};

  @override
  Future<Map<String, dynamic>> playlog(String intentId) async => {};

  @override
  Future<double> reportPlayhead(double positionSeconds) async => positionSeconds;

  @override
  Future<void> reportReleaseEnd() async {}

  @override
  Future<double> seek(double positionSeconds) async => positionSeconds;

  @override
  Future<String> skip({String? intentId}) async => 'mix';

  @override
  Future<void> stop() async {}

  @override
  Future<String> markPlayed({String? mixId}) async => mixId ?? 'mix';
}