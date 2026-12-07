import 'dart:async';

import 'package:flutter/foundation.dart';

import '../device_core/device_core_client.dart';
import '../device_core/device_core_peers_cache.dart';
import '../view_hub/shell_view_hub.dart';

/// Peers + pairing_session chrome painted from [ShellViewHub].
///
/// Verbs (offer / join / confirm / unpair / Sync) stay Device core calls.
/// Successful pairing verbs request **hard** hub intake for the sections they
/// change; Device notices keep both sections fresh in between. There is no
/// manual reload path. Sync is Event-log exchange only: it does not reload
/// the UI (Catalog/Peer changes arrive as section notices).
class PeersController extends ChangeNotifier {
  PeersController({
    required DeviceCoreClient core,
    required ShellViewHub hub,
    this.trustRetryDelay = const Duration(seconds: 1),
  })  : _core = core,
        _hub = hub {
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
  }

  final DeviceCoreClient _core;
  final ShellViewHub _hub;

  /// Pause before the second trust poll when Confirm reports `waiting`.
  final Duration trustRetryDelay;

  late final List<StreamSubscription<HubViewEvent>> _subs;
  bool _disposed = false;

  bool _busy = false;
  String? _error;

  bool get busy => _busy;
  String? get error => _error;

  CoreJson? get snapshot => _hub.view(ShellSection.peers).snapshot;
  CoreJson? get session => _hub.view(ShellSection.pairingSession).snapshot;

  List<CoreJson> get peers => asCoreJsonList(snapshot?['peers']);
  List<CoreJson> get candidates => asCoreJsonList(snapshot?['candidates']);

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

  Future<void> join({required String pin, String? peerUrl}) => _run(
        () => _hub.runMutation<void>(
          invoke: () => _core.joinPairingSession(pin: pin, peerUrl: peerUrl),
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

  /// Event-log exchange with Peers. Not a UI reload.
  Future<void> syncCatalog() => _run(_core.syncCatalog);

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
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }
}
