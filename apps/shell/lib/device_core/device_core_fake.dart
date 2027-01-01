import 'dart:async';

import 'device_core_client.dart';
import 'device_core_peers_cache.dart';
import 'playback_core_client.dart';

/// In-memory host for widget tests without embedded Python (ticket 06).
class FakeDeviceCoreClient implements DeviceCoreClient {
  FakeDeviceCoreClient({
    this.deviceIdValue = 'fake-device-id',
    this.localDeviceName = 'FakeBag',
    this.localDeviceSeq = 0,
    this.peers = const <CoreJson>[],
    this.candidates = const <CoreJson>[],
    this.cacheGroups = const <CoreJson>[],
    this.headlineKind = 'empty',
    this.originFetch = true,
  });

  final String deviceIdValue;
  String localDeviceName;
  int localDeviceSeq;
  List<CoreJson> peers;
  List<CoreJson> candidates;
  List<CoreJson> cacheGroups;
  String headlineKind;
  bool originFetch;

  /// Metered switch state (`setMetered` / `isMetered`).
  bool metered = false;

  /// Chronological `setMetered` values (OS auto + user flips in tests).
  final List<bool> meteredSets = <bool>[];

  /// When > 0, the next `setMetered` calls throw and decrement (coordinator retry tests).
  int setMeteredFailRemaining = 0;

  /// Fake music root (`musicDir` / `setMusicDir`).
  String musicDirPath = '/tmp/fake-music';

  /// Fake cookie override (`setOriginCookies`).
  String? cookiesFile;
  String? cookiesFromBrowser;

  /// Drives `cacheSnapshot` `fill_in_progress` (Android fill FGS tests).
  bool fillInProgress = false;

  /// Drives `cacheSnapshot` `downloads` (online FGS fill detail).
  List<CoreJson> cacheDownloads = <CoreJson>[];

  /// Rows returned by [artistsSnapshot].
  List<CoreJson> artists = <CoreJson>[];

  /// Paths returned by [artistCoverPath], keyed by artist id.
  final Map<String, String> artistCoverPaths = <String, String>{};

  /// Sequence entries returned by [intentSequence], keyed by Intent id.
  final Map<String, List<CoreJson>> intentSequences =
      <String, List<CoreJson>>{};

  /// Number of [artistsSnapshot] / [intentSequence] reads (chrome-read counts).
  int artistsPulls = 0;
  int sequencePulls = 0;

  /// Calls recorded for verb assertions.
  int syncCatalogCalls = 0;
  int refreshDiscoveryCalls = 0;
  int peersSnapshotCalls = 0;
  /// When set, [peersSnapshot] awaits this long (single-flight poll tests).
  Duration? peersSnapshotDelay;
  /// When set, [refreshDiscovery] awaits this (Peers open / discovering tests).
  Duration? refreshDiscoveryDelay;
  /// Optional override for [refreshDiscovery] (gate / fail tests).
  Future<CoreJson> Function()? refreshDiscoveryHook;
  final List<bool> fillAllRequests = <bool>[];
  final List<bool> includePinPulls = <bool>[];

  /// Intents returned by [intents] (playlog / player scope resolution).
  List<IntentSummary> intentSummaries = <IntentSummary>[];

  /// Per-section snapshot overrides keyed by section id (`mixes`, `playlog`,
  /// `intents`, `peers`, `cache`, `activity`, `pairing_session`, `player`).
  /// Tests set these to drive ShellViewHub pulls (return values, delays,
  /// failures). Unset sections keep the built-in defaults below.
  final Map<String, Future<CoreJson> Function()> snapshotHooks =
      <String, Future<CoreJson> Function()>{};

  /// Section ids in the order snapshots were pulled via the hooked methods.
  final List<String> snapshotPulls = <String>[];

  /// Intent ids passed to `playlog` / `playerState` (null = not scoped).
  final List<String?> playlogIntentIds = <String?>[];
  final List<String?> playerIntentIds = <String?>[];

  /// Intent ids passed to `focusIntent`.
  final List<String> focusIntentIds = <String>[];

  /// When set, `focusIntent` throws it.
  Object? focusIntentError;

  /// Mutation invocations in order, e.g. `rate:<mix>:3`, `reject:<mix>`,
  /// `unreject:<mix>`, `tag:<mix>:<tag>`, `untag:<mix>:<tag>`,
  /// `drop:<intent>:<mix>`, `queue:<intent>:<mix>:<position>`.
  final List<String> mutationCalls = <String>[];

  /// Per-mix tag lists mutated by [mixTag] / [mixUntag]; [tagsSuggest] unions them.
  final Map<String, List<String>> mixTags = <String, List<String>>{};

  /// Number of [tagsSuggest] calls (available-tags cache hit assertions).
  int tagsSuggestCalls = 0;

  /// Optional per-verb hook (`rate` / `reject` / `unreject` / `tag` / `untag` /
  /// `drop` / `queue`)
  /// run before the invoke returns: tests gate it (pending visibility) or
  /// throw from it (invoke failure).
  final Map<String, Future<void> Function()> mutationHooks =
      <String, Future<void> Function()>{};

  /// Result of [playablePath]; defaults to not ready.
  PlayablePathResult playableResult =
      const PlayablePathResult.notReady('fake');

  /// Artist ids passed to [artistAdhocIntent].
  final List<String> artistAdhocIntentCalls = <String>[];

  /// Reply for [artistAdhocIntent] (default: ok + synthetic id + hasLocal).
  CoreJson? artistAdhocIntentResult;

  /// When set, [artistAdhocIntent] throws it.
  Object? artistAdhocIntentError;

  /// `playIntent` calls (Play intent / row ▶ wiring assertions).
  final List<({String? intentId, String? mixId})> playIntentCalls =
      <({String? intentId, String? mixId})>[];

  /// Reply for `playIntent` (default: playing the given mix).
  Map<String, dynamic>? playIntentResult;

  /// When set, `playIntent` throws it.
  Object? playIntentError;

  /// `previousRestore` mix ids (Previous on a past row wiring assertions).
  final List<String> previousRestoreCalls = <String>[];

  /// Reply for `previousRestore` (default: playing the given mix).
  Map<String, dynamic>? previousRestoreResult;
  int resumeListeningCalls = 0;
  Map<String, dynamic>? resumeListeningResult;

  /// When set, `previousRestore` throws it.
  Object? previousRestoreError;

  /// `beginTransport` mix ids and [pause] calls (transport verb assertions).
  final List<String?> beginTransportMixIds = <String?>[];
  int pauseCalls = 0;
  int skipCalls = 0;

  Future<CoreJson> _mutate(String verb, String call) async {
    mutationCalls.add(call);
    final hook = mutationHooks[verb];
    if (hook != null) {
      await hook();
    }
    return <String, dynamic>{'ok': true};
  }

  final StreamController<String> _notices =
      StreamController<String>.broadcast();

  /// Active [sectionNotices] listeners (tests assert subscribe / cancel).
  int get noticeListenerCount => _noticeListeners;
  int _noticeListeners = 0;

  /// Push a section id as the Device host would (ids only, no payload).
  void emitSectionNotice(String section) => _notices.add(section);

  /// Push a malformed host event (stream error) for hub error handling.
  void emitNoticeError(Object error) => _notices.addError(error);

  Future<CoreJson> _snapshot(String section, CoreJson Function() fallback) {
    snapshotPulls.add(section);
    final hook = snapshotHooks[section];
    if (hook != null) {
      return hook();
    }
    return Future<CoreJson>.value(fallback());
  }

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
  Stream<String> sectionNotices() {
    late final StreamController<String> out;
    StreamSubscription<String>? upstream;
    out = StreamController<String>(
      onListen: () {
        _noticeListeners++;
        upstream = _notices.stream.listen(
          out.add,
          onError: out.addError,
        );
      },
      onCancel: () async {
        _noticeListeners--;
        await upstream?.cancel();
      },
    );
    return out.stream;
  }

  @override
  Future<CoreJson> peersSnapshot() async {
    peersSnapshotCalls++;
    final delay = peersSnapshotDelay;
    if (delay != null) {
      await Future<void>.delayed(delay);
    }
    return _snapshot(
      'peers',
      () => {
        'peers': peers,
        'candidates': candidates,
        'localDevice': {
          'id': deviceIdValue,
          'name': localDeviceName,
          'seq': localDeviceSeq,
        },
      },
    );
  }

  @override
  Future<CoreJson> refreshDiscovery() async {
    refreshDiscoveryCalls++;
    final hook = refreshDiscoveryHook;
    if (hook != null) {
      return hook();
    }
    final delay = refreshDiscoveryDelay;
    if (delay != null) {
      await Future<void>.delayed(delay);
    }
    return peersSnapshot();
  }

  @override
  Future<CoreJson> unpair(String deviceId) async {
    peers = peers.where((p) => p['id'] != deviceId).toList();
    return peersSnapshot();
  }

  @override
  Future<CoreJson> renameDevice(String name) async {
    final safe = name.trim();
    final unchanged = safe == localDeviceName;
    if (!unchanged) {
      localDeviceName = safe;
    }
    return {
      'ok': true,
      'unchanged': unchanged,
      'name': localDeviceName,
      'localDevice': {
        'id': deviceIdValue,
        'name': localDeviceName,
      },
    };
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
  Future<CoreJson> pairingSessionStatus({bool includePin = false}) {
    includePinPulls.add(includePin);
    return _snapshot('pairing_session', () {
        if (_pairSession == null) {
          return {'active': false};
        }
        final copy = Map<String, dynamic>.from(_pairSession!);
        if (!includePin) {
          copy.remove('pin');
        }
        return copy;
      });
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
  Future<CoreJson> syncCatalog() async {
    syncCatalogCalls++;
    return {'ok': true, 'peers': <CoreJson>[]};
  }

  @override
  Future<CoreJson> rememberPeerLocator({
    required String deviceId,
    required String url,
  }) async =>
      {'ok': true};

  @override
  Future<CoreJson> cacheSnapshot() => _snapshot(
        'cache',
        () => {
          'groups': cacheGroups,
          'cache_summary': {'count': 0, 'duration_seconds': 0, 'size_bytes': 0},
          'fill_in_progress': fillInProgress,
          'downloads': List<CoreJson>.from(cacheDownloads),
          'downloading_mix_id':
              cacheDownloads.isEmpty ? null : cacheDownloads.first['mix_id'],
        },
      );

  @override
  Future<CoreJson> fillStatus() async => <String, dynamic>{
        'fill_in_progress': fillInProgress,
        'downloads': [
          for (final d in cacheDownloads)
            <String, dynamic>{...d, 'title': _cacheMixTitle(d['mix_id'])},
        ],
      };

  String? _cacheMixTitle(Object? mixId) {
    for (final group in cacheGroups) {
      for (final mix in (group['mixes'] as List? ?? const [])) {
        if (mix is Map && mix['id'] == mixId) {
          return mix['title'] as String?;
        }
      }
    }
    return null;
  }

  @override
  Future<CoreJson> cacheSupplyHeadline() async => {
        'kind': headlineKind,
        'message': 'Test headline ($headlineKind)',
      };

  @override
  Future<bool> originFetchEnabled() async => originFetch;

  @override
  Future<List<IntentSummary>> intents() async =>
      List<IntentSummary>.of(intentSummaries);

  @override
  Future<Map<String, dynamic>> playlog(String intentId) {
    playlogIntentIds.add(intentId);
    return _snapshot('playlog', () => {});
  }

  @override
  Future<void> focusIntent(String intentId) async {
    focusIntentIds.add(intentId);
    final error = focusIntentError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<Map<String, dynamic>> playerState({String? intentId}) {
    playerIntentIds.add(intentId);
    return _snapshot('player', () => {});
  }

  @override
  Future<Map<String, dynamic>> playIntent({
    String? intentId,
    String? mixId,
  }) async {
    playIntentCalls.add((intentId: intentId, mixId: mixId));
    final error = playIntentError;
    if (error != null) {
      throw error;
    }
    return playIntentResult ??
        {
          'mixId': mixId ?? 'mix',
          'playing': true,
          'positionSeconds': 0.0,
        };
  }

  @override
  Future<Map<String, dynamic>> resumeListening() async {
    resumeListeningCalls++;
    return resumeListeningResult ??
        {
          'mixId': 'mix',
          'playing': true,
          'positionSeconds': 0.0,
        };
  }

  @override
  Future<Map<String, dynamic>> previousRestore({required String mixId}) async {
    previousRestoreCalls.add(mixId);
    final error = previousRestoreError;
    if (error != null) {
      throw error;
    }
    return previousRestoreResult ??
        {
          'mixId': mixId,
          'playing': true,
          'positionSeconds': 0.0,
        };
  }

  @override
  Future<Map<String, dynamic>> beginTransport({
    required String intentId,
    String? mixId,
    double? positionSeconds,
    bool holdPlayhead = false,
  }) async {
    beginTransportMixIds.add(mixId);
    return {
      'mixId': mixId ?? 'mix',
      'intentId': intentId,
      'playing': true,
      'positionSeconds': positionSeconds ?? 0.0,
    };
  }

  @override
  Future<PlayablePathResult> playablePath({
    required String intentId,
    required String mixId,
    double? timelineSeconds,
  }) async =>
      playableResult;

  @override
  Future<double> tickPlayhead(double positionSeconds) async => positionSeconds;

  @override
  Future<double> reportPlayhead(double positionSeconds) async =>
      positionSeconds;

  @override
  Future<Map<String, dynamic>> reportReleaseEnd() async => {
        'outcome': 'idle',
        'mixId': null,
        'positionSeconds': 0.0,
      };

  @override
  Future<AdvanceReply> skip({String? intentId}) async {
    skipCalls++;
    return const AdvanceReply(mixId: 'mix', playing: true);
  }

  @override
  Future<void> pause({double? positionSeconds}) async {
    pauseCalls++;
  }

  @override
  Future<double> seek(double positionSeconds) async => positionSeconds;

  @override
  Future<void> stopPlayback() async {}

  @override
  Future<CoreJson> peerPlayhead(String deviceId) async => {
        'mix_id': null,
        'position_seconds': 0.0,
        'playing': false,
        'listening_mode': 'stopped',
      };

  @override
  Future<CoreJson> peerPause(String deviceId) async => {
        'ok': true,
        'playing': false,
        'listening_mode': 'paused',
      };

  @override
  Future<CoreJson> peerPlay(String deviceId) async => {
        'ok': true,
        'playing': true,
        'listening_mode': 'playing',
      };

  @override
  Future<CoreJson> peerMarkPlayed(String deviceId) async => {
        'ok': true,
        'mixId': null,
        'retiredMixId': 'mix',
        'playing': false,
        'listening_mode': 'stopped',
      };

  @override
  Future<CoreJson> peerSkip(String deviceId) async => {
        'ok': true,
        'mixId': null,
        'retiredMixId': 'mix',
        'playing': false,
        'listening_mode': 'stopped',
      };

  @override
  Future<AdvanceReply> markPlayed({String? mixId, String? intentId}) async =>
      AdvanceReply(mixId: mixId ?? 'mix', playing: mixId == null);

  /// Intent ids passed to [rejectAndContinue] (null when omitted).
  final List<String?> rejectAndContinueCalls = <String?>[];

  @override
  Future<AdvanceReply> rejectAndContinue({String? intentId}) async {
    rejectAndContinueCalls.add(intentId);
    return const AdvanceReply(mixId: 'mix-next', playing: true);
  }

  @override
  Future<String?> coverPath(String mixId) async => null;

  @override
  Future<String?> artistCoverPath(String artistId) async =>
      artistCoverPaths[artistId];

  @override
  Future<CoreJson> mixesSnapshot() =>
      _snapshot('mixes', () => {'mixes': []});

  @override
  Future<CoreJson> artistsSnapshot() async {
    artistsPulls++;
    return {'artists': artists};
  }

  @override
  Future<CoreJson> artistsAdd(List<String> urls) async {
    mutationCalls.add('artistsAdd:${urls.join(',')}');
    final hook = mutationHooks['artistsAdd'];
    if (hook != null) {
      await hook();
    }
    return Map<String, dynamic>.from(artistsAddReply);
  }

  /// Reply payload for [artistsAdd] (tests set `busy: true`).
  CoreJson artistsAddReply = <String, dynamic>{
    'ok': true,
    'started': true,
    'busy': false,
  };

  /// Optional hook for [artistsSearch]; when unset returns [artistsSearchHits].
  Future<CoreJson> Function(String query, List<String>? platforms, int? limit)?
      artistsSearchHook;

  /// Default hits for [artistsSearch] when no hook is set.
  List<CoreJson> artistsSearchHits = <CoreJson>[];

  int artistsSearchCalls = 0;

  @override
  Future<CoreJson> artistsSearch({
    required String query,
    List<String>? platforms,
    int? limit,
  }) async {
    artistsSearchCalls += 1;
    final hook = artistsSearchHook;
    if (hook != null) {
      return hook(query, platforms, limit);
    }
    return {
      'ok': true,
      'hits': List<CoreJson>.from(artistsSearchHits),
    };
  }

  /// Optional hook for [artistsListUploads]; when unset returns [artistsListUploadsReply].
  Future<CoreJson> Function(String url, int? limit)? artistsListUploadsHook;

  /// Default reply for [artistsListUploads] when no hook is set.
  CoreJson artistsListUploadsReply = <String, dynamic>{
    'ok': true,
    'platform': 'soundcloud',
    'platformId': '',
    'name': '',
    'url': '',
    'uploads': <CoreJson>[],
  };

  int artistsListUploadsCalls = 0;
  final List<String> artistsListUploadsUrls = <String>[];

  @override
  Future<CoreJson> artistsListUploads({
    required String url,
    int? limit,
  }) async {
    artistsListUploadsCalls += 1;
    artistsListUploadsUrls.add(url);
    final hook = artistsListUploadsHook;
    if (hook != null) {
      return hook(url, limit);
    }
    return Map<String, dynamic>.from(artistsListUploadsReply);
  }

  @override
  Future<CoreJson> artistsRefresh({List<String>? artistIds}) => _mutate(
        'artistsRefresh',
        artistIds == null
            ? 'artistsRefresh'
            : 'artistsRefresh:${artistIds.join(',')}',
      );

  @override
  Future<CoreJson> artistDelete(String artistId) =>
      _mutate('artistDelete', 'artistDelete:$artistId');

  /// When set, returned as `mixMatchingIntents` for [mixId] (else empty).
  Map<String, List<CoreJson>> matchingIntentsByMix = {};

  /// When set, [mixMatchingIntents] throws it.
  Object? matchingIntentsError;

  @override
  Future<CoreJson> mixMatchingIntents(String mixId) async {
    final error = matchingIntentsError;
    if (error != null) {
      throw error;
    }
    return {
      'intents': matchingIntentsByMix[mixId] ?? <CoreJson>[],
    };
  }

  @override
  Future<CoreJson> mixRate(String mixId, int stars) =>
      _mutate('rate', 'rate:$mixId:$stars');

  @override
  Future<CoreJson> mixReject(String mixId) =>
      _mutate('reject', 'reject:$mixId');

  @override
  Future<CoreJson> mixUnreject(String mixId) =>
      _mutate('unreject', 'unreject:$mixId');

  @override
  Future<CoreJson> mixTag(String mixId, String tag) async {
    final cleaned = tag.trim().toLowerCase();
    await _mutate('tag', 'tag:$mixId:$tag');
    if (cleaned.isNotEmpty) {
      final list = mixTags.putIfAbsent(mixId, () => <String>[]);
      if (!list.contains(cleaned)) list.add(cleaned);
    }
    return {
      'ok': true,
      'mix': {'id': mixId, 'tags': List<String>.of(mixTags[mixId] ?? const [])},
    };
  }

  @override
  Future<CoreJson> mixUntag(String mixId, String tag) async {
    final cleaned = tag.trim().toLowerCase();
    await _mutate('untag', 'untag:$mixId:$tag');
    mixTags[mixId]?.remove(cleaned);
    return {
      'ok': true,
      'mix': {'id': mixId, 'tags': List<String>.of(mixTags[mixId] ?? const [])},
    };
  }

  @override
  Future<CoreJson> tagsSuggest({String query = ''}) async {
    tagsSuggestCalls++;
    final counts = <String, int>{};
    for (final tags in mixTags.values) {
      for (final tag in tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    final needle = query.trim().toLowerCase();
    var matches = counts.keys
        .where((name) => needle.isEmpty || name.startsWith(needle))
        .toList();
    matches.sort((a, b) {
      final byCount = (counts[b] ?? 0).compareTo(counts[a] ?? 0);
      if (byCount != 0) return byCount;
      return a.compareTo(b);
    });
    if (needle.isNotEmpty) {
      matches = matches.take(6).toList();
    }
    return {'tags': matches};
  }

  @override
  Future<CoreJson> intentsSnapshot() => _snapshot(
        'intents',
        () => {
          'intents': <CoreJson>[],
          'devices': <CoreJson>[],
        },
      );

  @override
  Future<CoreJson> intentCreate(CoreJson body) async => {'ok': true};

  @override
  Future<CoreJson> artistAdhocIntent(String artistId) async {
    artistAdhocIntentCalls.add(artistId);
    final error = artistAdhocIntentError;
    if (error != null) {
      throw error;
    }
    return artistAdhocIntentResult ??
        {
          'ok': true,
          'intentId': 'adhoc-$artistId',
          'hasLocal': true,
        };
  }

  /// Bodies passed to [intentUpdate] (includes `intentId`).
  final List<CoreJson> intentUpdateCalls = <CoreJson>[];

  @override
  Future<CoreJson> intentUpdate(String intentId, CoreJson body) async {
    intentUpdateCalls.add({'intentId': intentId, ...body});
    return {'ok': true};
  }

  @override
  Future<CoreJson> intentDelete(String intentId) async => {'ok': true};

  @override
  Future<CoreJson> intentSetHours({
    required String intentId,
    required String deviceId,
    required int budgetSeconds,
    String? expiresAt,
    bool clearExpiresAt = false,
  }) async =>
      {'ok': true};

  @override
  Future<CoreJson> intentRefreshSequence(String intentId) async =>
      {'ok': true};

  @override
  Future<CoreJson> intentSequence(String intentId) async {
    sequencePulls++;
    return {'entries': intentSequences[intentId] ?? <CoreJson>[]};
  }

  @override
  Future<CoreJson> intentSequenceDrop({
    required String intentId,
    required String mixId,
  }) =>
      _mutate('drop', 'drop:$intentId:$mixId');

  @override
  Future<CoreJson> intentSequenceQueue({
    required String intentId,
    required String mixId,
    required String position,
  }) =>
      _mutate('queue', 'queue:$intentId:$mixId:$position');

  /// Optional hook for [activitySnapshot]; when unset returns [activityNotes].
  Future<CoreJson> Function()? activitySnapshotHook;

  /// Default operational notes for [activitySnapshot] when no hook is set.
  List<Map<String, dynamic>> activityNotes = <Map<String, dynamic>>[];

  /// Recorded [activitySnapshot] call count.
  int activitySnapshotCalls = 0;

  @override
  Future<CoreJson> activitySnapshot() async {
    activitySnapshotCalls += 1;
    final hook = activitySnapshotHook;
    if (hook != null) {
      return hook();
    }
    return <String, dynamic>{
      'entries': [
        for (final e in activityNotes) Map<String, dynamic>.from(e),
      ],
    };
  }

  /// Optional hook for [eventsPage]; when unset returns empty page.
  Future<CoreJson> Function({
    int limit,
    int? beforeRowid,
    List<String>? excludeTypes,
  })? eventsPageHook;

  /// Recorded [eventsPage] calls (`limit`, `beforeRowid`).
  final List<({int limit, int? beforeRowid})> eventsPageCalls =
      <({int limit, int? beforeRowid})>[];

  @override
  Future<CoreJson> eventsPage({
    int limit = 64,
    int? beforeRowid,
    List<String>? excludeTypes,
  }) async {
    eventsPageCalls.add((limit: limit, beforeRowid: beforeRowid));
    snapshotPulls.add('activity');
    final hook = eventsPageHook;
    if (hook != null) {
      return hook(
        limit: limit,
        beforeRowid: beforeRowid,
        excludeTypes: excludeTypes,
      );
    }
    return <String, dynamic>{
      'entries': <CoreJson>[],
      'has_more': false,
      'next_before_rowid': null,
    };
  }

  @override
  Future<void> setMetered(bool value) async {
    if (setMeteredFailRemaining > 0) {
      setMeteredFailRemaining -= 1;
      throw StateError('setMetered forced failure');
    }
    metered = value;
    meteredSets.add(value);
  }

  @override
  Future<bool> isMetered() async => metered;

  @override
  Future<String> musicDir() async => musicDirPath;

  @override
  Future<CoreJson> setMusicDir(String path) async {
    musicDirPath = path;
    return {'ok': true, 'musicDir': musicDirPath};
  }

  @override
  Future<CoreJson> originCookiesSettings() async => {
        'cookiefile': cookiesFile,
        'cookiesFromBrowser': cookiesFromBrowser,
        'override': cookiesFile != null || cookiesFromBrowser != null,
      };

  @override
  Future<CoreJson> setOriginCookies({
    String? cookiefile,
    String? cookiesFromBrowser,
  }) async {
    if (cookiefile != null && cookiefile.isNotEmpty) {
      cookiesFile = cookiefile;
      this.cookiesFromBrowser = null;
    } else if (cookiesFromBrowser != null && cookiesFromBrowser.isNotEmpty) {
      this.cookiesFromBrowser = cookiesFromBrowser;
      cookiesFile = null;
    } else {
      cookiesFile = null;
      this.cookiesFromBrowser = null;
    }
    return {
      'ok': true,
      'cookiefile': cookiesFile,
      'cookiesFromBrowser': this.cookiesFromBrowser,
    };
  }

  @override
  Future<CoreJson> requestFill({
    String? overrideIntentId,
    bool overrideAllIntents = false,
  }) async {
    fillAllRequests.add(overrideAllIntents);
    return {'ok': true};
  }
}