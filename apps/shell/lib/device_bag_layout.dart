import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'device_name.dart';

/// Parent of per-device bag folders (``…/.tunebag``), without the device name.
Future<Directory> resolveTunebagBagParent() async {
  if (Platform.isAndroid || Platform.isIOS) {
    final docs = await getApplicationDocumentsDirectory();
    return Directory(p.join(docs.path, '.tunebag'));
  }
  final home = Platform.environment['HOME'] ??
      Platform.environment['USERPROFILE'] ??
      Platform.environment['HOMEPATH'];
  if (home == null || home.trim().isEmpty) {
    throw StateError('Cannot resolve Tunebag data directory');
  }
  return Directory(p.join(home.trim(), '.tunebag'));
}

/// Resolves the on-disk bag root for ``tunebag.sqlite`` + ``tls/`` (ADR-0013).
///
/// Desktop: ``~/.tunebag/<deviceName>/``. Android/iOS: app documents sandbox (no ``HOME``).
Future<String> resolveDeviceBagDirectory(String deviceName) async {
  final sanitized = sanitizeDeviceName(deviceName) ??
      defaultDeviceNameForPlatform();
  final parent = await resolveTunebagBagParent();
  return p.join(parent.path, sanitized);
}

/// Move the bag folder after a display-name rename (core must be stopped).
Future<void> relocateDeviceBagDirectory({
  required String oldName,
  required String newName,
}) async {
  final oldPath = await resolveDeviceBagDirectory(oldName);
  final newPath = await resolveDeviceBagDirectory(newName);
  if (oldPath == newPath) {
    return;
  }
  final source = Directory(oldPath);
  final target = Directory(newPath);
  if (target.existsSync()) {
    throw StateError('Bag already exists at $newPath');
  }
  if (source.existsSync()) {
    source.renameSync(newPath);
  }
}
