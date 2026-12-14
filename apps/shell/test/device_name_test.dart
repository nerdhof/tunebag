import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tunebag_shell/device_name.dart';

void main() {
  group('resolveTunebagRoot', () {
    test('uses HOME on Unix', () {
      expect(
        resolveTunebagRoot({'HOME': '/home/alice'}),
        '/home/alice${Platform.pathSeparator}.tunebag',
      );
    });

    test('uses USERPROFILE on Windows when HOME absent', () {
      expect(
        resolveTunebagRoot({'USERPROFILE': r'C:\Users\alice'}),
        'C:\\Users\\alice${Platform.pathSeparator}.tunebag',
      );
    });

    test('throws when no home directory in environment', () {
      expect(
        () => resolveTunebagRoot({}),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('defaultDeviceNameForPlatform', () {
    test('returns per-OS Bag fallbacks', () {
      expect(
        defaultDeviceNameForPlatform(
          isAndroid: true,
          isIOS: false,
          isMacOS: false,
          isLinux: false,
          isWindows: false,
        ),
        'DoridBag',
      );
      expect(
        defaultDeviceNameForPlatform(
          isAndroid: false,
          isIOS: true,
          isMacOS: false,
          isLinux: false,
          isWindows: false,
        ),
        'AppleBag',
      );
      expect(
        defaultDeviceNameForPlatform(
          isAndroid: false,
          isIOS: false,
          isMacOS: true,
          isLinux: false,
          isWindows: false,
        ),
        'MacBag',
      );
      expect(
        defaultDeviceNameForPlatform(
          isAndroid: false,
          isIOS: false,
          isMacOS: false,
          isLinux: true,
          isWindows: false,
        ),
        'TuxBag',
      );
      expect(
        defaultDeviceNameForPlatform(
          isAndroid: false,
          isIOS: false,
          isMacOS: false,
          isLinux: false,
          isWindows: true,
        ),
        'WinBag',
      );
    });
  });

  group('sanitizeDeviceName', () {
    test('strips path separators and rejects empty', () {
      expect(sanitizeDeviceName('  wabaz  '), 'wabaz');
      expect(sanitizeDeviceName('a/b\\c'), 'a_b_c');
      expect(sanitizeDeviceName('   '), isNull);
    });
  });

  group('preferBagName', () {
    test('returns null when empty', () {
      expect(preferBagName(const []), isNull);
    });

    test('returns sole bag', () {
      expect(
        preferBagName([
          (
            name: 'laptop',
            size: 100,
            modified: DateTime(2024),
          ),
        ]),
        'laptop',
      );
    });

    test('prefers newest among populated bags', () {
      expect(
        preferBagName([
          (
            name: 'testing',
            size: 10 * 1024 * 1024,
            modified: DateTime(2024, 1, 1),
          ),
          (
            name: 'laptop',
            size: 9 * 1024 * 1024,
            modified: DateTime(2026, 12, 6),
          ),
          (
            name: 'Tunebag',
            size: 4096,
            modified: DateTime(2026, 12, 7),
          ),
        ]),
        'laptop',
      );
    });
  });

  group('resolveDeviceName', () {
    late Directory tmpRoot;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      tmpRoot = Directory.systemTemp.createTempSync('tunebag-bags-');
    });

    tearDown(() {
      if (tmpRoot.existsSync()) {
        tmpRoot.deleteSync(recursive: true);
      }
    });

    void writeBag(String name, {required int size, DateTime? modified}) {
      final dir = Directory('${tmpRoot.path}/$name')..createSync();
      final file = File('${dir.path}/tunebag.sqlite')
        ..writeAsBytesSync(List<int>.filled(size, 1));
      if (modified != null) {
        file.setLastModifiedSync(modified);
      }
    }

    test('TUNEBAG_DEVICE_NAME wins over prefs and on-disk bags', () async {
      writeBag('laptop', size: 2 * 1024 * 1024);
      SharedPreferences.setMockInitialValues({
        kDeviceNamePreferenceKey: 'laptop',
      });
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        environment: {'TUNEBAG_DEVICE_NAME': 'rust-shell'},
        systemDeviceName: () async => 'ignored-system',
        platformDefault: 'MacBag',
      );
      expect(name, 'rust-shell');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kDeviceNamePreferenceKey), 'laptop');
    });

    test('ignores blank TUNEBAG_DEVICE_NAME', () async {
      writeBag('laptop', size: 1000);
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        environment: {'TUNEBAG_DEVICE_NAME': '  '},
        systemDeviceName: () async => null,
        platformDefault: 'MacBag',
      );
      expect(name, 'laptop');
    });

    test('uses system device name when no bags', () async {
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        systemDeviceName: () async => 'wabaz',
        platformDefault: 'DoridBag',
      );
      expect(name, 'wabaz');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kDeviceNamePreferenceKey), 'wabaz');
    });

    test('falls back to platform Bag when system name blank', () async {
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        systemDeviceName: () async => '  ',
        platformDefault: 'DoridBag',
      );
      expect(name, 'DoridBag');
    });

    test('picks sole existing bag', () async {
      writeBag('laptop', size: 1000);
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        systemDeviceName: () async => 'wabaz',
        platformDefault: 'MacBag',
      );
      expect(name, 'laptop');
    });

    test('migrates empty Tunebag prefs to newest populated bag', () async {
      writeBag(
        'testing',
        size: 2 * 1024 * 1024,
        modified: DateTime(2024, 1, 1),
      );
      writeBag(
        'laptop',
        size: 2 * 1024 * 1024,
        modified: DateTime(2026, 12, 6),
      );
      writeBag('Tunebag', size: 4096, modified: DateTime(2026, 12, 7));
      SharedPreferences.setMockInitialValues({
        kDeviceNamePreferenceKey: 'Tunebag',
      });
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        systemDeviceName: () async => null,
        platformDefault: 'MacBag',
      );
      expect(name, 'laptop');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kDeviceNamePreferenceKey), 'laptop');
    });

    test('sticky Tunebag prefs upgrade to system name and rename bag', () async {
      writeBag('Tunebag', size: 2 * 1024 * 1024);
      SharedPreferences.setMockInitialValues({
        kDeviceNamePreferenceKey: 'Tunebag',
      });
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        bagParentForRename: tmpRoot,
        systemDeviceName: () async => 'wabaz',
        platformDefault: 'DoridBag',
        scanHomeBags: false,
      );
      expect(name, 'wabaz');
      expect(Directory('${tmpRoot.path}/wabaz').existsSync(), isTrue);
      expect(Directory('${tmpRoot.path}/Tunebag').existsSync(), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kDeviceNamePreferenceKey), 'wabaz');
    });

    test('sole Tunebag bag on desktop upgrades to system name', () async {
      writeBag('Tunebag', size: 2 * 1024 * 1024);
      SharedPreferences.setMockInitialValues({
        kDeviceNamePreferenceKey: 'Tunebag',
      });
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        systemDeviceName: () async => 'wabaz',
        platformDefault: 'MacBag',
      );
      expect(name, 'wabaz');
      expect(Directory('${tmpRoot.path}/wabaz').existsSync(), isTrue);
      expect(Directory('${tmpRoot.path}/Tunebag').existsSync(), isFalse);
    });

    test('keeps stored populated preference', () async {
      writeBag('laptop', size: 2 * 1024 * 1024);
      writeBag('testing', size: 3 * 1024 * 1024);
      SharedPreferences.setMockInitialValues({
        kDeviceNamePreferenceKey: 'laptop',
      });
      final name = await resolveDeviceName(
        tunebagRoot: tmpRoot,
        systemDeviceName: () async => 'wabaz',
        platformDefault: 'MacBag',
      );
      expect(name, 'laptop');
    });

    test('sandbox layout uses system name without scanning bags', () async {
      writeBag('laptop', size: 2 * 1024 * 1024);
      final name = await resolveDeviceName(
        environment: const {},
        scanHomeBags: false,
        systemDeviceName: () async => 'wabaz',
        platformDefault: 'DoridBag',
      );
      expect(name, 'wabaz');
    });

    test('sandbox falls back to DoridBag without system name', () async {
      final name = await resolveDeviceName(
        environment: const {},
        scanHomeBags: false,
        systemDeviceName: () async => null,
        platformDefault: 'DoridBag',
      );
      expect(name, 'DoridBag');
    });
  });
}
