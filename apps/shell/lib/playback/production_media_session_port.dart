import 'dart:io';

import 'audio_service_media_session_port.dart';
import 'desktop_media_session_port.dart';
import 'linux_windows_audio_service_media_session_port.dart';
import 'media_session_port.dart';
import 'tunebag_audio_handler.dart';

/// Selects the production media integration for the running OS.
Future<MediaSessionPort> productionMediaSessionPort() async {
  // Android / iOS / macOS share Darwin+Android audio_service Now Playing.
  if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
    return AudioServiceMediaSessionPort.create();
  }
  if (Platform.isLinux || Platform.isWindows) {
    final handler = await initTunebagAudioService();
    LinuxWindowsAudioServiceMediaSessionPort.registerHandler(handler);
    return LinuxWindowsAudioServiceMediaSessionPort();
  }
  return DesktopMediaSessionPort();
}