import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'device_bag_layout.dart';

/// MethodChannel for POSIX paths that Rust Cache can use (not SAF tree URIs).
const kDevicePathsChannel = 'dev.tunebag/device_paths';

/// True when [path] can be created and written via Dart `dart:io` (same class of
/// access Rust `std::fs` needs). SAF-reconstructed Android paths fail this.
Future<bool> probeMusicDirWritable(String path) async {
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    return false;
  }
  try {
    final dir = Directory(trimmed);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final probe = File(p.join(dir.path, '.tunebag_write_probe'));
    await probe.writeAsString('ok', flush: true);
    await probe.delete();
    return true;
  } catch (_) {
    return false;
  }
}

/// Default audio root: ``<bagDir>/music``.
Future<String> resolveDefaultMusicDir(String deviceName) async {
  final bag = await resolveDeviceBagDirectory(deviceName);
  return p.join(bag, 'music');
}

/// App external media music root (``…/Android/media/<pkg>/music``).
///
/// POSIX-writable without all-files access; other apps may scan it.
Future<String> resolveAndroidSharedMediaMusicDir({
  MethodChannel? channel,
}) async {
  final ch = channel ?? const MethodChannel(kDevicePathsChannel);
  final path = await ch.invokeMethod<String>('sharedMediaMusicDir');
  if (path == null || path.trim().isEmpty) {
    throw StateError('sharedMediaMusicDir returned empty');
  }
  return path.trim();
}
