import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

const kDefaultDeviceName = 'Tunebag';
const kDeviceNamePreferenceKey = 'device_name';

/// Resolves the primary Device name for `~/.tunebag/<name>/` (ADR-0013).
Future<String> resolveDeviceName({SharedPreferences? preferences}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  final stored = prefs.getString(kDeviceNamePreferenceKey);
  if (stored != null && stored.trim().isNotEmpty) {
    return stored.trim();
  }

  final fromBag = _singleExistingBagName();
  if (fromBag != null) {
    await prefs.setString(kDeviceNamePreferenceKey, fromBag);
    return fromBag;
  }

  await prefs.setString(kDeviceNamePreferenceKey, kDefaultDeviceName);
  return kDefaultDeviceName;
}

String? _singleExistingBagName() {
  if (Platform.isAndroid) {
    return null;
  }
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) {
    return null;
  }
  final root = Directory('$home/.tunebag');
  if (!root.existsSync()) {
    return null;
  }
  final candidates = root
      .listSync()
      .whereType<Directory>()
      .where((dir) => File('${dir.path}/tunebag.sqlite').existsSync())
      .toList();
  if (candidates.length == 1) {
    return candidates.first.path.split(Platform.pathSeparator).last;
  }
  return null;
}