import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

const kDefaultDeviceName = 'Tunebag';
const kDeviceNamePreferenceKey = 'device_name';

/// Bags at or below this sqlite size are treated as empty seeds (Explore only).
const kEmptyBagSqliteBytes = 64 * 1024;

/// Resolves the Tunebag bag parent directory (ADR-0013).
///
/// Unix: ``$HOME/.tunebag``
/// Windows: ``%USERPROFILE%\.tunebag`` (``USERPROFILE`` preferred over ``HOMEPATH``).
String resolveTunebagRoot(Map<String, String> environment) {
  final home = environment['HOME'] ??
      environment['USERPROFILE'] ??
      environment['HOMEPATH'];
  if (home == null || home.trim().isEmpty) {
    throw StateError('No home directory in process environment');
  }
  return '${home.trim()}${Platform.pathSeparator}.tunebag';
}

/// Lists bag directories under ``root`` that contain ``tunebag.sqlite``.
List<({String name, int size, DateTime modified})> listBagCandidates(
  Directory root,
) {
  if (!root.existsSync()) {
    return const [];
  }
  final out = <({String name, int size, DateTime modified})>[];
  for (final entity in root.listSync().whereType<Directory>()) {
    final sqlite = File('${entity.path}${Platform.pathSeparator}tunebag.sqlite');
    if (!sqlite.existsSync()) {
      continue;
    }
    final stat = sqlite.statSync();
    out.add((
      name: entity.path.split(Platform.pathSeparator).last,
      size: stat.size,
      modified: stat.modified,
    ));
  }
  return out;
}

/// Chooses a bag name from on-disk candidates (ADR-0013 continuity).
///
/// - None → ``null`` (caller uses default).
/// - One → that name.
/// - Several → most recently modified among non-empty bags; else largest overall.
String? preferBagName(
  List<({String name, int size, DateTime modified})> candidates, {
  int emptySqliteBytes = kEmptyBagSqliteBytes,
}) {
  if (candidates.isEmpty) {
    return null;
  }
  if (candidates.length == 1) {
    return candidates.first.name;
  }
  final populated =
      candidates.where((c) => c.size > emptySqliteBytes).toList();
  final pool = populated.isNotEmpty ? populated : List.of(candidates);
  pool.sort((a, b) {
    final byTime = b.modified.compareTo(a.modified);
    if (byTime != 0) {
      return byTime;
    }
    return b.size.compareTo(a.size);
  });
  return pool.first.name;
}

bool bagLooksPopulated(
  String name,
  List<({String name, int size, DateTime modified})> candidates, {
  int emptySqliteBytes = kEmptyBagSqliteBytes,
}) {
  for (final c in candidates) {
    if (c.name == name) {
      return c.size > emptySqliteBytes;
    }
  }
  return false;
}

/// Resolves the primary Device name for ``~/.tunebag/<name>/`` (ADR-0013).
///
/// ``TUNEBAG_DEVICE_NAME`` (when non-blank) wins for this launch and does not
/// rewrite SharedPreferences, so a dogfood Shell can open a second bag without
/// sticky-overwriting the remembered daily-driver name.
///
/// Android/iOS bags live under the app documents sandbox ([resolveDeviceBagDirectory]);
/// there is no ``HOME`` / ``~/.tunebag`` scan. Pass [scanHomeBags] to override in tests.
Future<String> resolveDeviceName({
  SharedPreferences? preferences,
  Directory? tunebagRoot,
  Map<String, String>? environment,
  bool? scanHomeBags,
}) async {
  final env = environment ?? Platform.environment;
  final fromEnv = env['TUNEBAG_DEVICE_NAME']?.trim();
  if (fromEnv != null && fromEnv.isNotEmpty) {
    return fromEnv;
  }

  final prefs = preferences ?? await SharedPreferences.getInstance();
  final stored = prefs.getString(kDeviceNamePreferenceKey)?.trim();
  final scanBags =
      scanHomeBags ?? !(Platform.isAndroid || Platform.isIOS);
  final List<({String name, int size, DateTime modified})> candidates;
  if (!scanBags) {
    // Sandbox SKUs: bag path comes from path_provider, not $HOME/.tunebag.
    candidates = const [];
  } else if (tunebagRoot != null) {
    candidates = listBagCandidates(tunebagRoot);
  } else {
    candidates = listBagCandidates(Directory(resolveTunebagRoot(env)));
  }
  final preferred = preferBagName(candidates);

  if (stored != null && stored.isNotEmpty) {
    if (bagLooksPopulated(stored, candidates) ||
        preferred == null ||
        preferred == stored) {
      return stored;
    }
    // Prefs point at an empty seed while a real bag exists (first-run multi-bag miss).
  }

  final chosen = preferred ?? kDefaultDeviceName;
  await prefs.setString(kDeviceNamePreferenceKey, chosen);
  return chosen;
}
