import '../device_core/playback_core_client.dart';
import '../playback/shell_playback_controller.dart';

class PlaylogController {
  PlaylogController({
    required PlaybackCoreClient core,
    required ShellPlaybackController playback,
  })  : _core = core,
        _playback = playback;

  final PlaybackCoreClient _core;
  final ShellPlaybackController _playback;

  String? intentId;
  Map<String, dynamic>? snapshot;

  Future<void> refresh() async {
    final resolved = intentId ?? (await _core.intents()).firstOrNull?.id;
    if (resolved == null) {
      snapshot = null;
      return;
    }
    intentId = resolved;
    await _playback.selectIntent(resolved);
    snapshot = await _core.playlog(resolved);
  }

  Future<void> playRow(Map<String, dynamic> row) async {
    final id = row['id']?.toString();
    final intent = intentId;
    if (id == null || intent == null) {
      return;
    }
    final offset = row['offset'];
    if (offset is int && offset < 0) {
      await _playback.playMix(
        intentId: intent,
        mixId: id,
        timelineSeconds: 0,
      );
    } else {
      await _playback.playMix(intentId: intent, mixId: id);
    }
    await refresh();
  }

  Future<void> pauseCurrent() async {
    await _playback.pause();
    await refresh();
  }

  List<Map<String, dynamic>> get rows {
    final items = snapshot?['items'] as List<dynamic>? ?? [];
    return items.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }
}

extension _FirstOrNull<E> on List<E> {
  E? get firstOrNull => isEmpty ? null : first;
}