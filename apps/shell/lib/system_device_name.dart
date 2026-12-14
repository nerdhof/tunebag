import 'package:flutter/services.dart';

const _channel = MethodChannel('dev.tunebag/device_core');

/// Reads the OS user-visible device / computer name via TunebagDeviceCore.
///
/// Returns ``null`` when the channel is missing, errors, or the OS name is blank.
Future<String?> fetchSystemDeviceName() async {
  try {
    final raw = await _channel.invokeMethod<String>('systemDeviceName');
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}
