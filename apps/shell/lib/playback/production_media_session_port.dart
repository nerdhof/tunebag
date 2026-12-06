import 'dart:io';

import 'audio_service_media_session_port.dart';
import 'desktop_media_session_port.dart';
import 'media_session_port.dart';

/// Selects the desktop media integration for the running OS.
MediaSessionPort productionMediaSessionPort() {
  if (Platform.isLinux || Platform.isWindows) {
    return AudioServiceMediaSessionPort();
  }
  return DesktopMediaSessionPort();
}