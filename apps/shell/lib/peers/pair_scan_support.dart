import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

/// Camera QR scan is available on Android, iOS, and macOS (not web/Linux/Windows).
bool get supportsPairQrScan {
  if (kIsWeb) {
    return false;
  }
  return Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
}
