import 'device_core_client.dart';
import 'device_core_peers_cache.dart';

/// In-memory host for widget tests without embedded Python (ticket 06).
class FakeDeviceCoreClient implements DeviceCoreClient, DevicePeersCacheApi {
  FakeDeviceCoreClient({
    this.deviceIdValue = 'fake-device-id',
    this.peers = const <CoreJson>[],
    this.candidates = const <CoreJson>[],
    this.cacheGroups = const <CoreJson>[],
    this.headlineKind = 'empty',
    this.originFetch = true,
  });

  final String deviceIdValue;
  List<CoreJson> peers;
  List<CoreJson> candidates;
  List<CoreJson> cacheGroups;
  String headlineKind;
  bool originFetch;

  bool _started = false;
  CoreJson? _pairSession;

  @override
  Future<void> start({String? deviceName, String? dataDir}) async {
    _started = true;
  }

  @override
  Future<void> stop() async {
    _started = false;
  }

  @override
  Future<String> deviceId() async {
    if (!_started) {
      throw StateError('device core not started');
    }
    return deviceIdValue;
  }

  @override
  Future<bool> ping() async => _started;

  @override
  Future<CoreJson> peersSnapshot() async => {
        'peers': peers,
        'candidates': candidates,
      };

  @override
  Future<CoreJson> refreshDiscovery() async => peersSnapshot();

  @override
  Future<CoreJson> unpair(String deviceId) async {
    peers = peers.where((p) => p['id'] != deviceId).toList();
    return peersSnapshot();
  }

  @override
  Future<CoreJson> startPairingSession() async {
    _pairSession = {
      'active': true,
      'state': 'waiting',
      'pin': '12345678',
      'offer': {'v': 2, 'url': 'https://example.test', 'pin': '12345678'},
    };
    return _pairSession!;
  }

  @override
  Future<CoreJson> pairingSessionStatus({bool includePin = false}) async {
    if (_pairSession == null) {
      return {'active': false};
    }
    final copy = Map<String, dynamic>.from(_pairSession!);
    if (!includePin) {
      copy.remove('pin');
    }
    return copy;
  }

  @override
  Future<CoreJson> joinPairingSession({
    required String pin,
    String? peerUrl,
    String? sessionId,
  }) async {
    _pairSession = {
      'active': true,
      'state': 'pending_confirm',
      'sas': 'ABCD-1234',
    };
    return _pairSession!;
  }

  @override
  Future<CoreJson> confirmPairingSession() async => {
        'ok': true,
        'complete': true,
        'waiting': false,
        'peer': {'id': 'peer-1', 'name': 'Peer'},
        'session': _pairSession ?? {},
      };

  @override
  Future<CoreJson> refreshPairingSessionTrust() async =>
      confirmPairingSession();

  @override
  Future<CoreJson> cancelPairingSession() async {
    _pairSession = {'active': false, 'state': 'cancelled'};
    return _pairSession!;
  }

  @override
  Future<void> syncCatalog() async {}

  @override
  Future<CoreJson> cacheSnapshot() async => {
        'groups': cacheGroups,
        'cache_summary': {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
        'fill_in_progress': false,
        'downloads': <CoreJson>[],
        'downloading_mix_id': null,
      };

  @override
  Future<CoreJson> cacheSupplyHeadline() async => {
        'kind': headlineKind,
        'message': 'Test headline ($headlineKind)',
      };

  @override
  Future<bool> originFetchEnabled() async => originFetch;
}