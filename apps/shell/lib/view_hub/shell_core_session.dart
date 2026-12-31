import 'dart:async';

import '../cache/tunebag_online_coordinator.dart';
import '../device_core/device_core_client.dart';
import '../device_library_prefs.dart';
import '../playback/decode_port.dart';
import '../playback/media_session_port.dart';
import '../playback/shell_playback_controller.dart';
import 'shell_view_hub.dart';

/// Owns the Device core lifecycle **and** the [ShellViewHub] attachment, so
/// the two cannot drift: the hub attaches after every `core.start` and
/// detaches before every `core.stop` (the host ends the notice subscription on
/// stop, so a restart must re-attach).
///
/// Also the **Shell interactive-ready** module (CONTEXT glossary): the one
/// place that orders cold start, in [startInteractive].
///
/// Surfaces read the hub through `ShellViewHubScope`.
class ShellCoreSession {
  ShellCoreSession({required this.core, required this.hub});

  final DeviceCoreClient core;
  final ShellViewHub hub;

  /// Cold start up to interactive-ready. Completes once the hub holds
  /// Intents / Player / Playlog, media handlers are bound, the hub is attached
  /// and `coverPath` for Current has been issued (not answered) so Cover
  /// hydrate may have started. Does not wait for fill.
  ///
  /// [mount] paints the UI, before interactive-ready; it returns when the first
  /// frame is done, so the notice subscription cannot delay that frame.
  Future<void> startInteractive({
    String? deviceName,
    String? dataDir,
    Future<void> Function(DeviceCoreClient core) applyPrefs =
        applyDeviceLibraryPrefs,
    required Future<MediaSessionPort> Function() createMediaPort,
    required DecodePort decode,
    TunebagOnlineCoordinator? onlineFgs,
    required Future<void> Function(ShellPlaybackController playback) mount,
  }) async {
    // The OS media session needs no Device core, so it opens alongside start.
    final mediaPort = createMediaPort();
    // Awaited below; do not report it as unhandled if core.start throws first.
    mediaPort.ignore();
    await core.start(deviceName: deviceName, dataDir: dataDir);
    // Music dir + cookies prefs before first fill (default music root if unset).
    await applyPrefs(core);
    // mixesSnapshot on a full bag is ~30s+; keep soft mixes/cache off until
    // those tabs open so Playlog/Player/Intents are not starved.
    hub.deferHeavySoftRefresh();
    // Warm Tag picker catalog before Catalog's hard mixesSnapshot can starve
    // tagsSuggest on the host queue (projected available_tags; cheap RPC).
    unawaited(hub.prefetchAvailableTags());

    // Handlers are bound only now: a media key must not reach a stopped core.
    late final ShellPlaybackController playback;
    await Future.wait<void>([
      mediaPort.then((media) {
        playback = ShellPlaybackController(
          core: core,
          decode: decode,
          media: media,
        );
        return playback.bindMediaHandlers();
      }),
      _seedHub(),
    ]);

    // Before [mount]: pushes OS metered ahead of the fill request below.
    onlineFgs?.attach();
    await mount(playback);
    // Subscribe before coverPath, so the cover-ready notice is not missed.
    await hub.attach();
    _issueCurrentCover();
    // bridge_start does not kick Cache fill.
    unawaited(core.requestFill());
  }

  /// Confirmed snapshots before first frame, so surfaces do not paint an empty
  /// hub and race post-frame pulls on the host queue.
  Future<void> _seedHub() async {
    final intents = await core.intents();
    if (intents.isNotEmpty) {
      hub.playbackIntentId ??= intents.first.id;
    }
    await hub.requestRefresh(ShellSection.intents, ApplyStrength.hard);
    await hub.requestRefresh(ShellSection.player, ApplyStrength.hard);
    if (hub.playbackIntentId != null) {
      await hub.requestRefresh(ShellSection.playlog, ApplyStrength.hard);
    }
    // Rust playlog prefers mesh Focus over the pull hint; align hub scope so
    // Playlog remount / Player pulls do not stay on intents.first.
    final focused =
        hub.view(ShellSection.playlog).snapshot?['focused_intent_id'];
    if (focused is String) {
      hub.playbackIntentId = focused;
    }
  }

  void _issueCurrentCover() {
    final mixId = hub.view(ShellSection.player).snapshot?['current_mix_id'];
    if (mixId is String) {
      // Only the request matters here; the Player paints and reports errors.
      core.coverPath(mixId).ignore();
    }
  }

  /// `core.start`, then `hub.attach()` (restart path and tests).
  Future<void> start({String? deviceName, String? dataDir}) async {
    await core.start(deviceName: deviceName, dataDir: dataDir);
    await hub.attach();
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
