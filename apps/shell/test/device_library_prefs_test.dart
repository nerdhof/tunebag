import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_library_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('applyDeviceLibraryPrefs pushes music dir and cookies to core', () async {
    final root = await Directory.systemTemp.createTemp('tunebag_prefs_music_');
    addTearDown(() => root.delete(recursive: true));
    final music = p.join(root.path, 'lib');
    SharedPreferences.setMockInitialValues({
      kMusicDirPreferenceKey: music,
      kCookiesFromBrowserPreferenceKey: 'firefox',
    });
    final core = FakeDeviceCoreClient();
    await applyDeviceLibraryPrefs(core);
    expect(core.musicDirPath, music);
    expect(core.cookiesFromBrowser, 'firefox');
    expect(core.cookiesFile, isNull);
  });

  test('persistCookiesPreference clears the other source', () async {
    SharedPreferences.setMockInitialValues({});
    await persistCookiesPreference(cookiefile: '/tmp/cookies.txt');
    var prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kCookiesFilePreferenceKey), '/tmp/cookies.txt');
    expect(prefs.getString(kCookiesFromBrowserPreferenceKey), isNull);

    await persistCookiesPreference(cookiesFromBrowser: 'chrome');
    prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kCookiesFromBrowserPreferenceKey), 'chrome');
    expect(prefs.getString(kCookiesFilePreferenceKey), isNull);
  });
}
