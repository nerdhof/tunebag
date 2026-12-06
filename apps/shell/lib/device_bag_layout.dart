import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Resolves the on-disk bag root for ``tunebag.sqlite`` + ``tls/`` (ADR-0013).
///
/// Desktop: ``~/.tunebag/<deviceName>/``. Android/iOS: app documents sandbox (no ``HOME``).
Future<String> resolveDeviceBagDirectory(String deviceName) async {
  final sanitized = deviceName.trim().isEmpty ? 'Tunebag' : deviceName.trim();
  if (Platform.isAndroid || Platform.isIOS) {
    final docs = await getApplicationDocumentsDirectory();
    return p.join(docs.path, '.tunebag', sanitized);
  }
  final home = Platform.environment['HOME'];
  if (home != null && home.isNotEmpty) {
    return p.join(home, '.tunebag', sanitized);
  }
  throw StateError('Cannot resolve Tunebag data directory');
}