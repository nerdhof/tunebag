import 'package:shared_preferences/shared_preferences.dart';

import 'device_core/device_core_client.dart';
import 'device_music_dir.dart';

const kMusicDirPreferenceKey = 'music_dir';
const kCookiesFilePreferenceKey = 'cookies_file';
const kCookiesFromBrowserPreferenceKey = 'cookies_from_browser';

Future<String?> loadMusicDirPreference({
  SharedPreferences? preferences,
}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  final value = prefs.getString(kMusicDirPreferenceKey)?.trim();
  if (value == null || value.isEmpty) {
    return null;
  }
  return value;
}

Future<void> persistMusicDirPreference(
  String? path, {
  SharedPreferences? preferences,
}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  if (path == null || path.trim().isEmpty) {
    await prefs.remove(kMusicDirPreferenceKey);
  } else {
    await prefs.setString(kMusicDirPreferenceKey, path.trim());
  }
}

Future<({String? cookiefile, String? cookiesFromBrowser})>
    loadCookiesPreference({
  SharedPreferences? preferences,
}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  final file = prefs.getString(kCookiesFilePreferenceKey)?.trim();
  final browser = prefs.getString(kCookiesFromBrowserPreferenceKey)?.trim();
  return (
    cookiefile: (file == null || file.isEmpty) ? null : file,
    cookiesFromBrowser: (browser == null || browser.isEmpty) ? null : browser,
  );
}

Future<void> persistCookiesPreference({
  String? cookiefile,
  String? cookiesFromBrowser,
  SharedPreferences? preferences,
}) async {
  final prefs = preferences ?? await SharedPreferences.getInstance();
  if (cookiefile != null && cookiefile.trim().isNotEmpty) {
    await prefs.setString(kCookiesFilePreferenceKey, cookiefile.trim());
    await prefs.remove(kCookiesFromBrowserPreferenceKey);
  } else if (cookiesFromBrowser != null &&
      cookiesFromBrowser.trim().isNotEmpty) {
    await prefs.setString(
      kCookiesFromBrowserPreferenceKey,
      cookiesFromBrowser.trim(),
    );
    await prefs.remove(kCookiesFilePreferenceKey);
  } else {
    await prefs.remove(kCookiesFilePreferenceKey);
    await prefs.remove(kCookiesFromBrowserPreferenceKey);
  }
}

/// Apply persisted music dir + cookies to a started Device core (before fill).
///
/// Drops a persisted music path that is no longer POSIX-writable (e.g. an old
/// Android SAF reconstruction) so startup does not fail with ENOENT.
Future<void> applyDeviceLibraryPrefs(DeviceCoreClient core) async {
  final music = await loadMusicDirPreference();
  if (music != null) {
    if (await probeMusicDirWritable(music)) {
      await core.setMusicDir(music);
    } else {
      await persistMusicDirPreference(null);
    }
  }
  final cookies = await loadCookiesPreference();
  if (cookies.cookiefile != null || cookies.cookiesFromBrowser != null) {
    await core.setOriginCookies(
      cookiefile: cookies.cookiefile,
      cookiesFromBrowser: cookies.cookiesFromBrowser,
    );
  }
}

/// Labels for desktop browser cookie pulldown (yt-dlp `--cookies-from-browser`).
const kBrowserCookieChoices = <String>[
  'chrome',
  'firefox',
  'brave',
  'edge',
];
