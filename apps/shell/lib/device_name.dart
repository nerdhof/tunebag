import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'system_device_name.dart';

/// Pre-platform-default sticky name; recognized for upgrade only.
const kLegacyDefaultDeviceName = 'Tunebag';

const kDeviceNamePreferenceKey = 'device_name';

/// Bags at or below this sqlite size are treated as empty seeds (Explore only).
const kEmptyBagSqliteBytes = 64 * 1024;

/// Per-SKU fallback when the OS device name is unavailable.
String defaultDeviceNameForPlatform({
  bool? isAndroid,
  bool? isIOS,
  bool? isMacOS,
  bool? isLinux,
  bool? isWindows,
}) {
  final android = isAndroid ?? Platform.isAndroid;
  final ios = isIOS ?? Platform.isIOS;
  final macOS = isMacOS ?? Platform.isMacOS;
  final linux = isLinux ?? Platform.isLinux;
  final windows = isWindows ?? Platform.isWindows;
  if (android) return 'DoridBag';
  if (ios) return 'AppleBag';
  if (macOS) return 'MacBag';
  if (linux) return 'TuxBag';
  if (windows) return 'WinBag';
  return kLegacyDefaultDeviceName;
}

/// Path-safe device / bag folder name (CLI ``default_data_dir`` parity).
///
/// Returns ``null`` when the result would be empty after sanitize.
String? sanitizeDeviceName(String raw) {
  final safe = raw
      .trim()
      .replaceAll('/', '_')
      .replaceAll('\\', '_')
      .replaceAll('\u0000', '_');
  if (safe.isEmpty) return null;
  return safe;
}

/// Sticky prefs write for a user-chosen device display / bag name.
Future<void> persistDeviceName(
  String name, {
  SharedPreferences? preferences,
}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  await prefs.setString(kDeviceNamePreferenceKey, name);
}

/// True when ``TUNEBAG_DEVICE_NAME`` overrides the launch name (rename UI off).
bool deviceNameEnvOverrideActive({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final fromEnv = env['TUNEBAG_DEVICE_NAME']?.trim();
  return fromEnv != null && fromEnv.isNotEmpty;
}

bool isUpgradeableDefaultDeviceName(
  String name, {
  required String platformDefault,
}) {
  return name == kLegacyDefaultDeviceName || name == platformDefault;
}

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

/// Renames a legacy/platform-default bag folder to [chosen] when safe.
void maybeRenameDefaultBagDirectory({
  required Directory root,
  required String chosen,
  required Iterable<String> previousDefaults,
}) {
  if (!root.existsSync()) return;
  final target =
      Directory('${root.path}${Platform.pathSeparator}$chosen');
  if (target.existsSync()) return;
  for (final previous in previousDefaults) {
    if (previous == chosen) continue;
    final source =
        Directory('${root.path}${Platform.pathSeparator}$previous');
    if (!source.existsSync()) continue;
    try {
      source.renameSync(target.path);
      return;
    } on FileSystemException {
      // Best-effort; leave the old folder if rename fails.
      return;
    }
  }
}

/// Resolves the primary Device name for ``~/.tunebag/<name>/`` (ADR-0013).
///
/// ``TUNEBAG_DEVICE_NAME`` (when non-blank) wins for this launch and does not
/// rewrite SharedPreferences, so a dogfood Shell can open a second bag without
/// sticky-overwriting the remembered daily-driver name.
///
/// Android/iOS bags live under the app documents sandbox ([resolveDeviceBagDirectory]);
/// there is no ``HOME`` / ``~/.tunebag`` scan. Pass [scanHomeBags] to override in tests.
///
/// [systemDeviceName] injects the OS display name (production: MethodChannel).
/// [bagParentForRename] is the ``.tunebag`` directory used when upgrading a
/// sticky default name so the on-disk bag is not orphaned.
Future<String> resolveDeviceName({
  SharedPreferences? preferences,
  Directory? tunebagRoot,
  Map<String, String>? environment,
  bool? scanHomeBags,
  Future<String?> Function()? systemDeviceName,
  Directory? bagParentForRename,
  String? platformDefault,
}) async {
  final env = environment ?? Platform.environment;
  final fromEnv = env['TUNEBAG_DEVICE_NAME']?.trim();
  if (fromEnv != null && fromEnv.isNotEmpty) {
    return fromEnv;
  }

  final platformFallback =
      platformDefault ?? defaultDeviceNameForPlatform();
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
  // A sole on-disk "Tunebag"/"DoridBag"/… folder is not a user-chosen name;
  // ignore it so system / platform fallback can upgrade and rename.
  final preferredRaw = preferBagName(candidates);
  final preferred =
      (preferredRaw != null &&
              isUpgradeableDefaultDeviceName(
                preferredRaw,
                platformDefault: platformFallback,
              ))
          ? null
          : preferredRaw;

  if (stored != null && stored.isNotEmpty) {
    final upgradeable = isUpgradeableDefaultDeviceName(
      stored,
      platformDefault: platformFallback,
    );
    if (!upgradeable) {
      if (bagLooksPopulated(stored, candidates) ||
          preferred == null ||
          preferred == stored) {
        return stored;
      }
      // Prefs point at an empty seed while a real bag exists (first-run multi-bag miss).
    }
    // Legacy/platform default sticky prefs fall through to re-resolve.
  }

  final fetchSystem = systemDeviceName ?? fetchSystemDeviceName;
  final systemRaw = await fetchSystem();
  final systemSanitized =
      systemRaw == null ? null : sanitizeDeviceName(systemRaw);

  final chosen = preferred ?? systemSanitized ?? platformFallback;
  final renameRoot = bagParentForRename ??
      tunebagRoot ??
      (scanBags ? Directory(resolveTunebagRoot(env)) : null);
  if (renameRoot != null) {
    maybeRenameDefaultBagDirectory(
      root: renameRoot,
      chosen: chosen,
      previousDefaults: {
        kLegacyDefaultDeviceName,
        platformFallback,
        if (stored != null && stored.isNotEmpty) stored,
      },
    );
  }
  await prefs.setString(kDeviceNamePreferenceKey, chosen);
  return chosen;
}
