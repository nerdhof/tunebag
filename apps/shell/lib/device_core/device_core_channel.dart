import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'device_core_client.dart';
import 'device_core_peers_cache.dart';
import 'playback_core_client.dart';
import 'section_notice.dart';

const _channel = MethodChannel('dev.tunebag/device_core');

/// Host→Dart section-id push (ViewNoticeBus). Native hosts hop the Python
/// callback thread onto the platform thread before sending.
const _noticeChannel = EventChannel('dev.tunebag/device_core/notices');

/// Shared fan-out for [DeviceCoreChannelClient.sectionNotices].
///
/// Flutter EventChannels are single-subscriber on the platform side. Hub
/// attach plus every [CoverThumb] used to call [EventChannel.receiveBroadcastStream]
/// separately; the extra listen/cancel pairs race into
/// `No active stream to cancel` / `Stream already exists`.
final StreamController<String> _sectionNoticeFanout =
    StreamController<String>.broadcast();
StreamSubscription<dynamic>? _nativeSectionNotices;
var _sectionNoticeListeners = 0;

void _retainNativeSectionNotices() {
  _sectionNoticeListeners++;
  if (_sectionNoticeListeners != 1) {
    return;
  }
  _nativeSectionNotices = _noticeChannel.receiveBroadcastStream().listen(
    (event) {
      try {
        _sectionNoticeFanout.add(parseSectionNotice(event));
      } catch (error, stack) {
        _sectionNoticeFanout.addError(error, stack);
      }
    },
    onError: _sectionNoticeFanout.addError,
  );
}

Future<void> _releaseNativeSectionNotices() async {
  _sectionNoticeListeners--;
  if (_sectionNoticeListeners != 0) {
    return;
  }
  final sub = _nativeSectionNotices;
  _nativeSectionNotices = null;
  await sub?.cancel();
}

/// Clears notice fan-out bookkeeping between tests that mock the EventChannel.
@visibleForTesting
Future<void> debugResetDeviceCoreSectionNotices() async {
  _sectionNoticeListeners = 0;
  final sub = _nativeSectionNotices;
  _nativeSectionNotices = null;
  await sub?.cancel();
}
class DeviceCoreChannelClient implements DeviceCoreClient {
  const DeviceCoreChannelClient();

  Future<CoreJson> _invoke(String method, [Map<String, Object?>? args]) async {
    final raw = await _channel.invokeMethod<Object?>(
      'invoke',
      <String, Object?>{
        'method': method,
        if (args != null) 'args': args,
      },
    );
    if (raw == null) {
      return <String, dynamic>{};
    }
    return Map<String, dynamic>.from(raw as Map);
  }

  @override
  Future<void> start({String? deviceName, String? dataDir}) async {
    await _channel.invokeMethod<void>('start', <String, Object?>{
      if (deviceName != null) 'deviceName': deviceName,
      if (dataDir != null) 'dataDir': dataDir,
    });
  }

  @override
  Future<void> stop() async {
    await _channel.invokeMethod<void>('stop');
  }

  @override
  Future<String> deviceId() async {
    final id = await _channel.invokeMethod<String>('deviceId');
    if (id == null || id.isEmpty) {
      throw StateError('device core not started');
    }
    return id;
  }

  @override
  Stream<String> sectionNotices() {
    late final StreamController<String> out;
    StreamSubscription<String>? upstream;
    out = StreamController<String>(
      onListen: () {
        _retainNativeSectionNotices();
        upstream = _sectionNoticeFanout.stream.listen(
          out.add,
          onError: out.addError,
        );
      },
      onCancel: () async {
        await upstream?.cancel();
        await _releaseNativeSectionNotices();
      },
    );
    return out.stream;
  }

  @override
  Future<bool> ping() async {
    final alive = await _channel.invokeMethod<bool>('ping');
    return alive ?? false;
  }

  @override
  Future<List<IntentSummary>> intents() async {
    final raw = await _channel.invokeMethod<Object?>(
      'invoke',
      <String, Object?>{'method': 'intents'},
    );
    if (raw is! List) {
      return [];
    }
    return raw
        .map(
          (e) => IntentSummary(
            id: (e as Map)['id'] as String,
            name: e['name'] as String? ?? '',
          ),
        )
        .toList();
  }

  @override
  Future<Map<String, dynamic>> playlog(String intentId) =>
      _invoke('playlog', {'intentId': intentId});

  @override
  Future<void> focusIntent(String intentId) async {
    await _invoke('focusIntent', {'intentId': intentId});
  }

  @override
  Future<Map<String, dynamic>> playerState({String? intentId}) =>
      _invoke('playerState', {
        if (intentId != null) 'intentId': intentId,
      });

  @override
  Future<Map<String, dynamic>> playIntent({String? intentId, String? mixId}) =>
      _invoke('playIntent', {
        if (intentId != null) 'intentId': intentId,
        if (mixId != null) 'mixId': mixId,
      });

  @override
  Future<Map<String, dynamic>> resumeListening() => _invoke('resumeListening');

  @override
  Future<Map<String, dynamic>> previousRestore({required String mixId}) =>
      _invoke('previousRestore', {'mixId': mixId});

  @override
  Future<Map<String, dynamic>> beginTransport({
    required String intentId,
    String? mixId,
    double? positionSeconds,
    bool holdPlayhead = false,
  }) =>
      _invoke('beginTransport', {
        'intentId': intentId,
        if (mixId != null) 'mixId': mixId,
        if (positionSeconds != null) 'positionSeconds': positionSeconds,
        if (holdPlayhead) 'holdPlayhead': true,
      });

  @override
  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async {
    final result = await _invoke('playablePath', {
      'intentId': intentId,
      'mixId': mixId,
      if (timelineSeconds != null) 'timelineSeconds': timelineSeconds,
    });
    return PlayablePathResult.fromJson(result);
  }

  @override
  Future<double> tickPlayhead(double positionSeconds) async {
    final result = await _invoke('tickPlayhead', {
      'positionSeconds': positionSeconds,
    });
    return (result['positionSeconds'] as num).toDouble();
  }

  @override
  Future<double> reportPlayhead(double positionSeconds) async {
    final result = await _invoke('reportPlayhead', {
      'positionSeconds': positionSeconds,
    });
    return (result['positionSeconds'] as num).toDouble();
  }

  @override
  Future<Map<String, dynamic>> reportReleaseEnd() async {
    final result = await _invoke('reportReleaseEnd');
    return Map<String, dynamic>.from(result as Map);
  }

  @override
  Future<AdvanceReply> skip({String? intentId}) async {
    final result = await _invoke('skip', {
      if (intentId != null) 'intentId': intentId,
    });
    return AdvanceReply.fromJson(Map<String, dynamic>.from(result as Map));
  }

  @override
  Future<void> pause({double? positionSeconds}) async {
    await _invoke('pause', {
      if (positionSeconds != null) 'positionSeconds': positionSeconds,
    });
  }

  @override
  Future<double> seek(double positionSeconds) async {
    final result = await _invoke('seek', {
      'positionSeconds': positionSeconds,
    });
    return (result['positionSeconds'] as num).toDouble();
  }

  @override
  Future<void> stopPlayback() async {
    await _invoke('stop');
  }

  @override
  Future<CoreJson> peerPlayhead(String deviceId) =>
      _invoke('peerPlayhead', {'deviceId': deviceId});

  @override
  Future<CoreJson> peerPause(String deviceId) =>
      _invoke('peerPause', {'deviceId': deviceId});

  @override
  Future<CoreJson> peerPlay(String deviceId) =>
      _invoke('peerPlay', {'deviceId': deviceId});

  @override
  Future<CoreJson> peerMarkPlayed(String deviceId) =>
      _invoke('peerMarkPlayed', {'deviceId': deviceId});

  @override
  Future<CoreJson> peerSkip(String deviceId) =>
      _invoke('peerSkip', {'deviceId': deviceId});

  @override
  Future<AdvanceReply> markPlayed({String? mixId, String? intentId}) async {
    final result = await _invoke('markPlayed', {
      if (mixId != null) 'mixId': mixId,
      if (intentId != null) 'intentId': intentId,
    });
    return AdvanceReply.fromJson(Map<String, dynamic>.from(result as Map));
  }

  @override
  Future<AdvanceReply> rejectAndContinue({String? intentId}) async {
    final result = await _invoke('rejectAndContinue', {
      if (intentId != null) 'intentId': intentId,
    });
    return AdvanceReply.fromJson(Map<String, dynamic>.from(result as Map));
  }

  @override
  Future<String?> coverPath(String mixId) async {
    final result = await _invoke('coverPath', {'mixId': mixId});
    return result['path'] as String?;
  }

  @override
  Future<String?> artistCoverPath(String artistId) async {
    final result = await _invoke('artistCoverPath', {'artistId': artistId});
    return result['path'] as String?;
  }

  @override
  Future<CoreJson> peersSnapshot() => _invoke('peersSnapshot');

  @override
  Future<CoreJson> refreshDiscovery() => _invoke('refreshDiscovery');

  @override
  Future<CoreJson> unpair(String deviceId) =>
      _invoke('unpair', {'deviceId': deviceId});

  @override
  Future<CoreJson> renameDevice(String name) =>
      _invoke('renameDevice', {'name': name});

  @override
  Future<CoreJson> startPairingSession() => _invoke('pairSessionStart');

  @override
  Future<CoreJson> pairingSessionStatus({bool includePin = false}) =>
      _invoke('pairSessionStatus', {'includePin': includePin});

  @override
  Future<CoreJson> joinPairingSession({
    required String pin,
    String? peerUrl,
    String? sessionId,
  }) =>
      _invoke('pairSessionJoin', {
        'pin': pin,
        if (peerUrl != null) 'peerUrl': peerUrl,
        if (sessionId != null) 'sessionId': sessionId,
      });

  @override
  Future<CoreJson> confirmPairingSession() => _invoke('pairSessionConfirm');

  @override
  Future<CoreJson> refreshPairingSessionTrust() =>
      _invoke('pairSessionRefresh');

  @override
  Future<CoreJson> cancelPairingSession() => _invoke('pairSessionCancel');

  @override
  Future<CoreJson> syncCatalog() => _invoke('syncCatalog');

  @override
  Future<CoreJson> rememberPeerLocator({
    required String deviceId,
    required String url,
  }) =>
      _invoke('rememberPeerLocator', {
        'deviceId': deviceId,
        'url': url,
      });

  @override
  Future<CoreJson> cacheSnapshot() => _invoke('cacheSnapshot');

  @override
  Future<CoreJson> cacheSupplyHeadline() => _invoke('cacheSupplyHeadline');

  @override
  Future<CoreJson> fillStatus() => _invoke('fillStatus');

  @override
  Future<bool> originFetchEnabled() async {
    final caps = await _invoke('capabilities');
    return caps['origin_fetch'] == true;
  }

  @override
  Future<CoreJson> mixesSnapshot() => _invoke('mixesSnapshot');

  @override
  Future<CoreJson> artistsSnapshot() => _invoke('artistsSnapshot');

  @override
  Future<CoreJson> artistsAdd(List<String> urls) =>
      _invoke('artistsAdd', {'urls': urls});

  @override
  Future<CoreJson> artistsSearch({
    required String query,
    List<String>? platforms,
    int? limit,
  }) =>
      _invoke('artistsSearch', {
        'query': query,
        if (platforms != null) 'platforms': platforms,
        if (limit != null) 'limit': limit,
      });

  @override
  Future<CoreJson> artistsListUploads({
    required String url,
    int? limit,
  }) =>
      _invoke('artistsListUploads', {
        'url': url,
        if (limit != null) 'limit': limit,
      });

  @override
  Future<CoreJson> artistsRefresh({List<String>? artistIds}) => _invoke(
        'artistsRefresh',
        {if (artistIds != null) 'artistIds': artistIds},
      );

  @override
  Future<CoreJson> artistDelete(String artistId) =>
      _invoke('artistDelete', {'artistId': artistId});

  @override
  Future<CoreJson> mixMatchingIntents(String mixId) =>
      _invoke('mixMatchingIntents', {'mixId': mixId});

  @override
  Future<CoreJson> mixRate(String mixId, int stars) =>
      _invoke('mixRate', {'mixId': mixId, 'stars': stars});

  @override
  Future<CoreJson> mixReject(String mixId) =>
      _invoke('mixReject', {'mixId': mixId});

  @override
  Future<CoreJson> mixUnreject(String mixId) =>
      _invoke('mixUnreject', {'mixId': mixId});

  @override
  Future<CoreJson> mixTag(String mixId, String tag) =>
      _invoke('mixTag', {'mixId': mixId, 'tag': tag});

  @override
  Future<CoreJson> mixUntag(String mixId, String tag) =>
      _invoke('mixUntag', {'mixId': mixId, 'tag': tag});

  @override
  Future<CoreJson> tagsSuggest({String query = ''}) =>
      _invoke('tagsSuggest', {'query': query});

  @override
  Future<CoreJson> intentsSnapshot() => _invoke('intentsSnapshot');

  @override
  Future<CoreJson> intentCreate(CoreJson body) =>
      _invoke('intentCreate', body);

  @override
  Future<CoreJson> artistAdhocIntent(String artistId) =>
      _invoke('artistAdhocIntent', {'artistId': artistId});

  @override
  Future<CoreJson> intentUpdate(String intentId, CoreJson body) => _invoke(
        'intentUpdate',
        {...body, 'intentId': intentId},
      );

  @override
  Future<CoreJson> intentDelete(String intentId) =>
      _invoke('intentDelete', {'intentId': intentId});

  @override
  Future<CoreJson> intentSetHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
    String? expiresAt,
    bool clearExpiresAt = false,
  }) {
    final args = <String, Object?>{
      'intentId': intentId,
      'deviceId': deviceId,
      'budgetSeconds': budgetSeconds,
    };
    if (clearExpiresAt) {
      args['expiresAt'] = null;
    } else if (expiresAt != null) {
      args['expiresAt'] = expiresAt;
    }
    return _invoke('intentSetHours', args);
  }

  @override
  Future<CoreJson> intentRefreshSequence(String intentId) =>
      _invoke('intentRefreshSequence', {'intentId': intentId});

  @override
  Future<CoreJson> intentSequence(String intentId) =>
      _invoke('intentSequence', {'intentId': intentId});

  @override
  Future<CoreJson> intentSequenceDrop({
    required String intentId,
    required String mixId,
  }) =>
      _invoke('intentSequenceDrop', {
        'intentId': intentId,
        'mixId': mixId,
      });

  @override
  Future<CoreJson> intentSequenceQueue({
    required String intentId,
    required String mixId,
    required String position,
  }) =>
      _invoke('intentSequenceQueue', {
        'intentId': intentId,
        'mixId': mixId,
        'position': position,
      });

  @override
  Future<CoreJson> activitySnapshot() => _invoke('activitySnapshot');

  @override
  Future<CoreJson> eventsPage({
    int limit = 64,
    int? beforeRowid,
    List<String>? excludeTypes,
  }) =>
      _invoke('eventsPage', {
        'limit': limit,
        if (beforeRowid != null) 'beforeRowid': beforeRowid,
        if (excludeTypes != null) 'excludeTypes': excludeTypes,
      });

  @override
  Future<void> setMetered(bool metered) async {
    await _invoke('setMetered', {'metered': metered});
  }

  @override
  Future<bool> isMetered() async {
    final result = await _invoke('isMetered');
    return result['metered'] == true;
  }

  @override
  Future<String> musicDir() async {
    final result = await _invoke('musicDirSettings');
    return result['musicDir'] as String? ?? '';
  }

  @override
  Future<CoreJson> setMusicDir(String path) =>
      _invoke('setMusicDir', {'path': path});

  @override
  Future<CoreJson> originCookiesSettings() => _invoke('originCookiesSettings');

  @override
  Future<CoreJson> setOriginCookies({
    String? cookiefile,
    String? cookiesFromBrowser,
  }) =>
      _invoke('setOriginCookies', {
        if (cookiefile != null) 'cookiefile': cookiefile,
        if (cookiesFromBrowser != null) 'cookiesFromBrowser': cookiesFromBrowser,
      });

  @override
  Future<CoreJson> requestFill({
    String? overrideIntentId,
    bool overrideAllIntents = false,
  }) =>
      _invoke('requestFill', {
        if (overrideIntentId != null) 'overrideIntentId': overrideIntentId,
        if (overrideAllIntents) 'overrideAllIntents': true,
      });
}