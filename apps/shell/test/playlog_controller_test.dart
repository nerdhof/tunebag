import 'package:flutter_test/flutter_test.dart';
import 'package:tunebag_shell/device_core/playback_core_client.dart';
import 'package:tunebag_shell/playback/decode_port.dart';
import 'package:tunebag_shell/playback/media_session_port.dart';
import 'package:tunebag_shell/playback/shell_playback_controller.dart';
import 'package:tunebag_shell/playlog/playlog_controller.dart';

import 'shell_playback_controller_test.dart';

void main() {
  test('refresh loads playlog rows from core', () async {
    final core = FakePlaybackCoreClient();
    final playback = ShellPlaybackController(
      core: core,
      decode: FakeDecodePort(),
      media: FakeMediaSessionPort(),
    );
    final controller = PlaylogController(core: core, playback: playback);

    await controller.refresh();

    expect(controller.rows, isNotEmpty);
    expect(controller.intentId, 'intent-1');
  });

  test('playRow delegates to playback orchestrator', () async {
    final core = FakePlaybackCoreClient();
    final decode = FakeDecodePort();
    final playback = ShellPlaybackController(
      core: core,
      decode: decode,
      media: FakeMediaSessionPort(),
    );
    final controller = PlaylogController(core: core, playback: playback);
    await controller.refresh();

    await controller.playRow(controller.rows.first);

    expect(decode.loadCalls, 1);
  });
}