import 'dart:async';

import 'package:flutter/foundation.dart';

import '../peer_online/peer_online.dart';
import '../device_bag_layout.dart';
import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../device_library_prefs.dart';
import '../device_music_dir.dart';
import '../device_name.dart';
import '../view_hub/shell_core_session.dart';
import '../view_hub/shell_view_hub.dart';

/// Peers + pairing_session chrome painted from [ShellViewHub].
///
/// Verbs (offer / join / confirm / unpair / Sync) stay Device core calls.
/// Successful pairing verbs request **hard** hub intake for the sections they
/// change; Device notices keep both sections fresh in between. There is no
/// manual reload path. Sync is Event-log exchange: Catalog lands via section
/// notices; Peers also hard-refreshes after Sync so `receivedSeq` / `tipSeq`
/// paint even if a peers notice was coalesced behind the host lane.
class PeersController extends ChangeNotifier {
  PeersController({
    required DeviceCoreClient core,
    required ShellViewHub hub,
    this.trustRetryDelay = const Duration(seconds: 1),
    this.statusPollInterval = const Duration(seconds: 15),
    PeerOnline? peerOnline,
    ShellCoreSession? coreSession,
    String? deviceName,
  })  : _core = core,
        _hub = hub,
        _peerOnline = peerOnline,
        _coreSession = coreSession,
        _deviceName = deviceName {
    _subs = [
      _hub.subscribe(ShellSection.peers).listen((_) => notifyListeners()),
      _hub
          .subscribe(ShellSection.pairingSession)
          .listen((_) => notifyListeners()),
    ];
    for (final section in const [
      ShellSection.peers,
      ShellSection.pairingSession,
    ]) {
      if (_hub.view(section).snapshot == null) {
        unawaited(_hub.requestRefresh(section, ApplyStrength.soft));
      }
    }
    unawaited(refreshDiscovery());
    unawaited(_loadLibrarySettings());
    // Soft-refresh peers while the tab is open so meet-based status stays current.
    _statusPoll = Timer.periodic(statusPollInterval, (_) {
      unawaited(_hub.requestRefresh(ShellSection.peers, ApplyStrength.soft));
    });
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;
  final PeerOnline? _peerOnline;
  final ShellCoreSession? _coreSession;
  String? _deviceName;

  /// Pause before the second trust poll when Confirm reports `waiting`.
  final Duration trustRetryDelay;

  /// How often to re-probe peer reachability while this controller is alive.
  final Duration statusPollInterval;

  late final List<StreamSubscription<HubViewEvent>> _subs;
  Timer? _statusPoll;
  bool _disposed = false;

  bool _busy = false;
  bool _discovering = false;
  String? _error;

  bool get busy => _busy;

  /// True while the native NSD browse runs here, or Device core's background
  /// discovery pass is still running (`discovering` in the peers snapshot; the
  /// `peers` notice clears it). Does not raise [busy] — device / pair / Sync
  /// stay usable.
  bool get discovering => _discovering || snapshot?['discovering'] == true;

  String? get error => _error;

  /// False when ``TUNEBAG_DEVICE_NAME`` owns the launch name.
  bool get canRenameLocalDevice => !deviceNameEnvOverrideActive();

  CoreJson? get snapshot => _hub.view(ShellSection.peers).snapshot;
  CoreJson? get session => _hub.view(ShellSection.pairingSession).snapshot;

  List<CoreJson> get peers => asCoreJsonList(snapshot?['peers']);
  List<CoreJson> get candidates => asCoreJsonList(snapshot?['candidates']);

  CoreJson? get localDevice => asCoreJson(snapshot?['localDevice']);

  String get localDeviceName {
    final fromSnap = localDevice?['name'] as String?;
    if (fromSnap != null && fromSnap.isNotEmpty) {
      return fromSnap;
    }
    return _deviceName ?? 'This device';
  }

  /// Local authored event-log watermark from [peersSnapshot] (`localDevice.seq`).
  int? get localDeviceSeq {
    final seq = localDevice?['seq'];
    if (seq is int) return seq;
    if (seq is num) return seq.toInt();
    return null;
  }

  String _musicDir = '';
  String? _cookiesFile;
  String? _cookiesFromBrowser;

  String get musicDir => _musicDir;
  String? get cookiesFile => _cookiesFile;
  String? get cookiesFromBrowser => _cookiesFromBrowser;

  String get cookiesSummary {
    if (_cookiesFile != null && _cookiesFile!.isNotEmpty) {
      return _cookiesFile!;
    }
    if (_cookiesFromBrowser != null && _cookiesFromBrowser!.isNotEmpty) {
      return 'Browser: $_cookiesFromBrowser';
    }
    return 'Not set (env / mesh pool)';
  }

  Future<void> _loadLibrarySettings() async {
    try {
      _musicDir = await _core.musicDir();
      final cookies = await _core.originCookiesSettings();
      _cookiesFile = cookies['cookiefile'] as String?;
      _cookiesFromBrowser = cookies['cookiesFromBrowser'] as String?;
      if (!_disposed) {
        notifyListeners();
      }
    } catch (_) {
      // Surface stays usable; settings rows show empty until retry.
    }
  }

  Future<void> setMusicDir(String path) => _run(() async {
        if (!await probeMusicDirWritable(path)) {
          throw StateError(
            'Music folder is not writable on this device '
            '(mobile cannot use arbitrary document-picker paths)',
          );
        }
        final result = await _core.setMusicDir(path);
        _musicDir = (result['musicDir'] as String?) ?? path;
        await persistMusicDirPreference(_musicDir);
      });

  /// Relocate Cache audio back to ``<bagDir>/music`` and clear the Shell pref.
  Future<void> clearMusicDirToDefault() => _run(() async {
        final name = _deviceName ?? localDeviceName;
        final path = await resolveDefaultMusicDir(name);
        if (!await probeMusicDirWritable(path)) {
          throw StateError('Default music folder is not writable: $path');
        }
        final result = await _core.setMusicDir(path);
        _musicDir = (result['musicDir'] as String?) ?? path;
        await persistMusicDirPreference(null);
      });

  Future<void> setCookiesFile(String path) => _run(() async {
        final result = await _core.setOriginCookies(cookiefile: path);
        _cookiesFile = result['cookiefile'] as String? ?? path;
        _cookiesFromBrowser = null;
        await persistCookiesPreference(cookiefile: _cookiesFile);
      });

  Future<void> setCookiesFromBrowser(String browser) => _run(() async {
        final result =
            await _core.setOriginCookies(cookiesFromBrowser: browser);
        _cookiesFromBrowser =
            result['cookiesFromBrowser'] as String? ?? browser;
        _cookiesFile = null;
        await persistCookiesPreference(cookiesFromBrowser: _cookiesFromBrowser);
      });

  Future<void> clearCookies() => _run(() async {
        await _core.setOriginCookies();
        _cookiesFile = null;
        _cookiesFromBrowser = null;
        await persistCookiesPreference();
      });

  static const _pairingSections = [
    ShellSection.peers,
    ShellSection.pairingSession,
  ];

  Future<void> startPairing() => _run(
        () => _hub.runMutation<void>(
          invoke: () => _core.startPairingSession(),
          hardSections: _pairingSections,
        ),
      );

  Future<void> join({
    required String pin,
    String? peerUrl,
    String? sessionId,
  }) =>
      _run(
        () => _hub.runMutation<void>(
          invoke: () => _core.joinPairingSession(
            pin: pin,
            peerUrl: peerUrl,
            sessionId: sessionId,
          ),
          hardSections: _pairingSections,
        ),
      );

  Future<void> confirm() => _run(
        () => _hub.runMutation<void>(
          invoke: () async {
            final result = await _core.confirmPairingSession();
            if (result['waiting'] == true) {
              await Future<void>.delayed(trustRetryDelay);
              await _core.refreshPairingSessionTrust();
            }
          },
          hardSections: _pairingSections,
        ),
      );

  Future<void> unpair(String deviceId) => _run(
        () => _hub.runMutation<void>(
          invoke: () => _core.unpair(deviceId),
          hardSections: _pairingSections,
        ),
      );

  /// Self-rename: core event first, then prefs + bag folder relocate/restart.
  Future<void> renameLocalDevice(String rawName) => _run(() async {
        if (!canRenameLocalDevice) {
          throw StateError(
            'TUNEBAG_DEVICE_NAME overrides the device name for this launch',
          );
        }
        final sanitized = sanitizeDeviceName(rawName);
        if (sanitized == null) {
          throw ArgumentError('name required');
        }
        final previous = _deviceName ?? localDeviceName;
        final result = await _core.renameDevice(sanitized);
        final newName = (result['name'] as String?) ?? sanitized;
        final unchanged = result['unchanged'] == true;
        await persistDeviceName(newName);
        _deviceName = newName;
        if (!unchanged &&
            _coreSession != null &&
            sanitizeDeviceName(previous) != sanitizeDeviceName(newName)) {
          await _coreSession.stop();
          await relocateDeviceBagDirectory(
            oldName: previous,
            newName: newName,
          );
          final dataDir = await resolveDeviceBagDirectory(newName);
          await _coreSession.start(
            deviceName: newName,
            dataDir: dataDir,
          );
          await applyDeviceLibraryPrefs(_core);
          await _loadLibrarySettings();
        }
        await _hub.requestRefresh(ShellSection.peers, ApplyStrength.hard);
        await _core.refreshDiscovery();
      });

  String? _lastSyncSummary;
  String? get lastSyncSummary => _lastSyncSummary;

  /// Native NSD browse + core trust split. Peers surface paints from hub after.
  ///
  /// Uses [discovering], not [busy]: browse is 2.5–5s on empty LAN and must
  /// not freeze device settings / pairing / Sync on first Peers open.
  Future<void> refreshDiscovery() async {
    if (_disposed) {
      return;
    }
    _discovering = true;
    notifyListeners();
    try {
      await _core.refreshDiscovery();
      await _hub.requestRefresh(ShellSection.peers, ApplyStrength.hard);
    } catch (e) {
      _error = e.toString();
    } finally {
      _discovering = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  /// Event-log exchange with Peers; refreshes Peers seq chrome when done.
  Future<void> syncCatalog() => _run(() async {
        Future<void> body() async {
          _lastSyncSummary = null;
          final result = await _core.syncCatalog();
          final peerRows = asCoreJsonList(result['peers']);
          final failures = peerRows.where((p) => p['ok'] != true).toList();
          if (failures.isNotEmpty) {
            throw Exception(
              failures
                  .map((p) => '${p['name'] ?? p['id']}: ${p['error']}')
                  .join('; '),
            );
          }
          var applied = 0;
          var buffered = 0;
          var duplicates = 0;
          var ignored = 0;
          for (final p in peerRows) {
            applied += (p['applied'] as int?) ?? 0;
            buffered += (p['buffered'] as int?) ?? 0;
            duplicates += (p['duplicates'] as int?) ?? 0;
            ignored += (p['ignored'] as int?) ?? 0;
          }
          if (peerRows.isEmpty) {
            _lastSyncSummary =
                'No peer locators — pair again or set a locator below';
          } else {
            final extras = <String>[
              if (buffered > 0) 'buffered $buffered',
              if (ignored > 0) 'ignored $ignored',
              if (duplicates > 0) 'duplicates $duplicates',
            ];
            final suffix =
                extras.isEmpty ? '' : ' (${extras.join(', ')})';
            _lastSyncSummary =
                'Synced ${peerRows.length} peer(s), applied $applied events$suffix';
          }
          // Hard intake: seq watermarks are peersSnapshot-only and Sync may
          // have occupied the host lane so soft peers notices could not pull.
          await _hub.requestRefresh(ShellSection.peers, ApplyStrength.hard);
        }

        final online = _peerOnline;
        if (online != null) {
          await online.runWhileSyncing(body);
        } else {
          await body();
        }
      });

  Future<void> rememberPeerLocator({
    required String deviceId,
    required String url,
  }) =>
      _run(() => _hub.runMutation<void>(
            invoke: () => _core.rememberPeerLocator(
              deviceId: deviceId,
              url: url,
            ),
            hardSections: const [ShellSection.peers],
          ));

  Future<void> _run(Future<void> Function() action) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await action();
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _statusPoll?.cancel();
    _statusPoll = null;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }
}
