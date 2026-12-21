import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tunebag_shell/device_core/device_core_fake.dart';
import 'package:tunebag_shell/device_library_prefs.dart';
import 'package:tunebag_shell/device_music_dir.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('probeMusicDirWritable accepts a creatable directory', () async {
    final root = await Directory.systemTemp.createTemp('tunebag_music_ok_');
    addTearDown(() => root.delete(recursive: true));
    final music = Directory(p.join(root.path, 'music'));
    expect(await probeMusicDirWritable(music.path), isTrue);
    expect(await music.exists(), isTrue);
  });

  test('probeMusicDirWritable rejects empty and missing parents', () async {
    expect(await probeMusicDirWritable(''), isFalse);
    expect(await probeMusicDirWritable('   '), isFalse);
    // Unwritable / nonexistent mount-style path (no permission to create).
    expect(
      await probeMusicDirWritable('/proc/tunebag_no_such_music_root'),
      isFalse,
    );
  });

  test('resolveAndroidSharedMediaMusicDir reads the device_paths channel',
      () async {
    final binding = TestDefaultBinaryMessengerBinding.instance;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel(kDevicePathsChannel),
      (call) async {
        expect(call.method, 'sharedMediaMusicDir');
        return '/tmp/fake-android-media/music';
      },
    );
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(kDevicePathsChannel),
        null,
      );
    });

    final path = await resolveAndroidSharedMediaMusicDir();
    expect(path, '/tmp/fake-android-media/music');
  });

  test('applyDeviceLibraryPrefs drops a non-writable music preference',
      () async {
    SharedPreferences.setMockInitialValues({
      kMusicDirPreferenceKey: '/proc/tunebag_no_such_music_root',
      kCookiesFromBrowserPreferenceKey: 'firefox',
    });
    final core = FakeDeviceCoreClient();
    final before = core.musicDirPath;
    await applyDeviceLibraryPrefs(core);
    expect(core.musicDirPath, before);
    expect(core.cookiesFromBrowser, 'firefox');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kMusicDirPreferenceKey), isNull);
  });
}
