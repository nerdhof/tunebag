import '../device_core/device_core_client.dart';
import 'shell_view_hub.dart';

/// Owns the Device core lifecycle **and** the [ShellViewHub] attachment, so
/// the two cannot drift: the hub attaches after every `core.start` and
/// detaches before every `core.stop` (the host ends the notice subscription on
/// stop, so a restart must re-attach).
///
/// App bootstrap is the only caller; surfaces read the hub through
/// `ShellViewHubScope`.
class ShellCoreSession {
  ShellCoreSession({required this.core, required this.hub});

  final DeviceCoreClient core;
  final ShellViewHub hub;

  /// Device core only (no notice subscription). Prefer [attachHub] after first
  /// Flutter frame so EventChannel subscribe cannot block painting.
  Future<void> startCore({String? deviceName, String? dataDir}) async {
    await core.start(deviceName: deviceName, dataDir: dataDir);
  }

  /// Subscribe the hub to Device section notices (EventChannel).
  Future<void> attachHub() async {
    await hub.attach();
  }

  /// `core.start`, then `hub.attach()` (tests / callers that need both).
  Future<void> start({String? deviceName, String? dataDir}) async {
    await startCore(deviceName: deviceName, dataDir: dataDir);
    await attachHub();
  }

  /// Detach the hub, then `core.stop`.
  Future<void> stop() async {
    await hub.detach();
    await core.stop();
  }

  /// Core restart: stop, start, re-attach.
  Future<void> restart({String? deviceName, String? dataDir}) async {
    await stop();
    await start(deviceName: deviceName, dataDir: dataDir);
  }
}
